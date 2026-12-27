//
//  Library.swift
//  The model behind the main window: accounts, albums, sorting, selection and deletion.
//
import SwiftUI

/// Sort orders offered in the toolbar menu.
enum SortKey: String, CaseIterable, Identifiable {
    case pinDate
    case loadDate
    case title
    case source
    case saves
    case resolution
    case size
    case name
    var id: String { rawValue }
    /// Name shown in the user interface.
    var title: String {
        switch self {
        case .pinDate: return String(localized: "Pin date")
        case .loadDate: return String(localized: "Date downloaded")
        case .title: return String(localized: "Title")
        case .source: return String(localized: "Source")
        case .saves: return String(localized: "Saves")
        case .resolution: return String(localized: "Resolution")
        case .size: return String(localized: "File size")
        case .name: return String(localized: "File name")
        }
    }
}

/// Folder name as shown in the user interface; the name on disk is not changed.
func folderTitle(_ name: String) -> String {
    if name == allPins { return String(localized: "All Pins") }
    if name == looseFolder { return String(localized: "No board") }
    if name == looseFolder + looseSuffix { return String(localized: "No board (loose)") }
    return name
}

private enum SortValue {
    case number(Double)
    case text(String)
}

/// Identifier of the "All Pins" row; it cannot occur as a folder name.
let allPins = "/all"
/// Marks images lying directly in the account folder.
let looseSuffix = " (loose)"

/// One row of the middle column: a board, a section or "All Pins".
struct Album: Identifiable, Hashable {
    let name: String
    let files: [URL]
    var id: String { name }
}

/// Collects why each way of deleting a file failed, for the error message.
struct DeleteError: LocalizedError {
    let steps: [String]
    var errorDescription: String? { steps.joined(separator: "\n") }
}

private func describe(_ error: Error) -> String {
    let details = error as NSError
    return "\(details.localizedDescription) (\(details.domain) \(details.code))"
}

/// State of one main window. Every tab has its own instance.
@MainActor
final class Library: ObservableObject {
    /// Posted when files change, so that other tabs reload.
    static let changed = Notification.Name("PinSaverLibraryChanged")
    func announce() { NotificationCenter.default.post(name: Library.changed, object: self) }

