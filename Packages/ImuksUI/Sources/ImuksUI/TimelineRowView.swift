import ImuksData
import ImuksModels
import ImuksRichText
import SwiftUI

struct TimelineRowView: View {
    let row: TimelineRow
    let context: TimelineContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
            .background {
                Color.accentColor.opacity(context.room.highlighted == row.id ? 0.18 : 0)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: context.room.highlighted)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(row.id)
            .environment(\.openURL, OpenURLAction(handler: open))
    }

    @ViewBuilder private var content: some View {
        switch row.item {
        case .message(let message):
            if message.isEmote {
                EmoteView(message: message, blocks: row.blocks)
            } else {
                MessageView(message: message, row: row, context: context)
            }
        case .stateChange(let item): QuietLine(text: item.change.text(by: item.sender.shownName))
        case .hidden(let item): QuietLine(text: Text(verbatim: item.type))
        case .day(let day): QuietLine(text: Text(verbatim: Self.title(day))).fontWeight(.semibold).padding(.top, 8)
        case .unread: UnreadLine()
        }
    }

    /// Links to people, rooms and messages aren't for the browser.
    private func open(_ url: URL) -> OpenURLAction.Result {
        let link = url.absoluteString.removingPercentEncoding ?? url.absoluteString
        guard url.scheme == "matrix" || url.host() == "matrix.to" else { return .systemAction }
        if link.contains(context.room.roomID), let event = link.split(separator: "/").last(where: { $0.hasPrefix("$") }) {
            let id = String(event.prefix { $0 != "?" })
            Task { await context.room.reveal(id) }
        }
        return .handled
    }

    private static func title(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) || calendar.isDateInYesterday(day) {
            // "Today" and "Yesterday", in any language.
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.doesRelativeDateFormatting = true
            return formatter.string(from: day)
        }
        if calendar.isDate(day, equalTo: .now, toGranularity: .year) {
            return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        }
        return day.formatted(date: .long, time: .omitted)
    }
}

private struct QuietLine: View {
    let text: Text

    var body: some View {
        text.font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.vertical, 6)
            .padding(.horizontal, 24)
    }
}

private struct UnreadLine: View {
    var body: some View {
        HStack {
            line
            Text("New messages", bundle: .module).font(.footnote.weight(.semibold)).fixedSize()
            line
        }
        .foregroundStyle(.tint)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var line: some View { Capsule().frame(height: 1).accessibilityHidden(true) }
}

/// "* Ana waves": `/me`.
private struct EmoteView: View {
    let message: MessageItem
    let blocks: [RichBlock]

    var body: some View {
        Text("\(Text(verbatim: message.sender.shownName).fontWeight(.semibold)) \(Text(AttributedString(blocks.snippet)))")
            .italic()
            .frame(maxWidth: .infinity, alignment: message.isMine ? .trailing : .leading)
            .padding(.vertical, 6)
            .padding(.horizontal, 12)
    }
}

/// A message in its bubble, with what belongs to it around it.
private struct MessageView: View {
    private static let avatarSize: CGFloat = 28

    let message: MessageItem
    let row: TimelineRow
    let context: TimelineContext

    private var isMine: Bool { message.isMine }
    private var showsSender: Bool { !isMine && !context.isDirect }
    private var gutter: CGFloat { showsSender ? Self.avatarSize + 8 : 0 }

    var body: some View {
        VStack(alignment: isMine ? .trailing : .leading, spacing: 3) {
            sender
            HStack(alignment: .bottom, spacing: 8) {
                if isMine { Spacer(minLength: 44) }
                if showsSender {
                    if message.isLastInGroup {
                        AvatarView(
                            id: message.sender.userID, name: message.sender.shownName, mxc: message.avatar,
                            size: Self.avatarSize
                        )
                    } else {
                        Color.clear.frame(width: Self.avatarSize, height: 1)
                    }
                }
                bubble
                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .contextMenu { MessageMenu(message: message, context: context) }
                if !isMine { Spacer(minLength: 44) }
            }
            if !message.reactions.isEmpty { ReactionsView(message: message, room: context.room).padding(.leading, gutter) }
            footer.padding(.leading, gutter)
        }
        .padding(.top, message.isFirstInGroup ? 10 : 0)
        .padding(.bottom, 2)
        .opacity(message.sendState == .sending ? 0.6 : 1)
    }

