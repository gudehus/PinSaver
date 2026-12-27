//
//  Login.swift
//  Sign-in sheet. The person signs in on Pinterest's own page inside a web view;
//  the resulting session cookies (and optionally e-mail and password) go to the keychain.
//
import SwiftUI
import WebKit

/// Drives the web view: watches the login form and detects a successful sign-in.
@MainActor
final class LoginModel: NSObject, ObservableObject, WKUIDelegate, WKScriptMessageHandler {
    let web: WKWebView
    @Published var popup: WKWebView?
    @Published var loggedIn = false
    @Published var username = ""
    /// Credentials last typed or filled in on the Pinterest page
    private(set) var email = ""
    private(set) var password = ""
    /// Loaded from the keychain; filled in as soon as the form appears.
    var stored: (email: String, password: String)?
    @Published var filled = false
    private var timer: Timer?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        // A separate script world: scripts of the web page cannot reach the message channel.
        config.userContentController.addUserScript(WKUserScript(source: LoginModel.watcher, injectionTime: .atDocumentEnd,
                                                                forMainFrameOnly: true, in: .defaultClient))
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.configuration.userContentController.add(self, contentWorld: .defaultClient, name: "login")
        web.customUserAgent = userAgent
        web.uiDelegate = self
        web.load(URLRequest(url: URL(string: "https://www.pinterest.com/login/")!))
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.check() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        web.configuration.userContentController.removeScriptMessageHandler(forName: "login", contentWorld: .defaultClient)
    }

    func cookies() async -> [HTTPCookie] {
        await web.configuration.websiteDataStore.httpCookieStore.allCookies()
    }

    private func check() async {
        let list = await cookies()
        let now = list.contains { $0.name == "_auth" && $0.value == "1" }
        if now && !loggedIn {
            loggedIn = true
            popup = nil
            if let name = await PinterestAPI(cookies: list).ownUsername(), username.isEmpty { username = name }
        }
        loggedIn = now
    }

    private static let watcher = """
    (() => {
      let announced = null;
      const send = data => window.webkit.messageHandlers.login.postMessage(data);
      const look = () => {
        const field = document.querySelector('input#password, input[type=password]');
        if (field && field !== announced) { announced = field; send({ form: true }); }
      };
      document.addEventListener('input', event => {
        const field = event.target;
        if (field.matches('input#password, input[type=password]')) send({ password: field.value });
        else if (field.matches('input#email, input[type=email]')) send({ email: field.value });
      }, true);
      new MutationObserver(look).observe(document.documentElement, { childList: true, subtree: true });
      look();
    })();
    """

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let host = message.frameInfo.securityOrigin.host
        guard host == "pinterest.com" || host.hasSuffix(".pinterest.com"),
              let body = message.body as? [String: Any], let view = message.webView else { return }
        if let value = body["email"] as? String { email = value }
        if let value = body["password"] as? String { password = value }
        if body["form"] != nil { fill(view) }
    }

    /// Puts the saved credentials into empty fields.
    private func fill(_ view: WKWebView) {
        guard let stored = stored else { return }
        let script = """
        const set = (selector, value) => {
          const field = document.querySelector(selector);
          if (!field || field.value) return;
          Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(field, value);
          field.dispatchEvent(new Event('input', { bubbles: true }));
        };
        set('input#email, input[type=email]', email);
        set('input#password, input[type=password]', password);
        """
        view.callAsyncJavaScript(script, arguments: ["email": stored.email, "password": stored.password],
                                 in: nil, in: .defaultClient) { [weak self] result in
            if case .success = result { self?.filled = true }
        }
    }

    // Pop-up sign-in windows (Google and others).
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let child = WKWebView(frame: .zero, configuration: configuration)
        child.customUserAgent = userAgent
        child.uiDelegate = self
        popup = child
        return child
    }

    func webViewDidClose(_ webView: WKWebView) {
        if webView === popup { popup = nil }
    }
}

/// Embeds a WKWebView in SwiftUI.
struct WebView: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

