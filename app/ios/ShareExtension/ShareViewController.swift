import UIKit
import UniformTypeIdentifiers

/// "Spotlist" in the iPhone share sheet: saves the shared link to the user's Spotlist and closes, so they stay in the
/// app they were in (Instagram, say) and carry on.
///
/// A free Apple ID can't use App Groups, so the extension can't read the app's sign-in. It keeps a random key of its
/// own instead, which the server lets add links to one account and do nothing else (POST /api/share). The first
/// time, and after signing out, the server doesn't know the key, so the extension hands the link and the key to the
/// app: it opens spotlist://share?text=...&key=... (an undocumented route Apple may close, so not relied on alone),
/// and leaves both on the clipboard under private markers that expire in an hour (ShareInbox in AppDelegate.swift,
/// lib/share_inbox.dart). The app saves the link and gives the key to the server (AppState.adoptShareKey); from then
/// on a share saves here without opening Spotlist.
@objc(ShareViewController)
class ShareViewController: UIViewController {
    static let pasteboardType = "app.spotlist.share"
    static let keyPasteboardType = "app.spotlist.share-key"
    // the app's own colours (lib/theme.dart): brandDeep and mintNight, on paper and midnight
    private static let mint = dynamic(day: 0x087A5F, night: 0x4FD8AE)
    private static let page = dynamic(day: 0xF4FAF7, night: 0x0D0E12)

    private static func dynamic(day: Int, night: Int) -> UIColor {
        UIColor { t in
            let c = t.userInterfaceStyle == .dark ? night : day
            return UIColor(
                red: CGFloat((c >> 16) & 0xFF) / 255, green: CGFloat((c >> 8) & 0xFF) / 255,
                blue: CGFloat(c & 0xFF) / 255, alpha: 1)
        }
    }

    private var handled = false
    private var finished = false
    private let status = UILabel()
    private let detail = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let tick = UIImageView()
    private let done = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Self.page
        view.tintColor = Self.mint
        let title = UILabel()
        title.text = "Spotlist"
        title.font = .systemFont(ofSize: 22, weight: .bold)
        title.textColor = Self.mint
        title.accessibilityTraits = .header
        status.text = "Saving…"
        status.font = .preferredFont(forTextStyle: .headline)
        status.adjustsFontForContentSizeCategory = true
        status.numberOfLines = 0
        status.textAlignment = .center
        detail.font = .preferredFont(forTextStyle: .subheadline)
        detail.adjustsFontForContentSizeCategory = true
        detail.textColor = .secondaryLabel
        detail.numberOfLines = 0
        detail.textAlignment = .center
        detail.isHidden = true
        tick.image = UIImage(
            systemName: "checkmark.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .semibold))
        tick.tintColor = Self.mint
        tick.isHidden = true
        tick.isAccessibilityElement = false
        done.setTitle("Done", for: .normal)
        done.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        done.isHidden = true
        done.addTarget(self, action: #selector(finish), for: .touchUpInside)
        spinner.startAnimating()
        let stack = UIStackView(arrangedSubviews: [title, spinner, tick, status, detail, done])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32),
            done.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            done.widthAnchor.constraint(greaterThanOrEqualToConstant: 88),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !handled else { return }
        handled = true
        collectShared { [weak self] text in
            guard let self = self else { return }
            guard !text.isEmpty else {
                self.showFallback(title: "Nothing to save", detail: "Share a link to a reel, video, article or place.")
                return
            }
            self.save(text)
        }
    }

