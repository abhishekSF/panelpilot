import PanelPilotCore
import SwiftUI

struct MenuView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.focus?.name ?? "No display")
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(model.statusLine)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            sectionRule

            VStack(alignment: .leading, spacing: 3) {
                Text("Preset")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(model.activePresetID == nil ? Color.clear : InstrumentColor.amber)
                        .frame(width: 2, height: 14)
                        .accessibilityHidden(true)
                    Text(model.activePresetName)
                        .font(.system(size: 13, weight: .medium))
                }
                Text(model.presetNote)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            sectionRule

            VStack(alignment: .leading, spacing: 10) {
                ForEach(model.controls) { control in
                    ControlRow(model: model, control: control)
                }
                if model.controls.contains(where: \.adjustable) {
                    Text(model.writeNote)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            sectionRule

            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(model.presets.enumerated()), id: \.element.id) { index, preset in
                    Button {
                        model.preview(preset)
                    } label: {
                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(model.activePresetID == preset.id ? InstrumentColor.amber : Color.clear)
                                .frame(width: 2, height: 14)
                            Text(preset.name)
                                .font(.system(size: 13))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if model.activePresetID == preset.id {
                                Text("Preview")
                                    .font(.system(size: 11))
                                    .foregroundStyle(InstrumentColor.amber)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusable()
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command])
                    .accessibilityLabel("\(preset.name), dry run")
                    .accessibilityHint("Previews the preset and does not change the display.")
                    .accessibilityAddTraits(model.activePresetID == preset.id ? .isSelected : [])
                }
            }

            sectionRule

            VStack(alignment: .leading, spacing: 6) {
                Button("Restore") {}
                    .disabled(true)
                    .keyboardShortcut("0", modifiers: [.command])
                    .help("No verified session. Restore stays off so a stale session cannot overwrite a newer change.")
                    .accessibilityHint("Unavailable. PanelPilot has not recorded a verified session.")
                Button("Diagnostics") { model.openSettings() }
                    .keyboardShortcut(",", modifiers: [.command])
                    .accessibilityHint("Opens settings and the capability report.")
            }
            .font(.system(size: 13))
        }
        .padding(14)
        .frame(width: 308)
        .onAppear { model.refresh() }
    }

    private var sectionRule: some View {
        Divider().padding(.vertical, 10)
    }
}

struct ControlRow: View {
    @ObservedObject var model: AppModel
    let control: MenuControlState

    var body: some View {
        let upper = Double(max(control.maximum ?? 1, 1))
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(control.name)
                    .font(.system(size: 13))
                Spacer()
                Text(readout)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { model.drafts[control.id] ?? Double(control.current ?? 0) },
                    set: { model.setDraft(control.id, $0) }
                ),
                in: 0...upper,
                step: 1,
                onEditingChanged: { editing in
                    if !editing { model.commit(control.id) }
                }
            )
            .disabled(!control.adjustable)
            .controlSize(.small)
            Text(control.adjustable ? control.statusText : control.detail)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(control.name)
        .accessibilityValue(control.adjustable ? "\(readout) of \(control.maximum ?? 0). \(control.detail)" : control.detail)
    }

    private var readout: String {
        if let shown = model.drafts[control.id] ?? control.current.map(Double.init) {
            return "\(Int(shown.rounded()))"
        }
        return "—"
    }
}
