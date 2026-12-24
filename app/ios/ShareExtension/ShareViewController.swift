import UIKit
import UniformTypeIdentifiers

/// "Spotlist" in the iPhone share sheet: a tick over the app you're in (Instagram, say) that saves the shared link and
/// goes away about a second later. It never opens Spotlist by itself. (iOS always shows a share extension on a sheet
/// of its own, at full height: neither detents, preferredContentSize nor SLComposeServiceViewController change that.)
///
/// It can't read the app's sign-in, so it saves with a key that can add links to one account and do nothing else
/// (POST /api/share). The app and this extension keep that key in a keychain spot they share (Shared/ShareKey.swift),
/// and the app gives it to the server whenever someone is signed in. If the server doesn't know the key, nobody is
/// signed in: the sheet says so and offers a button. Only that button opens Spotlist, with
/// spotlist://share?text=...&key=... (an undocumented route Apple may close, so not relied on alone). The link also
/// waits on the clipboard under private markers that expire in an hour (ShareInbox in AppDelegate.swift,
/// lib/share_inbox.dart), so opening Spotlist by hand offers to save it too.
@objc(ShareViewController)
class ShareViewController: UIViewController {
    static let pasteboardType = "app.spotlist.share"
    static let keyPasteboardType = "app.spotlist.share-key"
    // the app's own colours (lib/theme.dart): brandDeep and mintNight, on its page colours
    private static let mint = dynamic(day: 0x087A5F, night: 0x4FD8AE)
    private static let onMint = dynamic(day: 0xFFFFFF, night: 0x0D0E12)
    private static let page = dynamic(day: 0xF4FAF7, night: 0x0D0E12)

    private static func dynamic(day: Int, night: Int) -> UIColor {
        UIColor { t in
            let c = t.userInterfaceStyle == .dark ? night : day
            return UIColor(
                red: CGFloat((c >> 16) & 0xFF) / 255, green: CGFloat((c >> 8) & 0xFF) / 255,
                blue: CGFloat(c & 0xFF) / 255, alpha: 1)
        }
    }

