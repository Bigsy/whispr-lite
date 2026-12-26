import Foundation
import Testing
@testable import WhisprLiteCore

@Suite struct InsertionFormatterTests {
    @Test func smartInsertionIsOptInAndSurvivesSaving() throws {
        var preferences = try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8))
        #expect(!preferences.smartInsertion)
        preferences.smartInsertion = true
        let data = try JSONEncoder().encode(preferences)
        #expect(try JSONDecoder().decode(Preferences.self, from: data).smartInsertion)
    }

    @Test func sentenceBoundariesAndPunctuation() {
        let formatter = InsertionFormatter()
        for (before, text, after, expected) in [
            ("", "Hello.", "", "Hello."),
            ("I think", "We can.", " do it.", " we can"),
            ("I think ", "We can.", "do it.", "we can "),
            ("I think\t", "We can.", ".", "we can"),
            ("Meet at ", "Three.", " today.", "three"),
            ("Done. ", "We can.", " Next step.", "We can."),
            ("Done!", "We can.", "\nNext", " We can."),
            ("Done\n  ", "We can.", "", "We can."),
            ("Wait,", "Please.", "!", " please"),
            ("A (", "New idea.", ")", "New idea"),
            ("Yes", ", thanks.", "", ", thanks."),
            ("Is ", "This right?", "?", "this right"),
            ("Go", "Now!", "!", " now"),
            ("Use ", "The U.S.", " spelling", "the U.S."),
            ("Wait ", "For it...", " please", "for it..."),
            ("Café", "And tea.", " please", " and tea"),
            ("你好", "世界。", "", "世界。"),
            ("Hola ", "Ángel.", " García", "Ángel."),
            ("Yes ", "We’re done.", "", "we’re done."),
            ("Yes ", "I’m ready.", "", "I’m ready."),
            ("Yes ", "I am.", "", "I am."),
            ("Yes ", "API.", "", "API."),
            ("Use ", "IT.", "", "IT."),
            ("Use ", "DoIt.", "", "DoIt."),
            ("Near ", "London.", "", "London."),
            ("Near ", "New York.", "", "New York."),
            ("Tell me ", "When I should.", "", "when I should."),
            ("Meet ", "Don.", "", "Don."),
            ("Meet ", "A. Smith.", "", "A. Smith."),
            ("Hello", "", "world", "")
        ] {
            let actual = formatter.format(text, context: .init(before: before, after: after))
            #expect(actual == expected, "before=\(before), text=\(text), after=\(after)")
        }
    }

    @Test func dictionarySpellingsWinOverSentenceCase() {
        let formatter = InsertionFormatter(dictionary: "The Hague\nnew town > New Town\ncheck > Check")
        let context = InsertionContext(before: "Visit ", after: " soon.")
        #expect(formatter.format("The Hague.", context: context) == "The Hague")
        #expect(formatter.format("New Town.", context: context) == "New Town")
        #expect(formatter.format("Check.", context: context) == "Check")
        #expect(formatter.format("The city.", context: context) == "the city")
    }

    @Test func selectionUsesBoundedUTF16RangesAndNeverReadsSelectedText() throws {
        let before = "A longer prefix 🧑🏽‍💻 says ", after = " before the next sentence."
        let selected = "👋🏾 replacement"
        let document = (before + selected + after) as NSString
        let selection = CFRange(location: before.utf16.count, length: selected.utf16.count)
        var reads: [NSRange] = []
        let context = InsertionContextReader.context(selection: selection, count: document.length) { range in
            let request = NSRange(location: range.location, length: range.length)
            reads.append(request)
            return document.substring(with: request)
        }
        #expect(reads == [NSRange(location: before.utf16.count - 16, length: 16),
                          NSRange(location: (before + selected).utf16.count, length: 16)])
        let value = try #require(context)
        #expect(InsertionFormatter().format("Hello.", context: value) == "hello")
    }

    @Test func invalidOrUnsupportedRangesProvideNoContext() {
        for (location, length) in [(-1, 0), (1, -1), (11, 0), (3, Int.max)] {
            let value = InsertionContextReader.context(selection: .init(location: location, length: length), count: 10) { _ in
                Issue.record("Unexpected AX read")
                return nil
            }
            #expect(value == nil)
        }
        let caret = CFRange(location: 2, length: 0)
        #expect(InsertionContextReader.context(selection: caret, count: 4) { _ in nil } == nil)
        #expect(InsertionContextReader.context(selection: caret, count: 4) { _ in "x" } == nil)
    }
}

