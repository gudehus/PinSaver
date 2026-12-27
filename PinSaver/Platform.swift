//
//  Platform.swift
//  File access that also works when the library lives in iCloud Drive.
//
import SwiftUI
import AppKit
typealias PlatformImage = NSImage
extension Image {
    init(platformImage: NSImage) { self.init(nsImage: platformImage) }
}

// MARK: - iCloud Drive

/// Files in iCloud Drive may be evicted; they are downloaded again when needed.
enum CloudFiles {
    /// Folder contents without hidden files; placeholders (".name.icloud") appear under their real name.
    static func list(_ folder: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        var result: [String: URL] = [:]
        for item in items {
            var name = item.lastPathComponent
            if name.hasPrefix(".") {
                guard name.hasSuffix(".icloud"), name.count > 8 else { continue }
                name = String(name.dropFirst().dropLast(7))
                if name.hasPrefix(".") { continue }
                result[name] = folder.appendingPathComponent(name)
            } else {
                result[name] = item
            }
        }
        return Array(result.values)
    }

    private static func placeholder(_ url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
    }

    static func isLocal(_ url: URL) -> Bool {
        if FileManager.default.fileExists(atPath: placeholder(url).path) { return false }
        let status = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
        return status != .notDownloaded
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path) || FileManager.default.fileExists(atPath: placeholder(url).path)
    }

    /// Reads a file, downloading it from iCloud first if necessary (blocking).
    static func data(_ url: URL) -> Data? {
        guard exists(url) else { return nil }
        var result: Data?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { result = try? Data(contentsOf: $0) }
        return result
    }

    /// All state files with the given prefix in `.pinsaver`, oldest first.
    static func stateFiles(_ base: URL, prefix: String) -> [URL] {
        let folder = base.appendingPathComponent(".pinsaver")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var urls: Set<URL> = []
        for var name in names {
            if name.hasPrefix(".") && name.hasSuffix(".icloud") { name = String(name.dropFirst().dropLast(7)) }
            if name.hasPrefix(prefix) { urls.insert(folder.appendingPathComponent(name)) }
        }
        func date(_ url: URL) -> Date {
            (try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return urls.sorted { date($0) < date($1) }
    }

    /// Downloads a file before it is opened by an API that cannot do so itself.
    static func fetch(_ url: URL) {
        if !isLocal(url) { _ = data(url) }
    }
}

/// Identifier of this Mac. Every device only writes its own state files,
/// so a synced library never produces write conflicts.
let deviceID: String = {
    if let id = UserDefaults.standard.string(forKey: "deviceID") { return id }
    let id = String(UUID().uuidString.prefix(8))
    UserDefaults.standard.set(id, forKey: "deviceID")
    return id
}()

// MARK: - Ablageort unter iOS

