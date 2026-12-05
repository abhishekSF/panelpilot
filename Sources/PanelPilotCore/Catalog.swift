import Foundation

public enum ControlStatus: String, Codable, Equatable, Sendable {
    case verified
    case supportedButUnverified
    case experimental
    case locked
    case unsupported
    case unavailable

    public var title: String {
        switch self {
        case .verified: "Verified"
        case .supportedButUnverified: "Supported, unverified"
        case .experimental: "Experimental"
        case .locked: "Locked"
        case .unsupported: "Unsupported"
        case .unavailable: "Unavailable"
        }
    }
}

public enum StandardControl: String, Codable, CaseIterable, Equatable, Sendable {
    case brightness
    case contrast
    case volume

    public var mccs: UInt8 {
        switch self {
        case .brightness: 0x10
        case .contrast: 0x12
        case .volume: 0x62
        }
    }

    public var displayName: String {
        switch self {
        case .brightness: "Brightness"
        case .contrast: "Contrast"
        case .volume: "Volume"
        }
    }
}

public struct ControlDescriptor: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var status: ControlStatus
    public var detail: String

    public init(id: String, name: String, status: ControlStatus, detail: String) {
        self.id = id
        self.name = name
        self.status = status
        self.detail = detail
    }
}

public struct DisplaySnapshot: Codable, Equatable, Identifiable, Sendable {
    public var id: UInt32
    public var name: String
    public var isBuiltin: Bool
    public var vendorID: UInt32
    public var modelID: UInt32
    public var vendorCode: String
    public var uuid: String
    public var width: Int
    public var height: Int
    public var refreshHz: Double
    public var edrPotential: Double?
    public var edrCurrent: Double?
    public var edrReference: Double?

    public init(
        id: UInt32,
        name: String,
        isBuiltin: Bool,
        vendorID: UInt32,
        modelID: UInt32,
        vendorCode: String,
        uuid: String,
        width: Int,
        height: Int,
        refreshHz: Double,
        edrPotential: Double?,
        edrCurrent: Double?,
        edrReference: Double?
    ) {
        self.id = id
        self.name = name
        self.isBuiltin = isBuiltin
        self.vendorID = vendorID
        self.modelID = modelID
        self.vendorCode = vendorCode
        self.uuid = uuid
        self.width = width
        self.height = height
        self.refreshHz = refreshHz
        self.edrPotential = edrPotential
        self.edrCurrent = edrCurrent
        self.edrReference = edrReference
    }

    public var isBenQ: Bool { vendorCode == "BNQ" }
}

public struct MenuControlState: Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var current: Int?
    public var maximum: Int?
    public var adjustable: Bool
    public var statusText: String
    public var detail: String

    public init(id: String, name: String, current: Int?, maximum: Int?, adjustable: Bool, statusText: String, detail: String) {
        self.id = id
        self.name = name
        self.current = current
        self.maximum = maximum
        self.adjustable = adjustable
        self.statusText = statusText
        self.detail = detail
    }
}

public enum MenuReadout {
    public static let sliderIDs = ["brightness", "contrast", "volume"]

    public static func isEW3280U(vendorCode: String, modelID: UInt32) -> Bool {
        vendorCode == "BNQ" && modelID == 0x7954
    }

    /// A slider is usable only after a successful read on this EW3280U.
    /// Picture mode, Brightness Intelligence+, and HDRi stay out of this list.
    public static func control(
        id: String,
        name: String,
        isTarget: Bool,
        outcome: String?,
        current: Int?,
        maximum: Int?,
        error: String?
    ) -> MenuControlState {
        let allowed = sliderIDs.contains(id)
        if isTarget && allowed, outcome == "read", let current, let maximum, maximum > 0 {
            return MenuControlState(
                id: id,
                name: name,
                current: current,
                maximum: maximum,
                adjustable: true,
                statusText: "Read",
                detail: "Releasing the slider writes this value to the EW3280U, then reads it back."
            )
        }
        if let error, !error.isEmpty {
            return MenuControlState(
                id: id, name: name, current: nil, maximum: maximum, adjustable: false,
                statusText: "Read failed",
                detail: error
            )
        }
        return MenuControlState(
            id: id, name: name, current: nil, maximum: nil, adjustable: false,
            statusText: isTarget ? "No reading" : "Unavailable",
            detail: isTarget ? "No DDC value yet." : "This display is not the EW3280U."
        )
    }

