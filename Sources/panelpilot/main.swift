import DDCTransport
import Foundation
import HDRAdapter
import PanelPilotCore
import PresetEngine

@main
enum PanelPilotCLI {
    static func main() async {
        do {
            let intent = try CLIParser.parse(Array(CommandLine.arguments.dropFirst()))
            if CLIParser.deniesWrite(intent) {
                FileHandle.standardError.write(Data("Refused. Pass --i-understand-this-changes-the-display to change the display. Nothing was sent.\n".utf8))
                exit(2)
            }
            switch intent {
            case .help:
                print(help)
            case .displaysList:
                printJSON(DisplaySurvey.online())
            case .inspect(let id):
                let displays = DisplaySurvey.online()
                let display = id.flatMap { wanted in displays.first { $0.id == wanted } } ?? DisplaySurvey.preferred(displays)
                printJSON(display)
            case .capabilities, .probeReadOnly:
                printJSON(await ReadOnlyProbe.run())
            case let .get(control):
                let report = await ReadOnlyProbe.run()
                printJSON(report.readings.first { $0.semantic == control.rawValue } ?? VCPReading(
                    semantic: control.rawValue, code: String(format: "0x%02X", control.mccs),
                    label: "unverified-until-repeated", outcome: "not-read", type: nil,
                    current: nil, maximum: nil, rawHex: nil, durationMs: 0
                ))
            case let .set(control, value, _):
                guard value >= 0, value <= Int(UInt16.max) else { throw CLIParseError("value is out of range") }
                let verified = try ArmedStandardWrite.set(code: control.mccs, value: UInt16(value))
                printJSON(WriteAcknowledgement(
                    control: control.rawValue,
                    value: Int(verified.readback),
                    verification: "single-readback-unverified-until-repeated"
                ))
            case let .hdrSet(enabled, _):
                guard let display = DisplaySurvey.preferred(DisplaySurvey.online()),
                      display.isBenQ, display.modelID == UInt32(WriteTarget.ew3280uProductID) else {
                    throw CLIParseError("HDR writes require the connected EW3280U.")
                }
                try SkyLightHDRWriter.setEnabled(enabled, displayID: display.id, armed: true)
                printJSON(WriteAcknowledgement(control: "macos.hdr", value: enabled ? 1 : 0, verification: "private-readback-unverified-until-repeated"))
            case let .presetApply(id, _):
                let preset = try preset(id)
                let engine = PresetEngine(ledger: SessionLedger(directory: ledgerDirectory()), displayKey: DisplayTarget.ledgerKey)
                let report = await engine.execute(preset, dryRun: false, armed: true, actuator: LiveActuator())
                printJSON(report)
            case .restore:
                let ledger = SessionLedger(directory: ledgerDirectory())
                guard let session = ledger.authoritativeSession(displayKey: DisplayTarget.ledgerKey) else {
                    printJSON(WriteAcknowledgement(control: "restore", value: 0, verification: "no-session; nothing was sent"))
                    break
                }
                let actuator = LiveActuator()
                let current = await actuator.snapshot(keys: session.entries.map(\.setting))
                let engine = PresetEngine(ledger: ledger, displayKey: DisplayTarget.ledgerKey)
                let report = await engine.restore(
                    sessionID: session.sessionID,
                    live: { current[$0] },
                    actuator: actuator,
                    armed: true
                )
                printJSON(report)
            case .presetList:
                printJSON(try PresetCatalog.bundled().map { PresetListItem(id: $0.id, name: $0.name, summary: $0.summary) })
            case .presetValidate(let id):
                let preset = try preset(id)
                let errors = PresetValidator.validate(preset)
                printJSON(PresetValidation(id: preset.id, valid: errors.isEmpty, errors: errors))
                if !errors.isEmpty { exit(1) }
            case .presetDryRun(let id):
                let preset = try preset(id)
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent("panelpilot-ledger", isDirectory: true)
                let engine = PresetEngine(ledger: SessionLedger(directory: directory), displayKey: "dry-run")
                let report = await engine.execute(preset, dryRun: true, armed: false, actuator: RefusingActuator())
                printJSON(report)
            case .hdrStatus:
                let display = DisplaySurvey.preferred(DisplaySurvey.online())
                let reading = display.map { PublicEDRReader().read(displayID: $0.id) }
                printJSON(HDRStatus(
                    display: display?.name ?? "none",
                    edr: reading,
                    backend: HDRRouting.backend(armed: false, fallback: false).rawValue,
                    note: "EDR headroom is not the macOS HDR toggle."
                ))
            case .diagnostics:
                print(diagnostics())
            }
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }

    static func preset(_ id: String) throws -> Preset {
        guard let preset = try PresetCatalog.bundled().first(where: { $0.id == id }) else {
            throw CLIParseError("No preset \(id).")
        }
        return preset
    }

    static func diagnostics() -> String {
        let displays = DisplaySurvey.online()
        let focus = DisplaySurvey.preferred(displays)
        let edrActive = DisplaySurvey.edrIsActive(focus)
        let document = DiagnosticsDocument(
            schemaVersion: 1,
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            host: HostDocument(os: HostFacts.osVersion(), model: HostFacts.modelIdentifier()),
            writesPerformed: false,
            hardwareVerification: "unverified-until-repeated",
            focus: focus?.name ?? "none",
            displays: displays.map { DisplayDocument(name: $0.name, vendor: $0.vendorCode, builtin: $0.isBuiltin, width: $0.width, height: $0.height) },
            controls: ControlCatalog.controls(for: focus, edrActive: edrActive).map {
                ControlDocument(id: $0.id, status: $0.status.rawValue, detail: $0.detail)
            },
            presets: ((try? PresetCatalog.bundled()) ?? []).map { PresetListItem(id: $0.id, name: $0.name, summary: $0.summary) },
            media: "IINA first, mpv second. Read-only. Neither is required.",
            hdrBackendWhenUnarmed: HDRRouting.backend(armed: false, fallback: false).rawValue
        )
        return jsonString(document)
    }

    static let help = """
    panelpilot displays list
    panelpilot displays inspect [--id N]
    panelpilot capabilities scan
    panelpilot brightness|contrast|volume get
    panelpilot brightness|contrast|volume set <n> --i-understand-this-changes-the-display
    panelpilot preset list|validate <id>|dry-run <id>|apply <id>
    panelpilot hdr status|on|off
    panelpilot diagnostics export
    panelpilot restore
    panelpilot probe read-only

    Without the write flag, set, apply, hdr on/off, and restore refuse and send nothing.
    """
}

private func ledgerDirectory() -> URL {
    let url = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        .appendingPathComponent("Library/Application Support/PanelPilot/ledger", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

enum DisplayTarget {
    static let ledgerKey = MenuReadout.ledgerKey
}

struct LiveActuator: SessionActuator {
    func snapshot(keys: [String]) async -> [String: String] {
        let report = await ReadOnlyProbe.run()
        let display = DisplaySurvey.preferred(DisplaySurvey.online())
        var values: [String: String] = [:]
        for key in keys {
            switch key {
            case "macos.hdr":
                values[key] = hdrToggle(for: display)
            case "monitor.brightness":
                values[key] = report.readings.first { $0.semantic == "brightness" }?.current.map(String.init) ?? "unknown"
            case "monitor.contrast":
                values[key] = report.readings.first { $0.semantic == "contrast" }?.current.map(String.init) ?? "unknown"
            default:
                values[key] = "unknown"
            }
        }
        return values
    }

    func apply(setting: PresetSetting, armed: Bool) async -> ActuatorResult {
        guard armed else { return .refused("not armed") }
        do {
            if setting.key == "macos.hdr", case let .bool(on) = setting.value {
                guard let display = ew3280u() else { return .failed("no EW3280U") }
                try SkyLightHDRWriter.setEnabled(on, displayID: display.id, armed: true)
                return .applied(readback: on ? HDRToggleState.on.rawValue : HDRToggleState.off.rawValue)
            }
            if case let .percentRange(min, max) = setting.value, min <= max {
                let code: UInt8? = setting.key == "monitor.brightness" ? 0x10 : setting.key == "monitor.contrast" ? 0x12 : nil
                guard let code else { return .skipped("no standard code") }
                let verified = try ArmedStandardWrite.set(code: code, value: UInt16((min + max) / 2))
                return .applied(readback: String(verified.readback))
            }
            return .skipped("no live mapping")
        } catch {
            return .failed(String(describing: error))
        }
    }

    func restore(setting: String, previous: String, armed: Bool) async -> ActuatorResult {
        guard armed else { return .refused("not armed") }
        if setting == "macos.hdr" {
            guard let enabled = HDRRestore.intendedEnabled(previous: previous) else {
                return .failed("HDR value \(previous) is not on or off. Nothing was sent.")
            }
            return await apply(setting: PresetSetting(key: setting, requirement: .required, value: .bool(enabled)), armed: true)
        }
        guard let number = Int(previous) else {
            return .failed("cannot restore \(setting) from \(previous)")
        }
        return await apply(
            setting: PresetSetting(key: setting, requirement: .required, value: .percentRange(min: number, max: number)),
            armed: true
        )
    }

    private func ew3280u() -> DisplaySnapshot? {
        guard let display = DisplaySurvey.preferred(DisplaySurvey.online()),
              display.isBenQ, display.modelID == UInt32(WriteTarget.ew3280uProductID) else { return nil }
        return display
    }

    /// Private toggle read when the symbol exists. EDR headroom is never stored here.
    private func hdrToggle(for display: DisplaySnapshot?) -> String {
        guard let display = display, display.isBenQ, display.modelID == UInt32(WriteTarget.ew3280uProductID),
              let enabled = try? SkyLightHDRWriter.isEnabled(displayID: display.id) else {
            return HDRToggleState.unknown.rawValue
        }
        return enabled ? HDRToggleState.on.rawValue : HDRToggleState.off.rawValue
    }
}

struct RefusingActuator: SessionActuator {
    func snapshot(keys: [String]) async -> [String: String] {
        Dictionary(uniqueKeysWithValues: keys.map { ($0, "unknown") })
    }
    func apply(setting: PresetSetting, armed: Bool) async -> ActuatorResult { .refused("not armed") }
    func restore(setting: String, previous: String, armed: Bool) async -> ActuatorResult { .refused("not armed") }
}

private struct WriteAcknowledgement: Codable {
    var control: String
    var value: Int
    var verification: String
}

private struct PresetListItem: Codable {
    var id: String
    var name: String
    var summary: String
}

private struct PresetValidation: Codable {
    var id: String
    var valid: Bool
    var errors: [String]
}

private struct HDRStatus: Codable {
    var display: String
    var edr: EDRReading?
    var backend: String
    var note: String
}

private struct HostDocument: Codable {
    var os: String
    var model: String
}

private struct DisplayDocument: Codable {
    var name: String
    var vendor: String
    var builtin: Bool
    var width: Int
    var height: Int
}

private struct ControlDocument: Codable {
    var id: String
    var status: String
    var detail: String
}

private struct DiagnosticsDocument: Codable {
    var schemaVersion: Int
    var generatedAt: String
    var host: HostDocument
    var writesPerformed: Bool
    var hardwareVerification: String
    var focus: String
    var displays: [DisplayDocument]
    var controls: [ControlDocument]
    var presets: [PresetListItem]
    var media: String
    var hdrBackendWhenUnarmed: String
}

private func printJSON<T: Encodable>(_ value: T) {
    print(jsonString(value))
}

private func jsonString<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(value) else { return "{}" }
    return String(data: data, encoding: .utf8) ?? "{}"
}
