import ImuksData
import ImuksRichText
import SwiftUI

struct RoomRow: View {
    let room: RoomSummary
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.calendar) private var calendar

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AvatarView(id: room.dmUserID ?? room.id, name: room.name, mxc: room.avatar, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                if typeSize.isAccessibilitySize {
                    // Side by side they'd leave the name no room.
                    name
                    time
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        name
                        Spacer(minLength: 8)
                        time
                    }
                }
                HStack(alignment: .top) {
                    preview.font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 8)
                    if let badge = room.unread.badge { BadgeView(badge: badge) }
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .accessibilityElement(children: .combine)
    }

    private var name: some View { Text(verbatim: room.name).font(.headline).lineLimit(typeSize.isAccessibilitySize ? 2 : 1) }

    private var time: some View {
        Text(verbatim: Self.time(Date(timeIntervalSince1970: Double(room.timestamp) / 1000), calendar))
            .font(.footnote)
            .fontWeight(room.unread.isAny ? .semibold : .regular)
            .foregroundStyle(room.unread.isAny ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .lineLimit(1)
    }

    private var preview: Text {
        let content: Text
        switch room.preview {
        case nil: return Text(verbatim: " ") // rows keep their height
        case .sticker: content = Text("Sticker", bundle: .module)
        case .encrypted: content = Text("Encrypted message", bundle: .module)
        case .text(let text): content = Text(AttributedString(text, onOneLine: true))
        }
        if room.isPreviewMine { return Text("You: \(content)", bundle: .module) }
        guard !room.isDirect, let sender = room.previewSender else { return content }
        return Text("\(Text(verbatim: sender)): \(content)")
    }

    /// As short as says which day it was.
    static func time(_ date: Date, _ calendar: Calendar, now: Date = .now) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: now).day ?? 0
        if (0..<7).contains(days) { return date.formatted(.dateTime.weekday(.abbreviated)) }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.day().month(.abbreviated))
        }
        return date.formatted(date: .numeric, time: .omitted)
    }
}

struct BadgeView: View {
    let badge: Unread.Badge
    @ScaledMetric(relativeTo: .caption) private var dot = 10

    var body: some View {
        switch badge {
        case .dot:
            Circle().fill(.tint).frame(width: dot, height: dot).padding(.vertical, 4)
                .accessibilityLabel(Text("Unread", bundle: .module))
        case .count(let count): capsule(Text(count, format: .number), .accentColor)
        case .mention(let count): capsule(Text("@\(count)", bundle: .module), .red)
        }
    }

    private func capsule(_ text: Text, _ color: Color) -> some View {
        text.font(.caption).fontWeight(.semibold).monospacedDigit()
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color, in: .capsule)
    }
}
