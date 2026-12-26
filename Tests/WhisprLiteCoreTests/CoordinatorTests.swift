import Testing
import Foundation
import CoreGraphics
import AVFoundation
@testable import WhisprLiteCore

@MainActor @Suite struct LifecycleTests {
    @Test func drainTimeoutKeepsTextAndShowsADismissibleNotice() async throws {
        let (coordinator, capture, insertion, _) = try await fixture()
        capture.drainTimedOut = true
        coordinator.press(); coordinator.release()
        try await poll { coordinator.state == .idle && insertion.texts.count == 1 }
        #expect(coordinator.audioUncertain && coordinator.notice != nil)
        #expect(insertion.texts[0] == "Demo dictation. This is fabricated text.")
        #expect(coordinator.recoveryText == insertion.texts[0])
        coordinator.cancel()
        #expect(coordinator.notice == nil && !coordinator.audioUncertain)
        capture.drainTimedOut = false
        coordinator.press(); coordinator.release()
        try await poll { insertion.texts.count == 2 }
        #expect(coordinator.notice == nil)
    }
    @Test(arguments: [TranscriptCoverage.Outcome.uncovered, .unrecovered, .partial, .noWords])
    func possibleMissingSpeechIsVisibleEvenWithoutDiagnostics(outcome: TranscriptCoverage.Outcome) async throws {
        let insertion = FakeInsertion()
        let coordinator = DictationCoordinator(capture: FakeCapture(), insertion: insertion, media: FakeMedia(),
            pipeline: .init(backend: UncertainBackend(outcome: outcome), cleanup: DemoCleanup()))
        coordinator.ready = true
        coordinator.press(); coordinator.release()
        try await poll { coordinator.state == .idle }
        #expect(coordinator.notice != nil)
        #expect(insertion.texts == (outcome == .noWords ? [] : ["Recoverable words."]))
    }
    @Test func rawFallbackInsertsOnceAndKeepsHistoryMarkedAsRaw() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let backend = FakeASRBackend(); try await backend.prepare()
        var pipeline = BatchPipeline(backend: backend, cleanup: FailingCleanup())
        pipeline.cleanupPolicy = .whenAvailable
        let insertion = FakeInsertion(), capture = FakeCapture()
        let coordinator = DictationCoordinator(capture: capture, insertion: insertion, media: FakeMedia(), pipeline: pipeline)
        let history = DictationHistory(directory: directory)
        history.configure(enabled: true, asr: "synthetic", prompt: "synthetic")
        coordinator.history = history; coordinator.ready = true
        coordinator.press(); coordinator.release(); coordinator.release()
        try await poll { coordinator.state == .idle }
        await history.flush()
        let entries = try decodeJSONLines(directory.appendingPathComponent("dictations.jsonl"), as: DictationHistory.Entry.self)
        #expect(insertion.texts.count == 1 && entries.count == 1)
        #expect(entries.first?.cleanup == .unavailable && entries.first?.raw == entries.first?.cleaned)
        #expect(coordinator.rawTranscriptionActive && coordinator.message.contains("Raw transcription"))
    }
    @Test func cancellationDuringOptionalCleanupNeverInsertsRawFallback() async throws {
        let backend = FakeASRBackend(); try await backend.prepare()
        let cleanup = RecordingCleanup(delay: .seconds(5)), insertion = FakeInsertion()
        var pipeline = BatchPipeline(backend: backend, cleanup: cleanup)
        pipeline.cleanupPolicy = .whenAvailable
        let coordinator = DictationCoordinator(capture: FakeCapture(), insertion: insertion, media: FakeMedia(), pipeline: pipeline)
        coordinator.ready = true
        coordinator.press(); coordinator.release()
        try await poll { await cleanup.started }
        coordinator.cancel()
        try await poll { coordinator.state == .idle }
        #expect(insertion.texts.isEmpty && coordinator.recoveryText == nil)
    }
    @Test func optionalModeDoesNotRetryAFailedEarlyCleanupAtRelease() async throws {
        let capture = EarlyCapture(), insertion = FakeInsertion(), cleanup = RefusingCleanup()
        var pipeline = BatchPipeline(backend: EarlyBackend(), cleanup: cleanup)
        pipeline.cleanupPolicy = .whenAvailable
        let coordinator = DictationCoordinator(capture: capture, insertion: insertion, media: FakeMedia(), pipeline: pipeline)
        coordinator.ready = true
        coordinator.press(); try capture.publish()
        try await poll { await cleanup.calls == 1 }
        // The early task settles before release; the complete authoritative ASR still runs.
        await coordinator.settleBackendWork()
        coordinator.release()
        try await poll { coordinator.state == .idle }
        #expect(await cleanup.calls == 1)
        #expect(insertion.texts == ["First sentence. Second sentence."] && coordinator.rawTranscriptionActive)
    }
    @Test func longRecordingReusesEarlyCleanupAndInsertsOnce() async throws {
        let capture = EarlyCapture(), insertion = FakeInsertion(), media = FakeMedia()
        let cleanup = RecordingCleanup()
        let coordinator = DictationCoordinator(capture: capture, insertion: insertion, media: media,
            pipeline: .init(backend: EarlyBackend(), cleanup: cleanup))
        coordinator.ready = true
        coordinator.press(); try capture.publish()
        try await poll { await cleanup.inputs.count == 1 }
        #expect(await cleanup.inputs == ["First sentence."])
        coordinator.release()
        try await poll { coordinator.state == .idle }
        #expect(await cleanup.inputs == ["First sentence.", "Second sentence."])
        #expect(insertion.texts == ["First sentence. Second sentence."])
        #expect(capture.ends == 1 && media.ends.count == 1)
    }
    @Test func earlyChunkReportRecordsReuseWithoutText() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let logger = DiagnosticLogger(directory: directory); logger.setEnabled(true)
        let capture = EarlyCapture(), cleanup = RecordingCleanup()
        let coordinator = DictationCoordinator(capture: capture, insertion: FakeInsertion(), media: FakeMedia(),
            pipeline: .init(backend: EarlyBackend(), cleanup: cleanup))
        coordinator.ready = true; coordinator.diagnostics = logger
        coordinator.press(); try capture.publish()
        try await poll { await cleanup.inputs.count == 1 }
        coordinator.release()
        try await poll { coordinator.state == .idle }
        await logger.flush()
        let records = try decodeJSONLines(directory.appendingPathComponent("debug.jsonl"), as: DiagnosticRecord.self)
        let report = try #require(records.first { $0.kind == .earlyChunks }?.early)
        #expect(report.chunks == 1 && report.cleaned == 1 && report.limitCuts == 0)
        #expect(report.stop == .complete && report.reuse == .reused)
        #expect(report.mismatchReason == nil)
        #expect(report.reusedWords == 2 && report.tailWords == 2 && report.waitMS != nil)
    }
    @Test(arguments: [
        ("First mistake. Second sentence.", EarlyChunkReport.MismatchReason.words),
        ("First sentence? Second sentence.", .punctuation),
        ("First sentence. Actually, change that.", .revisionCue)
    ]) func earlyChunkReportExplainsMismatchWithoutText(final: String, reason: EarlyChunkReport.MismatchReason) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let logger = DiagnosticLogger(directory: directory); logger.setEnabled(true)
        let capture = EarlyCapture(), insertion = FakeInsertion(), cleanup = RecordingCleanup()
        let coordinator = DictationCoordinator(capture: capture, insertion: insertion, media: FakeMedia(),
            pipeline: .init(backend: EarlyBackend(finalText: final), cleanup: cleanup))
        coordinator.ready = true; coordinator.diagnostics = logger
        coordinator.press(); try capture.publish()
        try await poll { await cleanup.inputs.count == 1 }
        coordinator.release()
        try await poll { coordinator.state == .idle }
        await logger.flush()
        let file = directory.appendingPathComponent("debug.jsonl")
        let records = try decodeJSONLines(file, as: DiagnosticRecord.self)
        let report = try #require(records.first { $0.kind == .earlyChunks }?.early)
        #expect(report.reuse == .mismatch && report.mismatchReason == reason)
        #expect(report.reusedWords == nil && report.tailWords == nil)
        #expect(await cleanup.inputs == ["First sentence.", final])
        #expect(insertion.texts == [final])
        let log = try String(contentsOf: file, encoding: .utf8)
        #expect(!log.contains("First sentence.") && !log.contains(final))
    }
    @Test func finalCleanupSkipsAChunkTheModelRefusedAndLogsWhy() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let logger = DiagnosticLogger(directory: directory); logger.setEnabled(true)
        var config = FakeASRConfiguration(); config.text = "Synthetic question about threads?"
        let backend = FakeASRBackend(config); try await backend.prepare()
        let capture = EarlyCapture(), insertion = FakeInsertion(), cleanup = RefusingCleanup()
        let coordinator = DictationCoordinator(capture: capture, insertion: insertion, media: FakeMedia(),
            pipeline: .init(backend: backend, cleanup: cleanup))
        coordinator.ready = true; coordinator.diagnostics = logger
        coordinator.press(); try capture.publish()
        try await poll { await cleanup.calls == 1 }
        coordinator.release()
        try await poll { coordinator.state == .error }
        // The whole recording was the refused chunk, so the final cleanup sends nothing.
        #expect(await cleanup.calls == 1 && insertion.texts.isEmpty)
        #expect(coordinator.recoveryText == "Synthetic question about threads?")
        #expect(coordinator.rawRecoveryText == coordinator.recoveryText)
        #expect(coordinator.message == AppError.cleanup.localizedDescription)
        await logger.flush()
        let records = try decodeJSONLines(directory.appendingPathComponent("debug.jsonl"), as: DiagnosticRecord.self)
        let early = try #require(records.first { $0.kind == .earlyChunks }?.early)
        #expect(early.stop == .failed && early.cleanupFailure == .length)
        let failure = try #require(records.first { $0.kind == .failure })
        #expect(failure.code == .cleanup && failure.cleanupFailure == .length)
    }
    @Test func loopingCleanupInsertsTheRawTranscriptOnceAndLabelsIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let logger = DiagnosticLogger(directory: directory.appendingPathComponent("logs")); logger.setEnabled(true)
        var config = FakeASRConfiguration(); config.text = "Synthetic where is."
        let backend = FakeASRBackend(config); try await backend.prepare()
        let capture = EarlyCapture(), insertion = FakeInsertion(), cleanup = LoopingCleanup()
        let coordinator = DictationCoordinator(capture: capture, insertion: insertion, media: FakeMedia(),
            pipeline: .init(backend: backend, cleanup: cleanup))
        let history = DictationHistory(directory: directory.appendingPathComponent("history"))
        history.configure(enabled: true, asr: "synthetic", prompt: "synthetic")
        coordinator.history = history; coordinator.ready = true; coordinator.diagnostics = logger
        coordinator.press(); try capture.publish()
        try await poll { await cleanup.calls == 1 }
        coordinator.release()
        try await poll { coordinator.state == .idle }
        // The early chunk was the whole recording: one request, then the transcript as heard.
        #expect(await cleanup.calls == 1 && insertion.texts == ["Synthetic where is."])
        #expect(!coordinator.rawTranscriptionActive && !coordinator.message.contains("Raw transcription"))
        await history.flush(); await logger.flush()
        let entries = try decodeJSONLines(directory.appendingPathComponent("history/dictations.jsonl"), as: DictationHistory.Entry.self)
        #expect(entries.count == 1 && entries.first?.cleanup == .repetition && entries.first?.cleaned == "Synthetic where is.")
        let records = try decodeJSONLines(directory.appendingPathComponent("logs/debug.jsonl"), as: DiagnosticRecord.self)
        #expect(records.first { $0.kind == .earlyChunks }?.early?.cleanupFailure == .repetition)
        #expect(records.first { $0.kind == .cleanupFallback }?.cleanupFailure == .repetition)
        #expect(!records.contains { $0.kind == .failure })
    }
    @Test func earlyChunkEndingMidSentenceCleansToItsLastFullStopAndCarriesTheRest() async throws {
        let capture = EarlyCapture(), insertion = FakeInsertion(), cleanup = RecordingCleanup()
        let backend = SentenceCutBackend()
        let coordinator = DictationCoordinator(capture: capture, insertion: insertion, media: FakeMedia(),
            pipeline: .init(backend: backend, cleanup: cleanup))
        coordinator.ready = true
        coordinator.press(); try capture.publish(samples: 32_000)
        try await poll { await cleanup.inputs.count == 1 }
        #expect(await cleanup.inputs == ["First sentence."])
        // The next chunk starts with the carried 1 s after the cut.
        try capture.publish(samples: 8_000)
        try await poll { await backend.lengths.count == 2 }
        #expect(await backend.lengths == [32_000, 24_000])
        coordinator.release()
        try await poll { coordinator.state == .idle }
        #expect(await cleanup.inputs == ["First sentence.", "Second part."])
        #expect(insertion.texts == ["First sentence. Second part."])
    }
    @Test(arguments: [true, false]) func earlyChunkRetriesOnceWhenItHasNoSentenceEnd(completesSentence: Bool) async throws {
        let capture = EarlyCapture(), insertion = FakeInsertion(), cleanup = RecordingCleanup()
        let backend = RunOnBackend(completesSentence: completesSentence)
        let coordinator = DictationCoordinator(capture: capture, insertion: insertion, media: FakeMedia(),
            pipeline: .init(backend: backend, cleanup: cleanup))
        coordinator.ready = true
        coordinator.press(); try capture.publish(samples: EarlyChunkRule.limitSamples)
        try await poll { await backend.lengths.count == 1 }
        #expect(await cleanup.inputs.isEmpty)
        try capture.publish(samples: EarlyChunkRule.limitSamples)
        if completesSentence {
            try await poll { await cleanup.inputs.count == 1 }
        } else {
            try await poll { await backend.lengths.count == 2 }
            try capture.publish(samples: 8_000)
            capture.finishChunks()
            await coordinator.settleBackendWork()
            #expect(await cleanup.inputs.isEmpty)
        }
        coordinator.release()
        try await poll { coordinator.state == .idle }
        #expect(await backend.lengths == [EarlyChunkRule.limitSamples, 2 * EarlyChunkRule.limitSamples, 2])
        #expect(await cleanup.inputs == (completesSentence
            ? ["The first sentence continues here.", "Final words."] : ["The first sentence continues here. Final words."]))
        #expect(insertion.texts == ["The first sentence continues here. Final words."])
    }
    @Test func cancellingDuringEarlyCleanupWaitsAndNeverInserts() async throws {
        let capture = EarlyCapture(), insertion = FakeInsertion(), media = FakeMedia()
        let cleanup = RecordingCleanup(delay: .milliseconds(80))
        let coordinator = DictationCoordinator(capture: capture, insertion: insertion, media: media,
            pipeline: .init(backend: EarlyBackend(), cleanup: cleanup))
        coordinator.ready = true
        coordinator.press(); try capture.publish()
        try await poll { await cleanup.started }
        #expect(await cleanup.started)
        coordinator.cancel()
        #expect(coordinator.isCancelling && coordinator.state == .processing)
        try await poll { coordinator.state == .idle }
        #expect(!coordinator.isCancelling)
        #expect(insertion.texts.isEmpty && capture.ends == 1 && media.ends.count == 1)
    }
    func fixture(_ config: FakeASRConfiguration = .init()) async throws -> (DictationCoordinator, FakeCapture, FakeInsertion, FakeMedia) {
        let capture = FakeCapture(), insertion = FakeInsertion(), media = FakeMedia()
        let backend = FakeASRBackend(config); try await backend.prepare()
        let coordinator = DictationCoordinator(capture: capture, insertion: insertion, media: media,
                                               pipeline: .init(backend: backend, cleanup: DemoCleanup()))
        coordinator.ready = true
        return (coordinator, capture, insertion, media)
    }
    @Test func releaseFinalizesAndInsertsExactlyOnce() async throws {
        let (coordinator, capture, insertion, media) = try await fixture()
        coordinator.press()
        #expect(insertion.snapshots.count == 1)
        coordinator.press(); coordinator.release(); coordinator.release()
        try await poll { coordinator.state == .idle }
        #expect(capture.begins == 1 && capture.ends == 1)
        #expect(insertion.texts.count == 1)
        #expect(insertion.snapshots.count == 1)
        #expect(insertion.snapshots.first?.session == media.begins.first)
        #expect(insertion.insertedTargets == insertion.snapshots.map(\.target))
        #expect(media.begins == media.ends)
    }
    @Test func failedCaptureLogsItsReport() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let logger = DiagnosticLogger(directory: directory); logger.setEnabled(true)
        let (coordinator, capture, insertion, _) = try await fixture()
        coordinator.diagnostics = logger
        var report = CaptureReport(failure: .gap)
        report.gaps = 1; report.firstGapAtMS = 341; report.idleSeconds = 8_400
        capture.endError = AppError.overflow; capture.captureReport = report
        coordinator.press(); coordinator.release()
        try await poll { coordinator.state == .error }
        await logger.flush()
        let records = try decodeJSONLines(directory.appendingPathComponent("debug.jsonl"), as: DiagnosticRecord.self)
        #expect(records.contains { $0.kind == .capture && $0.capture == report })
        #expect(insertion.texts.isEmpty)
    }
    @Test func historySavesCompletedDictationButNotCancelled() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = DictationHistory(directory: directory)
        history.configure(enabled: true, asr: "test", prompt: "")
        var config = FakeASRConfiguration(); config.inferenceDelay = .milliseconds(60)
        let (coordinator, _, insertion, _) = try await fixture(config)
        coordinator.history = history
        coordinator.press(); coordinator.release()
        try await poll { coordinator.state == .idle }
        coordinator.press(); coordinator.release(); coordinator.cancel()
        try await poll { coordinator.state == .idle }
        try await Task.sleep(for: .milliseconds(100)) // Past the cancelled inference.
        await history.flush()
        let lines = try String(contentsOf: directory.appendingPathComponent(DictationHistory.fileName), encoding: .utf8)
            .split(separator: "\n")
        #expect(lines.count == 1 && insertion.texts.count == 1)
    }
    @Test func busyPressIsIgnoredThroughItsRelease() async throws {
        let (coordinator, capture, _, _) = try await fixture()
        coordinator.press(); coordinator.release(); coordinator.press()
        try await poll { coordinator.state == .idle }
        coordinator.release()
        #expect(capture.begins == 1)
    }
    @Test func cancelledLateCompletionCannotPasteAndMediaEndsBeforeInference() async throws {
        var config = FakeASRConfiguration(); config.ignoresCancellation = true; config.inferenceDelay = .milliseconds(150)
        let (coordinator, _, insertion, media) = try await fixture(config)
        coordinator.press(); coordinator.release()
        try await poll { media.ends.count == 1 }
        coordinator.cancel()
        try await Task.sleep(for: .milliseconds(180))
        #expect(insertion.texts.isEmpty)
        #expect(media.ends.count == 1)
        #expect(coordinator.state == .idle)
    }
    @Test func escapeRecordingAndRepeatedEndAreHarmless() async throws {
        let (coordinator, capture, insertion, media) = try await fixture()
        coordinator.press(); coordinator.cancel(); coordinator.release()
        try await poll { coordinator.state == .idle }
        #expect(capture.ends == 1 && media.ends.count == 1)
        #expect(insertion.texts.isEmpty)
    }
    @Test func suspendStopsCaptureAndPreventsNewRecording() async throws {
        let (coordinator, capture, insertion, media) = try await fixture()
        coordinator.press()
        coordinator.suspend()
        try await poll { coordinator.state == .idle }
        #expect(capture.suspended == 1 && capture.ends == 1)
        #expect(media.ends.count == 1 && insertion.texts.isEmpty)
        coordinator.press()
        #expect(capture.begins == 1)
    }
    @Test func ceilingFinalizesOnceAndOffersCopy() async throws {
        let (coordinator, capture, insertion, media) = try await fixture()
        coordinator.safetyDuration = .milliseconds(5)
        coordinator.press()
        try await poll { coordinator.state == .error }
        coordinator.release()
        #expect(capture.ends == 1 && media.ends.count == 1)
        #expect(insertion.texts.isEmpty)
        #expect(coordinator.recoveryText != nil)
    }
    @Test func releaseReadsCaptureBoundaryBeforeProcessing() async throws {
        let (coordinator, capture, insertion, _) = try await fixture()
        capture.boundaryValue = 123.45
        capture.onBoundary = { #expect(coordinator.state == .recording) }
        coordinator.press(); coordinator.release()
        try await poll { coordinator.state == .idle && insertion.texts.count == 1 }
        #expect(capture.endBoundary == 123.45)
    }
    @Test func copyOnlyWithEarlyChunksDismissesStraightToIdle() async throws {
        let capture = EarlyCapture(), insertion = FakeInsertion(), media = FakeMedia()
        let coordinator = DictationCoordinator(capture: capture, insertion: insertion, media: media,
            pipeline: .init(backend: EarlyBackend(), cleanup: DemoCleanup()))
        coordinator.ready = true; coordinator.holdWarmupInterval = nil
        coordinator.safetyDuration = .milliseconds(30)
        coordinator.press()
        try capture.publish()
        try await poll { coordinator.state == .error }
        #expect(coordinator.message.contains("Copy the result"))
        #expect(coordinator.recoveryText != nil && insertion.texts.isEmpty)
        coordinator.cancel()
        #expect(coordinator.state == .idle)
        #expect(coordinator.message == "Ready")
        #expect(media.ends.count == 1)
    }
    @Test func notReadyPressExplainsInsteadOfSilentlySwallowing() async throws {
        let (coordinator, capture, _, _) = try await fixture()
        coordinator.ready = false
        coordinator.press(); coordinator.release()
        #expect(coordinator.state == .error && capture.begins == 0)
        #expect(coordinator.message.contains("isn't ready"))
        coordinator.ready = true
        coordinator.press()
        #expect(coordinator.state == .recording)
    }
    @Test func escapeWhileIdleChangesNothing() async throws {
        let (coordinator, _, _, _) = try await fixture()
        var changes = 0
        coordinator.onChange = { changes += 1 }
        coordinator.cancel(); coordinator.cancel()
        #expect(changes == 0 && coordinator.state == .idle)
        coordinator.ready = false; coordinator.press()
        #expect(coordinator.state == .error)
        coordinator.cancel()
        #expect(coordinator.state == .idle)
    }
    @Test func captureStartsBeforeTargetSnapshot() async throws {
        let capture = FakeCapture(), media = FakeMedia()
        let insertion = OrderedInsertion(capture)
        let backend = FakeASRBackend(); try await backend.prepare()
        let coordinator = DictationCoordinator(capture: capture, insertion: insertion, media: media,
                                               pipeline: .init(backend: backend, cleanup: DemoCleanup()))
        coordinator.ready = true
        coordinator.press()
        #expect(insertion.beginsAtSnapshot == [1])
        coordinator.cancel()
    }
    @Test func targetFailureKeepsRecoveryText() async throws {
        let (coordinator, _, insertion, _) = try await fixture()
        insertion.shouldFail = true
        coordinator.press(); coordinator.release()
        try await poll { coordinator.state == .error }
        #expect(coordinator.recoveryText != nil && insertion.texts.isEmpty)
    }
    @Test func holdWarmupRepeatsWhileHeldAndStopsAtRelease() async throws {
        let backend = WarmupBackend(), capture = FakeCapture(), insertion = FakeInsertion(), media = FakeMedia()
        let coordinator = DictationCoordinator(capture: capture, insertion: insertion, media: media,
            pipeline: .init(backend: backend, cleanup: DemoCleanup()))
        coordinator.ready = true; coordinator.holdWarmupInterval = .milliseconds(10)
        coordinator.press()
        // Wait for repeats rather than a fixed hold, so a slow runner cannot starve the loop.
        try await poll(timeout: .seconds(5)) { await backend.warmCalls >= 2 }
        coordinator.release()
        try await poll { coordinator.state == .idle && insertion.texts.count == 1 }
        let held = await backend.warmCalls
        #expect(held >= 2)
        #expect(await backend.finalBeforeWarmSettled == false)
        try await Task.sleep(for: .milliseconds(150))
        #expect(await backend.warmCalls == held)
        coordinator.holdWarmupInterval = nil
        coordinator.press(); coordinator.release()
        try await poll { coordinator.state == .idle && insertion.texts.count == 2 }
        #expect(await backend.warmCalls == held)
    }
    @Test func cancelledHoldWarmupSettlesBeforeNextFinalASR() async throws {
        let gate = AsyncGate()
        let backend = WarmupBackend(warmGate: gate), capture = FakeCapture(), insertion = FakeInsertion(), media = FakeMedia()
        let coordinator = DictationCoordinator(capture: capture, insertion: insertion, media: media,
            pipeline: .init(backend: backend, cleanup: DemoCleanup()))
        coordinator.ready = true
        coordinator.press()
        await gate.waitUntilEntered()
        coordinator.cancel()
        try await poll { coordinator.state == .idle }
        coordinator.press(); coordinator.release()
        await gate.open()
        try await poll { coordinator.state == .idle && insertion.texts.count == 1 }
        await coordinator.settleBackendWork()
        #expect(await backend.warmCalls == 1)
        #expect(await backend.finalBeforeWarmSettled == false)
        #expect(insertion.texts == ["Synthetic words"])
    }
    @Test func holdWarmupRestartsAfterAnEarlyChunk() async throws {
        let backend = WarmupBackend(), capture = EarlyCapture(), insertion = FakeInsertion(), media = FakeMedia()
        let coordinator = DictationCoordinator(capture: capture, insertion: insertion, media: media,
            pipeline: .init(backend: backend, cleanup: DemoCleanup()))
        coordinator.ready = true; coordinator.holdWarmupInterval = .seconds(2)
        coordinator.press()
        try await poll { await backend.warmCalls >= 1 }
        #expect(await backend.warmCalls == 1)
        try capture.publish()
        try await poll { await backend.warmCalls >= 2 }
        #expect(await backend.warmCalls >= 2)
        coordinator.release()
        try await poll { coordinator.state == .idle && insertion.texts.count == 1 }
        #expect(await backend.transcribedWhileWarming == false)
    }
}

