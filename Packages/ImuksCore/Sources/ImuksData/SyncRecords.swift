import GomuksProtocol
import ImuksDatabase

// Wire types to cache rows.

extension RoomRecord {
    init(_ room: Room, generation: Int64) {
        self.init(roomID: room.roomID, generation: generation)
        name = room.name.nonBlank
        nameQuality = room.nameQuality
        avatar = room.avatar.nonBlank
        explicitAvatar = room.explicitAvatar
        topic = room.topic.nonBlank
        canonicalAlias = room.canonicalAlias.nonBlank
        dmUserID = room.dmUserID.nonBlank
        roomType = room.roomType
        isSpace = room.isSpace
        encrypted = room.encryptionEvent != nil
        replacementRoom = (room.tombstone?["replacement_room"]?.string).nonBlank
        heroes = (room.lazyLoadSummary?.heroes ?? []).joined(separator: "\n")
        joinedMembers = room.lazyLoadSummary?.joinedMemberCount
        invitedMembers = room.lazyLoadSummary?.invitedMemberCount
        hasMemberList = room.hasMemberList
        previewEventRowID = room.previewEventRowID
        sortingTs = room.sortingTimestamp
        unreadHighlights = room.unreadHighlights
        unreadNotifications = room.unreadNotifications
        unreadMessages = room.unreadMessages
        markedUnread = room.markedUnread ?? false
    }
}

extension EventRecord {
    init(_ event: Event) {
        let content = event.effectiveContent
        self.init(
            rowID: event.rowID, roomID: event.roomID, eventID: event.eventID, sender: event.sender,
            type: event.effectiveType, timestamp: event.timestamp, content: JSONValue.object(content).serialized
        )
        stateKey = event.stateKey
        unsigned = event.unsigned.map { JSONValue.object($0).serialized }
        previewText = (event.localContent?.previewText).nonBlank
        previewHTML = EventContent.previewHTML(content, event.localContent)
        relatesTo = event.relatesTo
        relationType = event.relationType
        redactedBy = event.redactedBy
        reactions = event.reactions.map { JSONValue.object($0.mapValues { .int(Int64($0)) }).serialized }
        lastEditRowID = event.lastEditRowID.flatMap { $0 == 0 ? nil : $0 }
        transactionID = event.transactionID
        sendError = event.sendError
        decryptionError = event.decryptionError
    }
}

extension AccountDataRecord {
    init(_ data: AccountData, roomID: String, generation: Int64) {
        self.init(
            roomID: roomID, type: data.type, content: JSONValue.object(data.content).serialized, generation: generation
        )
    }
}

extension InvitedRoomRecord {
    /// Pulls the parts worth showing out of the stripped invite state.
    init(_ invite: InvitedRoom, generation: Int64) {
        func content(_ type: String) -> JSONValue? { invite.inviteState.first { $0["type"]?.string == type }?["content"] }
        let member = invite.inviteState.last {
            $0["type"]?.string == "m.room.member" && $0["content"]?["membership"]?.string == "invite"
        }
        self.init(
            roomID: invite.roomID,
            createdAt: invite.createdAt,
            name: (content("m.room.name")?["name"]?.string).nonBlank,
            avatar: (content("m.room.avatar")?["url"]?.string).nonBlank,
            inviter: member?["sender"]?.string,
            isDirect: member?["content"]?["is_direct"]?.bool ?? false,
            inviteState: JSONValue.array(invite.inviteState.map(JSONValue.object)).serialized,
            generation: generation
        )
    }
}
