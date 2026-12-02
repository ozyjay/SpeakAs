import Foundation
import XCTest
@testable import SpeakAs

final class DictationLogTests: XCTestCase {
    func testLogAppendsTimestampedSpeechToAPrivateFile() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? manager.removeItem(at: directory) }
        let file = directory.appending(path: "Dictation.log")
        let log = DictationLog(file: file)

        try log.append("First recognised segment", at: Date(timeIntervalSince1970: 0))
        try log.append("Second\nsegment", at: Date(timeIntervalSince1970: 1))

        XCTAssertEqual(
            try String(contentsOf: file, encoding: .utf8),
            "1970-01-01T00:00:00Z\tFirst recognised segment\n1970-01-01T00:00:01Z\tSecond segment\n"
        )
        XCTAssertEqual(try manager.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
    }
}