private actor RunOnBackend: ASRBackend {
    let completesSentence: Bool
    private(set) var lengths: [Int] = []

    init(completesSentence: Bool) { self.completesSentence = completesSentence }
    func prepare() {}
    func readiness() -> BackendReadiness { .ready }
    func transcribe(_ audio: PCM16k) -> ASRResult {
        lengths.append(audio.samples.count)
        let text: String
        switch audio.samples.count {
        case EarlyChunkRule.limitSamples: text = "The first sentence"
        case 2 * EarlyChunkRule.limitSamples:
            text = completesSentence ? "The first sentence continues here." : "The first sentence continues here"
        default: text = "The first sentence continues here. Final words."
        }
        return .init(text: text, audioDuration: audio.duration)
    }
}

private actor UncertainBackend: ASRBackend {
    let outcome: TranscriptCoverage.Outcome
    init(outcome: TranscriptCoverage.Outcome) { self.outcome = outcome }
    func prepare() {}
    func readiness() -> BackendReadiness { .ready }
    func transcribe(_ audio: PCM16k) -> ASRResult {
        var coverage = TranscriptCoverage(outcome, audioSeconds: audio.duration)
        coverage.speechAfterSeconds = 1
        return .init(text: outcome == .noWords ? "" : "Recoverable words.", audioDuration: audio.duration, coverage: coverage)
    }
}