    public static let ledgerKey = "EW3280U-7954"

    /// Names the monitor and the last read or write. A control that just read is not called unverified.
    public static func statusLine(monitor: String, controls: [MenuControlState], notice: String? = nil) -> String {
        if let notice, !notice.isEmpty {
            return "\(monitor) · \(notice)"
        }
        if let failure = controls.first(where: { $0.statusText == "Read failed" }) {
            return "\(monitor) · \(failure.name) read failed"
        }
        if controls.contains(where: \.adjustable) {
            return "\(monitor) · Read succeeded"
        }
        return "\(monitor) · No reading"
    }
}

public enum SliderTracking {
    /// Volume’s maximum is 50. The track uses that maximum, not 100.
    public static func upperBound(maximum: Int?) -> Double {
        guard let maximum, maximum > 0 else { return 1 }
        return Double(maximum)
    }

    /// During a drag the thumb shows the drag. Otherwise it sits on the value just read.
    public static func displayed(editing: Bool, drag: Double, reading: Int?) -> Double {
        if editing { return drag }
        if let reading { return Double(reading) }
        return drag
    }

    /// One write, and only when the gesture has ended on a different value.
    public static func commitValue(requested: Int, current: Int?, maximum: Int) -> Int? {
        let clamped = min(maximum, max(0, requested))
        guard clamped != current else { return nil }
        return clamped
    }
}

public enum ControlCatalog {
    public static func controls(for display: DisplaySnapshot?, edrActive: Bool) -> [ControlDescriptor] {
        guard let display else {
            return StandardControl.allCases.map {
                ControlDescriptor(
                    id: $0.rawValue,
                    name: $0.displayName,
                    status: .unavailable,
                    detail: "No display is selected."
                )
            } + researchControls(status: .unavailable, detail: "No display is selected.")
        }
        if display.isBuiltin {
            return StandardControl.allCases.map {
                ControlDescriptor(
                    id: $0.rawValue,
                    name: $0.displayName,
                    status: .unavailable,
                    detail: "The built-in display is not controlled over DDC/CI."
                )
            } + researchControls(status: .unavailable, detail: "Not an external BenQ.")
        }
        let standard: [ControlDescriptor] = StandardControl.allCases.map { control in
            let locked = edrActive && control != .volume
            return ControlDescriptor(
                id: control.rawValue,
                name: control.displayName,
                status: locked ? .locked : .supportedButUnverified,
                detail: locked
                    ? "Precaution while EDR headroom is up. Many HDR panels ignore this write. Not verified on this unit."
                    : "Standard MCCS \(hex(control.mccs)). Expected on many monitors. Not verified on this unit."
            )
        }
        let researchDetail = display.isBenQ
            ? "Research lead from other BenQ models. Not a verified EW3280U control, and not sent."
            : "BenQ-specific leads apply only to a BenQ. This display is \(display.vendorCode)."
        return standard + researchControls(status: .experimental, detail: researchDetail)
    }

    private static func researchControls(status: ControlStatus, detail: String) -> [ControlDescriptor] {
        [
            ControlDescriptor(id: "pictureMode", name: "Picture mode", status: status, detail: detail),
            ControlDescriptor(id: "brightnessIntelligence", name: "Brightness Intelligence+", status: status, detail: detail),
            ControlDescriptor(id: "hdri", name: "Cinema HDRi", status: status, detail: detail),
            ControlDescriptor(id: "audioScenario", name: "Audio scenario", status: status, detail: detail),
            ControlDescriptor(id: "hdrWrite", name: "macOS HDR write", status: status == .unavailable ? .unavailable : .experimental, detail: "Private API. Present in code, not called unless a write is explicitly armed. Not hardware-verified."),
        ]
    }

