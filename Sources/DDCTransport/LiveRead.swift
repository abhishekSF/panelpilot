import Foundation
import IOKit

/// Operations a read-only probe is allowed to perform. There is no set-VCP case.
public enum ProbePlan {
    public static let standardReads: [DDCOperation] = [
        .getVCP(0x10),
        .getVCP(0x12),
        .getVCP(0x62),
    ]

    public static var containsSet: Bool {
        standardReads.contains { operation in
            if case .setVCP = operation { return true }
            return false
        }
    }
}

public struct VCPReading: Codable, Equatable, Sendable {
    public var semantic: String
    public var code: String
    public var label: String
    public var outcome: String
    public var type: String?
    public var current: Int?
    public var maximum: Int?
    public var rawHex: String?
    public var durationMs: Int

    public init(semantic: String, code: String, label: String, outcome: String, type: String?, current: Int?, maximum: Int?, rawHex: String?, durationMs: Int) {
        self.semantic = semantic
        self.code = code
        self.label = label
        self.outcome = outcome
        self.type = type
        self.current = current
        self.maximum = maximum
        self.rawHex = rawHex
        self.durationMs = durationMs
    }
}

public struct ReadOnlyProbeReport: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var label: String
    public var writesPerformed: Bool
    public var vcpWritesAttempted: Int
    public var note: String
    public var matchedVendor: String?
    public var manufactureYear: Int?
    public var manufactureWeek: Int?
    public var productName: String?
    public var productID: String?
    public var chipAddress: String?
    public var readOffset: String
    public var readings: [VCPReading]
    public var edidAttempts: [String]
    public var capabilityString: String?
    public var capabilityLabel: String?
    public var errors: [String]
}

enum LiveIOAV {
    typealias Create = @convention(c) (CFAllocator?, io_service_t) -> UnsafeMutableRawPointer?
    typealias Read = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> Int32
    typealias Write = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeRawPointer, UInt32) -> Int32

    struct Symbols {
        var create: Create
        var read: Read
        var write: Write
    }

    static func symbols() -> Symbols? {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else {
            return nil
        }
        guard let create = dlsym(handle, "IOAVServiceCreateWithService"),
              let read = dlsym(handle, "IOAVServiceReadI2C"),
              let write = dlsym(handle, "IOAVServiceWriteI2C")
        else { return nil }
        return Symbols(
            create: unsafeBitCast(create, to: Create.self),
            read: unsafeBitCast(read, to: Read.self),
            write: unsafeBitCast(write, to: Write.self)
        )
    }
}

struct AVServiceBox {
    var pointer: UnsafeMutableRawPointer
    var chipAddress: UInt32

    func close() {
        Unmanaged<CFTypeRef>.fromOpaque(pointer).release()
    }
}

enum ServiceMatching {
    static func externalProxies() -> [io_service_t] {
        var iterator: io_iterator_t = 0
        let matching = IOServiceMatching("DCPAVServiceProxy")
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var services: [io_service_t] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            if location(of: service) == "External" {
                services.append(service)
            } else {
                IOObjectRelease(service)
            }
        }
        return services
    }

    static func location(of service: io_service_t) -> String? {
        guard let property = IORegistryEntryCreateCFProperty(service, "Location" as CFString, kCFAllocatorDefault, 0) else {
            return nil
        }
        let value = property.takeRetainedValue()
        return value as? String
    }

    static func usesMCDP29xx(_ service: io_service_t) -> Bool {
        var current: io_registry_entry_t = service
        var first = true
        for _ in 0..<12 {
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS else { break }
            if !first { IOObjectRelease(current) }
            first = false
            current = parent
            var name = [CChar](repeating: 0, count: 128)
            IOObjectGetClass(current, &name)
            if String(cString: name).contains("MCDP29") {
                IOObjectRelease(current)
                return true
            }
        }
        if !first { IOObjectRelease(current) }
        return false
    }
}

struct EDIDSummary: Equatable {
    var vendor: String
    var vendorID: UInt16
    var productID: UInt16
    var week: Int
    var year: Int
    var name: String?
}

