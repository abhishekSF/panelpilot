import DDCTransport
import HDRAdapter
@testable import MediaObserver
import PanelPilotCore
import PresetEngine
import XCTest

final class PacketTests: XCTestCase {
    func testReadRetryStopsAfterABadFrameLimit() {
        XCTAssertTrue(ReadRetry.shouldRetry("invalid(\"header\")", attempt: 0))
        XCTAssertTrue(ReadRetry.shouldRetry("invalid(\"checksum\")", attempt: 1))
        XCTAssertFalse(ReadRetry.shouldRetry("invalid(\"header\")", attempt: 2))
        XCTAssertFalse(ReadRetry.shouldRetry("disconnected", attempt: 0))
    }

    func testMenuShowsASuccessfulEW3280UReadAndHidesOtherControls() {
        let brightness = MenuReadout.control(
            id: "brightness", name: "Brightness", isTarget: true,
            outcome: "read", current: 100, maximum: 100, error: nil
        )
        XCTAssertTrue(brightness.adjustable)
        XCTAssertEqual(brightness.current, 100)
        let failed = MenuReadout.control(
            id: "contrast", name: "Contrast", isTarget: true,
            outcome: "error", current: nil, maximum: nil, error: "invalid(\"header\")"
        )
        XCTAssertFalse(failed.adjustable)
        XCTAssertEqual(failed.statusText, "Read failed")
        let picture = MenuReadout.control(
            id: "pictureMode", name: "Picture mode", isTarget: true,
            outcome: "read", current: 1, maximum: 20, error: nil
        )
        XCTAssertFalse(picture.adjustable)
        let otherDisplay = MenuReadout.control(
            id: "volume", name: "Volume", isTarget: false,
            outcome: "read", current: 10, maximum: 50, error: nil
        )
        XCTAssertFalse(otherDisplay.adjustable)
        let line = MenuReadout.statusLine(monitor: "BenQ EW3280U", controls: [brightness])
        XCTAssertEqual(line, "BenQ EW3280U · Read succeeded")
        XCTAssertFalse(line.contains("unverified"))
        let failureLine = MenuReadout.statusLine(monitor: "BenQ EW3280U", controls: [failed])
        XCTAssertEqual(failureLine, "BenQ EW3280U · Contrast read failed")
        XCTAssertFalse(failureLine.contains("unverified"))
        XCTAssertEqual(SliderTracking.upperBound(maximum: 50), 50)
        XCTAssertEqual(SliderTracking.upperBound(maximum: 100), 100)
        XCTAssertEqual(SliderTracking.displayed(editing: true, drag: 20, reading: 41), 20)
        XCTAssertEqual(SliderTracking.displayed(editing: false, drag: 20, reading: 41), 41)
        XCTAssertEqual(SliderTracking.commitValue(requested: 64, current: 100, maximum: 100), 64)
        XCTAssertNil(SliderTracking.commitValue(requested: 41, current: 41, maximum: 50))
        XCTAssertEqual(SliderTracking.commitValue(requested: 80, current: 41, maximum: 50), 50)
        XCTAssertTrue(MenuReadout.isEW3280U(vendorCode: "BNQ", modelID: 0x7954))
        XCTAssertFalse(MenuReadout.isEW3280U(vendorCode: "BNQ", modelID: 1))
    }

    func testGetBrightnessIncludesSourceAddress() {
        XCTAssertEqual(DDCPacket.getVCP(0x10), [0x82, 0x01, 0x10, 0xAC])
        let omittedSource = 0x6E ^ 0x82 ^ 0x01 ^ 0x10
        XCTAssertNotEqual(omittedSource, 0xAC)
    }

    func testZeroChecksumIsKept() {
        let packet = DDCPacket.getVCP(0xBC)
        XCTAssertEqual(packet, [0x82, 0x01, 0xBC, 0x00])
        XCTAssertEqual(packet.count, 4)
    }

    func testSetAndCapabilitiesLengths() {
        XCTAssertEqual(DDCPacket.setVCP(code: 0x10, value: 50), [0x84, 0x03, 0x10, 0x00, 0x32, 0x9A])
        XCTAssertEqual(DDCPacket.capabilities(offset: 0), [0x83, 0xF3, 0x00, 0x00, 0x4F])
        XCTAssertEqual(DDCPacket.copies(for: .capabilities(offset: 0)), 1)
        XCTAssertEqual(DDCPacket.copies(for: .getVCP(0x10)), 1)
        XCTAssertFalse(ProbePlan.containsSet)
    }

