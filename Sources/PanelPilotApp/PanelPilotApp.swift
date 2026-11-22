import AppKit
import SwiftUI

@main
struct PanelPilotApp: App {
    @StateObject private var model = AppModel()

    init() {
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            Image(systemName: "display")
                .accessibilityLabel("PanelPilot")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(model: model)
        }
    }
}

enum InstrumentColor {
    static let amber = Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return dark
            ? NSColor(srgbRed: 0.86, green: 0.64, blue: 0.34, alpha: 1)
            : NSColor(srgbRed: 0.52, green: 0.30, blue: 0.08, alpha: 1)
    }))
}
