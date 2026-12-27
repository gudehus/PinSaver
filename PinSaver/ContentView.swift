//
//  ContentView.swift
//  The main window (accounts, albums, image grid), its toolbar, and the Settings window.
//
import SwiftUI

/// Asks for the sign-in sheet; an empty account means "add a new one".
struct LoginRequest: Identifiable {
    let account: String
    var id: String { "login-" + account }
}

let defaultBasePath = NSHomeDirectory() + "/Downloads/Pinterest"
let thumbSizes = 90.0...520.0

/// Settings window: where the image library is stored.
struct SettingsView: View {
    @AppStorage("basePath") private var basePath = defaultBasePath

    var body: some View {
        Form {
            LabeledContent("Storage location") {
                VStack(alignment: .trailing, spacing: 14) {
                    Text((basePath as NSString).abbreviatingWithTildeInPath)
                        .textSelection(.enabled)
                        .lineLimit(2)
                    HStack {
                        Button {
                            NSWorkspace.shared.open(URL(fileURLWithPath: basePath))
                        } label: { Label("Show in Finder", systemImage: "arrow.up.forward.square") }
                        Button(action: choose) { Label("Choose …", systemImage: "folder") }
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 540)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: basePath)
        if panel.runModal() == .OK, let url = panel.url { basePath = url.path }
    }
}

/// The content of one window or tab.
struct ContentView: View {
    @StateObject private var library = Library()
    @ObservedObject private var downloads = DownloadCenter.shared
    @AppStorage("basePath") private var basePath = defaultBasePath
    @AppStorage("thumbSize") private var thumbSize = 180.0
    @AppStorage("showInfo") private var showInfo = false
    @State private var pinchStart: Double?
    @State private var login: LoginRequest?
    @State private var logOf: Downloader?
    @State private var confirmDelete = false
    @State private var accountToDelete: String?
    @State private var exporting = false
    @State private var photoMessage: String?
    /// Delays reducing a multiple selection, so that a double-click does not change it.
    @State private var collapse: Task<Void, Never>?
    /// Column that has the keyboard focus.
    private enum Pane: CaseIterable { case accounts, albums, grid }
    @FocusState private var pane: Pane?
    @State private var gridWidth = 0.0
    @Environment(\.scenePhase) private var scenePhase

    /// Own spacer: in customizable toolbars ToolbarSpacer ends up at the start instead of between the groups.
    private var toolbarGap: some View {
        Color.clear.frame(width: 12, height: 1)
    }

    /// A List reports its selection during a view update, so apply it afterwards;
    /// otherwise SwiftUI warns "Publishing changes from within view updates".
    private func deferred(_ path: ReferenceWritableKeyPath<Library, String?>) -> Binding<String?> {
        Binding(get: { library[keyPath: path] },
                set: { value in Task { @MainActor in library[keyPath: path] = value } })
    }

    var body: some View {
        NavigationSplitView {
            List(selection: deferred(\.account)) {
                Section("Accounts") {
                    ForEach(library.accounts, id: \.self) { name in
                        accountRow(name)
                            .tag(name)
                            .contextMenu {
                                Button { login = LoginRequest(account: name) } label: { Label("Sign In …", systemImage: "key") }
                                Button(role: .destructive) { accountToDelete = name } label: { Label("Delete Account …", systemImage: "person.badge.minus") }
                                    .disabled(Downloader.active.contains(name.lowercased()))
                            }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading) {
                    Button { login = LoginRequest(account: "") } label: { Label("Add Account …", systemImage: "person.badge.plus") }
                    Button { login = LoginRequest(account: library.account ?? "") } label: { Label("Sign In …", systemImage: "key") }
                        .disabled(library.account == nil)
                    Button { accountToDelete = library.account } label: { Label("Delete Account …", systemImage: "person.badge.minus") }
                        .disabled(library.account == nil
                                  || Downloader.active.contains(library.account?.lowercased() ?? ""))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .focused($pane, equals: .accounts)
            .navigationSplitViewColumnWidth(min: 170, ideal: 200)
        } content: {
            List(selection: deferred(\.selectedAlbum)) {
                ForEach(library.albums) { album in
                    Text(folderTitle(album.name)).badge(album.files.count).tag(album.id)
                }
            }
            .focused($pane, equals: .albums)
            .navigationSplitViewColumnWidth(min: 190, ideal: 230)
        } detail: {
            VStack(spacing: 0) {
                ScrollViewReader { scroller in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: thumbSize, maximum: thumbSize * 1.4), spacing: 10)], spacing: 10) {
                        ForEach(library.current, id: \.self) { url in cell(url) }
                    }
                    .padding(10)
                }
                // Clicking empty space clears the selection.
                .contentShape(Rectangle())
                .onTapGesture { pane = .grid; library.marked = [] }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
                .id((library.account ?? "") + "/" + (library.selectedAlbum ?? ""))
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { value in
                            let start = pinchStart ?? thumbSize
                            pinchStart = start
                            thumbSize = min(max(start * value.magnification, thumbSizes.lowerBound), thumbSizes.upperBound)
                        }
                        .onEnded { _ in pinchStart = nil }
                )
                .focusable()
                .focused($pane, equals: .grid)
                .focusEffectDisabled()
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                    collapse?.cancel()
                    // Number of columns the grid creates at this width.
                    let columns = max(1, Int((gridWidth - 10) / (thumbSize + 10)))
                    let offset = press.key == .leftArrow ? -1 : press.key == .rightArrow ? 1
                        : press.key == .upArrow ? -columns : columns
                    let extend = press.modifiers.contains(.shift)
                    // Change only after the current view update, otherwise SwiftUI warns.
                    Task { @MainActor in
                        if let url = library.move(by: offset, extend: extend) { scroller.scrollTo(url) }
                    }
                    return .handled
                }
                }
                Divider()
                HStack(spacing: 8) {
                    Text("\(library.current.count) images, \(library.marked.count) selected")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "photo").imageScale(.small)
                    Slider(value: $thumbSize, in: thumbSizes)
                        .controlSize(.small)
                        .frame(width: 160)
                        .help("Image size (⌘+ / ⌘−)")
                    Image(systemName: "photo").imageScale(.large)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                ForEach(downloads.list) { downloader in
                    Divider()
                    DownloadRow(downloader: downloader,
                                showLog: { logOf = downloader },
                                close: { downloads.dismiss(downloader) })
                }
            }
        }
        .inspector(isPresented: $showInfo) {
            InfoPanel(urls: library.current.filter { library.marked.contains($0) }, library: library)
                .inspectorColumnWidth(min: 220, ideal: 280, max: 420)
        }
        .navigationTitle(tabTitle)
        .onReceive(NotificationCenter.default.publisher(for: Library.changed)) { note in
            if note.object as? Library !== library { refresh() }
        }
        .toolbar(id: "bereiche7") {
            // Folder and account
            ToolbarItem(id: "load", placement: .primaryAction) {
                if let active = downloads.downloader(for: library.account), active.running {
                    Button { active.stop() } label: { Label("Stop", systemImage: "stop.circle") }
                        .help("Cancel download")
                } else {
                    Button(action: load) { Label("Download", systemImage: "arrow.down.circle") }
                        .help("Download images of the selected account")
                        .disabled(library.account == nil)
                }
            }
            ToolbarItem(id: "reload", placement: .primaryAction) {
                Button { refresh() } label: { Label("Reload", systemImage: "arrow.clockwise") }
                    .help("Rescan folder")
            }
            ToolbarItem(id: "sort", placement: .primaryAction) {
                Menu {
                    Picker("Sort by", selection: $library.sort) {
                        ForEach(SortKey.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Picker("Order", selection: $library.ascending) {
                        Label("Ascending", systemImage: "arrow.up").tag(true)
                        Label("Descending", systemImage: "arrow.down").tag(false)
                    }
                    .pickerStyle(.inline)
                } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
                    .help("Sort")
            }
            // Pins
            ToolbarItem(id: "gap1", placement: .primaryAction) { toolbarGap }
                .sharedBackgroundVisibility(.hidden)
            ToolbarItem(id: "fullscreen", placement: .primaryAction) {
                Button { openViewer(viewerStart) } label: { Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") }
                    .help("Full screen (double-click an image)")
                    .disabled(library.current.isEmpty)
            }
            ToolbarItem(id: "delete", placement: .primaryAction) {
                Button { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                    .help("Delete selected images (⌫, without asking ⌘⌫)")
                    .disabled(library.marked.isEmpty)
            }
            ToolbarItem(id: "photos", placement: .primaryAction) {
                Button { addToPhotos(markedInOrder) } label: { Label("Add to Photos Album", systemImage: "photo.badge.plus") }
                    .help("Add selected images to the “PinSaver” album in Photos")
                    .disabled(library.marked.isEmpty || exporting)
            }
            ToolbarItem(id: "info", placement: .primaryAction) {
                Button { showInfo.toggle() } label: { Label("Info", systemImage: "info.circle") }
                    .help("Image details (⌘I)")
            }
            ToolbarItem(id: "gap2", placement: .primaryAction) { toolbarGap }
                .sharedBackgroundVisibility(.hidden)
            ToolbarItem(id: "settings", placement: .primaryAction) {
                SettingsLink { Label("Settings", systemImage: "gearshape") }
                    .help("Settings (⌘,)")
            }
        }
        // Keyboard shortcuts work even if the button was removed from the toolbar.
        .background { shortcuts }
        .onChange(of: basePath) { refresh() }
        // Pick up changes made by other devices.
        .onChange(of: scenePhase) { if scenePhase == .active { refresh() } }
        .sheet(item: $login) { request in
            LoginSheet(account: request.account) { name in
                library.add(account: name)
                library.loadProfiles(force: library.account)
            }
        }
        .sheet(item: $logOf) { downloader in
            VStack {
                ScrollView {
                    Text(downloader.log.joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button { logOf = nil } label: { Label("Close", systemImage: "xmark") }.keyboardShortcut(.cancelAction)
            }
            .padding()
            .frame(width: 700, height: 420)
        }
        .confirmationDialog("Move \(library.marked.count) image(s) to the Trash? They won’t be downloaded again.",
                            isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive) { library.delete(Array(library.marked)) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete account “\(accountToDelete ?? "")”?",
                            isPresented: Binding(get: { accountToDelete != nil }, set: { if !$0 { accountToDelete = nil } }),
                            presenting: accountToDelete) { name in
            Button("Delete Account and All Images", role: .destructive) { library.remove(account: name, withImages: true) }
            Button("Delete Account Only, Keep Images") { library.remove(account: name, withImages: false) }
            Button("Cancel", role: .cancel) {}
        } message: { name in
            Text("Also delete all downloaded images (\(library.counts[name] ?? 0))? They will be moved to the Trash.")
        }
        .alert("Photos", isPresented: Binding(get: { photoMessage != nil }, set: { if !$0 { photoMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(photoMessage ?? "")
        }
        .alert("Error", isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
            Button("OK") {}
        } message: {
            Text(library.error ?? "")
        }
        .onAppear { refresh() }
        .background(TabProbe())
        .background(TabKey(action: cycleFocus))
        .frame(minWidth: 1000, minHeight: 620)
    }

    /// Tabs are told apart by account and folder.
    private var tabTitle: String {
        guard let account = library.account else { return "PinSaver" }
        guard let album = library.selectedAlbum else { return account }
        return account + " – " + folderTitle(album)
    }

    private var shortcuts: some View {
        Group {
            Button("Select All") { library.marked.formUnion(library.current) }
                .keyboardShortcut("a", modifiers: .command)
            Button("Delete") { confirmDelete = true }
                .keyboardShortcut(.delete, modifiers: [])
                .disabled(library.marked.isEmpty)
            Button("Delete Without Asking") { library.delete(Array(library.marked)) }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(library.marked.isEmpty)
            Button("Info") { showInfo.toggle() }
                .keyboardShortcut("i", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func accountRow(_ name: String) -> some View {
        HStack(spacing: 8) {
            Group {
                if let avatar = library.avatars[name] {
                    Image(platformImage: avatar).resizable().scaledToFill()
                } else {
                    Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
                }
            }
            .frame(width: 34, height: 34)
            .clipShape(Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1)
                if let pins = library.pinCounts[name] {
                    Text("\(pins.formatted()) Pins").font(.caption).foregroundStyle(.secondary)
                }
                Text("\((library.counts[name] ?? 0).formatted()) images downloaded").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func cell(_ url: URL) -> some View {
        let isMarked = library.marked.contains(url)
        return Thumbnail(url: url, size: thumbSize)
            .contentShape(Rectangle())
            .onTapGesture {
                pane = .grid
                let flags = NSEvent.modifierFlags
                if flags.contains(.shift) || flags.contains(.command) {
                    library.toggle(url, range: flags.contains(.shift))
                    return
                }
                click(url)
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                if !NSEvent.modifierFlags.isDisjoint(with: [.shift, .command]) { return }
                collapse?.cancel()
                openViewer(url)
            })
            .contextMenu {
                Button { openViewer(url) } label: { Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") }
                Button { if !isMarked { library.select(url) }; showInfo = true } label: { Label("Information", systemImage: "info.circle") }
                // If the image is selected, the command applies to all selected images.
                Button { addToPhotos(isMarked ? markedInOrder : [url]) } label: { Label("Add to Photos Album", systemImage: "photo.badge.plus") }
                    .disabled(exporting)
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Label("Show in Finder", systemImage: "folder") }
            }
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(isMarked ? selectionColor : Color.clear, lineWidth: 3))
    }

    /// As in the Finder: coloured only while the images have keyboard focus.
    private var selectionColor: Color {
        pane == .grid ? .accentColor : .gray
    }

    /// Selected images in the order shown, followed by those from other folders.
    private var markedInOrder: [URL] {
        let shown = library.current.filter { library.marked.contains($0) }
        return shown + library.marked.subtracting(shown).sorted { $0.path < $1.path }
    }

    private func addToPhotos(_ urls: [URL]) {
        exporting = true
        Task {
            photoMessage = await PhotoAlbum.add(urls)
            exporting = false
        }
    }

    /// Tab key: accounts → albums → images; backwards with Shift.
    private func cycleFocus(forward: Bool) {
        let order = Pane.allCases
        let next: Pane
        if let pane = pane, let i = order.firstIndex(of: pane) {
            next = order[(i + (forward ? 1 : order.count - 1)) % order.count]
        } else {
            next = forward ? .accounts : .grid
        }
        pane = next
        if next == .grid { library.selectFirstIfNone() }
    }

    /// Click without modifier keys.
    private func click(_ url: URL) {
        collapse?.cancel()
        // With a multiple selection, first wait whether this becomes a double-click.
        if library.marked.count > 1 && library.marked.contains(url) {
            let wait = NSEvent.doubleClickInterval
            collapse = Task {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                if !Task.isCancelled { library.select(url) }
            }
        } else {
            library.select(url)
        }
    }

    private var viewerStart: URL? {
        library.current.first { library.marked.contains($0) } ?? library.current.first
    }

    /// With several images selected, full screen shows only those.
    private func openViewer(_ url: URL?) {
        guard let url = url else { return }
        let chosen = library.current.filter { library.marked.contains($0) }
        let subset = chosen.count > 1 && chosen.contains(url)
        let files = subset ? chosen : library.current
        guard let i = files.firstIndex(of: url) else { return }
        Viewer.shared.show(files: files, index: i, selection: subset, library: library)
    }

    private func load() {
        guard let name = library.account else { return }
        refresh()
        downloads.start(account: name, base: library.base) {
            refresh()
            library.loadProfiles(force: name)
            library.announce()
        }
    }

    private func refresh() {
        library.base = URL(fileURLWithPath: (basePath as NSString).expandingTildeInPath)
        library.reload()
    }
}

/// One status line per download, always with the account name.
private struct DownloadRow: View {
    @ObservedObject var downloader: Downloader
    var showLog: () -> Void
    var close: () -> Void

    var body: some View {
        HStack {
            if downloader.running { ProgressView().controlSize(.small) }
            Text(verbatim: downloader.account).bold()
            Text(downloader.status).lineLimit(2)
            Spacer()
            Button(action: showLog) { Label("Log", systemImage: "doc.text") }
            if downloader.running {
                Button { downloader.stop() } label: { Label("Stop", systemImage: "stop.circle") }
            } else {
                Button(action: close) { Label("Close", systemImage: "xmark") }
            }
        }
        .padding(8)
    }
}
