import Foundation

public enum ActuatorResult: Equatable, Sendable {
    case applied(readback: String)
    case skipped(String)
    case failed(String)
    case refused(String)
}

public protocol SessionActuator: Sendable {
    func snapshot(keys: [String]) async -> [String: String]
    func apply(setting: PresetSetting, armed: Bool) async -> ActuatorResult
    func restore(setting: String, previous: String, armed: Bool) async -> ActuatorResult
}

public struct StepReport: Codable, Equatable, Sendable {
    public var setting: String
    public var requirement: String
    public var outcome: String
    public var detail: String

    public init(setting: String, requirement: String, outcome: String, detail: String) {
        self.setting = setting
        self.requirement = requirement
        self.outcome = outcome
        self.detail = detail
    }
}

public struct ExecutionReport: Codable, Equatable, Sendable {
    public var presetID: String
    public var dryRun: Bool
    public var phases: [String]
    public var outcome: String
    public var steps: [StepReport]
    public var sessionID: String?

    public init(presetID: String, dryRun: Bool, phases: [String], outcome: String, steps: [StepReport], sessionID: String?) {
        self.presetID = presetID
        self.dryRun = dryRun
        self.phases = phases
        self.outcome = outcome
        self.steps = steps
        self.sessionID = sessionID
    }
}

public enum HardwareMap {
    public static let neverWrite: Set<String> = [
        "monitor.pictureMode",
        "monitor.brightnessIntelligence",
        "monitor.colorTemperature",
        "monitor.gamma",
        "macos.nightShift",
    ]
    public static let armedWrite: Set<String> = [
        "macos.hdr",
        "monitor.brightness",
        "monitor.contrast",
    ]
}

public struct PresetEngine {
    public var ledger: SessionLedger
    public var displayKey: String

    public init(ledger: SessionLedger, displayKey: String) {
        self.ledger = ledger
        self.displayKey = displayKey
    }

    public func execute(
        _ preset: Preset,
        dryRun: Bool,
        armed: Bool,
        actuator: any SessionActuator
    ) async -> ExecutionReport {
        var phases = ["discover", "snapshot", "validate", "plan"]
        let errors = PresetValidator.validate(preset)
        let ordered = PlanOrder.ordered(preset.settings)
        if !errors.isEmpty {
            phases.append("failed")
            return ExecutionReport(
                presetID: preset.id, dryRun: dryRun, phases: phases, outcome: "failed",
                steps: errors.map { StepReport(setting: preset.id, requirement: "required", outcome: "failed", detail: $0) },
                sessionID: nil
            )
        }
        let keys = ordered.map(\.key)
        let before = await actuator.snapshot(keys: keys)
        if dryRun {
            let steps = ordered.map { setting in
                StepReport(
                    setting: setting.key,
                    requirement: setting.requirement.rawValue,
                    outcome: "planned",
                    detail: planDetail(setting, armed: armed)
                )
            }
            return ExecutionReport(
                presetID: preset.id, dryRun: true, phases: phases, outcome: "planned",
                steps: steps, sessionID: nil
            )
        }

        let intended = ordered.map { setting in
            LedgerEntry(setting: setting.key, before: before[setting.key] ?? "unknown", after: nil, phase: "intended")
        }
        let session: SessionRecord
        do {
            session = try ledger.begin(displayKey: displayKey, presetID: preset.id, entries: intended)
        } catch {
            phases.append("failed")
            return ExecutionReport(
                presetID: preset.id, dryRun: false, phases: phases, outcome: "failed",
                steps: [StepReport(setting: preset.id, requirement: "required", outcome: "failed", detail: String(describing: error))],
                sessionID: nil
            )
        }

        phases.append("apply")
        var steps: [StepReport] = []
        var applied: [(PresetSetting, String)] = []
        for setting in ordered {
            let outcome = await act(setting, armed: armed, actuator: actuator)
            steps.append(StepReport(
                setting: setting.key,
                requirement: setting.requirement.rawValue,
                outcome: outcome.name,
                detail: outcome.detail
            ))
            if case let .applied(readback) = outcome.result {
                do {
                    try ledger.markApplied(sessionID: session.sessionID, setting: setting.key, after: readback)
                    applied.append((setting, readback))
                } catch {
                    steps.append(StepReport(
                        setting: setting.key, requirement: setting.requirement.rawValue,
                        outcome: "failed", detail: "Ledger did not record the write: \(error)"
                    ))
                    return await finishRollback(
                        preset: preset, session: session, applied: applied + [(setting, readback)],
                        before: before, armed: armed, actuator: actuator, phases: &phases, steps: &steps
                    )
                }
            }
            if setting.requirement == .required && outcome.name != "applied" {
                return await finishRollback(
                    preset: preset, session: session, applied: applied,
                    before: before, armed: armed, actuator: actuator, phases: &phases, steps: &steps
                )
            }
        }

        phases.append("verify")
        let after = await actuator.snapshot(keys: applied.map(\.0.key))
        var mismatch = false
        for (setting, expected) in applied {
            if after[setting.key] != expected {
                mismatch = true
                steps.append(StepReport(
                    setting: setting.key, requirement: setting.requirement.rawValue,
                    outcome: "failed", detail: "Readback \(after[setting.key] ?? "unreadable") did not match \(expected)."
                ))
            }
        }
        if mismatch {
            return await finishRollback(
                preset: preset, session: session, applied: applied,
                before: before, armed: armed, actuator: actuator, phases: &phases, steps: &steps
            )
        }

        let skipped = steps.contains { $0.outcome == "skipped" || $0.outcome == "refused" }
        let outcome = skipped ? "partialSuccess" : "complete"
        phases.append(outcome)
        if !close(session, phase: outcome, steps: &steps) {
            return ExecutionReport(
                presetID: preset.id, dryRun: false, phases: phases + ["failed"], outcome: "failed",
                steps: steps, sessionID: session.sessionID.uuidString
            )
        }
        return ExecutionReport(
            presetID: preset.id, dryRun: false, phases: phases, outcome: outcome,
            steps: steps, sessionID: session.sessionID.uuidString
        )
    }