    /// Where the extension sends links: the live server, from Info.plist (SpotlistServer). A build of the app that
    /// talks to another server still works: that server knows the key, this one doesn't, so every share hands off.
    static var server: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "SpotlistServer") as? String).flatMap(URL.init(string:))
    }

    /// The extension's own key, made once and kept in its own settings. 32 random bytes, as hex.
    static var shareKey: String {
        let defaults = UserDefaults.standard
        if let k = defaults.string(forKey: "share_key"), k.count >= 32 { return k }
        let k = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        defaults.set(k, forKey: "share_key")
        return k
    }

    private func save(_ text: String) {
        guard let server = Self.server else { return handOff(text) }
        var req = URLRequest(url: server.appendingPathComponent("api/share"), timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.shareKey, forHTTPHeaderField: "X-Share-Key")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["url": text])
        URLSession.shared.dataTask(with: req) { [weak self] data, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let body = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch code {
                case 200..<300:
                    self.showSaved(already: body?["already_saved"] as? Bool == true)
                case 401:
                    self.handOff(text) // the server doesn't know this key yet
                case 400..<500 where code != 408:
                    self.showFallback(
                        title: "Couldn't save this",
                        detail: body?["detail"] as? String ?? "Spotlist couldn't save that link.")
                default: // offline, timed out, or the server is down: the app offers to save it next time it opens
                    Self.leaveOnClipboard(text)
                    self.showFallback(
                        title: "Not saved yet",
                        detail: "Spotlist couldn't reach its server. Open Spotlist in the next hour and it will offer "
                            + "to save this link.")
                }
            }
        }.resume()
    }

    private func showSaved(already: Bool) {
        guard !finished, done.isHidden else { return }
        spinner.stopAnimating()
        spinner.isHidden = true
        status.text = already ? "Already in Spotlist" : "Saved to Spotlist"
        tick.isHidden = false
        if !UIAccessibility.isReduceMotionEnabled {
            tick.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
            UIView.animate(
                withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0.8,
                options: [], animations: { self.tick.transform = .identity })
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        UIAccessibility.post(notification: .announcement, argument: status.text)
        // Long enough to see the tick, then back to whatever they were watching.
        DispatchQueue.main.asyncAfter(deadline: .now() + (UIAccessibility.isVoiceOverRunning ? 2.5 : 1.0)) {
            [weak self] in self?.finish()
        }
    }

    /// The server doesn't know this share sheet yet: open Spotlist with the link and the key, as before.
    private func handOff(_ text: String) {
        guard let url = Self.appURL(for: text) else {
            return showFallback(title: "Nothing to save", detail: "Share a link to a reel, video, article or place.")
        }
        status.text = "Opening Spotlist…"
        Self.leaveOnClipboard(text)
        let asked = openContainingApp(url) { [weak self] opened in
            DispatchQueue.main.async { opened ? self?.finish() : self?.showOpenSpotlist() }
        }
        if !asked { showOpenSpotlist() }
        // If iOS neither opens the app nor answers, don't leave a spinner up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.showOpenSpotlist() }
    }

    static func appURL(for text: String) -> URL? {
        var c = URLComponents()
        c.scheme = "spotlist"
        c.host = "share"
        c.queryItems = [URLQueryItem(name: "text", value: text), URLQueryItem(name: "key", value: shareKey)]
        // URLComponents leaves "+" as it is, and the app reads "+" as a space: a Google Maps search would lose all
        // but its first word.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url
    }

    /// The link as plain text (so it can be pasted anywhere) plus private markers the app can detect without
    /// reading the clipboard, so iOS shows no paste prompt until the user chooses to save it.
    static func leaveOnClipboard(_ text: String) {
        UIPasteboard.general.setItems(
            [[
                pasteboardType: Data(text.utf8),
                keyPasteboardType: Data(shareKey.utf8),
                UTType.utf8PlainText.identifier: text,
            ]],
            options: [.expirationDate: Date().addingTimeInterval(3600)])
    }

    private func showOpenSpotlist() {
        showFallback(
            title: "Almost there",
            detail: "Open Spotlist to finish saving this link. After that, sharing saves without leaving the app "
                + "you're in.")
    }

    private func showFallback(title: String, detail text: String) {
        guard !finished, done.isHidden, tick.isHidden else { return }
        spinner.stopAnimating()
        spinner.isHidden = true
        status.text = title
        detail.text = text
        detail.isHidden = false
        done.isHidden = false
        UIAccessibility.post(notification: .screenChanged, argument: status)
    }

    @objc private func finish() {
        guard !finished else { return }
        finished = true
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    /// Links first, then any text (Instagram sends the reel link; some apps send "caption + link" as text).
    private func collectShared(_ done: @escaping (String) -> Void) {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        var parts: [String] = []
        let lock = NSLock()
        let group = DispatchGroup()
        func add(_ s: String) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return }
            lock.lock(); if !parts.contains(t) { parts.append(t) }; lock.unlock()
        }
        for item in items {
            if let t = item.attributedContentText?.string { add(t) }
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    group.enter()
                    provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { value, _ in
                        if let u = value as? URL { add(u.absoluteString) } else if let s = value as? String { add(s) }
                        group.leave()
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    group.enter()
                    provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { value, _ in
                        if let s = value as? String { add(s) }
                        group.leave()
                    }
                }
            }
        }
        group.notify(queue: .main) { done(parts.joined(separator: "\n")) }
    }

    /// Extensions can't call UIApplication.shared; walk the responder chain to the app and call
    /// open(_:options:completionHandler:) through a typed function pointer (perform(_:with:with:) can't pass the
    /// third argument). Returns false if no application object was found.
    private func openContainingApp(_ url: URL, completion: @escaping (Bool) -> Void) -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let r = responder {
            if let app = r as? UIApplication, app.responds(to: selector) {
                typealias OpenURL = @convention(c) (
                    AnyObject, Selector, NSURL, NSDictionary, (@convention(block) (Bool) -> Void)?) -> Void
                let open = unsafeBitCast(app.method(for: selector), to: OpenURL.self)
                let block: @convention(block) (Bool) -> Void = { completion($0) }
                open(app, selector, url as NSURL, NSDictionary(), block)
                return true
            }
            responder = r.next
        }
        return false
    }
}