enum EDIDParser {
    static func summary(_ bytes: [UInt8]) -> EDIDSummary? {
        guard bytes.count >= 128 else { return nil }
        let header: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]
        guard Array(bytes.prefix(8)) == header else { return nil }
        let sum = bytes.prefix(128).reduce(0) { ($0 + Int($1)) & 0xFF }
        guard sum == 0 else { return nil }
        let vendorID = UInt16(bytes[8]) << 8 | UInt16(bytes[9])
        let productID = UInt16(bytes[10]) | UInt16(bytes[11]) << 8
        return EDIDSummary(
            vendor: pnp(vendorID),
            vendorID: vendorID,
            productID: productID,
            week: Int(bytes[16]),
            year: 1990 + Int(bytes[17]),
            name: descriptor(bytes, tag: 0xFC)
        )
    }

    static func pnp(_ vendorID: UInt16) -> String {
        func letter(_ value: UInt16) -> Character {
            Character(UnicodeScalar(Int(value & 0x1F) + 64) ?? UnicodeScalar(63))
        }
        return String([letter(vendorID >> 10), letter(vendorID >> 5), letter(vendorID)])
    }

    /// Product-name descriptor only. Serial-number descriptors are not returned.
    private static func descriptor(_ bytes: [UInt8], tag: UInt8) -> String? {
        for start in stride(from: 54, through: 108, by: 18) {
            guard bytes[start] == 0, bytes[start + 1] == 0, bytes[start + 2] == 0, bytes[start + 3] == tag else {
                continue
            }
            var chars: [UInt8] = []
            for index in (start + 5)..<min(bytes.count, start + 18) {
                if bytes[index] == 0x0A { break }
                chars.append(bytes[index])
            }
            let text = String(decoding: chars, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : text
        }
        return nil
    }
}

/// Read-only DDC session. `perform` rejects set-VCP. The packet sent for a read
/// is a Get VCP or capabilities request, checked before it touches the bus.
public final class ReadOnlyAVTransport: DDCTransport, @unchecked Sendable {
    private let symbols: LiveIOAV.Symbols
    private let service: AVServiceBox
    private let lock = NSLock()

    init(symbols: LiveIOAV.Symbols, service: AVServiceBox) {
        self.symbols = symbols
        self.service = service
    }

    deinit { service.close() }

    func capabilityFragment(at offset: UInt16) throws -> CapabilityChunk {
        let packet = DDCPacket.capabilities(offset: offset)
        guard packet.count == 5, packet[1] == 0xF3 else {
            throw DDCError.refused("capabilities packet was not a single read")
        }
        let reply = try transact(packet: packet, readLength: 38)
        guard reply.count == 38, reply[0] == 0x6E, reply[2] == 0xE3 else {
            let hex = reply.map { String(format: "%02X", $0) }.joined(separator: " ")
            throw DDCError.invalid("header raw=\(hex)")
        }
        let length = Int(reply[1] & 0x7F)
        guard (3...35).contains(length) else { throw DDCError.invalid("length") }
        let checksumIndex = length + 2
        guard checksumIndex < reply.count else { throw DDCError.invalid("length") }
        guard DDCChecksum.reply(reply.prefix(checksumIndex)) == reply[checksumIndex] else {
            throw DDCError.invalid("checksum")
        }
        let echoed = UInt16(reply[3]) << 8 | UInt16(reply[4])
        return CapabilityChunk(offset: echoed, data: Array(reply[5..<checksumIndex]))
    }

    public func perform(_ operation: DDCOperation) async throws -> DDCResponse {
        try await BlockingIO.value { try self.performBlocking(operation) }
    }

    private func performBlocking(_ operation: DDCOperation) throws -> DDCResponse {
        switch operation {
        case .setVCP:
            throw DDCError.refused("read-only transport does not send set VCP")
        case let .getVCP(code):
            let packet = DDCPacket.getVCP(code)
            guard packet.count == 4, packet[1] == 0x01 else {
                throw DDCError.refused("get packet was not a 4-byte read")
            }
            let reply = try transact(packet: packet, readLength: 11)
            switch DDCPacket.decodeGetVCPReply(reply, expectedCode: code) {
            case let .value(type, current, maximum):
                return .vcp(type: type, current: current, maximum: maximum)
            case .unsupported:
                return .unsupported
            case let .invalid(reason):
                throw DDCError.invalid(reason)
            }
        case let .capabilities(offset):
            let packet = DDCPacket.capabilities(offset: offset)
            guard packet.count == 5, packet[1] == 0xF3, DDCPacket.copies(for: operation) == 1 else {
                throw DDCError.refused("capabilities packet was not a single read")
            }
            let reply = try transact(packet: packet, readLength: 38)
            switch DDCPacket.decodeCapabilitiesReply(reply, expectedOffset: offset) {
            case let .success(chunk):
                return .capabilities(Data(chunk.data))
            case let .failure(error):
                let hex = reply.map { String(format: "%02X", $0) }.joined(separator: " ")
                throw DDCError.invalid("\(error) raw=\(hex)")
            }
        }
    }

