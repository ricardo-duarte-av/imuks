import Foundation
import GomuksProtocol
import ImuksData
import ImuksDatabase
import Observation

/// What's being written in a room: a message, an answer or a change to one, and pictures to go with it.
@Observable
public final class ComposerModel {
    /// The message being answered.
    public struct Quote: Codable, Equatable, Sendable {
        public let eventID: String
        public let sender: String
        public let senderName: String
        /// nil for one without text, such as a picture.
        public let text: String?
        public let thread: String?

        /// `text`: what it says as it's read, without its markdown.
        init(_ message: MessageItem, text: String?) {
            eventID = message.eventID
            sender = message.sender.userID
            senderName = message.sender.shownName
            self.text = text.map { String($0.prefix(200)) }
            thread = message.thread?.eventID
        }
    }

    public enum Mode: Equatable {
        case new
        case reply(Quote)
        /// `isCaption`: what's written goes under a file, and may be nothing.
        case edit(eventID: String, isCaption: Bool)
    }

    public enum Problem: Equatable {
        /// It starts with a slash, but isn't something we can do.
        case unknownCommand
        /// It couldn't even be kept for sending: the disk is full, most likely.
        case notKept
        /// The room, or its homeserver, didn't take a reaction or a deletion.
        case changeRefused
        /// A picture couldn't be read.
        case badPhoto
    }

    static let maxPhotos = 10
    /// What gomuks understands at the start of a message, as far as it only changes how that looks.
    private static let commands: Set = ["/me", "/notice", "/plain", "/html", "/htmlmd", "/rainbow", "/rawinputbody"]
    private static let typingLasts = 10_000
    private static let typingRenewed = Duration.seconds(5)

    public var text = "" {
        didSet { if text != oldValue { textChanged() } }
    }
    public private(set) var mode = Mode.new
    public private(set) var photos: [Photo] = []
    public var problem: Problem?
    /// Goes up when there's something to write: the keyboard should come up.
    public private(set) var focusRequests = 0

    @ObservationIgnored private let graph: AccountGraph
    @ObservationIgnored private let roomID: String
    /// The draft from before an edit started: it comes back after.
    @ObservationIgnored private var setAside: (text: String, mode: Mode, photos: [Photo])?
    /// What the message being edited said.
    @ObservationIgnored private var original: (text: String, content: JSONObject?)?
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// Messages go to the outbox one after the other, in the order they were sent.
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var typingSaid: ContinuousClock.Instant?

    init(graph: AccountGraph, roomID: String) {
        self.graph = graph
        self.roomID = roomID
    }

    public var isEditing: Bool { if case .edit = mode { true } else { false } }
    public var canAddPhotos: Bool { !isEditing && photos.count < Self.maxPhotos }

