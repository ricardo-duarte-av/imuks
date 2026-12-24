/// Cuts a byte stream into lines, whatever pieces it arrives in.
struct LineSplitter {
    private var buffer: [UInt8] = []

    /// The lines completed by `chunk`.
    mutating func append(_ chunk: some Collection<UInt8>) -> [[UInt8]] {
        var lines: [[UInt8]] = []
        // Only the new bytes are searched: a sync line can be megabytes, in thousands of pieces.
        var rest = chunk[...]
        while let newline = rest.firstIndex(of: 0x0A) {
            buffer.append(contentsOf: rest[..<newline])
            lines.append(buffer)
            buffer = []
            rest = rest[rest.index(after: newline)...]
        }
        buffer.append(contentsOf: rest)
        return lines
    }

    /// What's left after the last newline. An interrupted line is worthless, so callers only want this
    /// when the stream ended cleanly.
    mutating func finish() -> [UInt8]? {
        defer { buffer = [] }
        return buffer.isEmpty ? nil : buffer
    }
}