    private static func hex(_ value: UInt8) -> String { String(format: "0x%02X", value) }
}

public enum HostFacts {
    public static func modelIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 1 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }

    public static func osVersion() -> String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }
}

public enum CLIIntent: Equatable, Sendable {
    case help
    case displaysList
    case inspect(id: UInt32?)
    case capabilities
    case get(StandardControl)
    case set(StandardControl, Int, armed: Bool)
    case presetList
    case presetValidate(String)
    case presetDryRun(String)
    case presetApply(String, armed: Bool)
    case hdrStatus
    case hdrSet(Bool, armed: Bool)
    case diagnostics
    case restore(armed: Bool)
    case probeReadOnly
}

public enum CLIParser {
    public static func parse(_ arguments: [String]) throws -> CLIIntent {
        var args = arguments
        let armed = args.contains("--i-understand-this-changes-the-display")
        args.removeAll { $0 == "--i-understand-this-changes-the-display" || $0 == "--json" }
        guard let command = args.first else { return .help }
        switch command {
        case "help", "--help", "-h":
            return .help
        case "displays":
            let sub = args.dropFirst().first ?? "list"
            if sub == "list" { return .displaysList }
            if sub == "inspect" { return .inspect(id: flagID(args)) }
            throw CLIParseError("Unknown displays command.")
        case "capabilities":
            return .capabilities
        case "brightness", "contrast", "volume":
            guard let control = StandardControl(rawValue: command) else { throw CLIParseError("Unknown control.") }
            let sub = args.dropFirst().first ?? "get"
            if sub == "get" { return .get(control) }
            if sub == "set" {
                guard args.count >= 3, let value = Int(args[2]) else { throw CLIParseError("set needs an integer.") }
                return .set(control, value, armed: armed)
            }
            throw CLIParseError("Use get or set.")
        case "preset":
            let sub = args.dropFirst().first ?? "list"
            switch sub {
            case "list": return .presetList
            case "validate":
                guard let id = args.dropFirst(2).first else { throw CLIParseError("validate needs a preset id.") }
                return .presetValidate(id)
            case "dry-run":
                guard let id = args.dropFirst(2).first else { throw CLIParseError("dry-run needs a preset id.") }
                return .presetDryRun(id)
            case "apply":
                guard let id = args.dropFirst(2).first else { throw CLIParseError("apply needs a preset id.") }
                return .presetApply(id, armed: armed)
            default:
                throw CLIParseError("Unknown preset command.")
            }
        case "hdr":
            let sub = args.dropFirst().first ?? "status"
            if sub == "status" { return .hdrStatus }
            if sub == "on" { return .hdrSet(true, armed: armed) }
            if sub == "off" { return .hdrSet(false, armed: armed) }
            throw CLIParseError("Use hdr status, on, or off.")
        case "diagnostics":
            return .diagnostics
        case "restore":
            return .restore(armed: armed)
        case "probe":
            return .probeReadOnly
        default:
            throw CLIParseError("Unknown command \(command).")
        }
    }

    public static func deniesWrite(_ intent: CLIIntent) -> Bool {
        switch intent {
        case let .set(_, _, armed), let .presetApply(_, armed), let .hdrSet(_, armed), let .restore(armed):
            return !armed
        default:
            return false
        }
    }

    private static func flagID(_ args: [String]) -> UInt32? {
        guard let index = args.firstIndex(of: "--id"), args.index(after: index) < args.endIndex else { return nil }
        return UInt32(args[args.index(after: index)])
    }
}

public struct CLIParseError: Error, Equatable, CustomStringConvertible {
    public var description: String
    public init(_ description: String) { self.description = description }
}
