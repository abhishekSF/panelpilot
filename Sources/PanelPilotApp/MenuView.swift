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
                Text(model.activePresetID == nil
                     ? "Choose a preset to preview it. Nothing is sent until you apply."
                     : model.presetNote)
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
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusable()
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command])
                    .accessibilityLabel("\(preset.name), preview")
                    .accessibilityHint("Previews the preset. The display is not changed.")
                    .accessibilityAddTraits(model.activePresetID == preset.id ? .isSelected : [])
                }
                if let name = model.activePresetName == "None" ? nil : model.activePresetName, model.activePresetID != nil {
                    Button("Apply \(name)") { model.confirmPreset() }
                        .font(.system(size: 13))
                        .keyboardShortcut(.return, modifiers: [.command])
                        .help("This changes the EW3280U.")
                        .accessibilityHint("Applies the previewed preset and changes the monitor.")
                }
            }

            sectionRule

            VStack(alignment: .leading, spacing: 6) {
                Button("Restore") { model.restore() }
                    .font(.system(size: 13, weight: .medium))
                    .keyboardShortcut("r", modifiers: [.command])
                    .focusable()
                    .help("Restores the last session this app changed, in one step.")
                    .accessibilityHint("Restores the last PanelPilot session.")
                Button("Diagnostics") { model.openSettings() }
                    .font(.system(size: 13))
                    .keyboardShortcut(",", modifiers: [.command])
                    .accessibilityHint("Opens settings and the capability report.")
            }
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
    @FocusState private var focused: Bool
    @State private var value: Double = 0
    @State private var editing = false
    @State private var sawFocus = false

    var body: some View {
        let upper = SliderTracking.upperBound(maximum: control.maximum)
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
                value: $value,
                in: 0...upper,
                step: 1,
                onEditingChanged: { active in
                    editing = active
                    if !active { finishDrag() }
                }
            )
            .disabled(!control.adjustable)
            .controlSize(.small)
            Text(control.adjustable ? "\(Int(upper)) max" : control.detail)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .focusable(control.adjustable)
        .focused($focused)
        .onAppear { adoptReading() }
        .onChange(of: control.current) { _, _ in adoptReading() }
        .onChange(of: focused) { _, isFocused in
            if isFocused {
                sawFocus = true
            } else if sawFocus {
                finishDrag()
            }
        }
        .onKeyPress(.leftArrow) { nudge(-1); return .handled }
        .onKeyPress(.rightArrow) { nudge(1); return .handled }
        .onKeyPress(.return) { finishDrag(); return .handled }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(control.name)
        .accessibilityValue(control.adjustable ? "\(readout) of \(Int(upper))" : control.detail)
        .accessibilityHint(control.adjustable ? "Arrow keys change the preview. Return writes it to the monitor." : control.detail)
    }

    private var readout: String {
        guard control.current != nil || editing else { return "—" }
        return "\(Int(SliderTracking.displayed(editing: editing, drag: value, reading: control.current).rounded()))"
    }

    private func adoptReading() {
        guard !editing, let current = control.current else { return }
        value = Double(current)
    }

    private func nudge(_ delta: Int) {
        guard control.adjustable else { return }
        editing = true
        let upper = SliderTracking.upperBound(maximum: control.maximum)
        value = min(upper, max(0, value + Double(delta)))
    }

    private func finishDrag() {
        editing = false
        guard control.adjustable else { return }
        model.commitSlider(control.id, Int(value.rounded()))
    }
}
