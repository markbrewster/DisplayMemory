import Foundation
import DisplayMemoryCore

struct StoreData: Codable {
    var setups: [String: Setup] = [:]
    var excludedApps: [String] = []
    var paused = false
}

/// Saved setups, kept as one JSON file on this Mac. Nothing leaves the machine.
final class Store {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("DisplayMemory", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private let url = Store.directory.appendingPathComponent("setups.json")
    private var saveTimer: Timer?
    var data = StoreData()

    init() {
        guard let raw = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let loaded = try? decoder.decode(StoreData.self, from: raw) {
            data = loaded
        } else {
            // Keep an unreadable file rather than silently overwriting it.
            let backup = Store.directory.appendingPathComponent("setups.unreadable.json")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: url, to: backup)
            Log.write("could not read setups.json; moved it to setups.unreadable.json")
        }
    }

    /// Saves soon, batching the frequent small changes from tracking.
    func saveSoon() {
        guard saveTimer == nil else { return }
        saveTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
            self?.saveNow()
        }
    }

    func saveNow() {
        saveTimer?.invalidate()
        saveTimer = nil
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(data).write(to: url, options: .atomic)
        } catch {
            Log.write("save failed: \(error.localizedDescription)")
        }
    }
}