    @ViewBuilder private var sender: some View {
        if showsSender, message.isFirstInGroup {
            name.font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.leading, gutter + 12)
        } else {
            // The layout shows whose it is; VoiceOver has to be told.
            Color.clear.frame(width: 1, height: 0).accessibilityElement()
                .accessibilityLabel(isMine ? Text("You", bundle: .module) : Text(verbatim: message.sender.shownName))
        }
    }

    private var name: Text {
        guard message.sender.profileName != nil else { return Text(verbatim: message.sender.shownName) }
        return Text("\(message.sender.shownName) via \(message.sender.userName)", bundle: .module)
    }

    // MARK: Bubble

    @ViewBuilder private var bubble: some View {
        if isBare {
            VStack(alignment: isMine ? .trailing : .leading, spacing: 4) {
                if message.reply != nil { reply(isMine: false) }
                MessageContentView(content: message.content, blocks: row.blocks, isMine: false, context: context)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if message.thread != nil {
                    Label { Text("Thread", bundle: .module) } icon: { Image(systemName: "bubble.left.and.text.bubble.right") }
                        .font(.caption.weight(.medium))
                        .opacity(0.8)
                        .padding([.horizontal, .top], 12)
                        .padding(.bottom, -8)
                }
                if message.reply != nil { reply(isMine: isMine).padding([.horizontal, .top], 8) }
                MessageContentView(content: message.content, blocks: row.blocks, isMine: isMine, context: context)
            }
            .foregroundStyle(isMine ? Color.white : Color.primary)
            .background(fill)
            .clipShape(shape)
        }
    }

    /// Big emoji and stickers stand on their own.
    private var isBare: Bool {
        switch message.content {
        case .text(let text): text.isBigEmoji
        case .sticker: true
        default: false
        }
    }

    private var fill: Color {
        if isMine { return .bubble }
        return message.mentionsMe ? Color.accentColor.opacity(0.22) : Color(.secondarySystemBackground)
    }

    /// Corners on the sender's side tighten where the group goes on, so that it reads as one.
    private var shape: UnevenRoundedRectangle {
        let (big, small): (CGFloat, CGFloat) = (18, 6)
        let (top, bottom) = (message.isFirstInGroup ? big : small, message.isLastInGroup ? big : small)
        return isMine
            ? UnevenRoundedRectangle(
                topLeadingRadius: big, bottomLeadingRadius: big, bottomTrailingRadius: bottom, topTrailingRadius: top,
                style: .continuous
            )
            : UnevenRoundedRectangle(
                topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: big, topTrailingRadius: big,
                style: .continuous
            )
    }

