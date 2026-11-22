import Foundation

public struct LedgerEntry: Codable, Equatable, Sendable {
    public var setting: String
    public var before: String
    public var after: String?
    public var phase: String

    public init(setting: String, before: String, after: String?, phase: String) {
        self.setting = setting
        self.before = before
        self.after = after
        self.phase = phase
    }
}

public struct SessionRecord: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var sessionID: UUID
    public var displayKey: String
    public var presetID: String
    public var generation: UInt64
    public var phase: String
    public var entries: [LedgerEntry]

    public init(schemaVersion: Int, sessionID: UUID, displayKey: String, presetID: String, generation: UInt64, phase: String, entries: [LedgerEntry]) {
        self.schemaVersion = schemaVersion
        self.sessionID = sessionID
        self.displayKey = displayKey
        self.presetID = presetID
        self.generation = generation
        self.phase = phase
        self.entries = entries
    }
}

struct LedgerHead: Codable, Equatable {
    var generation: UInt64
    var authoritativeSessionID: UUID?
}

public enum RestoreDecision: Equatable {
    case allowed(entries: [LedgerEntry])
    case stale(reason: String)
    case incomplete(reason: String)
}

public enum LedgerError: Error, Equatable {
    case stale
    case missing
}

/// Atomic session ledger. A session records the generation it owns. A later
/// user change advances that generation, so a crashed session cannot restore
/// over the newer change.
public final class SessionLedger: @unchecked Sendable {
    private let directory: URL
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directory: URL) {
        self.directory = directory
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func headGeneration(displayKey: String) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return loadHead(displayKey).generation
    }

    @discardableResult
    public func begin(displayKey: String, presetID: String, entries: [LedgerEntry]) throws -> SessionRecord {
        lock.lock()
        defer { lock.unlock() }
        var head = loadHead(displayKey)
        head.generation += 1
        let session = SessionRecord(
            schemaVersion: 1,
            sessionID: UUID(),
            displayKey: displayKey,
            presetID: presetID,
            generation: head.generation,
            phase: "intended",
            entries: entries
        )
        head.authoritativeSessionID = session.sessionID
        try write(session, to: sessionURL(session.sessionID))
        try write(head, to: headURL(displayKey))
        return session
    }

    public func markApplied(sessionID: UUID, setting: String, after: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard var session = loadSession(sessionID) else { throw LedgerError.missing }
        guard session.generation == loadHead(session.displayKey).generation,
              loadHead(session.displayKey).authoritativeSessionID == sessionID
        else { throw LedgerError.stale }
        session.entries = session.entries.map { entry in
            guard entry.setting == setting else { return entry }
            var copy = entry
            copy.after = after
            copy.phase = "applied"
            return copy
        }
        session.phase = "applying"
        try write(session, to: sessionURL(sessionID))
    }

    public func close(sessionID: UUID, phase: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard var session = loadSession(sessionID) else { throw LedgerError.missing }
        session.phase = phase
        try write(session, to: sessionURL(sessionID))
    }

    @discardableResult
    public func noteUserChange(displayKey: String) throws -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        var head = loadHead(displayKey)
        head.generation += 1
        head.authoritativeSessionID = nil
        try write(head, to: headURL(displayKey))
        return head.generation
    }

    public func authoritativeSession(displayKey: String) -> SessionRecord? {
        lock.lock()
        defer { lock.unlock() }
        guard let id = loadHead(displayKey).authoritativeSessionID else { return nil }
        return loadSession(id)
    }

    public func session(_ id: UUID) -> SessionRecord? {
        lock.lock()
        defer { lock.unlock() }
        return loadSession(id)
    }

    public func restoreDecision(sessionID: UUID, live: (String) -> String?) -> RestoreDecision {
        lock.lock()
        defer { lock.unlock() }
        guard let session = loadSession(sessionID) else {
            return .incomplete(reason: "Session \(sessionID) is not on disk.")
        }
        let head = loadHead(session.displayKey)
        guard session.generation == head.generation, head.authoritativeSessionID == sessionID else {
            return .stale(reason: "Session generation \(session.generation) is not the head \(head.generation). A newer change owns this display.")
        }
        let applied = session.entries.filter { $0.phase == "applied" }
        guard !applied.isEmpty else {
            return .incomplete(reason: "Write-ahead exists, but no step was applied. Nothing will be restored.")
        }
        for entry in applied {
            guard let after = entry.after, let value = live(entry.setting) else {
                return .stale(reason: "\(entry.setting) cannot be read. Refusing to restore over an unknown value.")
            }
            guard value == after else {
                return .stale(reason: "\(entry.setting) is \(value), not the recorded \(after). The user or the monitor changed it.")
            }
        }
        return .allowed(entries: applied)
    }

    private func loadHead(_ displayKey: String) -> LedgerHead {
        let url = headURL(displayKey)
        guard let data = try? Data(contentsOf: url), let head = try? decoder.decode(LedgerHead.self, from: data) else {
            return LedgerHead(generation: 0, authoritativeSessionID: nil)
        }
        return head
    }

    private func loadSession(_ id: UUID) -> SessionRecord? {
        guard let data = try? Data(contentsOf: sessionURL(id)) else { return nil }
        return try? decoder.decode(SessionRecord.self, from: data)
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try encoder.encode(value)
        let temporary = url.appendingPathExtension("tmp")
        try data.write(to: temporary, options: .atomic)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: url)
        }
    }

    private func headURL(_ displayKey: String) -> URL {
        directory.appendingPathComponent("head-\(sanitize(displayKey)).json")
    }

    private func sessionURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("session-\(id.uuidString).json")
    }

    private func sanitize(_ value: String) -> String {
        let allowed = value.map { character -> Character in
            character.isLetter || character.isNumber ? character : "-"
        }
        return String(allowed)
    }
}
