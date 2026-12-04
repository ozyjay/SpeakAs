import Darwin
import Foundation

struct DictationLog {
    enum Outcome: String, Encodable {
        case committed, unchanged, deferred, failed, queued, retry, undo, clear
    }

    private struct Input: Encodable {
        let event = "input"
        let document: UUID
        let sourceID: Int
        let origin: String
        let text: String?
    }

    struct State: Encodable {
        struct Item: Encodable {
            let id: Int
            let kind: String
            let version: Int
            let group: String?
            let evidenceIDs: [Int]
            let text: String

            init(_ item: RevisionItem) {
                id = item.id
                kind = item.kind.rawValue
                version = item.version
                group = item.group
                evidenceIDs = item.evidenceIDs
                text = item.text
            }
        }

        struct Deferred: Encodable {
            let sourceID: Int
            let targetIDs: [Int]
            let reconsidered: Bool

            init(_ evidence: DeferredEvidence) {
                sourceID = evidence.source.id
                targetIDs = evidence.targets.sorted()
                reconsidered = evidence.reconsidered
            }
        }

        let event = "state"
        let document: UUID
        let outcome: Outcome
        let engine: String?
        let sourceIDs: [Int]
        let pendingSourceIDs: [Int]
        let deferred: [Deferred]
        let format: String?
        let items: [Item]
        let output: String
        let error: String?
        let insertionIssue: String?
    }

    private let file: URL

    init(file: URL) {
        self.file = file
    }

    static func developmentLog(bundle: Bundle = .main) -> Self? {
        guard bundle.object(forInfoDictionaryKey: "SpeakAsLogDictation") as? Bool == true else { return nil }
        return Self(file: FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Logs/SpeakAs/Dictation.log"))
    }

    func appendInput(_ source: RevisionSource, document: UUID, at date: Date = .now) throws {
        try append(Input(
            document: document, sourceID: source.id, origin: source.origin.rawValue,
            text: source.origin == .typed ? nil : source.text
        ), at: date)
    }

    func appendState(_ state: State, at date: Date = .now) throws {
        try append(state, at: date)
    }

    private func append(_ entry: some Encodable, at date: Date) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var line = Data("\(date.ISO8601Format())\t".utf8)
        line.append(try encoder.encode(entry))
        line.append(0x0A)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let descriptor = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        guard fchmod(descriptor, 0o600) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        try handle.write(contentsOf: line)
    }
}