    @Published var accounts: [String] = []
    @Published var account: String? { didSet { if account != oldValue { Task { marked = []; reloadAlbums(); selectFirstIfNone() } } } }
    @Published var albums: [Album] = []
    /// Number of image files on disk per account
    @Published var counts: [String: Int] = [:]
    /// Number of pins per account as reported by Pinterest
    @Published var pinCounts = UserDefaults.standard.dictionary(forKey: "pinCounts") as? [String: Int] ?? [:]
    @Published var avatars: [String: PlatformImage] = [:]
    private var requested: Set<String> = []
    @Published var selectedAlbum: String? { didSet { if selectedAlbum != oldValue { Task { marked = []; updateCurrent(); selectFirstIfNone() } } } }
    @Published private(set) var current: [URL] = []
    @Published var sort = SortKey(rawValue: UserDefaults.standard.string(forKey: "sort") ?? "") ?? .pinDate {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: "sort"); updateCurrent() }
    }
    @Published var ascending = UserDefaults.standard.bool(forKey: "ascending") {
        didSet { UserDefaults.standard.set(ascending, forKey: "ascending"); updateCurrent() }
    }
    private var metadata: [String: PinMeta] = [:]
    @Published var marked: Set<URL> = []
    @Published var error: String?
    private var anchor: URL?
    /// Image the arrow keys continue from.
    private(set) var cursor: URL?

    var base = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads/Pinterest")

    func meta(for url: URL) -> PinMeta? {
        let stem = url.deletingPathExtension().lastPathComponent
        return metadata[stem] ?? pinID(of: url).flatMap { metadata["pinterest_" + $0] }
    }

    private func value(_ url: URL) -> SortValue? {
        switch sort {
        case .pinDate:
            return meta(for: url)?.pinDate.map { .number($0.timeIntervalSince1970) }
        case .loadDate:
            return (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate).map { .number($0.timeIntervalSince1970) }
        case .title:
            return meta(for: url)?.title.map { .text($0) }
        case .source:
            return meta(for: url)?.domain.map { .text($0) }
        case .saves:
            return meta(for: url)?.saves.map { .number(Double($0)) }
        case .resolution:
            if let m = meta(for: url), let w = m.width, let h = m.height { return .number(Double(w * h)) }
            let facts = FileFacts(url: url)   // only reads files that are available locally
            if let w = facts.width, let h = facts.height { return .number(Double(w * h)) }
            return nil
        case .size:
            return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { .number(Double($0)) }
        case .name:
            return .text(url.lastPathComponent)
        }
    }

    /// Sorts the selected album; images without a value for the sort key go to the end.
    private func updateCurrent() {
        let files = albums.first { $0.id == selectedAlbum }?.files ?? []
        let up = ascending
        current = files.map { ($0, value($0)) }.sorted { a, b in
            switch (a.1, b.1) {
            case let (.number(x)?, .number(y)?):
                if x != y { return up ? x < y : x > y }
            case let (.text(x)?, .text(y)?):
                let order = x.localizedStandardCompare(y)
                if order != .orderedSame { return (order == .orderedAscending) == up }
            case (.some, .none): return true
            case (.none, .some): return false
            default: break
            }
            return a.0.lastPathComponent > b.0.lastPathComponent
        }.map { $0.0 }
    }

    private var saved: [String] {
        get { UserDefaults.standard.stringArray(forKey: "accounts") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "accounts") }
    }

    func add(account name: String) {
        if !saved.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { saved.append(name) }
        hidden.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        reload()
        account = accounts.first { $0.caseInsensitiveCompare(name) == .orderedSame }
        announce()
    }

    /// Accounts that are hidden although their folder still exists.
    private var hidden: [String] {
        get { UserDefaults.standard.stringArray(forKey: "hiddenAccounts") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "hiddenAccounts") }
    }

    /// Removes an account, its sign-in and profile data and, if requested, moves its images to the Trash.
    func remove(account name: String, withImages: Bool) {
        func same(_ other: String) -> Bool { other.caseInsensitiveCompare(name) == .orderedSame }
        let folder = base.appendingPathComponent(name)
        if withImages && FileManager.default.fileExists(atPath: folder.path) {
            var stems: [String] = []
            var queue = [folder]
            while let next = queue.popLast() {
                for url in CloudFiles.list(next) {
                    if url.hasDirectoryPath { queue.append(url) }
                    else if imageExtensions.contains(url.pathExtension.lowercased()) {
                        stems.append(url.deletingPathExtension().lastPathComponent)
                    }
                }
            }
            do {
                do { try discard(folder) } catch { try deleteWithFinder([folder], after: error) }
            } catch {
                self.error = String(localized: "The folder couldn’t be deleted: \(error.localizedDescription)")
                return
            }
            // Allow downloading again if the account is added again.
            if let archive = Archive(base: base) {
                for stem in stems { archive.remove(stem.replacingOccurrences(of: "_", with: "")) }
            }
        }
        Session.delete(account: name)
        Keychain.delete("login:" + name.lowercased())
        saved.removeAll(where: same)
        hidden.removeAll(where: same)
        if !withImages { hidden.append(name) }
        pinCounts = pinCounts.filter { !same($0.key) }
        UserDefaults.standard.set(pinCounts, forKey: "pinCounts")
        avatars[name] = nil
        requested.remove(name)
        try? FileManager.default.removeItem(at: avatarFile(name))
        marked = []
        reload()
        announce()
    }

    private func avatarFile(_ name: String) -> URL {
        base.appendingPathComponent(".avatars").appendingPathComponent(name.lowercased() + ".img")
    }

    /// Fetches avatar and pin count, once per launch unless forced.
    func loadProfiles(force: String? = nil) {
        if let force = force { requested.remove(force) }
        for name in accounts {
            if avatars[name] == nil, let data = CloudFiles.data(avatarFile(name)), let image = PlatformImage(data: data) { avatars[name] = image }
            if !requested.insert(name).inserted { continue }
            let file = avatarFile(name)
            Task {
                let api = PinterestAPI(cookies: Session.load(account: name) ?? [])
                let profile = await api.profile(name)
                if let pins = profile.pins {
                    pinCounts[name] = pins
                    UserDefaults.standard.set(pinCounts, forKey: "pinCounts")
                }
                guard let address = profile.avatar, let url = URL(string: address),
                      let (data, response) = try? await api.session.data(from: url),
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let image = PlatformImage(data: data) else { return }
                avatars[name] = image
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
        }
    }

    private func countImages(_ name: String) -> Int {
        let dir = base.appendingPathComponent(name)
        return imageFiles(dir).count + subfolders(dir).reduce(0) { sum, sub in sum + countImages(name + "/" + sub.lastPathComponent) }
    }

    /// Moves a file or folder to the Trash.
    /// Some macOS 26 versions refuse `trashItem` for files in iCloud Drive although the Finder can
    /// delete them. In that case the item is moved into the user's Trash folder directly.
    /// If that fails as well, callers ask the Finder, see `deleteWithFinder`.
    private func discard(_ url: URL) throws {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch let trashError {
            guard FileManager.default.fileExists(atPath: url.path) else { throw trashError }
            do {
                try moveToTrashFolder(url)
            } catch {
                throw DeleteError(steps: [String(localized: "Trash: \(describe(trashError))"), String(localized: "Move: \(describe(error))")])
            }
        }
    }

    /// Moves an item to ~/.Trash under a name that is not taken yet. Never overwrites anything.
    private func moveToTrashFolder(_ url: URL) throws {
        let trash = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".Trash", isDirectory: true)
        let stem = url.deletingPathExtension().lastPathComponent
        var target = trash.appendingPathComponent(url.lastPathComponent)
        if FileManager.default.fileExists(atPath: target.path) {
            let name = "\(stem) \(UUID().uuidString.prefix(8))"
            target = trash.appendingPathComponent(url.pathExtension.isEmpty ? name : name + "." + url.pathExtension)
        }
        var coordinationError: NSError?
        var moveError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forMoving, error: &coordinationError) { source in
            do { try FileManager.default.moveItem(at: source, to: target) } catch { moveError = error }
        }
        if let error = moveError ?? coordinationError { throw error }
    }

    /// Last resort: lets the Finder delete the items, all in one request.
    /// macOS asks once whether PinSaver may control the Finder.
    private func deleteWithFinder(_ urls: [URL], after earlier: Error) throws {
        let items = urls.map { url -> String in
            let path = url.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return "POSIX file \"\(path)\""
        }
        let source = """
        set theItems to {\(items.joined(separator: ", "))}
        with timeout of 600 seconds
            tell application "Finder" to delete theItems
        end timeout
        """
        var info: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&info)
        // What counts is whether the files are gone, not what the Finder answers.
        if !urls.contains(where: { CloudFiles.exists($0) }) { return }
        let message = info?[NSAppleScript.errorMessage] as? String ?? String(localized: "the file is still there")
        let number = info?[NSAppleScript.errorNumber] as? Int ?? 0
        let steps = (earlier as? DeleteError)?.steps ?? [String(localized: "Trash: \(describe(earlier))")]
        let failure = DeleteError(steps: steps + [String(localized: "Finder: \(message) (\(number))")])
        NSLog("PinSaver: deleting failed: %@", failure.localizedDescription)
        throw failure
    }

    private func subfolders(_ url: URL) -> [URL] {
        return CloudFiles.list(url).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func imageFiles(_ url: URL) -> [URL] {
        return CloudFiles.list(url).filter { imageExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
    }

    func reload() {
        metadata = FileManager.default.fileExists(atPath: base.path) ? MetaStore(base: base).all() : [:]
        var names = subfolders(base).map { $0.lastPathComponent }
        for name in saved where !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            names.append(name)
        }
        names.removeAll { name in hidden.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
        accounts = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if account == nil || !accounts.contains(account ?? "") { account = accounts.first }
        counts = Dictionary(uniqueKeysWithValues: accounts.map { ($0, countImages($0)) })
        loadProfiles()
        reloadAlbums()
    }

    private func reloadAlbums() {
        var result: [Album] = []
        if let account = account {
            let dir = base.appendingPathComponent(account)
            let loose = imageFiles(dir)
            if !loose.isEmpty { result.append(Album(name: looseFolder + looseSuffix, files: loose)) }
            var queue: [(URL, String)] = subfolders(dir).map { ($0, $0.lastPathComponent) }
            while !queue.isEmpty {
                let (folder, name) = queue.removeFirst()
                let files = imageFiles(folder)
                if !files.isEmpty { result.append(Album(name: name, files: files)) }
                queue.insert(contentsOf: subfolders(folder).map { ($0, name + " / " + $0.lastPathComponent) }, at: 0)
            }
        }
        if let account = account { counts[account] = result.reduce(0) { $0 + $1.files.count } }
        if !result.isEmpty { result.insert(Album(name: allPins, files: result.flatMap { $0.files }), at: 0) }
        albums = result
        if !result.contains(where: { $0.id == selectedAlbum }) { selectedAlbum = result.first?.id }
        marked = marked.filter { CloudFiles.exists($0) }
        updateCurrent()
    }

    func toggle(_ url: URL, range: Bool) {
        let files = current
        if range, let a = anchor, let i = files.firstIndex(of: a), let j = files.firstIndex(of: url) {
            marked.formUnion(files[min(i, j)...max(i, j)])
        } else if marked.contains(url) {
            marked.remove(url)
        } else {
            marked.insert(url)
        }
        anchor = url
        cursor = url
    }

    /// Arrow keys: moves the selection by `offset` images; `extend` (Shift) grows it instead.
    func move(by offset: Int, extend: Bool) -> URL? {
        let files = current
        guard !files.isEmpty else { return nil }
        let start = cursor.flatMap { marked.contains($0) ? files.firstIndex(of: $0) : nil }
            ?? files.firstIndex { marked.contains($0) }
        guard let i = start else {
            select(files[0])
            return files[0]
        }
        var j = i + offset
        // Moving down into a shorter last row selects the last image.
        if j >= files.count { j = i / max(abs(offset), 1) < (files.count - 1) / max(abs(offset), 1) ? files.count - 1 : i }
        if j < 0 { j = i }
        let target = files[j]
        if extend {
            let a = anchor.flatMap { files.firstIndex(of: $0) } ?? i
            anchor = files[a]
            cursor = target
            marked = Set(files[min(a, j)...max(a, j)])
        } else {
            select(target)
        }
        return target
    }

    /// Makes visible where the keyboard acts.
    func selectFirstIfNone() {
        if marked.isEmpty, let first = current.first { select(first) }
    }

    /// Plain click: only this image is selected.
    func select(_ url: URL) {
        marked = [url]
        anchor = url
        cursor = url
    }

    /// Moves images to the Trash and remembers their checksums so they are not downloaded again.
    func delete(_ urls: [URL]) {
        var hashes: [String] = []
        var refused: [(url: URL, hash: String?)] = []
        var firstError: Error?
        for url in urls {
            // Checksum first: afterwards the file is gone.
            let hash = CloudFiles.data(url).map { DeletedList.hash($0) }
            do {
                try discard(url)
                if let hash = hash { hashes.append(hash) }
            } catch {
                refused.append((url, hash))
                if firstError == nil { firstError = error }
            }
        }
        var failures = 0
        var reason = ""
        if let firstError = firstError {
            do { try deleteWithFinder(refused.map { $0.url }, after: firstError) }
            catch { reason = error.localizedDescription }
            for item in refused {
                if CloudFiles.exists(item.url) { failures += 1 }
                else if let hash = item.hash { hashes.append(hash) }
            }
        }
        do { try DeletedList(base: base).add(hashes) }
        catch { self.error = String(localized: "The deletion list couldn’t be saved: \(error.localizedDescription)") }
        if failures > 0 { self.error = String(localized: "\(failures) image(s) couldn’t be deleted.\n\(reason)") }
        marked.subtract(urls)
        reloadAlbums()
        announce()
    }
}
