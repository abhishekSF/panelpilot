import Darwin
import Foundation

public enum ContentKind: String, Codable, Equatable, Sendable {
    case sdr
    case hdr
    case unknown
}

public enum ContentClassifier {
    /// Classifies transfer characteristics only. The file name is ignored on purpose.
    public static func classify(videoParams: [String: Any]?, fileName: String? = nil) -> ContentKind {
        _ = fileName
        guard let videoParams else { return .unknown }
        let gamma = (videoParams["gamma"] as? String)?.lowercased()
        let transfer = (videoParams["transfer"] as? String)?.lowercased()
        if gamma == "pq" || gamma == "hlg" || transfer == "pq" || transfer == "hlg" {
            return .hdr
        }
        if let matrix = (videoParams["colormatrix"] as? String)?.lowercased(), matrix.contains("dolby") {
            return .hdr
        }
        if gamma != nil || transfer != nil { return .sdr }
        return .unknown
    }
}

public struct MediaCandidate: Equatable, Sendable {
    public var player: String
    public var path: String

    public init(player: String, path: String) {
        self.player = player
        self.path = path
    }
}

public enum MediaDiscovery {
    public static func candidates(iinaSocket: String?, mpvSocket: String?) -> [MediaCandidate] {
        var result: [MediaCandidate] = []
        if let iinaSocket, !iinaSocket.isEmpty {
            result.append(MediaCandidate(player: "iina", path: iinaSocket))
        }
        if let mpvSocket, !mpvSocket.isEmpty {
            result.append(MediaCandidate(player: "mpv", path: mpvSocket))
        }
        return result
    }

    public static var preferredDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support/PanelPilot/sockets", isDirectory: true)
    }
}

public enum MediaSocketDirectory {
    public static func create(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}

func unixAddress(_ path: String) -> sockaddr_un {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8CString)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
        for (index, byte) in bytes.enumerated() where index < raw.count {
            raw[index] = UInt8(bitPattern: byte)
        }
    }
    return address
}

public enum MediaError: Error, Equatable {
    case forbiddenCommand(String)
    case pathTooLong
    case socket(Int32)
    case disconnected
    case malformed
}

public enum IPCPolicy {
    public static let allowed = ["get_property", "observe_property", "unobserve_property"]

    public static func validate(_ command: [String]) throws {
        guard let name = command.first else { throw MediaError.forbiddenCommand("") }
        guard allowed.contains(name) else { throw MediaError.forbiddenCommand(name) }
        if name == "run" || name == "subprocess" { throw MediaError.forbiddenCommand(name) }
    }
}

/// Read-only mpv JSON IPC client. IINA speaks the same protocol.
public final class MPVIPCClient: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var nextRequestID = 1

    public init(path: String, readTimeout: TimeInterval = 2) throws {
        guard path.utf8.count < 100 else { throw MediaError.pathTooLong }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MediaError.socket(errno) }
        var timeout = timeval(tv_sec: Int(readTimeout), tv_usec: suseconds_t((readTimeout - floor(readTimeout)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let address = unixAddress(path)
        let bound = withUnsafePointer(to: address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddr in
                Darwin.connect(fd, sockaddr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            throw MediaError.socket(errno)
        }
        self.fd = fd
    }

    deinit { Darwin.close(fd) }

    public func request(_ command: [String]) throws -> Data {
        try IPCPolicy.validate(command)
        lock.lock()
        let requestID = nextRequestID
        nextRequestID += 1
        lock.unlock()
        let object: [String: Any] = ["command": command, "request_id": requestID]
        let body = try JSONSerialization.data(withJSONObject: object)
        var line = body
        line.append(0x0A)
        lock.lock()
        defer { lock.unlock() }
        try writeAll(line)
        let response = try readLine()
        if let json = try JSONSerialization.jsonObject(with: response) as? [String: Any],
           let returned = json["request_id"] as? Int, returned != requestID {
            throw MediaError.malformed
        }
        return response
    }

    public func videoParams() throws -> [String: Any]? {
        let data = try request(["get_property", "video-params"])
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return json?["data"] as? [String: Any]
    }

    private func writeAll(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let count = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if count < 0 { throw MediaError.socket(errno) }
                sent += count
            }
        }
    }

    private func readLine() throws -> Data {
        var buffer = Data()
        var byte: UInt8 = 0
        while buffer.count < 1_048_576 {
            let count = Darwin.read(fd, &byte, 1)
            if count == 0 { throw MediaError.disconnected }
            if count < 0 { throw MediaError.socket(errno) }
            if byte == 0x0A { return buffer }
            buffer.append(byte)
        }
        throw MediaError.malformed
    }
}

public enum MediaObserver {
    /// Connects to the first existing candidate. IINA is listed before mpv.
    /// Missing sockets are skipped. Neither player has to be installed.
    public static func connect(candidates: [MediaCandidate]) -> (player: String, client: MPVIPCClient)? {
        for candidate in candidates {
            guard FileManager.default.fileExists(atPath: candidate.path) else { continue }
            if let client = try? MPVIPCClient(path: candidate.path) {
                return (candidate.player, client)
            }
        }
        return nil
    }
}
