import Foundation

/// DDC/CI checksums.
///
/// A host request XORs destination `0x6E` and source `0x51` into the checksum.
/// Omitting `0x51` is a known cause of monitors silently dropping Get VCP.
/// A reply XORs the host write address `0x50` across the declared bytes.
/// A checksum of `0x00` is a real byte. Callers must not trim trailing zeros.
public enum DDCChecksum {
    public static let destination: UInt8 = 0x6E
    public static let source: UInt8 = 0x51
    public static let replySeed: UInt8 = 0x50

    public static func xor(_ bytes: some Sequence<UInt8>, seed: UInt8) -> UInt8 {
        bytes.reduce(seed) { $0 ^ $1 }
    }

    public static func request(_ body: some Sequence<UInt8>) -> UInt8 {
        xor(body, seed: destination ^ source)
    }

    public static func reply(_ covered: some Sequence<UInt8>) -> UInt8 {
        xor(covered, seed: replySeed)
    }
}

public enum PacketError: Error, Equatable, Sendable {
    case length
    case header
    case opcode
    case checksum
    case echo
    case offset
    case result(UInt8)
}

public enum DDCPacket {
    /// Get VCP request. Exactly four bytes: length, opcode `0x01`, code, checksum.
    public static func getVCP(_ code: UInt8) -> [UInt8] {
        let body: [UInt8] = [0x82, 0x01, code]
        return body + [DDCChecksum.request(body)]
    }

    /// Set VCP request. Exactly six bytes. Not used by the read-only probe.
    public static func setVCP(code: UInt8, value: UInt16) -> [UInt8] {
        let body: [UInt8] = [0x84, 0x03, code, UInt8(value >> 8), UInt8(truncatingIfNeeded: value)]
        return body + [DDCChecksum.request(body)]
    }

    /// Capabilities request at `offset`. Exactly five bytes. One packet, never a second copy.
    public static func capabilities(offset: UInt16) -> [UInt8] {
        let body: [UInt8] = [0x83, 0xF3, UInt8(offset >> 8), UInt8(truncatingIfNeeded: offset)]
        return body + [DDCChecksum.request(body)]
    }

    public static func copies(for operation: DDCOperation) -> Int {
        switch operation {
        case .capabilities, .getVCP:
            return 1
        case .setVCP:
            return 2
        }
    }
}

public enum GetVCPDecode: Equatable, Sendable {
    case value(type: UInt8, current: UInt16, maximum: UInt16)
    case unsupported
    case invalid(String)
}

extension DDCPacket {
    /// Decodes a fixed 11-byte Get VCP reply. The length byte, not a scan for
    /// the last non-zero byte, decides where the checksum sits.
    public static func decodeGetVCPReply(_ bytes: [UInt8], expectedCode: UInt8) -> GetVCPDecode {
        guard bytes.count == 11 else {
            return .invalid("fixed length 11, got \(bytes.count)")
        }
        guard bytes[0] == 0x6E, bytes[1] == 0x88, bytes[2] == 0x02 else {
            return .invalid("header")
        }
        let expected = DDCChecksum.reply(bytes.prefix(10))
        guard expected == bytes[10] else { return .invalid("checksum") }
        guard bytes[4] == expectedCode else { return .invalid("echo") }
        if bytes[3] == 0x01 { return .unsupported }
        guard bytes[3] == 0x00 else { return .invalid("result \(bytes[3])") }
        let maximum = UInt16(bytes[6]) << 8 | UInt16(bytes[7])
        let current = UInt16(bytes[8]) << 8 | UInt16(bytes[9])
        return .value(type: bytes[5], current: current, maximum: maximum)
    }

    /// Decodes one capabilities reply from a fixed 38-byte read buffer.
    /// `length` is taken from the length byte. Bytes after the checksum are ignored,
    /// including zeros, so a `0x00` checksum is kept.
    public static func decodeCapabilitiesReply(_ bytes: [UInt8], expectedOffset: UInt16) -> Result<CapabilityChunk, PacketError> {
        guard bytes.count == 38 else { return .failure(.length) }
        guard bytes[0] == 0x6E else { return .failure(.header) }
        let length = Int(bytes[1] & 0x7F)
        guard (3...35).contains(length) else { return .failure(.length) }
        let checksumIndex = length + 2
        guard checksumIndex < bytes.count else { return .failure(.length) }
        guard bytes[2] == 0xE3 else { return .failure(.opcode) }
        let offset = UInt16(bytes[3]) << 8 | UInt16(bytes[4])
        guard offset == expectedOffset else { return .failure(.offset) }
        let covered = bytes.prefix(checksumIndex)
        guard DDCChecksum.reply(covered) == bytes[checksumIndex] else { return .failure(.checksum) }
        let data = Array(bytes[5..<checksumIndex])
        return .success(CapabilityChunk(offset: offset, data: data))
    }
}

public struct CapabilityChunk: Equatable, Sendable {
    public var offset: UInt16
    public var data: [UInt8]

    public init(offset: UInt16, data: [UInt8]) {
        self.offset = offset
        self.data = data
    }
}