    private var finished = false
    private var shared = ""
    private let badge = UIView()
    private let status = UILabel()
    private let detail = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let icon = UIImageView()
    private let open = UIButton(type: .system)
    private let done = UIButton(type: .system)
    private let buttons = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Self.page
        view.tintColor = Self.mint
        layOut()
        // Straight away, not once the sheet has slid in: most links are saved by the time it stops moving.
        collectShared { [weak self] text in
            guard let self = self else { return }
            guard !text.isEmpty else {
                self.showProblem(title: "Nothing to save", detail: "Share a link to a reel, video, article or place.")
                return
            }
            self.shared = text
            self.save(text)
        }
    }

    private func layOut() {
        badge.backgroundColor = Self.mint.withAlphaComponent(0.12)
        badge.layer.cornerRadius = 42
        spinner.color = Self.mint
        spinner.startAnimating()
        icon.contentMode = .center
        icon.isHidden = true
        icon.isAccessibilityElement = false
        for v in [spinner, icon] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            badge.addSubview(v)
            v.centerXAnchor.constraint(equalTo: badge.centerXAnchor).isActive = true
            v.centerYAnchor.constraint(equalTo: badge.centerYAnchor).isActive = true
        }
        status.text = "Saving to Spotlist"
        status.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 22, weight: .bold))
        status.adjustsFontForContentSizeCategory = true
        status.textAlignment = .center
        status.numberOfLines = 0
        detail.font = .preferredFont(forTextStyle: .body)
        detail.adjustsFontForContentSizeCategory = true
        detail.textColor = .secondaryLabel
        detail.textAlignment = .center
        detail.numberOfLines = 0
        detail.isHidden = true
        style(open, "Open Spotlist", filled: true, action: #selector(openSpotlist))
        style(done, "OK", filled: false, action: #selector(finish))
        buttons.addArrangedSubview(open)
        buttons.addArrangedSubview(done)
        buttons.axis = .vertical
        buttons.spacing = 10
        buttons.isHidden = true
        let stack = UIStackView(arrangedSubviews: [badge, status, detail, buttons])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.setCustomSpacing(20, after: badge)
        stack.setCustomSpacing(28, after: detail)
        // Scrolls only when the largest text sizes need more room than there is.
        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = false
        for v in [stack, scroll] { v.translatesAutoresizingMaskIntoConstraints = false }
        scroll.addSubview(stack)
        view.addSubview(scroll)
        let content = scroll.contentLayoutGuide, frame = scroll.frameLayoutGuide
        let centred = stack.centerYAnchor.constraint(equalTo: content.centerYAnchor)
        let fits = content.heightAnchor.constraint(equalTo: frame.heightAnchor)
        fits.priority = .defaultLow
        let wide = stack.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -64)
        wide.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.widthAnchor.constraint(equalTo: frame.widthAnchor),
            content.heightAnchor.constraint(greaterThanOrEqualTo: frame.heightAnchor),
            fits, centred, wide,
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
            stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -24),
            badge.widthAnchor.constraint(equalToConstant: 84),
            badge.heightAnchor.constraint(equalToConstant: 84),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    private func style(_ b: UIButton, _ title: String, filled: Bool, action: Selector) {
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 16, weight: .semibold))
        b.titleLabel?.adjustsFontForContentSizeCategory = true
        b.titleLabel?.adjustsFontSizeToFitWidth = true
        b.setTitleColor(filled ? Self.onMint : Self.mint, for: .normal)
        b.backgroundColor = filled ? Self.mint : Self.mint.withAlphaComponent(0.12)
        b.layer.cornerRadius = 14
        b.layer.cornerCurve = .continuous
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        b.addTarget(self, action: action, for: .touchUpInside)
    }

    /// Where the extension sends links: the live server, from Info.plist (SpotlistServer). A build of the app that
    /// talks to another server still works: that server knows the key, this one doesn't, so every share hands off.
    static var server: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "SpotlistServer") as? String).flatMap(URL.init(string:))
    }

    /// The key it shares with the app. Its own settings hold the key from before they shared one, and stand in if the
    /// keychain can't be used: then the button hands the key to the app.
    static let shareKey: String = {
        let own = UserDefaults.standard.string(forKey: "share_key")
        if let key = ShareKey.readOrMake(seed: own) { return key }
        if let own = own, own.count >= 32 { return own }
        let key = ShareKey.random()
        UserDefaults.standard.set(key, forKey: "share_key")
        return key
    }()

    private func save(_ text: String) {
        guard let server = Self.server else { return showSignIn(text) }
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
                    self.showSignIn(text) // the server doesn't know this key: nobody is signed in
                case 400..<500 where code != 408:
                    self.showProblem(
                        title: "Couldn't save this",
                        detail: body?["detail"] as? String ?? "Spotlist couldn't save that link.")
                default: // offline, timed out, or the server is down: the app offers to save it next time it opens
                    Self.leaveOnClipboard(text)
                    self.showProblem(
                        title: "Not saved yet",
                        detail: "You seem to be offline. Share it again in a moment, or open Spotlist within the hour "
                            + "and it will offer to save this link.")
                }
            }
        }.resume()
    }

    private func showSaved(already: Bool) {
        guard !finished, buttons.isHidden else { return }
        status.text = already ? "Already in Spotlist" : "Saved to Spotlist"
        show("checkmark")
        badge.backgroundColor = Self.mint
        icon.tintColor = Self.onMint
        if !UIAccessibility.isReduceMotionEnabled {
            badge.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
            UIView.animate(
                withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0.8,
                options: [], animations: { self.badge.transform = .identity })
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        UIAccessibility.post(notification: .announcement, argument: status.text)
        // Long enough to see the tick, then back to whatever they were watching.
        DispatchQueue.main.asyncAfter(deadline: .now() + (UIAccessibility.isVoiceOverRunning ? 2.5 : 0.8)) {
            [weak self] in self?.finish()
        }
    }

    private func show(_ symbol: String) {
        spinner.stopAnimating()
        spinner.isHidden = true
        icon.image = UIImage(
            systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .bold))
        icon.tintColor = Self.mint
        icon.isHidden = false
    }

    /// Nobody is signed in to Spotlist on this phone. Say so here, and leave opening it to them.
    private func showSignIn(_ text: String) {
        Self.leaveOnClipboard(text)
        showProblem(
            title: "Sign in to Spotlist first",
            detail: "Open Spotlist once and it saves this link. After that you never have to leave the app you're in.",
            offerToOpen: true)
    }

    private func showProblem(title: String, detail text: String, offerToOpen: Bool = false) {
        guard !finished, buttons.isHidden, icon.isHidden else { return }
        show(offerToOpen ? "person.fill" : "exclamationmark")
        status.text = title
        detail.text = text
        detail.isHidden = false
        open.isHidden = !offerToOpen
        done.setTitle(offerToOpen ? "Not now" : "OK", for: .normal)
        buttons.isHidden = false
        UIAccessibility.post(notification: .screenChanged, argument: status)
    }

    /// The only way this opens Spotlist: someone tapped the button.
    @objc private func openSpotlist() {
        guard let url = Self.appURL(for: shared) else { return finish() }
        open.isEnabled = false
        let stuck = { [weak self] in
            guard let self = self, !self.finished else { return }
            self.detail.text = "Open Spotlist from your Home Screen, and it will offer to save this link."
            self.open.isHidden = true
        }
        let asked = openContainingApp(url) { [weak self] opened in
            DispatchQueue.main.async { opened ? self?.finish() : stuck() }
        }
        if !asked { return stuck() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: stuck) // iOS neither opened it nor answered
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