    private func finishRollback(
        preset: Preset,
        session: SessionRecord,
        applied: [(PresetSetting, String)],
        before: [String: String],
        armed: Bool,
        actuator: any SessionActuator,
        phases: inout [String],
        steps: inout [StepReport]
    ) async -> ExecutionReport {
        var rollbackFailed = false
        if !applied.isEmpty {
            phases.append("rollingBack")
            for (setting, _) in applied.reversed() {
                let prior = before[setting.key] ?? "unknown"
                let restored = await actuator.restore(setting: setting.key, previous: prior, armed: armed)
                if case .applied = restored {
                    steps.append(StepReport(setting: setting.key, requirement: setting.requirement.rawValue, outcome: "rolledBack", detail: "Restored the snapshotted value."))
                } else {
                    rollbackFailed = true
                    steps.append(StepReport(setting: setting.key, requirement: setting.requirement.rawValue, outcome: "rollbackFailed", detail: "Best-effort rollback did not land."))
                }
            }
        }
        let final = rollbackFailed || applied.isEmpty ? "failed" : "rolledBack"
        phases.append(final)
        _ = close(session, phase: final == "failed" ? "rollbackFailed" : "rolledBack", steps: &steps)
        return ExecutionReport(
            presetID: preset.id, dryRun: false, phases: phases, outcome: final,
            steps: steps, sessionID: session.sessionID.uuidString
        )
    }

    @discardableResult
    private func close(_ session: SessionRecord, phase: String, steps: inout [StepReport]) -> Bool {
        do {
            try ledger.close(sessionID: session.sessionID, phase: phase)
            return true
        } catch {
            steps.append(StepReport(setting: "ledger", requirement: "required", outcome: "failed", detail: "Could not record session phase \(phase): \(error)"))
            return false
        }
    }

