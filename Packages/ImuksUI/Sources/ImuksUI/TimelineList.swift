import ImuksData
import ImuksModels
import SwiftUI

/// What rows need besides their own content.
struct TimelineContext {
    let room: RoomModel
    let media: MediaStore?
    /// Only two people here: no need to say who's who.
    let isDirect: Bool
    let openImage: (Media) -> Void
    let delete: (MessageItem) -> Void
    let pickReaction: (MessageItem) -> Void
}

/// The messages, from the bottom up. SwiftUI's own lists can't yet keep still while history is added above,
/// so this is a table turned upside down, its rows turned back: the newest message is its first row, and
/// older ones only ever go on at its far end, where nothing on screen depends on them.
struct TimelineList: UIViewControllerRepresentable {
    let room: RoomModel
    /// Newest first.
    let rows: [TimelineRow]
    let target: RoomModel.ScrollTarget?
    let hasOlder: Bool
    let insets: EdgeInsets
    let context: TimelineContext
    @Binding var isAtBottom: Bool

    func makeUIViewController(context: Context) -> TimelineController { TimelineController(context: self.context) }

    func updateUIViewController(_ controller: TimelineController, context: Context) {
        controller.onBottomChange = { isAtBottom in
            // Not while SwiftUI is updating.
            Task { if self.isAtBottom != isAtBottom { withAnimation { self.isAtBottom = isAtBottom } } }
        }
        controller.context = self.context
        // Along with the keyboard, or the composer growing.
        let insets = insets
        if controller.isOnScreen {
            context.animate { controller.setInsets(top: insets.top, bottom: insets.bottom) }
        } else {
            controller.setInsets(top: insets.top, bottom: insets.bottom)
        }
        controller.show(rows, hasOlder: hasOlder)
        controller.scroll(to: target)
    }
}

/// Without a safe area: rows near the edges of the screen would be made taller by it.
private final class TimelineTable: UITableView {
    override var safeAreaInsets: UIEdgeInsets { .zero }
}

final class TimelineController: UIViewController, UITableViewDelegate, UIGestureRecognizerDelegate {
    private static let flip = CGAffineTransform(scaleX: 1, y: -1)

    var context: TimelineContext
    var onBottomChange: (Bool) -> Void = { _ in }

    var isOnScreen: Bool { viewIfLoaded?.window != nil }

    private let table = TimelineTable(frame: .zero, style: .plain)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var rows: [TimelineRow] = []
    private var byID: [String: TimelineRow] = [:]
    /// Measured ones, so that rows off screen are where the table thinks they are.
    private var heights: [String: CGFloat] = [:]
    private var target: RoomModel.ScrollTarget?
    private var isAtBottom = true
    private var swiping: (path: IndexPath, message: MessageItem)?
    private var isFarEnough = false
    private lazy var source = UITableViewDiffableDataSource<Int, String>(tableView: table) { [weak self] table, path, id in
        let cell = table.dequeueReusableCell(withIdentifier: "row", for: path)
        self?.fill(cell, id)
        return cell
    }

    init(context: TimelineContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("Not from a storyboard") }

    override func loadView() { view = table }

    override func viewDidLoad() {
        super.viewDidLoad()
        table.transform = Self.flip
        table.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        table.separatorStyle = .none
        table.allowsSelection = false
        table.backgroundColor = .systemBackground
        table.contentInsetAdjustmentBehavior = .never
        table.keyboardDismissMode = .interactive
        table.scrollsToTop = false // its top is the newest message
        table.insetsContentViewsToSafeArea = false
        // The system's takes the flipped table's ends for each other, and fades all of it: see `TopFade`.
        table.topEdgeEffect.isHidden = true
        table.bottomEdgeEffect.isHidden = true
        table.delegate = self
        source.defaultRowAnimation = .top
        spinner.frame.size.height = 44
        spinner.startAnimating()
        let swipe = UIPanGestureRecognizer(target: self, action: #selector(swiped))
        swipe.delegate = self
        table.addGestureRecognizer(swipe)
    }

    /// The same for what's inside the rows, which gets its own from here.
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        guard let outer = parent?.view.safeAreaInsets, additionalSafeAreaInsets.top != -outer.top else { return }
        additionalSafeAreaInsets = UIEdgeInsets(top: -outer.top, left: -outer.left, bottom: -outer.bottom, right: -outer.right)
    }

    private func fill(_ cell: UITableViewCell, _ id: String) {
        guard let row = byID[id] else { return }
        let context = context
        cell.backgroundColor = .clear
        cell.contentConfiguration = UIHostingConfiguration {
            TimelineRowView(row: row, context: context).environment(\.media, context.media).ignoresSafeArea()
        }
        .margins(.all, 0)
        .minSize(width: 0, height: 0)
        cell.contentView.transform = Self.flip
    }

    // MARK: Content

    func show(_ new: [TimelineRow], hasOlder: Bool) {
        let footer = hasOlder && !new.isEmpty ? spinner : nil
        if table.tableFooterView !== footer { table.tableFooterView = footer }
        guard new != rows else { return }
        let old = byID
        let arrived = !rows.isEmpty && new.first?.id != rows.first?.id
        rows = new
        byID = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { $1 })

        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(new.map(\.id))
        snapshot.reconfigureItems(new.filter { row in old[row.id].map { $0 != row } ?? false }.map(\.id))