    func testReplyRoundTripAndZeroChecksum() {
        let reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32, 0xF2]
        XCTAssertEqual(DDCChecksum.reply(reply.prefix(10)), 0xF2)
        guard case let .value(type, current, maximum) = DDCPacket.decodeGetVCPReply(reply, expectedCode: 0x10) else {
            return XCTFail("expected a value")
        }
        XCTAssertEqual(type, 0)
        XCTAssertEqual(current, 50)
        XCTAssertEqual(maximum, 100)

        var zero = reply
        zero[9] = 0xC0
        zero[10] = 0x00
        XCTAssertEqual(DDCChecksum.reply(zero.prefix(10)), 0x00)
        guard case .value = DDCPacket.decodeGetVCPReply(zero, expectedCode: 0x10) else {
            return XCTFail("a zero checksum is valid")
        }
        XCTAssertEqual(DDCPacket.decodeGetVCPReply(Array(zero.prefix(10)), expectedCode: 0x10), .invalid("fixed length 11, got 10"))
    }

    func testReplyRejectsBadChecksumUnsupportedAndEcho() {
        var reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32, 0xF2]
        reply[10] = 0x00
        XCTAssertEqual(DDCPacket.decodeGetVCPReply(reply, expectedCode: 0x10), .invalid("checksum"))
        reply[10] = 0xF2
        reply[3] = 0x01
        reply[10] = DDCChecksum.reply(reply.prefix(10))
        XCTAssertEqual(DDCPacket.decodeGetVCPReply(reply, expectedCode: 0x10), .unsupported)
        reply[3] = 0x00
        reply[10] = DDCChecksum.reply(reply.prefix(10))
        XCTAssertEqual(DDCPacket.decodeGetVCPReply(reply, expectedCode: 0x12), .invalid("echo"))
    }

    func testCapabilitiesChecksumUsesDeclaredLength() throws {
        let text = Array("(prot(monitor)type(LCD)".utf8)
        let length = 3 + text.count
        var bytes = [UInt8](repeating: 0x00, count: 38)
        bytes[0] = 0x6E
        bytes[1] = 0x80 | UInt8(length)
        bytes[2] = 0xE3
        bytes.replaceSubrange(5..<(5 + text.count), with: text)
        let checksumIndex = length + 2
        bytes[checksumIndex] = DDCChecksum.reply(bytes.prefix(checksumIndex))
        bytes[checksumIndex + 1] = 0x00
        let chunk = try DDCPacket.decodeCapabilitiesReply(bytes, expectedOffset: 0).get()
        XCTAssertEqual(chunk.data, text)
        XCTAssertEqual(bytes[checksumIndex + 1], 0x00)
    }
}

