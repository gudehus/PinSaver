//
//  Viewer.swift
//  Thumbnails and the full screen viewer.
//
import SwiftUI
import ImageIO

// MARK: - Images

let thumbnailCache = NSCache<NSString, PlatformImage>()

/// Decodes an image scaled down to at most `maxPixel` on its longer side.
func loadImage(_ url: URL, maxPixel: Int) -> PlatformImage? {
    CloudFiles.fetch(url)
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixel
    ]
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
}

struct Thumbnail: View {
    let url: URL
    let size: Double
    @State var image: PlatformImage?

    var body: some View {
        ZStack {
            Color.gray.opacity(0.15)
            if let image = image {
                Image(platformImage: image).resizable().scaledToFit()
            }
        }
        .frame(height: size * 1.25)
        .task(id: cacheKey) {
            let key = cacheKey as NSString
            if let cached = thumbnailCache.object(forKey: key) {
                image = cached
                return
            }
            let target = url
            let pixels = maxPixel
            let loaded = await Task.detached { loadImage(target, maxPixel: pixels) }.value
            if let loaded = loaded { thumbnailCache.setObject(loaded, forKey: key) }
            image = loaded
        }
    }

    private var maxPixel: Int { size > 220 ? 1200 : 500 }
    private var cacheKey: String { "\(url.path)|\(maxPixel)" }
}

// MARK: - Full screen

/// What the full screen viewer shows: the files, the position and the state of its controls.
@MainActor
final class ViewerState: ObservableObject, Identifiable {
    @Published var files: [URL]
    @Published var index: Int
    @Published var showInfo = false
    /// The control bar hides itself when the mouse does not move.
    @Published private(set) var controlsVisible = true
    var overControls = false
    private var hideTask: Task<Void, Never>?

    func wake() {
        if !controlsVisible { controlsVisible = true }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if Task.isCancelled || overControls { return }
            controlsVisible = false
            if !showInfo { NSCursor.setHiddenUntilMouseMoves(true) }
        }
    }
    /// Only the selected images are shown.
    let selection: Bool
    init(files: [URL], index: Int, selection: Bool = false) {
        self.selection = selection
        self.files = files
        self.index = index
        startIndex = index
    }
    /// Image at which browsing started, and the net number of steps taken since.
    private var startIndex: Int
    private var travelled = 0
    var url: URL? { files.indices.contains(index) ? files[index] : nil }
    /// Symbol shown briefly when a full round brings back the start image.
    @Published private(set) var wrapSymbol: String?
    private var wrapTask: Task<Void, Never>?

    func step(_ d: Int) {
        if files.isEmpty { return }
        index = (index + d + files.count) % files.count
        travelled += d
        wrapTask?.cancel()
        wrapSymbol = nil
        if index != startIndex || abs(travelled) < files.count { return }
        wrapSymbol = travelled > 0 ? "arrow.counterclockwise" : "arrow.clockwise"
        travelled = 0
        wrapTask = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if !Task.isCancelled { wrapSymbol = nil }
        }
    }
    /// Deletes the current image; returns false when none is left or deleting
    /// failed, so that full screen closes and the error message in the main window is visible.
    func deleteCurrent(_ library: Library) -> Bool {
        guard let url = url else { return false }
        library.delete([url])
        if CloudFiles.exists(url) { return false }
        files.remove(at: index)
        // Keep the same start image; if it was deleted, its successor takes over.
        if index < startIndex { startIndex -= 1 }
        if startIndex >= files.count { startIndex = 0 }
        if index >= files.count { index = 0 }
        return !files.isEmpty
    }
}

/// A borderless window that can still receive key events.
final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// Opens and closes the full screen window and handles its keyboard commands.
@MainActor
final class Viewer {
    static let shared = Viewer()
    private var window: NSWindow?
    private var monitor: Any?
    private var mouseMonitor: Any?

    func show(files: [URL], index: Int, selection: Bool, library: Library) {
        close()
        guard let screen = NSApp.keyWindow?.screen ?? NSScreen.main else { return }
        let state = ViewerState(files: files, index: index, selection: selection)
        let w = KeyWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.backgroundColor = .black
        w.contentView = NSHostingView(rootView: ViewerView(state: state, library: library))
        w.setFrame(screen.frame, display: true)
        NSApp.presentationOptions = [.autoHideDock, .autoHideMenuBar]
        w.acceptsMouseMovedEvents = true
        w.makeKeyAndOrderFront(nil)
        window = w
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged]) { event in
            state.wake()
            return event
        }
        state.wake()

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Command combinations belong to the menus, except ⌘⌫, which deletes like ⌫.
            if event.modifierFlags.contains(.command) && event.keyCode != 51 { return event }
            switch event.keyCode {
            case 53: self?.close()                          // Esc
            case 123: state.step(-1)                        // left
            case 124, 49: state.step(1)                     // right, space
            case 34:                                        // I
                state.showInfo.toggle()
            case 51, 117:                                   // delete
                if !state.deleteCurrent(library) { self?.close() }
            default: return event
            }
            return nil
        }
    }

    func close() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
        mouseMonitor = nil
        NSCursor.setHiddenUntilMouseMoves(false)
        window?.orderOut(nil)
        window = nil
        NSApp.presentationOptions = []
    }
}

struct ViewerView: View {
    @ObservedObject var state: ViewerState
    @ObservedObject var library: Library
    @State private var confirmDelete = false
    @State private var image: PlatformImage?

    var body: some View {
        ZStack {
            // Double-clicking the image or the background leaves full screen.
            ZStack {
                Color.black
                if let image = image {
                    Image(platformImage: image).resizable().scaledToFit()
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                Viewer.shared.close()
            }
            VStack {
                Spacer()
                HStack(spacing: 24) {
                    Button { state.step(-1) } label: { Label("Back", systemImage: "chevron.left") }
                    if state.selection {
                        Text("\(state.index + 1) / \(state.files.count) selected")
                    } else {
                        Text(verbatim: "\(state.index + 1) / \(state.files.count)")
                    }
                    Button { state.step(1) } label: { Label("Next", systemImage: "chevron.right") }
                    Button { state.showInfo.toggle() } label: { Label("Info (I)", systemImage: "info.circle") }
                    Button { Viewer.shared.close() } label: { Label("Close (Esc)", systemImage: "xmark") }
                }
                .padding(12)
                .background(.ultraThinMaterial, in: Capsule())
                .onHover { inside in
                    state.overControls = inside
                    if !inside { state.wake() }
                }
                .padding(.bottom, 24)
                .opacity(state.controlsVisible ? 1 : 0)
                .allowsHitTesting(state.controlsVisible)
                .animation(.easeInOut(duration: 0.3), value: state.controlsVisible)
            }
        }
        .overlay {
            ZStack {
                if let symbol = state.wrapSymbol {
                    Image(systemName: symbol)
                        .font(.system(size: 64, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(36)
                        .background(.ultraThinMaterial, in: Circle())
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: state.wrapSymbol)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .trailing) {
            if state.showInfo {
                InfoPanel(urls: state.url.map { [$0] } ?? [], library: library)
                    .frame(width: 320)
                    .background(.regularMaterial)
            }
        }
        .ignoresSafeArea()
        .task(id: state.url) {
            guard let url = state.url else { return }
            let loaded = await Task.detached { loadImage(url, maxPixel: 4096) }.value
            if !Task.isCancelled { image = loaded }
        }
    }
}

