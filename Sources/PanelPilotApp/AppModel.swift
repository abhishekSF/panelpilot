import AppKit
import DDCTransport
import Foundation
import HDRAdapter
import MediaObserver
import PanelPilotCore
import PresetEngine

@MainActor
final class AppModel: ObservableObject {
    @Published var displays: [DisplaySnapshot] = []
    @Published var focus: DisplaySnapshot?
    @Published var controls: [MenuControlState] = []
    @Published var writeNote = "Releasing a slider changes the EW3280U."
    private var writesInFlight: Set<String> = []
    @Published var presets: [Preset] = []
    @Published var activePresetID: String?
    @Published var activePresetName = "None"
    @Published var presetNote = "Select a preset to preview. Nothing is sent."
    @Published var statusLine = "Looking for a display"
    @Published var diagnosticsJSON = ""
    @Published var mediaLine = "IINA first, then mpv. Not connected. Read only."

    init() {
        refresh()
    }

    func refresh() {
        displays = DisplaySurvey.online()
        focus = DisplaySurvey.preferred(displays)
        presets = (try? PresetCatalog.bundled()) ?? []
        let monitor = focus?.name ?? "No display"
        let target = focus.map { MenuReadout.isEW3280U(vendorCode: $0.vendorCode, modelID: $0.modelID) } ?? false
        if !target {
            controls = MenuReadout.sliderIDs.map { id in
                MenuReadout.control(id: id, name: Self.controlName(id), isTarget: false, outcome: nil, current: nil, maximum: nil, error: nil)
            }
            statusLine = focus == nil ? "No display" : "\(monitor) · Not the EW3280U"
        } else if !controls.contains(where: \.adjustable) {
            statusLine = "\(monitor) · Reading…"
        }
        diagnosticsJSON = Self.diagnostics(displays: displays, focus: focus, controls: controls, presets: presets)
        if target { Task { await loadReadings() } }
        let sockets = MediaDiscovery.candidates(
            iinaSocket: MediaDiscovery.preferredDirectory.appendingPathComponent("iina.sock").path,
            mpvSocket: MediaDiscovery.preferredDirectory.appendingPathComponent("mpv.sock").path
        )
        if sockets.allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) }) {
            mediaLine = "IINA first, then mpv. No socket is present. Read only."
        } else {
            mediaLine = "A player socket exists. PanelPilot stays a read-only client."
        }
    }

    func loadReadings() async {
        guard let focus, MenuReadout.isEW3280U(vendorCode: focus.vendorCode, modelID: focus.modelID) else { return }
        let report = await ReadOnlyProbe.run(includeCapabilities: false)
        var next: [MenuControlState] = []
        for id in MenuReadout.sliderIDs {
            let reading = report.readings.first { $0.semantic == id }
            let error = report.errors.first { $0.hasPrefix(id) }
            next.append(MenuReadout.control(
                id: id,
                name: Self.controlName(id),
                isTarget: true,
                outcome: reading?.outcome,
                current: reading?.current,
                maximum: reading?.maximum,
                error: reading?.outcome == "read" ? nil : (error ?? "No DDC reply")
            ))
        }
        controls = next
        statusLine = MenuReadout.statusLine(monitor: focus.name, controls: next)
        writeNote = next.contains(where: \.adjustable)
            ? "Dragging previews the number. Releasing the slider writes it to the EW3280U."
            : (next.first { $0.statusText == "Read failed" }?.detail ?? writeNote)
        diagnosticsJSON = Self.diagnostics(displays: displays, focus: focus, controls: controls, presets: presets)
    }

    func commitSlider(_ id: String, _ requested: Int) {
        guard !writesInFlight.contains(id),
              let control = controls.first(where: { $0.id == id }), control.adjustable,
              let maximum = control.maximum,
              let code = StandardControl(rawValue: id)?.mccs,
              let value = SliderTracking.commitValue(requested: requested, current: control.current, maximum: maximum)
        else { return }
        writesInFlight.insert(id)
        let monitor = focus?.name ?? "EW3280U"
        statusLine = "\(monitor) · Writing \(control.name.lowercased()) \(value)…"
        Task {
            let outcome: Result<Int, Error> = await Task.detached {
                do {
                    let verified = try ArmedStandardWrite.set(code: code, value: UInt16(value))
                    return .success(Int(verified.readback))
                } catch {
                    return .failure(error)
                }
            }.value
            writesInFlight.remove(id)
            switch outcome {
            case let .success(readback):
                replace(id, current: readback, maximum: maximum, error: nil)
                statusLine = "\(monitor) · \(control.name) write succeeded"
                writeNote = "\(control.name) is \(readback)."
            case let .failure(error):
                statusLine = "\(monitor) · \(control.name) write failed"
                writeNote = "\(control.name) was not changed. \(error)"
            }
        }
    }

    func confirmPreset() {
        guard let id = activePresetID, let preset = presets.first(where: { $0.id == id }) else { return }
        let monitor = focus?.name ?? "EW3280U"
        statusLine = "\(monitor) · Applying \(preset.name)…"
        Task {
            let engine = PresetEngine(ledger: SessionLedger(directory: Self.ledgerDirectory()), displayKey: MenuReadout.ledgerKey)
            let report = await engine.execute(preset, dryRun: false, armed: true, actuator: MenuActuator())
            let succeeded = report.outcome == "complete" || report.outcome == "partialSuccess"
            await loadReadings()
            statusLine = succeeded ? "\(monitor) · \(preset.name) applied" : "\(monitor) · \(preset.name) was not applied"
        }
    }

    func restore() {
        let monitor = focus?.name ?? "EW3280U"
        Task {
            let ledger = SessionLedger(directory: Self.ledgerDirectory())
            guard let session = ledger.authoritativeSession(displayKey: MenuReadout.ledgerKey) else {
                statusLine = "\(monitor) · Nothing to restore"
                return
            }
            let actuator = MenuActuator()
            let current = await actuator.snapshot(keys: session.entries.map(\.setting))
            let engine = PresetEngine(ledger: ledger, displayKey: MenuReadout.ledgerKey)
            let report = await engine.restore(sessionID: session.sessionID, live: { current[$0] }, actuator: actuator, armed: true)
            await loadReadings()
            statusLine = report.outcome == "complete" ? "\(monitor) · Restore succeeded" : "\(monitor) · Restore \(report.outcome)"
        }
    }

    private static func ledgerDirectory() -> URL {
        let url = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support/PanelPilot/ledger", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func preview(_ preset: Preset) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("panelpilot-preview", isDirectory: true)
        let engine = PresetEngine(ledger: SessionLedger(directory: directory), displayKey: "preview")
        Task {
            let report = await engine.execute(preset, dryRun: true, armed: false, actuator: PreviewActuator())
            self.activePresetID = preset.id
            self.activePresetName = preset.name
            let planned = report.steps.filter { $0.outcome == "planned" }.count
            self.presetNote = "Dry run. \(planned) steps planned. The display was not changed."
        }
    }

    func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }

    func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(diagnosticsJSON, forType: .string)
    }

    private func replace(_ id: String, current: Int, maximum: Int, error: String?) {
        controls = controls.map { state in
            guard state.id == id else { return state }
            return MenuReadout.control(
                id: id, name: state.name, isTarget: true,
                outcome: error == nil ? "read" : "error",
                current: current, maximum: maximum, error: error
            )
        }
    }

    private static func controlName(_ id: String) -> String {
        switch id {
        case "brightness": "Brightness"
        case "contrast": "Contrast"
        case "volume": "Volume"
        default: id
        }
    }

    private static func diagnostics(displays: [DisplaySnapshot], focus: DisplaySnapshot?, controls: [MenuControlState], presets: [Preset]) -> String {
        let payload: [String: Any] = [
            "schemaVersion": 1,
            "focus": focus?.name ?? "none",
            "controls": controls.map { ["id": $0.id, "name": $0.name, "status": $0.statusText, "current": $0.current as Any, "maximum": $0.maximum as Any, "detail": $0.detail] },
            "presets": presets.map(\.name),
            "media": "read-only IINA then mpv",
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }
}