@MainActor @Suite struct SmartInsertionTests {
    private func fixture() -> (TextInserter, MemoryClipboard, LockedCounter) {
        let clipboard = MemoryClipboard(), pastes = LockedCounter()
        let insertion = TextInserter(clipboard: ClipboardTransaction(clipboard))
        insertion.modifierGate.readHardware = { [] }
        insertion.frontmost = { (42, .other) }
        insertion.preparePaste = { { pastes.increment() } }
        insertion.readContext = { _ in .init(before: "I think", after: " today.") }
        return (insertion, clipboard, pastes)
    }

    @Test(arguments: [pid_t(101), nil])
    func differentOrUnknownAppGetsOrdinaryPaste(_ pid: pid_t?) async throws {
        let (insertion, clipboard, pastes) = fixture()
        insertion.configure(smartInsertion: true, dictionary: "")
        let target = insertion.snapshot(session: UUID())
        await insertion.contextTask?.value
        insertion.finishSnapshot(target: target)
        insertion.frontmost = { pid.map { ($0, .other) } }
        try await insertion.insertCleaned("We can.", target: target)
        #expect(clipboard.text == "We can." && pastes.value == 1)
        insertion.clipboard.settle()
    }

    @Test func missingAppAtPressStillPastes() async throws {
        let (insertion, clipboard, pastes) = fixture()
        insertion.configure(smartInsertion: true, dictionary: "")
        insertion.frontmost = { nil }
        let target = insertion.snapshot(session: UUID())
        #expect(insertion.contextTask == nil)
        try await insertion.insertCleaned("We can.", target: target)
        #expect(clipboard.text == "We can." && pastes.value == 1)
        insertion.clipboard.settle()
    }

    @Test func lateLookupCannotDelayPasteOrLeakIntoAnotherSession() async throws {
        let (insertion, clipboard, pastes) = fixture()
        let gate = AsyncGate()
        insertion.configure(smartInsertion: true, dictionary: "")
        insertion.readContext = { _ in
            await gate.enterAndWait()
            return .init(before: "old", after: "")
        }
        let target = insertion.snapshot(session: UUID())
        await gate.waitUntilEntered()
        let task = try #require(insertion.contextTask)
        insertion.finishSnapshot(target: target)
        #expect(task.isCancelled)
        try await insertion.insertCleaned("This works.", target: target)
        #expect(clipboard.text == "This works." && pastes.value == 1)
        insertion.readContext = { _ in nil }
        let next = insertion.snapshot(session: UUID())
        await gate.open()
        await task.value
        try await insertion.insertCleaned("This works.", target: next)
        #expect(clipboard.text == "This works." && pastes.value == 2)
        insertion.clipboard.settle()
    }

    @Test func disabledAndTerminalPathsDoNotRequestContext() async throws {
        let (insertion, clipboard, pastes) = fixture()
        insertion.readContext = { _ in Issue.record("Unexpected context request"); return nil }
        let target = insertion.snapshot(session: UUID())
        #expect(insertion.contextTask == nil)
        insertion.frontmost = { Issue.record("Unexpected app check during paste"); return nil }
        try await insertion.insertCleaned("Original", target: target)
        insertion.configure(smartInsertion: true, dictionary: "")
        insertion.frontmost = { (42, .appleTerminal) }
        let terminal = insertion.snapshot(session: UUID())
        #expect(insertion.contextTask == nil)
        try await insertion.insertCleaned("Original", target: terminal)
        #expect(clipboard.text == "Original" && pastes.value == 2)
        insertion.clipboard.settle()
    }

    @Test(arguments: [CleanupPolicy.required, .disabled, .whenAvailable])
    func onlyCleanedPasteIsFormattedAndRecoveryIsStandalone(_ policy: CleanupPolicy) async throws {
        let (insertion, clipboard, pastes) = fixture()
        insertion.configure(smartInsertion: true, dictionary: "")
        var config = FakeASRConfiguration()
        config.text = "We can."
        let backend = FakeASRBackend(config)
        try await backend.prepare()
        var pipeline = BatchPipeline(backend: backend, cleanup: policy == .required ? DemoCleanup() : FailingCleanup())
        pipeline.cleanupPolicy = policy
        let coordinator = DictationCoordinator(capture: FakeCapture(), insertion: insertion, media: FakeMedia(), pipeline: pipeline)
        coordinator.ready = true
        coordinator.press()
        await insertion.contextTask?.value
        coordinator.release()
        try await poll { coordinator.state == .idle }
        #expect(pastes.value == 1)
        #expect(clipboard.text == (policy == .required ? " we can" : "We can."))
        #expect(coordinator.recoveryText == "We can." && coordinator.rawRecoveryText == "We can.")
        coordinator.press()
        #expect(coordinator.recoveryText == nil && coordinator.rawRecoveryText == nil)
        coordinator.cancel()
        insertion.clipboard.settle()
    }
}
