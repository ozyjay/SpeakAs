import OSLog

enum Diagnostics {
    private static let subsystem = "com.ozyjay.speakas"
    static let shortcut = Logger(subsystem: subsystem, category: "shortcut")
    static let capture = Logger(subsystem: subsystem, category: "capture")
    static let insertion = Logger(subsystem: subsystem, category: "insertion")
}
