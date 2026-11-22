import PanelPilotCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("PanelPilot")
                        .font(.system(size: 20, weight: .semibold))
                    Text("A menu-bar instrument for the BenQ EW3280U. This window reads public display state and does not change the panel.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                rule
                section("Display") {
                    Text(model.focus?.name ?? "No display")
                        .font(.system(size: 13, weight: .medium))
                    Text(model.statusLine)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                rule
                section("Controls") {
                    ForEach(ControlCatalog.controls(for: model.focus, edrActive: DisplaySurvey.edrIsActive(model.focus))) { control in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(control.name)
                                    .font(.system(size: 13))
                                Spacer()
                                Text(control.status.title)
                                    .font(.system(size: 12))
                                    .foregroundStyle(control.status == .experimental ? InstrumentColor.amber : Color.secondary)
                            }
                            Text(control.detail)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 4)
                        .accessibilityElement(children: .combine)
                    }
                }

                rule
                section("Media") {
                    Text(model.mediaLine)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Point IINA or mpv at a socket inside ~/Library/Application Support/PanelPilot/sockets, mode 0700. PanelPilot only sends get_property and observe_property.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                rule
                section("Diagnostics") {
                    TextEditor(text: .constant(model.diagnosticsJSON))
                        .font(.system(size: 11, design: .monospaced))
                        .frame(height: 200)
                        .accessibilityLabel("Diagnostics JSON")
                    Button("Copy diagnostics") { model.copyDiagnostics() }
                        .keyboardShortcut("c", modifiers: [.command, .shift])
                }
            }
            .padding(24)
            .frame(maxWidth: 640, alignment: .leading)
        }
        .frame(minWidth: 560, minHeight: 640)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { model.refresh() }
    }

    private var rule: some View { Divider() }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            content()
        }
    }
}
