/// Pictures drawn on the spot, as uncompressed BMP: no image files to ship, nor anything of Apple's needed.
enum DemoPicture {
    static func named(_ name: String) -> [UInt8]? {
        switch name {
        case "beds": landscape(width: 900, height: 600)
        case "sticker": landscape(width: 256, height: 256)
        default: nil
        }
    }

    /// Hills under a sunrise.
    private static func landscape(width: Int, height: Int) -> [UInt8] {
        let stride = (width * 3 + 3) / 4 * 4
        var out: [UInt8] = [0x42, 0x4D]
        func put(_ value: Int, bytes: Int) { for byte in 0..<bytes { out.append(UInt8(value >> (8 * byte) & 0xFF)) } }
        put(54 + stride * height, bytes: 4)
        put(0, bytes: 4)
        put(54, bytes: 4)
        put(40, bytes: 4)
        put(width, bytes: 4)
        put(height, bytes: 4)
        put(1, bytes: 2)
        put(24, bytes: 2)
        put(0, bytes: 24)
        out.reserveCapacity(54 + stride * height)
        // From the bottom row up, blue first.
        for y in 0..<height {
            for x in 0..<width {
                let (h, v) = (Double(x) / Double(width), Double(y) / Double(height))
                let near = 0.32 + 0.5 * (h - 0.3) * (h - 0.3)
                let far = 0.52 - 0.6 * (h - 0.7) * (h - 0.7)
                let sun = (h - 0.7) * (h - 0.7) * 2.2 + (v - 0.68) * (v - 0.68)
                let color: (Double, Double, Double) =
                    if v < near { (46 + 60 * v, 110 + 90 * v, 62) } else if v < far { (90, 150, 120) } else if sun < 0.012 {
                        (255, 240, 190)
                    } else { (250 - 90 * v, 170 + 20 * v, 120 + 120 * v) }
                out.append(UInt8(color.2))
                out.append(UInt8(color.1))
                out.append(UInt8(color.0))
            }
            for _ in width * 3..<stride { out.append(0) }
        }
        return out
    }
}
