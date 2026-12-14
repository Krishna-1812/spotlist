import UIKit
import UniformTypeIdentifiers

/// "Spotlist" in the iPhone share sheet.
///
/// A free Apple ID can't use App Groups, so the extension can't save anything itself. It hands the link over two
/// ways: it opens spotlist://share?text=... (an undocumented route Apple may close, so not relied on alone), and it
/// leaves the link on the clipboard under a private marker that expires in an hour. If Spotlist doesn't open, the
/// user opens it and it offers to save that link (ShareInbox in AppDelegate.swift, lib/share_inbox.dart).
@objc(ShareViewController)
class ShareViewController: UIViewController {
    static let pasteboardType = "app.spotlist.share"
    private var handled = false
    private var finished = false
    private let status = UILabel()
    private let detail = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let done = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let title = UILabel()
        title.text = "Spotlist"
        title.font = .systemFont(ofSize: 22, weight: .bold)
        title.textColor = UIColor(red: 0.071, green: 0.722, blue: 0.525, alpha: 1) // mint #12B886
        status.text = "Opening Spotlist…"
        status.font = .systemFont(ofSize: 17, weight: .semibold)
        detail.font = .systemFont(ofSize: 15)
        detail.textColor = .secondaryLabel
        detail.numberOfLines = 0
        detail.textAlignment = .center
        done.setTitle("Done", for: .normal)
        done.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        done.isHidden = true
        done.addTarget(self, action: #selector(finish), for: .touchUpInside)
        spinner.startAnimating()
        let stack = UIStackView(arrangedSubviews: [title, spinner, status, detail, done])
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
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !handled else { return }
        handled = true
        collectShared { [weak self] text in
            guard let self = self else { return }
            guard !text.isEmpty, let url = Self.appURL(for: text) else {
                self.showFallback(title: "Nothing to save", detail: "Share a link to a reel, video, article or place.")
                return
            }
            Self.leaveOnClipboard(text)
            let asked = self.openContainingApp(url) { [weak self] opened in
                DispatchQueue.main.async { opened ? self?.finish() : self?.showOpenSpotlist() }
            }
            if !asked { self.showOpenSpotlist() }
            // If iOS neither opens the app nor answers, don't leave a spinner up.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.showOpenSpotlist() }
        }
    }

    static func appURL(for text: String) -> URL? {
        var c = URLComponents()
        c.scheme = "spotlist"
        c.host = "share"
        c.queryItems = [URLQueryItem(name: "text", value: text)]
        return c.url
    }

    /// The link as plain text (so it can be pasted anywhere) plus a private marker the app can detect without
    /// reading the clipboard, so iOS shows no paste prompt until the user chooses to save it.
    static func leaveOnClipboard(_ text: String) {
        UIPasteboard.general.setItems(
            [[pasteboardType: Data(text.utf8), UTType.utf8PlainText.identifier: text]],
            options: [.expirationDate: Date().addingTimeInterval(3600)])
    }

    private func showOpenSpotlist() {
        showFallback(title: "Almost there", detail: "Open Spotlist to finish saving this link.")
    }

    private func showFallback(title: String, detail text: String) {
        guard !finished, done.isHidden else { return }
        spinner.stopAnimating()
        spinner.isHidden = true
        status.text = title
        detail.text = text
        done.isHidden = false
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
