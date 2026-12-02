import AVFoundation
import Speech
import XCTest
@testable import SpeakAs

final class SpokenRevisionIntegrationTests: XCTestCase {
    func testRecordedSpeechRevisesDocument() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SPEAKAS_TEST_AUDIO"] == "1",
            "Set SPEAKAS_TEST_AUDIO=1 to run the local audio integration test."
        )

        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/monday_wednesday_test1.m4a")
        let installed = try await installedTranscriber()
        let transcriber = try XCTUnwrap(
            installed, "Set SPEAKAS_INSTALL_SPEECH_ASSET=1 to install the Apple Speech asset for this test."
        )
        let transcript = try await transcribe(fixture, using: transcriber)
        print("Fixture transcript: \(transcript)")

        // These spoken cues split this specific recording into revision steps.
        let correction = try XCTUnwrap(transcript.range(of: "actually", options: .caseInsensitive))
        let assignment = try XCTUnwrap(
            transcript.range(of: "one more thing", options: .caseInsensitive,
                             range: correction.upperBound..<transcript.endIndex)
        )
        let phrases = [
            String(transcript[..<correction.lowerBound]),
            String(transcript[correction.lowerBound..<assignment.lowerBound]),
            String(transcript[assignment.lowerBound...]),
        ]
        let expected = [
            ["monday", "blue", "dark mode"],
            ["wednesday", "green", "offline"],
            ["priya", "offline", "tuesday"],
        ]
        for (index, phrase) in phrases.enumerated() {
            let words = normalised(phrase)
            let missing = expected[index].filter { !words.contains($0) }
            guard missing.isEmpty else {
                XCTFail("Speech checkpoint \(index + 1) missed \(missing): \(phrase)")
                return
            }
        }

        let presentation = try XCTUnwrap(RevisionPresentation(format: .bullets))
        let checkpoints = [
            expected[0],
            expected[1] + ["dark mode"],
            expected[1] + ["dark mode", "priya", "tuesday"],
        ]
        var snapshot = RevisionSnapshot()
        var darkMode: RevisionItem?
        var themeID: Int?
        for (index, phrase) in phrases.enumerated() {
            let previous = snapshot
            snapshot = try await RevisionEngine.revise(snapshot, with: phrase, presentation: presentation)
            let words = normalised(snapshot.output)
            print("Revision checkpoint \(index + 1): \(snapshot.output)")
            for term in checkpoints[index] {
                XCTAssertTrue(words.contains(term), "Revision checkpoint \(index + 1) lost \(term)")
            }
            if index > 0 {
                XCTAssertFalse(words.contains("monday"), "Revision kept the superseded launch day")
                XCTAssertFalse(words.contains("blue"), "Revision kept the superseded theme colour")
                if let darkMode {
                    XCTAssertTrue(snapshot.document.items.contains(darkMode), "Revision changed the original dark-mode item")
                }
            } else {
                darkMode = try XCTUnwrap(snapshot.document.items.first {
                    let text = normalised($0.text)
                    return text.contains("dark mode") && !text.contains("monday") && !text.contains("blue")
                }, "Dark mode should be stored separately from the launch date and colour.")
                themeID = try XCTUnwrap(snapshot.document.items.first {
                    normalised($0.text).contains("blue")
                }).id
            }
            if index == 1 {
                XCTAssertTrue(snapshot.document.items.contains {
                    $0.id == themeID && normalised($0.text).contains("green")
                }, "The replacement should retain the theme item's ID.")
            } else if index == 2 {
                XCTAssertTrue(previous.document.items.allSatisfy { snapshot.document.items.contains($0) },
                              "Adding Priya's assignment should preserve the existing document.")
                let newItems = snapshot.document.items.filter { item in
                    !previous.document.items.contains { $0.id == item.id }
                }
                XCTAssertEqual(newItems.count, 1)
                XCTAssertEqual(newItems.first?.kind, .task)
            }
        }
    }

    private func installedTranscriber() async throws -> SpeechTranscriber? {
        var installCandidate: SpeechTranscriber?
        for identifier in ["en_AU", "en_US"] {
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier))
            else { continue }

            let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
            let status = await AssetInventory.status(forModules: [transcriber])
            if status == .installed {
                return transcriber
            }
            if installCandidate == nil, status == .supported || status == .downloading {
                installCandidate = transcriber
            }
        }
        guard ProcessInfo.processInfo.environment["SPEAKAS_INSTALL_SPEECH_ASSET"] == "1",
              let installCandidate else { return nil }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [installCandidate]) {
            try await request.downloadAndInstall()
        }
        return await AssetInventory.status(forModules: [installCandidate]) == .installed ? installCandidate : nil
    }

    private func transcribe(_ url: URL, using transcriber: SpeechTranscriber) async throws -> String {
        let file = try AVAudioFile(forReading: url)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let results = Task {
            var chunks: [String] = []
            for try await result in transcriber.results where result.isFinal {
                chunks.append(String(result.text.characters))
            }
            return chunks.joined(separator: " ")
        }
        do {
            let end = try await analyzer.analyzeSequence(from: file)
            if let end {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await results.value
        } catch {
            await analyzer.cancelAndFinishNow()
            results.cancel()
            throw error
        }
    }

    private func normalised(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "off-line", with: "offline")
    }
}