private struct Credentials: Codable { let email, password: String }

/// The sheet around the web view, with the profile name and the save button.
struct LoginSheet: View {
    let account: String
    var done: (String) -> Void
    @StateObject private var model = LoginModel()
    @State private var name = ""
    @State private var remember = true
    @State private var message = ""
    @Environment(\.dismiss) private var dismiss

    init(account: String, done: @escaping (String) -> Void) {
        self.account = account
        self.done = done
    }

    private var key: String { "login:" + account.lowercased() }

    private var hint: String {
        if model.loggedIn { return String(localized: "Signed in. Now click “Save Sign-in”.") }
        if model.filled { return String(localized: "Email and password were filled in from the keychain. Click “Log in” on the page.") }
        return String(localized: "Enter your email and password directly on the Pinterest page. For passwords from the Passwords app, right-click the field, then choose AutoFill.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Sign in to Pinterest").font(.title2.bold())
                Label(hint, systemImage: model.loggedIn ? "checkmark.circle.fill" : "info.circle")
                    .foregroundStyle(model.loggedIn ? Color.green : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ZStack {
                WebView(web: model.web)
                if let popup = model.popup {
                    WebView(web: popup).id(ObjectIdentifier(popup))
                }
            }
            .border(Color.gray.opacity(0.4))
            Toggle("Remember email and password in the keychain and fill them in next time", isOn: $remember)
            HStack {
                profileField.frame(width: 300)
                Text(message).foregroundStyle(.red)
                Spacer()
                buttons
            }
        }
        .padding(20)
        .frame(width: 900, height: 740)
        .onAppear {
            name = account
            if !account.isEmpty, let data = Keychain.load(key),
               let stored = try? JSONDecoder().decode(Credentials.self, from: data) {
                model.stored = (stored.email, stored.password)
            }
        }
        .onChange(of: model.username) { if name.isEmpty { name = model.username } }
        .onDisappear { model.stop() }
    }

    private var profileField: some View {
        HStack {
            Text("Profile name:")
            TextField("Name from pinterest.com/name", text: $name)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
        }
    }

    @ViewBuilder
    private var buttons: some View {
        Button { dismiss() } label: { Label("Cancel", systemImage: "xmark") }.keyboardShortcut(.cancelAction)
        if account.isEmpty {
            Button { finish(withSession: false) } label: { Label("Add Without Sign-in", systemImage: "person.badge.plus") }
                .disabled(name.isEmpty)
        }
        Button { finish(withSession: true) } label: { Label("Save Sign-in", systemImage: "key.fill") }
            .buttonStyle(.borderedProminent)
            .disabled(!model.loggedIn || name.isEmpty)
    }

    private func finish(withSession: Bool) {
        let clean = profileName(name)
        if clean.isEmpty { message = String(localized: "Profile name not recognized."); return }
        Task {
            if withSession {
                if !Session.save(await model.cookies(), account: clean) {
                    message = String(localized: "The keychain refused to save.")
                    return
                }
                if !remember {
                    Keychain.delete("login:" + clean.lowercased())
                } else {
                    // Without new input the saved credentials are kept.
                    let email = model.email.isEmpty ? model.stored?.email ?? "" : model.email
                    let password = model.password.isEmpty ? model.stored?.password ?? "" : model.password
                    if !email.isEmpty && !password.isEmpty,
                       let data = try? JSONEncoder().encode(Credentials(email: email, password: password)) {
                        Keychain.save(data, key: "login:" + clean.lowercased())
                    }
                }
            }
            done(clean)
            dismiss()
        }
    }
}

/// Accepts a profile name or a profile address.
func profileName(_ input: String) -> String {
    var name = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if let range = name.range(of: "pinterest.") {
        let parts = name[range.upperBound...].split(separator: "/")
        if parts.count > 1 { name = String(parts[1]) }
    }
    name = name.trimmingCharacters(in: CharacterSet(charactersIn: "/@ "))
    return name.contains("/") || name.hasPrefix(".") || name.contains("@") ? "" : name
}