    public var canSend: Bool {
        if case .edit(_, isCaption: true) = mode { return true }
        return !trimmed.isEmpty || !photos.isEmpty
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: What to write

    func reply(to message: MessageItem, text: String?) {
        if isEditing { endEdit() }
        mode = .reply(Quote(message, text: text))
        focusRequests += 1
        saveSoon()
    }

    /// `content`: what the message says now, needed to change a file's caption.
    func edit(_ message: MessageItem, content: JSONObject?) {
        guard let source = message.editSource else { return }
        let isCaption = if case .text = message.content { false } else { true }
        if isCaption, content == nil { return }
        if !isEditing { setAside = (text, mode, photos) }
        original = (source, isCaption ? content : nil)
        mode = .edit(eventID: message.eventID, isCaption: isCaption)
        photos = []
        text = source
        focusRequests += 1
    }

    /// Writes a new message after all: what was typed stays, except for an edit's.
    public func cancelMode() {
        if isEditing { return endEdit() }
        mode = .new
        saveSoon()
    }

    private func endEdit() {
        let draft = setAside
        setAside = nil
        original = nil
        mode = draft?.mode ?? .new
        photos = draft?.photos ?? []
        text = draft?.text ?? ""
    }

    public func add(_ photo: Photo) { if canAddPhotos { photos.append(photo) } }

    public func remove(_ photo: Photo.ID) { photos.removeAll { $0.id == photo } }

    // MARK: Sending

    /// True when it's on its way. `encrypted`: the room is, and so must its files be.
    @discardableResult
    public func send(encrypted: Bool) -> Bool {
        guard canSend else { return false }
        let text = trimmed
        guard Self.isSendable(text) else {
            problem = .unknownCommand
            return false
        }
        if case .edit(let eventID, _) = mode {
            let original = original
            endEdit()
            stopTyping()
            guard text != original?.text else { return false }
            keep { [graph, roomID] in try await graph.edit(eventID, to: text, content: original?.content, in: roomID) }
            return true
        }
        var reply: ReplyTarget?
        if case .reply(let quote) = mode {
            reply = ReplyTarget(eventID: quote.eventID, sender: quote.sender, thread: quote.thread)
        }
        let photos = photos
        let before = (text: self.text, mode: mode)
        self.text = ""
        self.photos = []
        mode = .new
        stopTyping()
        keep { [weak self, graph, roomID, reply] in
            // How far it got, should it fail on the way: what's left is given back.
            var left = photos
            var reply = reply
            do {
                // One picture takes the text as its caption. Several come first, then the text on its own.
                let caption = photos.count == 1 ? text : ""
                for photo in photos {
                    try await graph.send(photo, caption: caption, in: roomID, encrypted: encrypted, replyingTo: reply)
                    left.removeFirst()
                    reply = nil
                }
                if photos.count != 1, !text.isEmpty { try await graph.send(text, in: roomID, replyingTo: reply) }
            } catch {
                self?.giveBack(before.text, before.mode, left)
                throw error
            }
        }
        return true
    }

    private func giveBack(_ text: String, _ mode: Mode, _ photos: [Photo]) {
        guard self.text.isEmpty, self.mode == .new, self.photos.isEmpty else { return }
        self.text = text
        self.mode = mode
        self.photos = photos
    }

    private func keep(_ enqueue: @escaping () async throws -> Void) {
        let previous = sending
        sending = Task {
            await previous?.value
            do { try await enqueue() } catch { problem = .notKept }
            // Only now: until the outbox has it, the draft is all there is.
            saveSoon()
        }
    }

    /// gomuks takes a message starting with a slash for a command, and doesn't send one it doesn't know. Two
    /// slashes send one.
    static func isSendable(_ text: String) -> Bool {
        guard text.hasPrefix("/"), !text.hasPrefix("//") else { return true }
        let parts = text.split(separator: " ", maxSplits: 1)
        return parts.count == 2 && commands.contains(parts[0].lowercased())
    }

    // MARK: Draft

    /// Puts back what was being written, unless writing has started.
    func load() async {
        guard !hasLoaded else { return }
        let draft = try? await graph.outboxDatabase.draft(in: roomID)
        guard !hasLoaded else { return }
        hasLoaded = true
        guard let draft, text.isEmpty, mode == .new else { return }
        if let reply = draft.reply, let quote = try? JSONDecoder().decode(Quote.self, from: Data(reply.utf8)) {
            mode = .reply(quote)
        }
        isRestoring = true
        text = draft.text
        isRestoring = false
    }

    /// A draft put back isn't someone typing.
    @ObservationIgnored private var isRestoring = false

    /// The room is being left, or the app: nothing may wait any longer.
    func leave() async {
        stopTyping()
        saving?.cancel()
        await sending?.value
        await save()
    }

    private func textChanged() {
        guard !isRestoring else { return }
        saveSoon()
        if text.isEmpty { return stopTyping() }
        if let typingSaid, ContinuousClock.now - typingSaid < Self.typingRenewed { return }
        typingSaid = .now
        Task { [graph, roomID] in await graph.setTyping(Self.typingLasts, in: roomID) }
    }

    private func stopTyping() {
        guard typingSaid != nil else { return }
        typingSaid = nil
        Task { [graph, roomID] in await graph.setTyping(0, in: roomID) }
    }

    private func saveSoon() {
        saving?.cancel()
        saving = Task {
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            await sending?.value
            await save()
        }
    }

    private func save() async {
        // Before it's been put back, there's nothing here that should replace it.
        guard hasLoaded else { return }
        let (text, mode) = setAside.map { ($0.text, $0.mode) } ?? (text, mode)
        var draft = Draft(roomID: roomID, text: text)
        if case .reply(let quote) = mode, let json = try? JSONEncoder().encode(quote) {
            draft.reply = String(decoding: json, as: UTF8.self)
        }
        try? await graph.outboxDatabase.save(draft)
    }
}