        let anchor = isAtBottom ? nil : anchor()
        let animates = isAtBottom && arrived && view.window != nil && !UIAccessibility.isReduceMotionEnabled
        source.apply(snapshot, animatingDifferences: animates)
        // Reading further up: what arrives below mustn't push it away.
        if let anchor, let path = source.indexPath(for: anchor.id) {
            table.layoutIfNeeded()
            let moved = table.rectForRow(at: path).minY - table.contentOffset.y - anchor.y
            if abs(moved) > 0.5 { table.contentOffset.y += moved }
        }
        // A page of nothing to show leaves the end as near as it was.
        Task { loadOlderIfNear() }
    }

    /// The lowest row on screen, and where it is.
    private func anchor() -> (id: String, y: CGFloat)? {
        for path in table.indexPathsForVisibleRows ?? [] {
            if let id = source.itemIdentifier(for: path), byID[id] != nil {
                return (id, table.rectForRow(at: path).minY - table.contentOffset.y)
            }
        }
        return nil
    }

    func setInsets(top: CGFloat, bottom: CGFloat) {
        // Upside down.
        let insets = UIEdgeInsets(top: bottom + 8, left: 0, bottom: top + 8, right: 0)
        guard table.contentInset != insets else { return }
        // What's on screen moves up with the keyboard, wherever it's scrolled to.
        let offset = table.contentOffset.y - (insets.top - table.contentInset.top)
        table.contentInset = insets
        table.verticalScrollIndicatorInsets = insets
        table.contentOffset.y = isAtBottom ? -insets.top : offset
    }

    // MARK: Swiping to reply

    /// To the left: to the right leads back to the room list.
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer, context.room.canPost else { return false }
        let velocity = pan.velocity(in: view.superview)
        guard velocity.x < 0, abs(velocity.x) > abs(velocity.y) * 2,
            let path = table.indexPathForRow(at: pan.location(in: table)),
            let message = source.itemIdentifier(for: path).flatMap({ byID[$0] })?.message,
            message.isAtServer, message.content != .redacted
        else { return false }
        swiping = (path, message)
        return true
    }

    @objc private func swiped(_ pan: UIPanGestureRecognizer) {
        guard let (path, message) = swiping else { return }
        let content = table.cellForRow(at: path)?.contentView
        let far: CGFloat = 60
        let pulled = max(0, -pan.translation(in: view.superview).x)
        switch pan.state {
        case .changed:
            let shown = min(pulled, far) + max(0, pulled - far) * 0.2
            content?.transform = Self.flip.translatedBy(x: -shown, y: 0)
            if pulled >= far, !isFarEnough { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
            isFarEnough = pulled >= far
        case .ended, .cancelled, .failed:
            if pan.state == .ended, isFarEnough { context.room.reply(to: message) }
            swiping = nil
            isFarEnough = false
            UIView.animate(withDuration: 0.25, delay: 0, options: .allowUserInteraction) { content?.transform = Self.flip }
        default: break
        }
    }

    // MARK: Scrolling

    func scroll(to target: RoomModel.ScrollTarget?) {
        guard let target, target != self.target else { return }
        self.target = target
        let calm = UIAccessibility.isReduceMotionEnabled
        if target.row == rows.first?.id {
            let isNear = table.contentOffset.y < table.bounds.height * 4
            return table.setContentOffset(CGPoint(x: 0, y: -table.contentInset.top), animated: isNear && !calm)
        }
        guard let path = source.indexPath(for: target.row) else { return }
        // The first new message goes to the top of the screen, with those after it below.
        let position = target.row == TimelineItem.unread.id ? UITableView.ScrollPosition.bottom : .middle
        let distance = abs(table.rectForRow(at: path).midY - table.contentOffset.y)
        if distance < table.bounds.height * 3, !calm { return table.scrollToRow(at: path, at: position, animated: true) }
        // Rows on the way there haven't been measured: once more when those around it have.
        for _ in 0..<2 {
            table.scrollToRow(at: path, at: position, animated: false)
            table.layoutIfNeeded()
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let isAtBottom = table.contentOffset.y <= 40 - table.contentInset.top
        if isAtBottom != self.isAtBottom {
            self.isAtBottom = isAtBottom
            onBottomChange(isAtBottom)
        }
        loadOlderIfNear()
    }

    private func loadOlderIfNear() {
        let left = table.contentSize.height - table.contentOffset.y - table.bounds.height
        let room = context.room
        guard !rows.isEmpty, left < table.bounds.height * 1.5, room.hasOlder, !room.isLoadingOlder else { return }
        Task { await room.loadOlder() }
    }

    func tableView(_ table: UITableView, willDisplay cell: UITableViewCell, forRowAt path: IndexPath) {
        if source.itemIdentifier(for: path) == TimelineItem.unread.id, context.room.newMessages > 0 {
            Task { withAnimation { context.room.unreadSeen() } }
        }
    }

    func tableView(_ table: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt path: IndexPath) {
        if let id = source.itemIdentifier(for: path) { heights[id] = cell.frame.height }
    }

    func tableView(_ table: UITableView, estimatedHeightForRowAt path: IndexPath) -> CGFloat {
        source.itemIdentifier(for: path).flatMap { heights[$0] } ?? 56
    }
}