    private func transact(packet: [UInt8], readLength: Int) throws -> [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        let wrote = packet.withUnsafeBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return -1 }
            return symbols.write(service.pointer, service.chipAddress, 0x51, base, UInt32(packet.count))
        }
        guard wrote == 0 else { throw DDCError.i2c(wrote) }
        usleep(50_000)
        var buffer = [UInt8](repeating: 0, count: readLength)
        let read = buffer.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return -1 }
            return symbols.read(service.pointer, service.chipAddress, 0x51, base, UInt32(readLength))
        }
        guard read == 0 else { throw DDCError.i2c(read) }
        return buffer
    }
}

public enum ReadRetry {
    /// A bad frame after EDID is common. Retry those, and stop after `limit` failures.
    public static func shouldRetry(_ message: String, attempt: Int, limit: Int = 2) -> Bool {
        guard attempt < limit else { return false }
        let text = message.lowercased()
        return text.contains("header") || text.contains("checksum") || text.contains("echo") || text.contains("quarantined")
    }
}

public enum ReadOnlyProbe {
    public static func run(includeCapabilities: Bool = true) async -> ReadOnlyProbeReport {
        var report = ReadOnlyProbeReport(
            schemaVersion: 1,
            label: "unverified-until-repeated",
            writesPerformed: false,
            vcpWritesAttempted: 0,
            note: "Read-only. Every value stays unverified until the same read is repeated on another day.",
            matchedVendor: nil,
            manufactureYear: nil,
            manufactureWeek: nil,
            productName: nil,
            productID: nil,
            chipAddress: nil,
            readOffset: "0x51",
            readings: [],
            edidAttempts: [],
            capabilityString: nil,
            capabilityLabel: nil,
            errors: []
        )
        guard let symbols = LiveIOAV.symbols() else {
            report.errors.append("IOAVService symbols are unavailable. No DDC was attempted.")
            return report
        }
        let proxies = ServiceMatching.externalProxies()
        defer { proxies.forEach { IOObjectRelease($0) } }
        guard !proxies.isEmpty else {
            report.note = "No external DDC service was found. No DDC was attempted."
            return report
        }

        var match: (summary: EDIDSummary, service: AVServiceBox)?
        for proxy in proxies {
            let chip: UInt32 = ServiceMatching.usesMCDP29xx(proxy) ? 0xB7 : 0x37
            guard let created = symbols.create(kCFAllocatorDefault, proxy) else {
                report.errors.append("IOAVServiceCreateWithService failed for one external service.")
                continue
            }
            var edid = [UInt8](repeating: 0, count: 128)
            let status = edid.withUnsafeMutableBytes { raw -> Int32 in
                guard let base = raw.baseAddress else { return -1 }
                return symbols.read(created, 0x50, 0x00, base, 128)
            }
            let summary = status == 0 ? EDIDParser.summary(edid) : nil
            report.edidAttempts.append(
                "status \(status), vendor \(summary?.vendor ?? "unparsed")"
            )
            guard status == 0, let summary, summary.vendor == "BNQ" else {
                Unmanaged<CFTypeRef>.fromOpaque(created).release()
                continue
            }
            if match != nil {
                Unmanaged<CFTypeRef>.fromOpaque(created).release()
                report.errors.append("More than one BNQ EDID answered. No VCP reads were sent.")
                return report
            }
            match = (summary, AVServiceBox(pointer: created, chipAddress: chip))
        }

        guard let match else {
            report.note = "No external service returned a BNQ EDID. No VCP reads were sent."
            return report
        }
        report.matchedVendor = match.summary.vendor
        report.manufactureYear = match.summary.year
        report.manufactureWeek = match.summary.week
        report.productName = match.summary.name
        report.productID = String(format: "0x%04X", match.summary.productID)
        report.chipAddress = String(format: "0x%02X", match.service.chipAddress)

        let transport = ReadOnlyAVTransport(symbols: symbols, service: match.service)
        let channel = DDCChannel(transport: transport, timeoutNanoseconds: 2_000_000_000, failureLimit: 4)
        let names: [UInt8: String] = [0x10: "brightness", 0x12: "contrast", 0x62: "volume"]
        var busAnswered = false
        for operation in ProbePlan.standardReads {
            guard case let .getVCP(code) = operation else { continue }
            let started = Date()
            var response: DDCResponse?
            var lastError: String?
            for attempt in 0..<3 {
                do {
                    response = try await channel.send(operation)
                    lastError = nil
                    break
                } catch {
                    lastError = String(describing: error)
                    if ReadRetry.shouldRetry(lastError ?? "", attempt: attempt) {
                        await channel.clearQuarantine()
                        try? await Task.sleep(nanoseconds: 80_000_000)
                        continue
                    }
                    break
                }
            }
            if let response {
                busAnswered = true
                report.readings.append(reading(for: code, name: names[code] ?? "vcp", response: response, started: started, raw: nil))
            } else {
                report.readings.append(VCPReading(
                    semantic: names[code] ?? "vcp",
                    code: String(format: "0x%02X", code),
                    label: "unverified-until-repeated",
                    outcome: "error",
                    type: nil,
                    current: nil,
                    maximum: nil,
                    rawHex: nil,
                    durationMs: milliseconds(since: started)
                ))
                report.errors.append("\(names[code] ?? "vcp") read failed: \(lastError ?? "unknown")")
            }
        }

        if includeCapabilities && busAnswered {
            var offset: UInt16 = 0
            var collected: [UInt8] = []
            var nullRetries = 0
            for _ in 0..<24 {
                do {
                    let chunk = try await BlockingIO.value { try transport.capabilityFragment(at: offset) }
                    if chunk.data.isEmpty { break }
                    if chunk.offset != offset {
                        let ascii = String(decoding: chunk.data, as: UTF8.self)
                        report.errors.append("Capability offset echo \(chunk.offset) did not match request \(offset). Fragment: \(ascii)")
                        break
                    }
                    collected.append(contentsOf: chunk.data)
                    let next = Int(offset) + chunk.data.count
                    if next > 0xFFFF { break }
                    offset = UInt16(next)
                    usleep(40_000)
                } catch {
                    let message = String(describing: error)
                    if message.contains("raw=00 00") && nullRetries < 2 {
                        nullRetries += 1
                        usleep(80_000)
                        continue
                    }
                    report.errors.append("Capability read stopped: \(error)")
                    break
                }
            }
            if !collected.isEmpty {
                report.capabilityString = String(decoding: collected, as: UTF8.self)
                report.capabilityLabel = "unverified-until-repeated"
            }
        }
        return report
    }

