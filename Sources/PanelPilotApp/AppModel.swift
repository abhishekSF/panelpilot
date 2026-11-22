import AppKit
import Foundation
import MediaObserver
import PanelPilotCore
import PresetEngine

@MainActor
final class AppModel: ObservableObject {
    @Published var displays: [DisplaySnapshot] = []
    @Published var focus: DisplaySnapshot?
    @Published var controls: [ControlDescriptor] = []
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
        let edrActive = DisplaySurvey.edrIsActive(focus)
        controls = ControlCatalog.controls(for: focus, edrActive: edrActive).filter {
            ["brightness", "contrast", "volume"].contains($0.id)
        }
        presets = (try? PresetCatalog.bundled()) ?? []
        statusLine = Self.status(for: focus, edrActive: edrActive)
        diagnosticsJSON = Self.diagnostics(displays: displays, focus: focus, edrActive: edrActive, presets: presets)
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

    private static func status(for display: DisplaySnapshot?, edrActive: Bool) -> String {
        guard let display else { return "No display" }
        let edr: String
        if let current = display.edrCurrent {
            edr = edrActive ? "EDR active \(String(format: "%.2f", current))" : "EDR \(String(format: "%.2f", current))"
        } else {
            edr = "EDR unread"
        }
        if display.isBuiltin {
            return "\(display.name) · built-in · \(edr)"
        }
        return "\(display.vendorCode) · \(edr) · DDC unverified"
    }

    private static func diagnostics(displays: [DisplaySnapshot], focus: DisplaySnapshot?, edrActive: Bool, presets: [Preset]) -> String {
        let controls = ControlCatalog.controls(for: focus, edrActive: edrActive)
        let payload: [String: Any] = [
            "schemaVersion": 1,
            "writesPerformed": false,
            "hardwareVerification": "unverified-until-repeated",
            "focus": focus?.name ?? "none",
            "controls": controls.map { ["id": $0.id, "name": $0.name, "status": $0.status.rawValue, "detail": $0.detail] },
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
