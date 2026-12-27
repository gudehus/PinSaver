//
//  Downloader.swift
//  Downloads all images of one account and counts what happened to them.
//  The meaning of the counters is explained in README.md, "Understanding the numbers".
//
import Foundation

/// All downloads, shared by every window and tab.
@MainActor
final class DownloadCenter: ObservableObject {
    static let shared = DownloadCenter()
    /// At most one entry per account; finished ones stay until dismissed.
    @Published private(set) var list: [Downloader] = []

    var running: Bool { list.contains { $0.running } }

    func downloader(for account: String?) -> Downloader? {
        guard let account = account else { return nil }
        return list.first { $0.account.caseInsensitiveCompare(account) == .orderedSame }
    }

    func start(account: String, base: URL, finished: @escaping () -> Void) {
        if downloader(for: account)?.running == true { return }
        let downloader = Downloader(account: account)
        downloader.start(base: base) {
            self.objectWillChange.send()
            finished()
        }
        if let i = list.firstIndex(where: { $0.account.caseInsensitiveCompare(account) == .orderedSame }) {
            list[i] = downloader
        } else {
            list.append(downloader)
        }
    }

    func dismiss(_ downloader: Downloader) {
        list.removeAll { $0 === downloader && !$0.running }
    }
}

/// One download run for one account: boards, their sections, then all pins of the profile.
@MainActor
final class Downloader: ObservableObject, Identifiable {
    let account: String
    init(account: String) { self.account = account }
    @Published var running = false
    @Published var status = ""
    @Published var log: [String] = []

    /// Accounts currently being downloaded in any tab.
    static var active: Set<String> = []
    private var task: Task<Void, Never>?
    // Counters of the current run. Every image is counted once, even if Pinterest lists its pin twice.
    private var new = 0          // downloaded in this run
    private var present = 0      // already on disk
    private var removed = 0      // deleted earlier, not downloaded again
    private var handled: Set<String> = []        // images already counted
    private var failedImages: Set<String> = []
    private var failedBoards = 0
    private var seenPins: Set<String> = []       // distinct pins returned by Pinterest
    private var emptyPins: Set<String> = []      // pins without any image (e.g. video only)
    /// File names (without extension) of all images already in the library.
    private var onDisk: Set<String> = []
    private var metaStore: MetaStore?

    func stop() { task?.cancel() }

    func start(base: URL, finished: @escaping () -> Void) {
        guard !running else { return }
        if !Downloader.active.insert(account.lowercased()).inserted {
            status = String(localized: "This account is already being downloaded in another tab.")
            return
        }
        running = true
        new = 0; present = 0; removed = 0; failedBoards = 0
        handled = []; failedImages = []; seenPins = []; emptyPins = []; onDisk = []
        log = []
        status = String(localized: "Reading boards …")
        task = Task {
            var prefix = String(localized: "Done")
            do {
                try await work(account: account, base: base)
            } catch {
                if Task.isCancelled {
                    prefix = String(localized: "Cancelled")
                } else {
                    prefix = String(localized: "Error: \(error.localizedDescription)")
                    report(prefix)
                }
            }
            status = "\(prefix) – \(summary)"
            running = false
            Downloader.active.remove(account.lowercased())
            finished()
        }
    }

    private var summary: String {
        String(localized: "\(new) new, \(present) already there, \(removed) deleted, \(emptyPins.count) pins without image, \(failedImages.count + failedBoards) errors · \(seenPins.count) pins checked")
    }

    private func collectFiles(_ folder: URL) {
        for url in CloudFiles.list(folder) {
            if url.hasDirectoryPath {
                collectFiles(url)
            } else if imageExtensions.contains(url.pathExtension.lowercased()) {
                onDisk.insert(url.deletingPathExtension().lastPathComponent)
            }
        }
    }

    private func report(_ line: String) {
        log.append(line)
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }

    private func safe(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty || cleaned.hasPrefix(".") ? "_" + cleaned : cleaned
    }