    private static func reading(
        for code: UInt8,
        name: String,
        response: DDCResponse,
        started: Date,
        raw: String?
    ) -> VCPReading {
        switch response {
        case let .vcp(type, current, maximum):
            return VCPReading(
                semantic: name,
                code: String(format: "0x%02X", code),
                label: "unverified-until-repeated",
                outcome: "read",
                type: String(format: "0x%02X", type),
                current: Int(current),
                maximum: Int(maximum),
                rawHex: raw,
                durationMs: milliseconds(since: started)
            )
        case .unsupported:
            return VCPReading(
                semantic: name, code: String(format: "0x%02X", code),
                label: "unverified-until-repeated", outcome: "unsupported",
                type: nil, current: nil, maximum: nil, rawHex: raw,
                durationMs: milliseconds(since: started)
            )
        default:
            return VCPReading(
                semantic: name, code: String(format: "0x%02X", code),
                label: "unverified-until-repeated", outcome: "unexpected",
                type: nil, current: nil, maximum: nil, rawHex: raw,
                durationMs: milliseconds(since: started)
            )
        }
    }

    private static func milliseconds(since date: Date) -> Int {
        Int(Date().timeIntervalSince(date) * 1000)
    }
}

enum BlockingIO {
    static func value<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try body())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

public struct VerifiedWrite: Equatable, Sendable {
    public var code: UInt8
    public var requested: UInt16
    public var maximum: UInt16
    public var readback: UInt16

    public init(code: UInt8, requested: UInt16, maximum: UInt16, readback: UInt16) {
        self.code = code
        self.requested = requested
        self.maximum = maximum
        self.readback = readback
    }
}

public enum VCPWriteCheck {
    public static func withinMaximum(value: UInt16, maximum: UInt16) -> Bool {
        value <= maximum
    }
}

public enum WriteTarget {
    public static let ew3280uProductID: UInt16 = 0x7954

    public static func matchesEW3280U(vendor: String, productID: UInt16) -> Bool {
        vendor == "BNQ" && productID == ew3280uProductID
    }
}

