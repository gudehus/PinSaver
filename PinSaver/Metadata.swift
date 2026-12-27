//
//  Metadata.swift
//  What Pinterest reports about each pin, stored next to the images.
//
import Foundation
import SQLite3

/// Pinterest details of one image.
struct PinMeta: Codable, Equatable {
    var pinID = ""
    var pinDate: Date?
    var title: String?
    var note: String?
    var altText: String?
    var link: String?
    var domain: String?
    var pinner: String?
    var creator: String?
    var color: String?
    var saves: Int?
    var width: Int?
    var height: Int?

    init(pin: JSON) {
        func first(_ values: Any?...) -> String? {
            for value in values {
                if let s = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return s }
            }
            return nil
        }
        func person(_ value: Any?) -> String? {
            let p = value as? JSON
            return first(p?["full_name"], p?["username"])
        }
        let original = (pin["images"] as? JSON)?["orig"] as? JSON
        let stats = (pin["aggregated_pin_data"] as? JSON)?["aggregated_stats"] as? JSON

        pinID = text(pin["id"])
        pinDate = first(pin["created_at"]).flatMap { PinMeta.parser.date(from: $0) }
        title = first(pin["title"], pin["grid_title"])
        note = first(pin["closeup_unified_description"], pin["closeup_description"], pin["description"])
        altText = first(pin["alt_text"], pin["auto_alt_text"])
        link = first(pin["link"])
        domain = first(pin["domain"])
        pinner = person(pin["pinner"])
        creator = person(pin["native_creator"]) ?? person(pin["origin_pinner"])
        color = first(pin["dominant_color"])
        saves = (stats?["saves"] as? Int) ?? (pin["repin_count"] as? Int)
        width = original?["width"] as? Int
        height = original?["height"] as? Int
    }

    private static let parser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return f
    }()
}

/// Details per file name (without extension), stored inside the library.
/// An old SQLite database is only read; every device writes its own JSON file.
final class MetaStore {
    private let base: URL
    private var merged: [String: PinMeta] = [:]
    private var own: [String: PinMeta] = [:]
    private var dirty = false
    private var ownFile: URL { base.appendingPathComponent(".pinsaver/meta-\(deviceID).json") }

    init(base: URL) {
        self.base = base
        let decoder = JSONDecoder()
        let legacy = base.appendingPathComponent(".metadaten.sqlite3")
        if CloudFiles.exists(legacy) {
            CloudFiles.fetch(legacy)
            var db: OpaquePointer?
            var statement: OpaquePointer?
            if sqlite3_open_v2(legacy.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
               sqlite3_prepare_v2(db, "SELECT stem, json FROM meta", -1, &statement, nil) == SQLITE_OK {
                while sqlite3_step(statement) == SQLITE_ROW {
                    guard let stem = sqlite3_column_text(statement, 0), let blob = sqlite3_column_blob(statement, 1) else { continue }
                    let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(statement, 1)))
                    if let meta = try? decoder.decode(PinMeta.self, from: data) { merged[String(cString: stem)] = meta }
                }
            }
            sqlite3_finalize(statement)
            sqlite3_close(db)
        }
        for file in CloudFiles.stateFiles(base, prefix: "meta-") {
            guard let data = CloudFiles.data(file),
                  let entries = try? decoder.decode([String: PinMeta].self, from: data) else { continue }
            merged.merge(entries) { _, new in new }
            if file.lastPathComponent == ownFile.lastPathComponent { own = entries }
        }
    }

    func put(_ entries: [(String, PinMeta)]) {
        for (stem, meta) in entries where merged[stem] != meta {
            merged[stem] = meta
            own[stem] = meta
            dirty = true
        }
    }

    /// Writes the collected changes.
    func flush() {
        guard dirty, let data = try? JSONEncoder().encode(own) else { return }
        try? FileManager.default.createDirectory(at: ownFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? data.write(to: ownFile, options: .atomic)) != nil { dirty = false }
    }

    func all() -> [String: PinMeta] { merged }
}
