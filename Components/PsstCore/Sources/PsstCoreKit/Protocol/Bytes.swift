// PSST (LORA-CORE): little-endian byte helpers and hex for the companion frames.
import Foundation

struct ByteWriter {
    private(set) var data = Data()

    mutating func u8(_ value: UInt8) { data.append(value) }

    mutating func u16(_ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8(value >> 8))
    }

    mutating func u32(_ value: UInt32) {
        for shift in stride(from: 0, to: 32, by: 8) { data.append(UInt8((value >> UInt32(shift)) & 0xFF)) }
    }

    mutating func i32(_ value: Int32) { u32(UInt32(bitPattern: value)) }

    mutating func bytes(_ value: Data) { data.append(value) }

    /// A fixed-size field: the value cut to `size` bytes, padded with zeros.
    mutating func fixed(_ value: Data, size: Int) {
        let cut = value.prefix(size)
        data.append(cut)
        if cut.count < size { data.append(Data(repeating: 0, count: size - cut.count)) }
    }
}

struct ByteReader {
    private let bytes: [UInt8]
    private(set) var offset: Int

    init(_ data: Data, offset: Int = 0) {
        bytes = [UInt8](data)
        self.offset = offset
    }

    var remaining: Int { max(0, bytes.count - offset) }

    mutating func u8() -> UInt8? {
        guard remaining >= 1 else { return nil }
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func i8() -> Int8? { u8().map { Int8(bitPattern: $0) } }

    mutating func u16() -> UInt16? {
        guard remaining >= 2 else { return nil }
        defer { offset += 2 }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    mutating func u32() -> UInt32? {
        guard remaining >= 4 else { return nil }
        defer { offset += 4 }
        var value: UInt32 = 0
        for index in 0..<4 { value |= UInt32(bytes[offset + index]) << UInt32(8 * index) }
        return value
    }

    mutating func i32() -> Int32? { u32().map { Int32(bitPattern: $0) } }

    mutating func data(_ count: Int) -> Data? {
        guard remaining >= count else { return nil }
        defer { offset += count }
        return Data(bytes[offset..<(offset + count)])
    }

    /// The rest of the frame.
    mutating func rest() -> Data {
        defer { offset = bytes.count }
        return offset < bytes.count ? Data(bytes[offset...]) : Data()
    }

    /// A NUL-terminated string inside a fixed field of `size` bytes (or what is left of the frame).
    mutating func cString(size: Int) -> String? {
        guard remaining > 0 else { return nil }
        let field = data(min(size, remaining)) ?? Data()
        return PsstCoreText.decodeCString(field)
    }
}

public enum PsstCoreHex {
    public static func encode(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// Lowercase or uppercase hex → bytes; nil for odd length or a non-hex character.
    public static func decode(_ string: String) -> Data? {
        let chars = Array(string.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        var index = 0
        while index < chars.count {
            guard let high = nibble(chars[index]), let low = nibble(chars[index + 1]) else { return nil }
            out.append(high << 4 | low)
            index += 2
        }
        return out
    }

    /// Exactly `bytes` bytes of lowercase hex (the card and channel event fields).
    public static func isLowercaseHex(_ string: String, bytes: Int) -> Bool {
        string.utf8.count == bytes * 2 && string.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    private static func nibble(_ char: UInt8) -> UInt8? {
        switch char {
        case 0x30...0x39: char - 0x30
        case 0x61...0x66: char - 0x61 + 10
        case 0x41...0x46: char - 0x41 + 10
        default: nil
        }
    }
}

public enum PsstCoreText {
    /// UTF-8 text from a NUL-terminated (or unterminated) byte field; invalid sequences are repaired, not dropped.
    static func decodeCString(_ data: Data) -> String {
        let bytes = data.prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The longest prefix of `string` that fits into `maxBytes` UTF-8 bytes without cutting a character.
    public static func truncateUTF8(_ string: String, maxBytes: Int) -> String {
        guard string.utf8.count > maxBytes else { return string }
        var result = ""
        var used = 0
        for character in string {
            let size = String(character).utf8.count
            if used + size > maxBytes { break }
            result.append(character)
            used += size
        }
        return result
    }

    public static func byteCount(_ string: String) -> Int { string.utf8.count }
}