    @ViewBuilder private func reply(isMine: Bool) -> some View {
        if let reply = message.reply {
            Button { Task { await context.room.reveal(reply.eventID) } } label: {
                ReplyView(reply: reply, text: row.replyText, isMine: isMine)
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Shows the message it answers", bundle: .module))
        }
    }

    // MARK: Below

    /// Why it's still here, and what to do about it.
    private var unsent: some View {
        Menu {
            if case .failed(let reason) = message.sendState, !reason.isEmpty {
                Section { UnsentActions(message: message, room: context.room) } header: { Text(verbatim: reason) }
            } else {
                UnsentActions(message: message, room: context.room)
            }
        } label: {
            Label {
                message.sendState == .unknown ? Text("May not have been sent", bundle: .module) : Text("Not sent", bundle: .module)
            } icon: { Image(systemName: "exclamationmark.circle.fill") }
            .foregroundStyle(.red)
            .contentShape(.rect)
        }
        .accessibilityIdentifier("unsent")
    }

    @ViewBuilder private var footer: some View {
        if message.isLastInGroup || message.isEdited || message.sendState != .sent || message.threadReplies > 0
            || !message.readBy.isEmpty
        {
            HStack(spacing: 6) {
                if isMine { Spacer(minLength: 0) }
                if message.threadReplies > 0 {
                    Label { Text("\(message.threadReplies) replies", bundle: .module) } icon: { Image(systemName: "bubble.left.and.text.bubble.right") }
                        .foregroundStyle(.tint)
                }
                if message.isEdited { Text("Edited", bundle: .module) }
                switch message.sendState {
                case .sending: Text("Sending…", bundle: .module)
                case .failed, .unknown: unsent
                case .sent:
                    if message.isLastInGroup {
                        Text(Date(timeIntervalSince1970: Double(message.timestamp) / 1000), style: .time)
                    }
                }
                if !isMine { Spacer(minLength: 0) }
                if !message.readBy.isEmpty { ReadersView(readers: message.readBy) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, isMine ? 4 : 12)
        }
    }
}

private struct ReplyView: View {
    let reply: ReplyPreview
    let text: RichText?
    let isMine: Bool

    var body: some View {
        HStack(spacing: 8) {
            Capsule().fill(isMine ? AnyShapeStyle(.white) : AnyShapeStyle(.tint)).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                if let sender = reply.sender {
                    Text(verbatim: sender.shownName).font(.footnote.weight(.semibold))
                }
                content.font(.footnote).lineLimit(2).opacity(0.85)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(8)
        .background(isMine ? Color.white.opacity(0.18) : Color(.tertiarySystemFill), in: .rect(cornerRadius: 10))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var content: Text {
        switch reply.content {
        case nil: Text("An earlier message", bundle: .module)
        case .text(let formatted): Text(text.map { AttributedString($0, onOneLine: true) } ?? AttributedString(formatted.body))
        case .media(let content): content.label
        case .reaction(let key): Text("Reaction \(key.flatMap { $0.hasPrefix("mxc://") ? nil : $0 } ?? "")", bundle: .module)
        case .change(let change): change.text(by: reply.sender?.shownName ?? "")
        case .pinsChanged: Text("Pinned messages changed", bundle: .module)
        case .permissionsChanged: Text("Permissions changed", bundle: .module)
        case .redacted: Text("Deleted message", bundle: .module)
        case .undecryptable: Text("Can't be decrypted yet", bundle: .module)
        case .other(let type): Text(verbatim: type)
        }
    }
}

private struct ReactionsView: View {
    let message: MessageItem
    let room: RoomModel

    var body: some View {
        FlowLayout(spacing: 4) {
            ForEach(message.reactions, id: \.key) { reaction in
                Button { room.toggle(reaction.key, on: message) } label: { capsule(reaction) }
                    .buttonStyle(.plain)
                    .disabled(!room.canPost)
                    .accessibilityAddTraits(reaction.isMine ? .isSelected : [])
                    .accessibilityHint(Text("Adds or removes yours", bundle: .module))
            }
        }
    }

    private func capsule(_ reaction: Reaction) -> some View {
        HStack(spacing: 4) {
            if reaction.isImage {
                MediaImage(request: MediaRequest(mxc: reaction.key), pixels: 60).frame(width: 18, height: 18)
            } else {
                Text(verbatim: reaction.key).lineLimit(1)
            }
            if reaction.count > 1 { Text(reaction.count, format: .number).foregroundStyle(.secondary).monospacedDigit() }
        }
        .font(.footnote)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            reaction.isMine ? AnyShapeStyle(Color.accentColor.opacity(0.22)) : AnyShapeStyle(Color(.secondarySystemBackground)),
            in: .capsule
        )
        .overlay { if reaction.isMine { Capsule().strokeBorder(.tint, lineWidth: 1) } }
        .contentShape(.capsule)
        .accessibilityElement(children: .combine)
    }
}

/// Who has read up to here: a few faces, then a number.
private struct ReadersView: View {
    let readers: [Reader]

    var body: some View {
        HStack(spacing: -5) {
            ForEach(readers.prefix(3), id: \.userID) { reader in
                AvatarView(id: reader.userID, name: reader.name, mxc: reader.avatar, size: 16)
                    .overlay { Circle().strokeBorder(Color(.systemBackground), lineWidth: 1) }
            }
            if readers.count > 3 { Text(verbatim: "+\(readers.count - 3)").font(.caption2).padding(.leading, 8) }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Read by \(readers.map(\.name).formatted(.list(type: .and)))", bundle: .module))
    }
}

/// Side by side, going on in a new line when there's no more room.
struct FlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, place) in zip(subviews, arrange(subviews, width: bounds.width).places) {
            subview.place(
                at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: ProposedViewSize(place.size)
            )
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, places: [CGRect]) {
        var places: [CGRect] = []
        var (x, y, line, widest): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width { (x, y, line) = (0, y + line + spacing, 0) }
            places.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + line), places)
    }
}