final class ChannelTests: XCTestCase {
    func testOperationsDoNotOverlap() async {
        let mock = MockMonitor(
            behaviors: [0x10: .continuous(40, max: 100)],
            latencyNanoseconds: 40_000_000
        )
        let channel = DDCChannel(transport: mock, timeoutNanoseconds: 1_000_000_000)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask { _ = try? await channel.send(.getVCP(0x10)) }
            }
        }
        let snapshot = await mock.snapshotForTest()
        XCTAssertEqual(snapshot.maxInFlight, 1)
        XCTAssertEqual(snapshot.operations.count, 4)
    }

    func testTimeoutQuarantinesAndDisconnectQuarantines() async {
        let timingOut = MockMonitor(behaviors: [0x10: .timeout])
        let channel = DDCChannel(transport: timingOut, timeoutNanoseconds: 80_000_000)
        do {
            _ = try await channel.send(.getVCP(0x10))
            XCTFail("expected timeout")
        } catch DDCError.timeout {
        } catch {
            XCTFail("unexpected \(error)")
        }
        do {
            _ = try await channel.send(.getVCP(0x10))
            XCTFail("expected quarantine")
        } catch DDCError.quarantined {
        } catch {
            XCTFail("unexpected \(error)")
        }

        let dropping = MockMonitor(behaviors: [0x62: .disconnect])
        let other = DDCChannel(transport: dropping, timeoutNanoseconds: 500_000_000)
        do {
            _ = try await other.send(.getVCP(0x62))
            XCTFail("expected disconnect")
        } catch DDCError.disconnected {
        } catch {
            XCTFail("unexpected \(error)")
        }
        do {
            _ = try await other.send(.getVCP(0x62))
            XCTFail("expected quarantine")
        } catch DDCError.quarantined {
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testUnsupportedLockedAndBadReadback() async throws {
        let mock = MockMonitor(behaviors: [
            0x10: .locked(40, max: 100),
            0x12: .badReadback(stored: 50, reads: 10, max: 100),
            0x62: .unsupported,
        ])
        let channel = DDCChannel(transport: mock, timeoutNanoseconds: 500_000_000)
        _ = try await channel.send(.setVCP(code: 0x10, value: 15))
        let locked = try await channel.send(.getVCP(0x10))
        XCTAssertEqual(locked, .vcp(type: 0, current: 40, maximum: 100))
        let lockedStored = await mock.storedValue(0x10)
        XCTAssertEqual(lockedStored, 40)

        _ = try await channel.send(.setVCP(code: 0x12, value: 70))
        let lied = try await channel.send(.getVCP(0x12))
        XCTAssertEqual(lied, .vcp(type: 0, current: 10, maximum: 100))
        let liedStored = await mock.storedValue(0x12)
        XCTAssertEqual(liedStored, 70)

        let volume = try await channel.send(.getVCP(0x62))
        XCTAssertEqual(volume, .unsupported)
    }

    func testCapabilityReadIsSingleCopy() async throws {
        let mock = MockMonitor(capability: "prot(monitor)")
        let text = try await CapabilityReader.read(using: mock, maxChunks: 8)
        XCTAssertEqual(text, "prot(monitor)")
        let operations = await mock.snapshotForTest().operations
        XCTAssertFalse(operations.contains { if case .setVCP = $0 { return true }; return false })
        let reads = operations.filter { if case .capabilities = $0 { return true }; return false }
        XCTAssertEqual(reads.count, 2)
    }
}

private extension MockMonitor {
    func snapshotForTest() -> (operations: [DDCOperation], maxInFlight: Int) {
        (operations, maxInFlight)
    }
}

final class PresetTests: XCTestCase {
    func testBundledPresetsAreSemantic() throws {
        let presets = try PresetCatalog.bundled()
        XCTAssertEqual(presets.map(\.id), ["cinema-hdr", "cinema-sdr", "cinema-hdri", "productivity", "night", "reading"])
        let data = try JSONEncoder().encode(presets)
        XCTAssertNoThrow(try PresetValidator.rejectForbiddenKeys(data))
        for preset in presets {
            XCTAssertEqual(PresetValidator.validate(preset), [])
        }
        let poisoned = Data(#"[{"id":"x","vcp":"0x10"}]"#.utf8)
        XCTAssertThrowsError(try PresetValidator.rejectForbiddenKeys(poisoned))
    }

    func testDryRunDoesNotApplyAndOrdersHDRFirst() async throws {
        let preset = try XCTUnwrap(PresetCatalog.bundled().first { $0.id == "cinema-hdr" })
        let actuator = ScriptedActuator()
        let engine = PresetEngine(ledger: SessionLedger(directory: temporaryDirectory()), displayKey: "bench")
        let report = await engine.execute(preset, dryRun: true, armed: true, actuator: actuator)
        XCTAssertEqual(report.outcome, "planned")
        XCTAssertEqual(report.phases, ["discover", "snapshot", "validate", "plan"])
        XCTAssertEqual(report.steps.first?.setting, "macos.hdr")
        XCTAssertTrue(actuator.calls.filter { $0.hasPrefix("apply") }.isEmpty)
        XCTAssertTrue(report.steps.contains { $0.setting == "monitor.pictureMode" && $0.detail.contains("Skip") })
    }

    func testPartialSuccessSkipsUnverifiedOptionalSteps() async throws {
        let preset = try XCTUnwrap(PresetCatalog.bundled().first { $0.id == "cinema-hdr" })
        let actuator = ScriptedActuator()
        let engine = PresetEngine(ledger: SessionLedger(directory: temporaryDirectory()), displayKey: "bench")
        let report = await engine.execute(preset, dryRun: false, armed: true, actuator: actuator)
        XCTAssertEqual(report.outcome, "partialSuccess")
        XCTAssertEqual(actuator.calls, ["apply macos.hdr"])
        XCTAssertTrue(report.steps.contains { $0.setting == "monitor.pictureMode" && $0.outcome == "skipped" })
    }

    func testRequiredFailureRollsBack() async throws {
        let preset = Preset(
            id: "two-step",
            name: "Two step",
            summary: "Test",
            settings: [
                PresetSetting(key: "macos.hdr", requirement: .required, value: .bool(true)),
                PresetSetting(key: "monitor.brightness", requirement: .required, value: .percentRange(min: 10, max: 20)),
            ],
            policy: PresetPolicy(unsupported: "skipAndReport", requiredFailure: "rollback")
        )
        let actuator = ScriptedActuator()
        actuator.fail.insert("monitor.brightness")
        let engine = PresetEngine(ledger: SessionLedger(directory: temporaryDirectory()), displayKey: "bench")
        let report = await engine.execute(preset, dryRun: false, armed: true, actuator: actuator)
        XCTAssertEqual(report.outcome, "rolledBack")
        XCTAssertEqual(actuator.calls, ["apply macos.hdr", "apply monitor.brightness", "restore macos.hdr"])
        XCTAssertTrue(report.phases.contains("rollingBack"))
    }

    func testReadbackMismatchRollsBack() async throws {
        let preset = try XCTUnwrap(PresetCatalog.bundled().first { $0.id == "cinema-sdr" })
        let actuator = ScriptedActuator()
        actuator.reportReadback = "on"
        actuator.snapshotValue = "different"
        let engine = PresetEngine(ledger: SessionLedger(directory: temporaryDirectory()), displayKey: "bench")
        let report = await engine.execute(preset, dryRun: false, armed: true, actuator: actuator)
        XCTAssertEqual(report.outcome, "rolledBack")
        XCTAssertTrue(actuator.calls.contains("restore macos.hdr"))
    }

    func testUnarmedRequiredWriteFailsWithoutCallingActuator() async throws {
        let preset = try XCTUnwrap(PresetCatalog.bundled().first { $0.id == "cinema-hdr" })
        let actuator = ScriptedActuator()
        let engine = PresetEngine(ledger: SessionLedger(directory: temporaryDirectory()), displayKey: "bench")
        let report = await engine.execute(preset, dryRun: false, armed: false, actuator: actuator)
        XCTAssertEqual(report.outcome, "failed")
        XCTAssertTrue(actuator.calls.isEmpty)
    }

    func testRequiredSkipDoesNotReportComplete() async throws {
        let preset = Preset(
            id: "required-wish",
            name: "Required wish",
            summary: "Test",
            settings: [PresetSetting(key: "monitor.pictureMode", requirement: .required, value: .semantic("standard"))],
            policy: PresetPolicy(unsupported: "skipAndReport", requiredFailure: "rollback")
        )
        let actuator = ScriptedActuator()
        let report = await PresetEngine(ledger: SessionLedger(directory: temporaryDirectory()), displayKey: "bench")
            .execute(preset, dryRun: false, armed: true, actuator: actuator)
        XCTAssertEqual(report.outcome, "failed")
        XCTAssertNotEqual(report.outcome, "complete")
        XCTAssertTrue(actuator.calls.isEmpty)
    }

    func testReadbackMismatchDoesNotClaimRollbackWhenRestoreFails() async throws {
        let directory = temporaryDirectory()
        let ledger = SessionLedger(directory: directory)
        let preset = try XCTUnwrap(PresetCatalog.bundled().first { $0.id == "cinema-sdr" })
        let actuator = ScriptedActuator()
        actuator.reportReadback = "on"
        actuator.snapshotValue = "different"
        actuator.fail.insert("restore-macos.hdr")
        let report = await PresetEngine(ledger: ledger, displayKey: "bench")
            .execute(preset, dryRun: false, armed: true, actuator: actuator)
        XCTAssertEqual(report.outcome, "failed")
        XCTAssertTrue(report.steps.contains { $0.outcome == "rollbackFailed" })
        XCTAssertEqual(ledger.authoritativeSession(displayKey: "bench")?.phase, "rollbackFailed")
    }

    func testLedgerFailureIsNotReportedAsSuccess() async throws {
        let directory = temporaryDirectory()
        let ledger = SessionLedger(directory: directory)
        let preset = try XCTUnwrap(PresetCatalog.bundled().first { $0.id == "cinema-hdr" })
        let actuator = ScriptedActuator()
        actuator.onApply = {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.lastPathComponent.hasPrefix("session-") {
                try? FileManager.default.removeItem(at: file)
            }
        }
        let report = await PresetEngine(ledger: ledger, displayKey: "bench")
            .execute(preset, dryRun: false, armed: true, actuator: actuator)
        XCTAssertNotEqual(report.outcome, "complete")
        XCTAssertNotEqual(report.outcome, "partialSuccess")
        XCTAssertTrue(report.steps.contains { $0.detail.contains("Ledger did not record") })
    }
}

final class LedgerTests: XCTestCase {
    func testCrashCannotRestoreOverANewerUserChange() throws {
        let ledger = SessionLedger(directory: temporaryDirectory())
        let session = try ledger.begin(
            displayKey: "BNQ",
            presetID: "cinema-hdr",
            entries: [LedgerEntry(setting: "macos.hdr", before: "off", after: nil, phase: "intended")]
        )
        XCTAssertNotNil(ledger.session(session.sessionID))
        try ledger.markApplied(sessionID: session.sessionID, setting: "macos.hdr", after: "on")
        XCTAssertEqual(
            ledger.restoreDecision(sessionID: session.sessionID, live: { _ in "on" }),
            .allowed(entries: [LedgerEntry(setting: "macos.hdr", before: "off", after: "on", phase: "applied")])
        )
        _ = try ledger.noteUserChange(displayKey: "BNQ")
        guard case .stale = ledger.restoreDecision(sessionID: session.sessionID, live: { _ in "on" }) else {
            return XCTFail("a newer generation must block restore")
        }
    }

    func testLiveMismatchAndIncompleteWriteAhead() throws {
        let ledger = SessionLedger(directory: temporaryDirectory())
        let session = try ledger.begin(
            displayKey: "BNQ",
            presetID: "night",
            entries: [LedgerEntry(setting: "monitor.brightness", before: "40", after: nil, phase: "intended")]
        )
        guard case .incomplete = ledger.restoreDecision(sessionID: session.sessionID, live: { _ in "40" }) else {
            return XCTFail("unapplied write-ahead must not restore")
        }
        try ledger.markApplied(sessionID: session.sessionID, setting: "monitor.brightness", after: "15")
        guard case .stale = ledger.restoreDecision(sessionID: session.sessionID, live: { _ in "30" }) else {
            return XCTFail("a changed live value must not be overwritten")
        }
    }

    func testRestoreRefusesStaleSessionWithoutTouchingTheActuator() async throws {
        let directory = temporaryDirectory()
        let ledger = SessionLedger(directory: directory)
        let session = try ledger.begin(
            displayKey: "bench",
            presetID: "cinema-hdr",
            entries: [LedgerEntry(setting: "macos.hdr", before: "off", after: nil, phase: "intended")]
        )
        try ledger.markApplied(sessionID: session.sessionID, setting: "macos.hdr", after: "on")
        _ = try ledger.noteUserChange(displayKey: "bench")
        let actuator = ScriptedActuator()
        let engine = PresetEngine(ledger: ledger, displayKey: "bench")
        let report = await engine.restore(sessionID: session.sessionID, live: { _ in "on" }, actuator: actuator, armed: true)
        XCTAssertEqual(report.outcome, "stale")
        XCTAssertTrue(actuator.calls.isEmpty)
    }
}

final class MediaAndSafetyTests: XCTestCase {
    func testClassifierIgnoresFileNames() {
        XCTAssertEqual(ContentClassifier.classify(videoParams: ["gamma": "pq"], fileName: "notes.txt"), .hdr)
        XCTAssertEqual(ContentClassifier.classify(videoParams: ["gamma": "hlg"]), .hdr)
        XCTAssertEqual(ContentClassifier.classify(videoParams: ["colormatrix": "dolbyvision"]), .hdr)
        XCTAssertEqual(ContentClassifier.classify(videoParams: ["gamma": "bt.1886"]), .sdr)
        XCTAssertEqual(ContentClassifier.classify(videoParams: nil, fileName: "movie.hdr.mkv"), .unknown)
    }

    func testIPCRejectsRun() {
        XCTAssertThrowsError(try IPCPolicy.validate(["run", "say", "hello"]))
        XCTAssertThrowsError(try IPCPolicy.validate(["subprocess"]))
        XCTAssertNoThrow(try IPCPolicy.validate(["get_property", "video-params"]))
    }

    func testIINAIsBeforeMPVAndSocketDirectoryIsPrivate() throws {
        let candidates = MediaDiscovery.candidates(iinaSocket: "/tmp/iina.sock", mpvSocket: "/tmp/mpv.sock")
        XCTAssertEqual(candidates.map(\.player), ["iina", "mpv"])
        let directory = URL(fileURLWithPath: "/tmp/panelpilot-sock-\(getpid())", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        try MediaSocketDirectory.create(at: directory)
        let mode = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual((mode?.intValue ?? 0) & 0o777, 0o700)
        try? FileManager.default.removeItem(at: directory)
    }

    func testReadOnlyIPCRoundTrip() throws {
        let path = "/tmp/panelpilot-ipc-\(getpid()).sock"
        unlink(path)
        let server = try SocketFixture(path: path)
        let client = try MPVIPCClient(path: path)
        let params = try client.videoParams()
        XCTAssertEqual(ContentClassifier.classify(videoParams: params), .hdr)
        server.stop()
        unlink(path)
    }

    func testWriteFlagAndHDRRouting() {
        XCTAssertTrue(CLIParser.deniesWrite(.set(.brightness, 20, armed: false)))
        XCTAssertFalse(CLIParser.deniesWrite(.set(.brightness, 20, armed: true)))
        XCTAssertTrue(CLIParser.deniesWrite(.hdrSet(true, armed: false)))
        XCTAssertEqual(HDRRouting.backend(armed: false, fallback: false), .publicRead)
        XCTAssertEqual(HDRRouting.backend(armed: true, fallback: false), .skyLight)
        XCTAssertEqual(HDRRouting.backend(armed: true, fallback: true), .monitorPanel)
        XCTAssertThrowsError(try LiveWriteGate.authorize(false))
        XCTAssertThrowsError(try PublicEDRReader().setEnabled(true, displayID: 1, armed: true))
        let reading = PublicEDRReader().read(displayID: CGMainDisplayID())
        XCTAssertTrue(["unavailable", "sdrHeadroom", "edrCapable", "extendedRangeActive"].contains(reading.classification))
        XCTAssertNil(HDRRestore.intendedEnabled(previous: reading.classification))
        XCTAssertNil(HDRRestore.intendedEnabled(previous: "unknown"))
        XCTAssertNil(HDRRestore.intendedEnabled(previous: "extendedRangeActive"))
        XCTAssertEqual(HDRRestore.intendedEnabled(previous: "on"), true)
        XCTAssertEqual(HDRRestore.intendedEnabled(previous: "off"), false)
        XCTAssertFalse(VCPWriteCheck.withinMaximum(value: 51, maximum: 50))
        XCTAssertTrue(VCPWriteCheck.withinMaximum(value: 50, maximum: 50))
        XCTAssertTrue(WriteTarget.matchesEW3280U(vendor: "BNQ", productID: 0x7954))
        XCTAssertFalse(WriteTarget.matchesEW3280U(vendor: "BNQ", productID: 0x0001))
        XCTAssertFalse(WriteTarget.matchesEW3280U(vendor: "GSM", productID: 0x7954))
    }

    func testIPCRejectsMismatchedRequestIDAndTimesOut() throws {
        let mismatch = "/tmp/panelpilot-mismatch-\(getpid()).sock"
        unlink(mismatch)
        let server = try ReplyFixture(path: mismatch, body: "{\"request_id\":99,\"error\":\"success\"}\n")
        let client = try MPVIPCClient(path: mismatch, readTimeout: 1)
        XCTAssertThrowsError(try client.videoParams())
        server.stop()
        unlink(mismatch)

        let silent = "/tmp/panelpilot-silent-\(getpid()).sock"
        unlink(silent)
        let hung = try ReplyFixture(path: silent, body: nil)
        let impatient = try MPVIPCClient(path: silent, readTimeout: 0.2)
        XCTAssertThrowsError(try impatient.videoParams())
        hung.stop()
        unlink(silent)
    }

    func testParserDefaultsToDryCommands() throws {
        XCTAssertEqual(try CLIParser.parse(["preset", "dry-run", "night"]), .presetDryRun("night"))
        XCTAssertEqual(try CLIParser.parse(["brightness", "get"]), .get(.brightness))
        XCTAssertEqual(try CLIParser.parse(["hdr", "on"]), .hdrSet(true, armed: false))
        XCTAssertEqual(
            try CLIParser.parse(["hdr", "on", "--i-understand-this-changes-the-display"]),
            .hdrSet(true, armed: true)
        )
    }
}

private final class ScriptedActuator: SessionActuator, @unchecked Sendable {
    var fail: Set<String> = []
    var calls: [String] = []
    var values: [String: String] = [:]
    var reportReadback: String?
    var snapshotValue: String?
    var onApply: (() -> Void)?

    func snapshot(keys: [String]) async -> [String: String] {
        Dictionary(uniqueKeysWithValues: keys.map { key in
            (key, snapshotValue ?? values[key] ?? "unknown")
        })
    }

    func apply(setting: PresetSetting, armed: Bool) async -> ActuatorResult {
        calls.append("apply \(setting.key)")
        onApply?()
        if fail.contains(setting.key) { return .failed("scripted failure") }
        let readback = reportReadback ?? "applied"
        if snapshotValue == nil { values[setting.key] = readback }
        return .applied(readback: readback)
    }

    func restore(setting: String, previous: String, armed: Bool) async -> ActuatorResult {
        calls.append("restore \(setting)")
        if fail.contains("restore-\(setting)") { return .failed("rollback failed") }
        values[setting] = previous
        return .applied(readback: previous)
    }
}

private final class ReplyFixture {
    private let fd: Int32
    private let thread: Thread

    init(path: String, body: String?) throws {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MediaError.socket(errno) }
        let address = unixAddress(path)
        let bound = withUnsafePointer(to: address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 1) == 0 else {
            Darwin.close(fd)
            throw MediaError.socket(errno)
        }
        self.fd = fd
        let thread = Thread {
            let client = Darwin.accept(fd, nil, nil)
            guard client >= 0 else { return }
            var buffer = [UInt8](repeating: 0, count: 512)
            _ = Darwin.read(client, &buffer, buffer.count)
            if let body {
                _ = body.withCString { Darwin.write(client, $0, strlen($0)) }
                Darwin.close(client)
            } else {
                Thread.sleep(forTimeInterval: 2)
                Darwin.close(client)
            }
        }
        thread.start()
        self.thread = thread
        Thread.sleep(forTimeInterval: 0.05)
    }

    func stop() {
        Darwin.close(fd)
        thread.cancel()
    }
}

private final class SocketFixture {
    private let fd: Int32
    private let thread: Thread

    init(path: String) throws {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MediaError.socket(errno) }
        let address = unixAddress(path)
        let bound = withUnsafePointer(to: address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 1) == 0 else {
            Darwin.close(fd)
            throw MediaError.socket(errno)
        }
        self.fd = fd
        let thread = Thread {
            let client = Darwin.accept(fd, nil, nil)
            guard client >= 0 else { return }
            var buffer = [UInt8](repeating: 0, count: 512)
            _ = Darwin.read(client, &buffer, buffer.count)
            let body = #"{"data":{"gamma":"pq"},"error":"success"}"# + "\n"
            _ = body.withCString { Darwin.write(client, $0, strlen($0)) }
            Darwin.close(client)
        }
        thread.start()
        self.thread = thread
        Thread.sleep(forTimeInterval: 0.05)
    }

    func stop() {
        Darwin.close(fd)
        thread.cancel()
    }
}

private func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