/// Set-VCP and HDR writes live behind an explicit permit. Nothing in the
/// read-only probe calls this type.
public enum ArmedStandardWrite {
    /// Writes brightness, contrast, or volume only to an EW3280U, then reads
    /// the code back. A value above the reported maximum is refused before the write.
    public static func set(code: UInt8, value: UInt16) throws -> VerifiedWrite {
        guard let symbols = LiveIOAV.symbols() else { throw DDCError.invalid("IOAVService is unavailable") }
        let proxies = ServiceMatching.externalProxies()
        defer { proxies.forEach { IOObjectRelease($0) } }
        var target: (io_service_t, UInt32)?
        for proxy in proxies {
            let chip: UInt32 = ServiceMatching.usesMCDP29xx(proxy) ? 0xB7 : 0x37
            guard let created = symbols.create(kCFAllocatorDefault, proxy) else { continue }
            var edid = [UInt8](repeating: 0, count: 128)
            let status = edid.withUnsafeMutableBytes { raw -> Int32 in
                guard let base = raw.baseAddress else { return -1 }
                return symbols.read(created, 0x50, 0x00, base, 128)
            }
            let summary = status == 0 ? EDIDParser.summary(edid) : nil
            Unmanaged<CFTypeRef>.fromOpaque(created).release()
            guard let summary, WriteTarget.matchesEW3280U(vendor: summary.vendor, productID: summary.productID) else {
                continue
            }
            if target != nil { throw DDCError.refused("more than one EW3280U answered; nothing was written") }
            target = (proxy, chip)
        }
        guard let target else { throw DDCError.refused("no EW3280U EDID matched; nothing was written") }
        let before = try LiveVCPWriter.read(code: code, service: target.0, chipAddress: target.1)
        guard VCPWriteCheck.withinMaximum(value: value, maximum: before.maximum) else {
            throw DDCError.refused("value \(value) is above the reported maximum \(before.maximum); nothing was written")
        }
        try LiveVCPWriter.set(code: code, value: value, service: target.0, chipAddress: target.1, armed: true)
        let after = try LiveVCPWriter.read(code: code, service: target.0, chipAddress: target.1)
        guard after.current == value else {
            throw DDCError.invalid("readback \(after.current) did not match requested \(value)")
        }
        return VerifiedWrite(code: code, requested: value, maximum: after.maximum, readback: after.current)
    }
}

public enum LiveVCPWriter {
    public static func read(code: UInt8, service: io_service_t, chipAddress: UInt32) throws -> (current: UInt16, maximum: UInt16) {
        guard let symbols = LiveIOAV.symbols(), let created = symbols.create(kCFAllocatorDefault, service) else {
            throw DDCError.invalid("IOAVService is unavailable")
        }
        defer { Unmanaged<CFTypeRef>.fromOpaque(created).release() }
        let packet = DDCPacket.getVCP(code)
        guard packet.count == 4, packet[1] == 0x01 else { throw DDCError.refused("get packet was not a 4-byte read") }
        let wrote = packet.withUnsafeBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return -1 }
            return symbols.write(created, chipAddress, 0x51, base, UInt32(packet.count))
        }
        guard wrote == 0 else { throw DDCError.i2c(wrote) }
        usleep(50_000)
        var buffer = [UInt8](repeating: 0, count: 11)
        let read = buffer.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return -1 }
            return symbols.read(created, chipAddress, 0x51, base, 11)
        }
        guard read == 0 else { throw DDCError.i2c(read) }
        switch DDCPacket.decodeGetVCPReply(buffer, expectedCode: code) {
        case let .value(_, current, maximum):
            return (current, maximum)
        case .unsupported:
            throw DDCError.unsupported
        case let .invalid(reason):
            throw DDCError.invalid(reason)
        }
    }

    public static func set(
        code: UInt8,
        value: UInt16,
        service: io_service_t,
        chipAddress: UInt32,
        armed: Bool
    ) throws {
        guard armed else {
            throw DDCError.refused("pass --i-understand-this-changes-the-display to change the display")
        }
        guard ProbePlan.standardReads.contains(.getVCP(code)) || code == 0x10 || code == 0x12 || code == 0x62 else {
            throw DDCError.refused("only standard brightness, contrast, and volume can be written")
        }
        guard let symbols = LiveIOAV.symbols(), let created = symbols.create(kCFAllocatorDefault, service) else {
            throw DDCError.invalid("IOAVService is unavailable")
        }
        defer { Unmanaged<CFTypeRef>.fromOpaque(created).release() }
        let packet = DDCPacket.setVCP(code: code, value: value)
        guard packet.count == 6, packet[1] == 0x03 else {
            throw DDCError.refused("set packet was not a 6-byte write")
        }
        for _ in 0..<DDCPacket.copies(for: .setVCP(code: code, value: value)) {
            let status = packet.withUnsafeBytes { raw -> Int32 in
                guard let base = raw.baseAddress else { return -1 }
                return symbols.write(created, chipAddress, 0x51, base, UInt32(packet.count))
            }
            guard status == 0 else { throw DDCError.i2c(status) }
            usleep(10_000)
        }
    }
}
