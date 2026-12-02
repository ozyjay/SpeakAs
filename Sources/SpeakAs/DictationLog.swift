import Darwin
import Foundation

struct DictationLog {
    private let file: URL

    init(file: URL) {
        self.file = file
    }

    static func developmentLog(bundle: Bundle = .main) -> Self? {
        guard bundle.object(forInfoDictionaryKey: "SpeakAsLogDictation") as? Bool == true else { return nil }
        return Self(file: FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Logs/SpeakAs/Dictation.log"))
    }

    func append(_ phrase: String, at date: Date = .now) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let descriptor = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let text = phrase.components(separatedBy: .newlines).joined(separator: " ")
        try handle.write(contentsOf: Data("\(date.ISO8601Format())\t\(text)\n".utf8))
        try handle.close()
    }
}
