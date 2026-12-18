import Foundation

/// 展示用格式化工具, 全部只依赖 Foundation 以便跨平台测试。
enum Formatters {

    private static let byteCountFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    /// 文件大小展示, 例如 "30.4 MB"。
    static func fileSize(_ bytes: Int64?) -> String {
        guard let bytes else { return "未知大小" }
        return byteCountFormatter.string(fromByteCount: bytes)
    }

    /// 版本日期展示。源中的日期是 ISO8601 字符串或 yyyy-MM-dd 字符串。
    static func displayDate(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        if let date = parseDate(raw) {
            return displayDateFormatter.string(from: date)
        }
        return String(raw.prefix(10))
    }

    private static let displayDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static func parseDate(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZZZZZ"
        if let date = formatter.date(from: raw) { return date }
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: raw)
    }

    /// 把应用名/版本号整理成安全的文件名。
    static func sanitizeFilename(_ name: String) -> String {
        let invalidCharacters = CharacterSet(charactersIn: "/\\:?%*|\"<>\0")
        let cleaned = name.components(separatedBy: invalidCharacters).joined(separator: "-")
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "app" : trimmed
    }
}
