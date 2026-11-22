import AppKit
import CoreGraphics
import Darwin
import Foundation

public struct EDRReading: Codable, Equatable, Sendable {
    public var potential: Double?
    public var current: Double?
    public var reference: Double?
    public var classification: String

    public init(potential: Double?, current: Double?, reference: Double?, classification: String) {
        self.potential = potential
        self.current = current
        self.reference = reference
        self.classification = classification
    }
}

/// The only values a session may store for the macOS HDR toggle.
/// EDR headroom (`extendedRangeActive`, `edrCapable`, `sdrHeadroom`) is a
/// separate public observation and must not be written back as on or off.
public enum HDRToggleState: String, Codable, Equatable, Sendable {
    case on
    case off
    case unknown
}

public enum HDRRestore {
    /// Returns the toggle to write back. Any other ledger string, including an
    /// EDR classification, returns nil so restoration does not turn HDR off.
    public static func intendedEnabled(previous: String) -> Bool? {
        switch HDRToggleState(rawValue: previous) {
        case .on: return true
        case .off: return false
        case .unknown, .none: return nil
        }
    }
}

public enum HDRError: Error, Equatable {
    case refused
    case unavailable(String)
    case failed(Int32)
}

public enum LiveWriteGate {
    public static func authorize(_ armed: Bool) throws {
        guard armed else { throw HDRError.refused }
    }
}

public enum HDRBackend: String, Equatable, Sendable {
    case publicRead
    case skyLight
    case monitorPanel
}

public enum HDRRouting {
    /// Unarmed callers stay on the public read. An armed caller uses SkyLight,
    /// or MonitorPanel only when the fallback is requested.
    public static func backend(armed: Bool, fallback: Bool) -> HDRBackend {
        guard armed else { return .publicRead }
        return fallback ? .monitorPanel : .skyLight
    }
}

public protocol HDRControlling: Sendable {
    func read(displayID: UInt32) -> EDRReading
    func setEnabled(_ enabled: Bool, displayID: UInt32, armed: Bool) throws
}

/// Public EDR headroom. `setEnabled` always refuses. This is the only HDR type
/// tests and the menu are allowed to call.
public struct PublicEDRReader: HDRControlling {
    public init() {}

    public func read(displayID: UInt32) -> EDRReading {
        let screen = NSScreen.screens.first { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }
        guard let screen else {
            return EDRReading(potential: nil, current: nil, reference: nil, classification: "unavailable")
        }
        let potential = Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)
        let current = Double(screen.maximumExtendedDynamicRangeColorComponentValue)
        let reference = Double(screen.maximumReferenceExtendedDynamicRangeColorComponentValue)
        let classification: String
        if current > 1.05 {
            classification = "extendedRangeActive"
        } else if potential > 1.05 {
            classification = "edrCapable"
        } else {
            classification = "sdrHeadroom"
        }
        return EDRReading(potential: potential, current: current, reference: reference, classification: classification)
    }

    public func setEnabled(_ enabled: Bool, displayID: UInt32, armed: Bool) throws {
        throw HDRError.refused
    }
}

/// Private SkyLight write. Symbol names follow the MIT iina-auto-hdr approach;
/// the body is ours. Tests must not call `setEnabled`.
public enum SkyLightHDRWriter {
    public static func isEnabled(displayID: CGDirectDisplayID) throws -> Bool {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) else {
            throw HDRError.unavailable("SkyLight")
        }
        guard let symbol = dlsym(handle, "SLSDisplayIsHDRModeEnabled") else {
            throw HDRError.unavailable("SLSDisplayIsHDRModeEnabled")
        }
        typealias ReadFn = @convention(c) (CGDirectDisplayID) -> Bool
        return unsafeBitCast(symbol, to: ReadFn.self)(displayID)
    }

    public static func setEnabled(_ enabled: Bool, displayID: CGDirectDisplayID, armed: Bool) throws {
        try LiveWriteGate.authorize(armed)
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) else {
            throw HDRError.unavailable("SkyLight")
        }
        guard let symbol = dlsym(handle, "SLSDisplaySetHDRModeEnabled") else {
            throw HDRError.unavailable("SLSDisplaySetHDRModeEnabled")
        }
        typealias SetFn = @convention(c) (CGDirectDisplayID, Bool) -> Int32
        let function = unsafeBitCast(symbol, to: SetFn.self)
        let status = function(displayID, enabled)
        if status != 0 { throw HDRError.failed(status) }
        let readback = try isEnabled(displayID: displayID)
        if readback != enabled {
            throw HDRError.unavailable("HDR readback was \(readback) after requesting \(enabled)")
        }
    }
}

/// Guarded MonitorPanel fallback. Every selector is checked with `responds(to:)`
/// before use. Tests must not call `setEnabled`.
public enum MonitorPanelHDRFallback {
    public static func setEnabled(_ enabled: Bool, displayID: CGDirectDisplayID, armed: Bool) throws {
        try LiveWriteGate.authorize(armed)
        guard dlopen("/System/Library/PrivateFrameworks/MonitorPanel.framework/MonitorPanel", RTLD_LAZY) != nil,
              let managerClass = NSClassFromString("MPDisplayMgr") as? NSObject.Type
        else { throw HDRError.unavailable("MonitorPanel") }
        let manager = managerClass.init()
        let displaysSelector = NSSelectorFromString("displays")
        guard manager.responds(to: displaysSelector),
              let displays = manager.value(forKey: "displays") as? [NSObject]
        else { throw HDRError.unavailable("displays") }
        let displayIDSelector = NSSelectorFromString("displayID")
        guard let display = displays.first(where: { item in
            item.responds(to: displayIDSelector) && (item.value(forKey: "displayID") as? UInt32) == displayID
        }) else { throw HDRError.unavailable("display") }
        let setter = NSSelectorFromString("setPreferHDRModes:")
        guard display.responds(to: setter) else { throw HDRError.unavailable("setPreferHDRModes:") }
        typealias SetFn = @convention(c) (NSObject, Selector, Bool) -> Void
        unsafeBitCast(display.method(for: setter), to: SetFn.self)(display, setter, enabled)
    }
}
