import AppKit
import DDCTransport
import Foundation
import MediaObserver
import PanelPilotCore
import PresetEngine

@MainActor
final class AppModel: ObservableObject {
    @Published var displays: [DisplaySnapshot] = []
    @Published var focus: DisplaySnapshot?
    @Published var controls: [MenuControlState] = []
    @Published var drafts: [String: Double] = [:]
    @Published var writeNote = "Releasing a slider changes the EW3280U."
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
        let edr = Self.edrText(focus)
        let target = focus.map { MenuReadout.isEW3280U(vendorCode: $0.vendorCode, modelID: $0.modelID) } ?? false
        if target {
            statusLine = "\(focus?.vendorCode ?? "BNQ") · \(edr) · Reading DDC…"
            controls = MenuReadout.sliderIDs.map { id in
                MenuReadout.control(id: id, name: Self.controlName(id), isTarget: true, outcome: nil, current: nil, maximum: nil, error: nil)
            }
        } else {
            controls = MenuReadout.sliderIDs.map { id in
                MenuReadout.control(id: id, name: Self.controlName(id), isTarget: false, outcome: nil, current: nil, maximum: nil, error: nil)
            }
            statusLine = Self.idleStatus(focus, edr: edr)
        }
        diagnosticsJSON = Self.diagnostics(displays: displays, focus: focus, controls: controls, presets: presets)
        Task { await loadReadings() }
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
        let edr = Self.edrText(focus)
        var next: [MenuControlState] = []
        for id in MenuReadout.sliderIDs {
            let reading = report.readings.first { $0.semantic == id }
            let error = report.errors.first { $0.hasPrefix(id) }
            let state = MenuReadout.control(
                id: id,
                name: Self.controlName(id),
                isTarget: true,
                outcome: reading?.outcome,
                current: reading?.current,
                maximum: reading?.maximum,
                error: reading?.outcome == "read" ? nil : (error ?? "No DDC reply")
            )
            next.append(state)
            if drafts[id] == nil, let current = state.current {
                setDraft(id, Double(current))
            }
        }
        controls = next
        statusLine = MenuReadout.statusLine(vendor: focus.vendorCode, edr: edr, controls: next)
        if next.contains(where: \.adjustable) {
            writeNote = "Releasing a slider changes the EW3280U."
        } else if let failure = next.first(where: { $0.statusText == "Read failed" }) {
            writeNote = failure.detail
        }
        diagnosticsJSON = Self.diagnostics(displays: displays, focus: focus, controls: controls, presets: presets)
    }

    func setDraft(_ id: String, _ value: Double) {
        var copy = drafts
        copy[id] = value
        drafts = copy
    }

    func commit(_ id: String) {
        guard let control = controls.first(where: { $0.id == id }), control.adjustable,
              let maximum = control.maximum, let current = control.current,
              let code = StandardControl(rawValue: id)?.mccs else { return }
        let requested = min(maximum, max(0, Int((drafts[id] ?? Double(current)).rounded())))
        setDraft(id, Double(requested))
        guard requested != current else { return }
        writeNote = "Writing \(control.name.lowercased()) \(requested) to the EW3280U…"
        Task {
            let outcome: Result<Int, Error> = await Task.detached {
                do {
                    let verified = try ArmedStandardWrite.set(code: code, value: UInt16(requested))
                    return .success(Int(verified.readback))
                } catch {
                    return .failure(error)
                }
            }.value
            switch outcome {
            case let .success(readback):
                replace(id, current: readback, maximum: maximum, error: nil)
                setDraft(id, Double(readback))
                writeNote = "\(control.name) is \(readback). The monitor changed."
            case let .failure(error):
                setDraft(id, Double(current))
                writeNote = "\(control.name) was not changed. \(error)"
            }
        }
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
        if let focus {
            statusLine = MenuReadout.statusLine(vendor: focus.vendorCode, edr: Self.edrText(focus), controls: controls)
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

    private static func edrText(_ display: DisplaySnapshot?) -> String {
        guard let current = display?.edrCurrent else { return "EDR unread" }
        return "EDR \(String(format: "%.2f", current))"
    }

    private static func idleStatus(_ display: DisplaySnapshot?, edr: String) -> String {
        guard let display else { return "No display" }
        if display.isBuiltin { return "\(display.name) · built-in · \(edr)" }
        return "\(display.vendorCode) · \(edr) · not the EW3280U"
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

private struct PreviewActuator: SessionActuator {
    func snapshot(keys: [String]) async -> [String: String] {
        Dictionary(uniqueKeysWithValues: keys.map { ($0, "unknown") })
    }
    func apply(setting: PresetSetting, armed: Bool) async -> ActuatorResult { .refused("preview") }
    func restore(setting: String, previous: String, armed: Bool) async -> ActuatorResult { .refused("preview") }
}