    public func restore(sessionID: UUID, live: (String) -> String?, actuator: any SessionActuator, armed: Bool) async -> ExecutionReport {
        let decision = ledger.restoreDecision(sessionID: sessionID, live: live)
        switch decision {
        case let .allowed(entries):
            guard armed else {
                return ExecutionReport(
                    presetID: "restore", dryRun: true, phases: ["validate"], outcome: "refused",
                    steps: [StepReport(setting: "restore", requirement: "required", outcome: "refused", detail: "Restore is a write. The display was not changed.")],
                    sessionID: sessionID.uuidString
                )
            }
            var steps: [StepReport] = []
            var landed = 0
            var missed = 0
            for entry in entries.reversed() {
                let result = await actuator.restore(setting: entry.setting, previous: entry.before, armed: true)
                if case .applied = result {
                    landed += 1
                    steps.append(StepReport(setting: entry.setting, requirement: "required", outcome: "applied", detail: "Restored \(entry.before)."))
                } else {
                    missed += 1
                    steps.append(StepReport(setting: entry.setting, requirement: "required", outcome: "rollbackFailed", detail: "Did not restore \(entry.before)."))
                }
            }
            if missed == 0 {
                guard let session = ledger.session(sessionID) else {
                    return ExecutionReport(presetID: "restore", dryRun: false, phases: ["apply", "failed"], outcome: "failed", steps: steps, sessionID: sessionID.uuidString)
                }
                if !close(session, phase: "restored", steps: &steps) {
                    return ExecutionReport(presetID: "restore", dryRun: false, phases: ["apply", "failed"], outcome: "failed", steps: steps, sessionID: sessionID.uuidString)
                }
                do {
                    _ = try ledger.noteUserChange(displayKey: displayKey)
                } catch {
                    steps.append(StepReport(setting: "ledger", requirement: "required", outcome: "failed", detail: "Restored, but the generation was not advanced: \(error)"))
                    return ExecutionReport(presetID: "restore", dryRun: false, phases: ["apply", "failed"], outcome: "failed", steps: steps, sessionID: sessionID.uuidString)
                }
                return ExecutionReport(presetID: "restore", dryRun: false, phases: ["apply", "complete"], outcome: "complete", steps: steps, sessionID: sessionID.uuidString)
            }
            let outcome = landed == 0 ? "failed" : "partialSuccess"
            if let session = ledger.session(sessionID) {
                _ = close(session, phase: "rollbackFailed", steps: &steps)
            }
            return ExecutionReport(presetID: "restore", dryRun: false, phases: ["apply", outcome], outcome: outcome, steps: steps, sessionID: sessionID.uuidString)
        case let .stale(reason), let .incomplete(reason):
            return ExecutionReport(
                presetID: "restore", dryRun: true, phases: ["validate"], outcome: "stale",
                steps: [StepReport(setting: "restore", requirement: "required", outcome: "skipped", detail: reason)],
                sessionID: sessionID.uuidString
            )
        }
    }

    private func act(_ setting: PresetSetting, armed: Bool, actuator: any SessionActuator) async -> RatedResult {
        if HardwareMap.neverWrite.contains(setting.key) || isWish(setting.value) {
            return RatedResult(result: .skipped("No verified operation. \(setting.value.phrase)."), name: "skipped", detail: "Skipped and reported. Nothing was sent.")
        }
        guard HardwareMap.armedWrite.contains(setting.key) else {
            return RatedResult(result: .skipped("No mapping."), name: "skipped", detail: "Skipped and reported.")
        }
        guard armed else {
            let result = ActuatorResult.refused("Write refused. The display was not changed.")
            if setting.requirement == .required {
                return RatedResult(result: result, name: "failed", detail: "Required write is not armed.")
            }
            return RatedResult(result: result, name: "refused", detail: "Optional write is not armed.")
        }
        let result = await actuator.apply(setting: setting, armed: true)
        switch result {
        case let .applied(readback):
            return RatedResult(result: .applied(readback: readback), name: "applied", detail: "Applied \(readback).")
        case let .skipped(reason):
            if setting.requirement == .required {
                return RatedResult(result: .failed(reason), name: "failed", detail: reason)
            }
            return RatedResult(result: .skipped(reason), name: "skipped", detail: reason)
        case let .failed(reason):
            return RatedResult(result: .failed(reason), name: "failed", detail: reason)
        case let .refused(reason):
            return RatedResult(result: .refused(reason), name: setting.requirement == .required ? "failed" : "refused", detail: reason)
        }
    }

    private func planDetail(_ setting: PresetSetting, armed: Bool) -> String {
        if HardwareMap.neverWrite.contains(setting.key) || isWish(setting.value) {
            return "Skip and report. \(setting.value.phrase). No command is embedded."
        }
        if !armed {
            return "Would be refused. Dry run does not change the display. \(setting.value.phrase)."
        }
        return "Armed plan would attempt \(setting.key) = \(setting.value.phrase). Still unverified on hardware."
    }

    private func isWish(_ value: SettingValue) -> Bool {
        switch value {
        case .modeManaged, .userChoice, .semantic:
            return true
        case .bool, .percentRange:
            return false
        }
    }
}

private struct RatedResult {
    var result: ActuatorResult
    var name: String
    var detail: String
}

private extension ActuatorResult {
    var failed: Bool {
        switch self {
        case .failed, .refused: return true
        case .applied, .skipped: return false
        }
    }
    var name: String {
        switch self {
        case .applied: "applied"
        case .skipped: "skipped"
        case .failed: "failed"
        case .refused: "refused"
        }
    }
}
