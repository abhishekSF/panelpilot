import Foundation

public enum MockBehavior: Sendable, Equatable {
    case continuous(UInt16, max: UInt16)
    case unsupported
    case locked(UInt16, max: UInt16)
    case badReadback(stored: UInt16, reads: UInt16, max: UInt16)
    case timeout
    case disconnect
}

/// In-memory monitor used by tests. It can ignore writes, lie on readback,
/// time out, or drop the connection.
public actor MockMonitor: DDCTransport {
    public private(set) var operations: [DDCOperation] = []
    public private(set) var maxInFlight = 0
    private var inFlight = 0
    private var behaviors: [UInt8: MockBehavior]
    private var current: [UInt8: UInt16] = [:]
    private var capability: [UInt8]
    private let latencyNanoseconds: UInt64

    public init(
        behaviors: [UInt8: MockBehavior] = [:],
        capability: String = "",
        latencyNanoseconds: UInt64 = 0
    ) {
        self.behaviors = behaviors
        self.capability = Array(capability.utf8)
        self.latencyNanoseconds = latencyNanoseconds
        for (code, behavior) in behaviors {
            switch behavior {
            case let .continuous(value, _):
                current[code] = value
            case let .locked(value, _):
                current[code] = value
            case let .badReadback(stored, _, _):
                current[code] = stored
            default:
                break
            }
        }
    }

    public func perform(_ operation: DDCOperation) async throws -> DDCResponse {
        operations.append(operation)
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        defer { inFlight -= 1 }
        if latencyNanoseconds > 0 {
            try await Task.sleep(nanoseconds: latencyNanoseconds)
        }
        switch operation {
        case let .getVCP(code):
            return try await respondGet(code)
        case let .setVCP(code, value):
            return try await respondSet(code, value)
        case let .capabilities(offset):
            return try await respondCapabilities(offset)
        }
    }

    public func storedValue(_ code: UInt8) -> UInt16? { current[code] }

    private func respondGet(_ code: UInt8) async throws -> DDCResponse {
        guard let behavior = behaviors[code] else { return .unsupported }
        switch behavior {
        case let .continuous(_, max):
            return .vcp(type: 0x00, current: current[code] ?? 0, maximum: max)
        case .unsupported:
            return .unsupported
        case let .locked(_, max):
            return .vcp(type: 0x00, current: current[code] ?? 0, maximum: max)
        case let .badReadback(_, reads, max):
            return .vcp(type: 0x00, current: reads, maximum: max)
        case .timeout:
            while !Task.isCancelled {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            throw DDCError.timeout
        case .disconnect:
            throw DDCError.disconnected
        }
    }

    private func respondSet(_ code: UInt8, _ value: UInt16) async throws -> DDCResponse {
        guard let behavior = behaviors[code] else { throw DDCError.unsupported }
        switch behavior {
        case .continuous:
            current[code] = value
            return .wrote
        case .unsupported:
            throw DDCError.unsupported
        case .locked:
            return .wrote
        case .badReadback:
            current[code] = value
            return .wrote
        case .timeout:
            while !Task.isCancelled {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            throw DDCError.timeout
        case .disconnect:
            throw DDCError.disconnected
        }
    }

    private func respondCapabilities(_ offset: UInt16) async throws -> DDCResponse {
        if behaviors[0xF3] == .timeout {
            while !Task.isCancelled {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            throw DDCError.timeout
        }
        if behaviors[0xF3] == .disconnect { throw DDCError.disconnected }
        let start = Int(offset)
        guard start < capability.count else { return .capabilities(Data()) }
        let end = min(capability.count, start + 16)
        return .capabilities(Data(capability[start..<end]))
    }
}
