import AIDockCore
import AppKit
import WebKit

/// Keeps the claude.ai session in a `WKWebsiteDataStore` private to this app and
/// observes the GET requests the site makes itself.
///
/// - The user enters the password on the site's own page; the app never sees it.
/// - Session cookies live only in this data store; no browser or other app data is read.
/// - The observation record is stripped of personal data (`RequestObservation`); raw bodies are never written to disk or logged.
@MainActor
final class ClaudeWebSession: NSObject, WKScriptMessageHandler, WKUIDelegate {
    static let host = "claude.ai"
    static let loginURL = URL(string: "https://claude.ai/login")!
    /// The site's usage page (Settings → Usage). If the URL changes, the user can navigate there from the menu.
    static let usagePageURL = URL(string: "https://claude.ai/settings/usage")!
    /// Raw URLs of observed usage requests (from the user's own session; local only).
    static let observedUsageURLsKey = "claude.observedUsageURLs"

    /// Persistent data store private to this app.
    private static let dataStoreID = UUID(uuidString: "6F1E4A52-9C1B-4D7E-8A53-2B7D0C9E41A7")!

    let webView: WKWebView
    private let defaults: UserDefaults
    private var records: [String: [String: Any]] = [:]
    private var popupWindows: [ObjectIdentifier: NSWindow] = [:]

    /// Called when a usage-like response is observed.
    var onUsageObserved: (() -> Void)?
    private(set) var observedRequestCount = 0
    private(set) var hasObservedUsage = false