    private func work(account: String, base: URL) async throws {
        let fm = FileManager.default
        let accountDir = base.appendingPathComponent(account)
        try fm.createDirectory(at: accountDir, withIntermediateDirectories: true)
        guard let archive = Archive(base: base) else {
            throw PinterestError(message: String(localized: "The list of downloaded images can’t be opened."))
        }
        renameLegacyFolder(accountDir)
        moveLooseImages(accountDir)
        collectFiles(base)
        metaStore = MetaStore(base: base)
        defer { metaStore?.flush() }

        let cookies = Session.load(account: account)
        let api = PinterestAPI(cookies: cookies ?? [])
        if cookies == nil { report(String(localized: "No saved sign-in: public boards only.")) }
        let deleted = DeletedList(base: base).load()

        let boards = try await api.boards(user: account)
        if cookies != nil && !api.loggedIn {
            throw PinterestError(message: String(localized: "Your sign-in has expired. Please sign in again."))
        }
        report(String(localized: "\(boards.count) entries in the profile"))

        for board in boards {
            try Task.checkCancellation()
            let id = text(board["id"])
            let name = text(board["name"])
            if id.isEmpty || name.isEmpty { continue }
            let folder = accountDir.appendingPathComponent(safe(name))
            report(String(localized: "Board: \(name)"))
            do {
                try await api.boardPins(id) { pins in
                    try await self.save(pins, to: folder, api: api, archive: archive, deleted: deleted)
                }
                if (board["section_count"] as? Int ?? 0) > 0 {
                    for section in try await api.sections(board: id) {
                        let sub = folder.appendingPathComponent(safe(text(section["title"])))
                        try await api.sectionPins(text(section["id"])) { pins in
                            try await self.save(pins, to: sub, api: api, archive: archive, deleted: deleted)
                        }
                    }
                }
            } catch {
                if Task.isCancelled { throw error }
                failedBoards += 1
                report("  \(name): \(error.localizedDescription)")
            }
        }

        report(String(localized: "All pins of the profile"))
        try await api.userPins(account) { pins in
            try await self.save(pins, to: accountDir.appendingPathComponent(looseFolder), api: api, archive: archive, deleted: deleted)
        }

        if cookies != nil && api.loggedIn { _ = Session.save(api.cookies, account: account) }
    }

    /// Renames the folder used by earlier builds, unless the new one already exists.
    private func renameLegacyFolder(_ accountDir: URL) {
        let old = accountDir.appendingPathComponent(legacyLooseFolder)
        let new = accountDir.appendingPathComponent(looseFolder)
        if FileManager.default.fileExists(atPath: old.path) && !FileManager.default.fileExists(atPath: new.path) {
            try? FileManager.default.moveItem(at: old, to: new)
        }
    }

    /// Moves images lying directly in the account folder into the "No board" folder.
    private func moveLooseImages(_ accountDir: URL) {
        let fm = FileManager.default
        let loose = CloudFiles.list(accountDir)
            .filter { imageExtensions.contains($0.pathExtension.lowercased()) }
        if loose.isEmpty { return }
        let target = accountDir.appendingPathComponent(looseFolder)
        try? fm.createDirectory(at: target, withIntermediateDirectories: true)
        for url in loose { try? fm.moveItem(at: url, to: target.appendingPathComponent(url.lastPathComponent)) }
    }

    private func save(_ pins: [JSON], to folder: URL, api: PinterestAPI, archive: Archive, deleted: Set<String>) async throws {
        let fm = FileManager.default
        var entries: [(String, PinMeta)] = []
        for pin in pins {
            let found = images(of: pin)
            let pinNumber = text(pin["id"])
            let type = text(pin["type"])
            // Pinterest mixes entries into its lists that are not pins.
            if !pinNumber.isEmpty && (type.isEmpty || type == "pin") {
                seenPins.insert(pinNumber)
                if found.isEmpty { emptyPins.insert(pinNumber) }
            }
            if found.isEmpty { continue }
            let meta = PinMeta(pin: pin)
            entries.append(("pinterest_" + meta.pinID, meta))
            for image in found { entries.append((image.stem, meta)) }
        }
        metaStore?.put(entries)

        for image in pins.flatMap({ images(of: $0) }) {
            try Task.checkCancellation()
            if handled.contains(image.key) { continue }
            if archive.contains(image.key) {
                // Downloaded before: if the file is gone, it was deleted.
                if onDisk.contains(image.stem) { present += 1 } else { removed += 1 }
                handled.insert(image.key)
            } else if onDisk.contains(image.stem) {
                archive.add(image.key)
                present += 1
                handled.insert(image.key)
            } else {
                var saved = false
                for url in candidates(image.url) {
                    guard let (data, response) = try? await api.session.data(from: url),
                          (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
                    if deleted.contains(DeletedList.hash(data)) {
                        removed += 1
                    } else {
                        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                        try data.write(to: folder.appendingPathComponent(image.stem + "." + url.pathExtension), options: .atomic)
                        onDisk.insert(image.stem)
                        new += 1
                    }
                    archive.add(image.key)
                    saved = true
                    break
                }
                if saved {
                    handled.insert(image.key)
                    failedImages.remove(image.key)
                } else {
                    try Task.checkCancellation()
                    // A second attempt is possible; the failure is only counted once.
                    if failedImages.insert(image.key).inserted {
                        report("  " + String(localized: "could not load: \(image.url)"))
                    }
                }
            }
            status = summary
        }
    }
}