private struct MenuActuator: SessionActuator {
    func snapshot(keys: [String]) async -> [String: String] {
        let report = await ReadOnlyProbe.run(includeCapabilities: false)
        let display = DisplaySurvey.preferred(DisplaySurvey.online())
        var values: [String: String] = [:]
        for key in keys {
            switch key {
            case "macos.hdr":
                if let display, MenuReadout.isEW3280U(vendorCode: display.vendorCode, modelID: display.modelID),
                   let enabled = try? SkyLightHDRWriter.isEnabled(displayID: display.id) {
                    values[key] = enabled ? HDRToggleState.on.rawValue : HDRToggleState.off.rawValue
                } else {
                    values[key] = HDRToggleState.unknown.rawValue
                }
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
                guard let display = DisplaySurvey.preferred(DisplaySurvey.online()),
                      MenuReadout.isEW3280U(vendorCode: display.vendorCode, modelID: display.modelID) else {
                    return .failed("no EW3280U")
                }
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
        guard let number = Int(previous) else { return .failed("cannot restore \(setting)") }
        return await apply(setting: PresetSetting(key: setting, requirement: .required, value: .percentRange(min: number, max: number)), armed: true)
    }
}

private struct PreviewActuator: SessionActuator {
    func snapshot(keys: [String]) async -> [String: String] {
        Dictionary(uniqueKeysWithValues: keys.map { ($0, "unknown") })
    }
    func apply(setting: PresetSetting, armed: Bool) async -> ActuatorResult { .refused("preview") }
    func restore(setting: String, previous: String, armed: Bool) async -> ActuatorResult { .refused("preview") }
}
