/// Decodes `/sse` lines (the `application/jsonl` format: one JSON object per line).
public enum FrameDecoder {
    public static func decode(_ line: String) throws -> GomuksFrame? {
        try decode(Array(line.utf8))
    }

    /// Returns nil for keepalive pings (`null`) and blank lines.
    public static func decode(_ line: [UInt8]) throws -> GomuksFrame? {
        if line.allSatisfy({ $0 == 0x20 || $0 == 0x0D || $0 == 0x09 }) { return nil }
        let json = try JSONValue(parsing: line)
        if json.isNull { return nil }
        let command = try json.required("command", in: GomuksFrame.self, \.string)
        return GomuksFrame(
            command: command,
            requestID: json.int64("request_id"),
            event: try event(command, json["data"] ?? .null)
        )
    }

    private static func event(_ command: String, _ data: JSONValue) throws -> GomuksEvent {
        switch command {
        case "sync_complete": .sync(try SyncComplete(json: data))
        case "run_id": .runID(try RunID(json: data))
        case "client_state": .clientState(try ClientState(json: data))
        case "sync_status": .syncStatus(try SyncStatus(json: data))
        case "image_auth_token": .imageAuthToken(data.string ?? "")
        case "init_complete": .initComplete
        case "events_decrypted": .eventsDecrypted(try EventsDecrypted(json: data))
        case "typing": .typing(try Typing(json: data))
        case "send_complete": .sendComplete(try SendComplete(json: data))
        default: .unknown(command: command, data: data.isNull ? nil : data)
        }
    }
}
