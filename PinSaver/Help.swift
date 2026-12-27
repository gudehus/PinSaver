//
//  Help.swift
//  Help menu and Help window. The window shows Help.html, which
//  scripts/build_help.py generates from README.md.
//
import SwiftUI
import WebKit

let helpWindowID = "help"

/// Replaces the standard Help menu entry.
struct HelpCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("PinSaver Help") { openWindow(id: helpWindowID) }
                .keyboardShortcut("?", modifiers: .command)
            Link("PinSaver on GitHub", destination: URL(string: "https://github.com/gudehus/PinSaver")!)
        }
    }
}

/// The bundled help page. Web links open in the default browser.
struct HelpView: NSViewRepresentable {
    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url, !url.isFileURL {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.navigationDelegate = context.coordinator
        if let page = Bundle.main.url(forResource: "Help", withExtension: "html") {
            view.loadFileURL(page, allowingReadAccessTo: page)
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}
}
