//
//  Storage.swift
//  Keychain access, saved sign-ins and the bookkeeping of downloaded and deleted images.
//
import Foundation
import Security
import CryptoKit
import SQLite3

let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "bmp", "tiff"]
/// Folder for pins that do not belong to any board.
let looseFolder = "No board"
/// Name of that folder in libraries created by earlier (German) builds.
let legacyLooseFolder = "Ohne Pinnwand"

// MARK: - Keychain

/// Minimal wrapper around generic passwords in the macOS keychain.
enum Keychain {
    static let service = "de.gudehus.PinSaver"

    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    @discardableResult
    static func save(_ data: Data, key: String) -> Bool {
        let status = SecItemUpdate(query(key) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        var item = query(key)
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = "PinSaver: \(key)"
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func load(_ key: String) -> Data? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    static func delete(_ key: String) {
        SecItemDelete(query(key) as CFDictionary)
    }
}

/// Codable form of an HTTP cookie.
struct StoredCookie: Codable {
    let name, value, domain, path: String
    let expires: Date?
    let secure: Bool

    init(_ c: HTTPCookie) {
        name = c.name; value = c.value; domain = c.domain; path = c.path
        expires = c.expiresDate; secure = c.isSecure
    }

    var cookie: HTTPCookie? {
        var p: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
        if let expires = expires { p[.expires] = expires }
        if secure { p[.secure] = "TRUE" }
        return HTTPCookie(properties: p)
    }
}

/// The Pinterest session (cookies) of each account, stored in the keychain.
enum Session {
    static func save(_ cookies: [HTTPCookie], account: String) -> Bool {
        let list = cookies.filter { $0.domain.contains("pinterest.") }.map(StoredCookie.init)
        guard let data = try? JSONEncoder().encode(list) else { return false }
        return Keychain.save(data, key: "session:" + account.lowercased())
    }

    static func load(account: String) -> [HTTPCookie]? {
        guard let data = Keychain.load("session:" + account.lowercased()),
              let list = try? JSONDecoder().decode([StoredCookie].self, from: data) else { return nil }
        return list.compactMap { $0.cookie }
    }

    static func delete(account: String) {
        Keychain.delete("session:" + account.lowercased())
    }
}

// MARK: - Deleted and already downloaded images

/// Appends lines to a state file of this device in `.pinsaver`.
func appendState(_ lines: [String], base: URL, name: String) throws {
    let folder = base.appendingPathComponent(".pinsaver")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent(name)
    CloudFiles.fetch(file)
    let data = Data((lines.joined(separator: "\n") + "\n").utf8)
    if FileManager.default.fileExists(atPath: file.path) {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    } else {
        try data.write(to: file)
    }
}

private func stateLines(_ url: URL) -> [String] {
    guard let data = CloudFiles.data(url) else { return [] }
    return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
}

/// SHA-256 checksums of deleted images, stored inside the library.
/// A download whose checksum is listed here is discarded.
struct DeletedList {
    let base: URL

    func load() -> Set<String> {
        var all = Set(stateLines(base.appendingPathComponent(".geloescht.txt")))
        for file in CloudFiles.stateFiles(base, prefix: "deleted-") { all.formUnion(stateLines(file)) }
        return all
    }

    func add(_ hashes: [String]) throws {
        if hashes.isEmpty { return }
        try appendState(hashes, base: base, name: "deleted-\(deviceID).txt")
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// The set of images that have been downloaded before. An old SQLite database is only read;
/// new entries are lines of the form "time TAB +/- TAB key" in the per-device state files.
final class Archive {
    private let base: URL
    private var entries: Set<String> = []

    init?(base: URL) {
        self.base = base
        let legacy = base.appendingPathComponent(".bereits-geladen.sqlite3")
        if CloudFiles.exists(legacy) {
            CloudFiles.fetch(legacy)
            var db: OpaquePointer?
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement); sqlite3_close(db) }
            guard sqlite3_open_v2(legacy.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, "SELECT entry FROM archive", -1, &statement, nil) == SQLITE_OK else { return nil }
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                if let text = sqlite3_column_text(statement, 0) { entries.insert(String(cString: text)) }
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { return nil }
        }
        var changes: [(Double, Bool, String)] = []
        for file in CloudFiles.stateFiles(base, prefix: "archive-") {
            for line in stateLines(file) {
                let parts = line.split(separator: "\t", maxSplits: 2).map(String.init)
                if parts.count == 3, let time = Double(parts[0]) { changes.append((time, parts[1] == "+", parts[2])) }
            }
        }
        for (_, added, key) in changes.sorted(by: { $0.0 < $1.0 }) {
            if added { entries.insert(key) } else { entries.remove(key) }
        }
    }

    func contains(_ key: String) -> Bool { entries.contains(key) }

    func remove(_ key: String) {
        if entries.remove(key) != nil { write("-", key) }
    }

    func add(_ key: String) {
        if entries.insert(key).inserted { write("+", key) }
    }

    private func write(_ sign: String, _ key: String) {
        try? appendState(["\(Date().timeIntervalSince1970)\t\(sign)\t\(key)"], base: base, name: "archive-\(deviceID).txt")
    }
}