    static var observationFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("AIDock", isDirectory: true).appendingPathComponent("observations.json")
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: Self.dataStoreID)
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.observerScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        configuration.userContentController.add(self, name: "aidock")
        webView.uiDelegate = self
    }

    /// If no claude.ai page is loaded, loads the usage page and waits for it to finish (at most 20 s).
    func ensureClaudePageLoaded() async -> Bool {
        func ready() -> Bool { webView.url?.host == Self.host && !webView.isLoading }
        if ready() { return true }
        if webView.url?.host != Self.host { webView.load(URLRequest(url: Self.usagePageURL)) }
        for _ in 0..<80 {
            try? await Task.sleep(for: .milliseconds(250))
            if ready() { return true }
        }
        return false
    }

    // MARK: - Observation

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // Only messages from the claude.ai page in the main frame are accepted.
        guard message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.host == Self.host,
              let payload = message.body as? [String: Any],
              let urlString = payload["url"] as? String,
              let url = URL(string: urlString), url.host == Self.host,
              let status = payload["status"] as? Int
        else { return }

        let sanitizedURL = RequestObservation.sanitizeURL(urlString)
        var record: [String: Any] = ["status": status]
        let isUsageLike = url.path.lowercased().contains("usage")

        if let text = payload["body"] as? String,
           let json = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) {
            record["shape"] = RequestObservation.shape(of: json)
            if isUsageLike {
                record["body"] = RequestObservation.sanitizedBody(json)
            }
        }
        records["GET \(sanitizedURL)"] = record
        observedRequestCount = records.count
        writeObservations()

        if isUsageLike, status == 200 {
            // The most recently observed URL stays last: when the account/organization changes, the provider uses the new one.
            var urls = defaults.stringArray(forKey: Self.observedUsageURLsKey) ?? []
            if urls.last != urlString {
                urls.removeAll { $0 == urlString }
                urls.append(urlString)
                defaults.set(Array(urls.suffix(10)), forKey: Self.observedUsageURLsKey)
            }
            hasObservedUsage = true
            DebugLog.write("usage request observed: \(sanitizedURL)")
            onUsageObserved?()
        }
    }

    /// Sanitized record for documenting endpoints. Written only when debugging (`AIDOCK_DEBUG_LOG`);
    /// in normal use, writing to disk on every request is wasted work. Writes happen on a background queue.
    private func writeObservations() {
        guard DebugLog.isEnabled,
              let data = try? JSONSerialization.data(
                  withJSONObject: records, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return }
        let url = Self.observationFileURL
        Self.writeQueue.async {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    private static let writeQueue = DispatchQueue(label: "com.local.aidock.observations", qos: .utility)

    // MARK: - WKUIDelegate

    /// Pages that request a new window (e.g. third-party sign-in) open in a real child window,
    /// so the link to the opener (`window.opener`) is kept and the sign-in flow can complete.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let popup = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 680), configuration: configuration)
        popup.uiDelegate = self
        let window = NSWindow(
            contentRect: popup.frame,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L("Sign In — AIDock")
        window.isReleasedWhenClosed = false
        window.contentView = popup
        window.center()
        window.makeKeyAndOrderFront(nil)
        popupWindows[ObjectIdentifier(popup)] = window
        return popup
    }

    func webViewDidClose(_ webView: WKWebView) {
        popupWindows.removeValue(forKey: ObjectIdentifier(webView))?.close()
    }

    // MARK: - Page script

    /// Reports the site's own `fetch` and `XMLHttpRequest` GET responses (same origin, JSON) to the app.
    /// Starts no requests and modifies none; it only reads a copy of responses the page already received.
    private static let observerScript = """
    (function () {
      if (window.__aidockObserver) return;
      window.__aidockObserver = true;
      var LIMIT = 200000;
      function post(url, status, body) {
        try {
          window.webkit.messageHandlers.aidock.postMessage({
            url: url, status: status, body: (typeof body === 'string' && body.length < LIMIT) ? body : null
          });
        } catch (e) {}
      }
      function resolve(url) {
        try {
          var u = new URL(url, location.href);
          return u.origin === location.origin ? u.href : null;
        } catch (e) { return null; }
      }
      var originalFetch = window.fetch;
      if (originalFetch) {
        window.fetch = function (input, init) {
          var promise = originalFetch.apply(this, arguments);
          try {
            var rawURL = typeof input === 'string' ? input : (input && input.url) || String(input);
            var method = ((init && init.method) || (input && input.method) || 'GET').toUpperCase();
            var href = resolve(rawURL);
            if (href && method === 'GET') {
              promise.then(function (response) {
                try {
                  var type = response.headers.get('content-type') || '';
                  if (type.indexOf('json') === -1) return;
                  response.clone().text().then(function (text) { post(href, response.status, text); }).catch(function () {});
                } catch (e) {}
              }).catch(function () {});
            }
          } catch (e) {}
          return promise;
        };
      }
      var originalOpen = XMLHttpRequest.prototype.open;
      var originalSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function (method, url) {
        this.__aidock = { method: String(method || 'GET').toUpperCase(), url: url };
        return originalOpen.apply(this, arguments);
      };
      XMLHttpRequest.prototype.send = function () {
        var xhr = this;
        xhr.addEventListener('load', function () {
          try {
            var info = xhr.__aidock;
            if (!info || info.method !== 'GET') return;
            var href = resolve(info.url);
            var type = xhr.getResponseHeader('content-type') || '';
            if (!href || type.indexOf('json') === -1) return;
            if (xhr.responseType === '' || xhr.responseType === 'text') post(href, xhr.status, xhr.responseText);
          } catch (e) {}
        });
        return originalSend.apply(this, arguments);
      };
    })();
    """
}

/// Sign-in window: a status line on top, the site itself below.
@MainActor
final class ClaudeLoginWindowController: NSObject {
    private let session: ClaudeWebSession
    private let window: NSWindow
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let linkField = NSTextField()

    init(session: ClaudeWebSession) {
        self.session = session
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()

        window.title = L("Sign In to Claude — AIDock")
        window.isReleasedWhenClosed = false

        let usageButton = NSButton(title: L("Open Usage Page"), target: self, action: #selector(openUsagePage))
        usageButton.setContentHuggingPriority(.required, for: .horizontal)
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let bar = NSStackView(views: [statusLabel, usageButton])
        bar.orientation = .horizontal
        bar.spacing = 12
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)

        // A sign-in link from email opens in the default browser and doesn't sign in this window.
        // If the link is pasted here, sign-in completes in this window's own session.
        linkField.placeholderString = L("Copy the sign-in link from the email and paste it here (don't click it)")
        linkField.target = self
        linkField.action = #selector(openPastedLink)
        linkField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let goButton = NSButton(title: L("Go to Link"), target: self, action: #selector(openPastedLink))
        goButton.setContentHuggingPriority(.required, for: .horizontal)
        let loginButton = NSButton(title: L("Sign-In Page"), target: self, action: #selector(openLoginPage))
        loginButton.setContentHuggingPriority(.required, for: .horizontal)
        let linkBar = NSStackView(views: [linkField, goButton, loginButton])
        linkBar.orientation = .horizontal
        linkBar.spacing = 8
        linkBar.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 8, right: 12)
        linkBar.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [bar, linkBar, session.webView])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        bar.translatesAutoresizingMaskIntoConstraints = false
        session.webView.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = stack
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            linkBar.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            linkBar.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            session.webView.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            session.webView.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
        ])

        session.onUsageObserved = { [weak self] in self?.updateStatus() }
        updateStatus()
    }

    func show() {
        if session.webView.url == nil {
            session.webView.load(URLRequest(url: ClaudeWebSession.loginURL))
        }
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func openLoginPage() {
        session.webView.load(URLRequest(url: ClaudeWebSession.loginURL))
    }

    /// Opens the pasted link in this window. Only claude.ai / anthropic.com https links,
    /// so no arbitrary site gets loaded into the session store.
    @objc private func openPastedLink() {
        let text = linkField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), url.scheme == "https", let host = url.host?.lowercased(),
              ["claude.ai", "anthropic.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) else {
            statusLabel.stringValue = L("Paste only a claude.ai sign-in link (https).")
            return
        }
        linkField.stringValue = ""
        session.webView.load(URLRequest(url: url))
        updateStatus()
    }

    @objc private func openUsagePage() {
        session.webView.load(URLRequest(url: ClaudeWebSession.usagePageURL))
    }

    private func updateStatus() {
        statusLabel.stringValue = session.hasObservedUsage
            ? L("✓ Usage data observed. You can close this window.")
            : L("1) Sign in. If you get a link by email, don't click it: copy and paste it below. 2) Click \"Open Usage Page\".")
    }
}
