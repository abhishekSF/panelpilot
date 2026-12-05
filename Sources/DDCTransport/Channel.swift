import Foundation

public enum DDCOperation: Equatable, Sendable {
    case getVCP(UInt8)
    case setVCP(code: UInt8, value: UInt16)
    case capabilities(offset: UInt16)
}

public enum DDCResponse: Equatable, Sendable {
    case vcp(type: UInt8, current: UInt16, maximum: UInt16)
    case unsupported
    case capabilities(Data)
    case wrote
}

public enum DDCError: Error, Equatable, Sendable {
    case timeout
    case disconnected
    case quarantined
    case invalid(String)
    case i2c(Int32)
    case refused(String)
    case unsupported
}

public protocol DDCTransport: Sendable {
    func perform(_ operation: DDCOperation) async throws -> DDCResponse
}

/// One in-flight DDC operation at a time. A timeout quarantines the channel and
/// does not start another operation until the timed-out call has finished.
public actor DDCChannel {
    private let transport: any DDCTransport
    private let timeoutNanoseconds: UInt64
    private let failureLimit: Int
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var consecutiveFailures = 0
    private var quarantined = false

    public init(
        transport: any DDCTransport,
        timeoutNanoseconds: UInt64 = 800_000_000,
        failureLimit: Int = 3
    ) {
        self.transport = transport
        self.timeoutNanoseconds = timeoutNanoseconds
        self.failureLimit = failureLimit
    }

    public var isQuarantined: Bool { quarantined }

    /// Lets a caller retry after a bad frame. A timeout still quarantines until this is called.
    public func clearQuarantine() {
        quarantined = false
        consecutiveFailures = 0
    }

    public func send(_ operation: DDCOperation) async throws -> DDCResponse {
        if quarantined { throw DDCError.quarantined }
        await acquire()
        if quarantined {
            release()
            throw DDCError.quarantined
        }

        let opTask = Task { try await self.transport.perform(operation) }
        let outcome = await Self.first(opTask, timeoutNanoseconds: timeoutNanoseconds)
        switch outcome {
        case .success(let value):
            consecutiveFailures = 0
            release()
            return value
        case .failure(let error):
            switch error {
            case .timeout:
                quarantined = true
                let task = opTask
                Task {
                    task.cancel()
                    _ = await task.result
                    await self.finishDrain()
                }
            case .disconnected:
                quarantined = true
                release()
            default:
                consecutiveFailures += 1
                if consecutiveFailures >= failureLimit { quarantined = true }
                release()
            }
            throw error
        }
    }

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func finishDrain() {
        release()
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    private static func first(
        _ operation: Task<DDCResponse, Error>,
        timeoutNanoseconds: UInt64
    ) async -> Result<DDCResponse, DDCError> {
        await withCheckedContinuation { continuation in
            let gate = ResumeGate()
            let sleeper = Task {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                if gate.claim() {
                    continuation.resume(returning: .failure(.timeout))
                }
            }
            Task {
                do {
                    let value = try await operation.value
                    if gate.claim() {
                        sleeper.cancel()
                        continuation.resume(returning: .success(value))
                    }
                } catch is CancellationError {
                    if gate.claim() {
                        sleeper.cancel()
                        continuation.resume(returning: .failure(.timeout))
                    }
                } catch let error as DDCError {
                    if gate.claim() {
                        sleeper.cancel()
                        continuation.resume(returning: .failure(error))
                    }
                } catch {
                    if gate.claim() {
                        sleeper.cancel()
                        continuation.resume(returning: .failure(.invalid(String(describing: error))))
                    }
                }
            }
        }
    }
}

private final class ResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

public struct CapabilityReader {
    /// Reads the capability string one chunk at a time. Each chunk is a single
    /// capabilities operation. This type has no set-VCP path.
    public static func read(
        using transport: any DDCTransport,
        maxChunks: Int = 32
    ) async throws -> String {
        var offset = 0
        var collected: [UInt8] = []
        var chunks = 0
        while chunks < maxChunks && offset < 4096 {
            let response = try await transport.perform(.capabilities(offset: UInt16(offset)))
            chunks += 1
            guard case let .capabilities(data) = response else {
                throw DDCError.invalid("capabilities response")
            }
            if data.isEmpty { break }
            collected.append(contentsOf: data)
            offset += data.count
        }
        return String(decoding: collected, as: UTF8.self)
    }
}
