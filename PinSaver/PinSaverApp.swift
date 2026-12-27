//
//  PinSaverApp.swift
//  App entry point, menu commands, window tabs and keyboard focus handling.
//
import SwiftUI

/// The application: main window, Settings window, Help window and menus.
@main
struct PinSaverApp: App {
    @AppStorage("thumbSize") private var thumbSize = 180.0

    var body: some Scene {
        WindowGroup("PinSaver", id: mainWindowID) { ContentView() }
            .commands {
                TabCommands()
                ToolbarCommands()
                HelpCommands()
                CommandGroup(after: .toolbar) {
                    Button { zoom(1.25) } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                        .keyboardShortcut("+", modifiers: .command)
                    Button { zoom(0.8) } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                        .keyboardShortcut("-", modifiers: .command)
                }
            }
        Settings { SettingsView() }
        Window("PinSaver Help", id: helpWindowID) { HelpView() }
            .defaultSize(width: 760, height: 800)
    }

    private func zoom(_ factor: Double) {
        thumbSize = min(max(thumbSize * factor, thumbSizes.lowerBound), thumbSizes.upperBound)
    }
}

let mainWindowID = "main"

/// Front window that the next new window has to join as a tab.
@MainActor private var tabTarget: NSWindow?

/// Opens a new tab. The new window is marked as a tab before it is first shown,
/// so that it does not flash up as a separate window.
@MainActor
func openTab(_ openWindow: OpenWindowAction) {
    let front = NSApp.keyWindow ?? NSApp.mainWindow
        ?? NSApp.windows.first { $0.isVisible && $0.toolbar != nil }
    let before = Set(NSApp.windows.map { ObjectIdentifier($0) })
    tabTarget = front
    front?.tabbingMode = .preferred
    openWindow(id: mainWindowID)
    guard let front = front else { return }
    Task { @MainActor in
        defer {
            tabTarget = nil
            front.tabbingMode = .automatic   // ⌘N keeps opening a separate window.
        }
        // SwiftUI does not create the window immediately.
        for _ in 1...40 {
            if let new = NSApp.windows.first(where: { !before.contains(ObjectIdentifier($0)) && $0.toolbar != nil }) {
                // In case macOS did not add it to the tab group itself.
                if !(front.tabbedWindows ?? []).contains(new) { front.addTabbedWindow(new, ordered: .above) }
                new.makeKeyAndOrderFront(nil)
                new.tabbingMode = .automatic
                return
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}

/// Notices when a window receives its content, which is before it becomes visible.
struct TabProbe: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window = window, let front = tabTarget, window !== front else { return }
            tabTarget = nil
            window.animationBehavior = .none
            window.tabbingMode = .preferred
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

/// File menu entry "New Tab" (⌘T).
struct TabCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button { openTab(openWindow) } label: { Label("New Tab", systemImage: "plus.rectangle.on.rectangle") }
                .keyboardShortcut("t", modifiers: .command)
        }
    }
}

/// Intercepts the Tab key in its own window; macOS would visit the columns in a different order.
struct TabKey: NSViewRepresentable {
    var action: (_ forward: Bool) -> Void

    final class Catcher: NSView {
        var action: ((Bool) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor = monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                // Ctrl-Tab keeps switching between window tabs.
                guard let self = self, event.keyCode == 48,
                      event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
                      let window = self.window, event.window === window, window.attachedSheet == nil
                else { return event }
                self.action?(!event.modifierFlags.contains(.shift))
                return nil
            }
        }
    }

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.action = action }
}
