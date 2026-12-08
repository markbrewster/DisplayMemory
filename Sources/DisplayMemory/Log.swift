import Foundation

/// A small local log of what the app decided and why. It never contains
/// window titles: only app identifiers, window numbers and coordinates.
enum Log {
    static let url = Store.directory.appendingPathComponent("displaymemory.log")
    private static let maxBytes = 512 * 1024
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func write(_ message: String) {
        let line = "\(formatter.string(from: Date()))  \(message)\n"
        guard let bytes = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            try? handle.write(contentsOf: bytes)
            if size > UInt64(maxBytes) { trim() }
        } else {
            try? bytes.write(to: url)
        }
    }

    /// Keeps the newest half once the log reaches its cap.
    private static func trim() {
        guard let all = try? Data(contentsOf: url) else { return }
        let tail = all.suffix(maxBytes / 2)
        let start = tail.firstIndex(of: UInt8(ascii: "\n")).map { tail.index(after: $0) } ?? tail.startIndex
        try? Data(tail[start...]).write(to: url, options: .atomic)
    }
}
