#if os(iOS)
import SwiftUI
import UIKit
import WebKit

/// In-app mobile web login for Bilibili (supports SMS code & password directly on iPhone).
/// Watches WKHTTPCookieStore for SESSDATA and injects cookies into CookieJar.shared.
struct BiliWebLoginView: UIViewRepresentable {
    let onSuccess: () -> Void
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(onSuccess: onSuccess, isLoading: $isLoading)
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.allowsInlineMediaPlayback = true
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        context.coordinator.attach(web)
        if let url = URL(string: "https://passport.bilibili.com/h5-app/passport/login") {
            web.load(URLRequest(url: url))
        }
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        let onSuccess: () -> Void
        @Binding var isLoading: Bool
        private weak var webView: WKWebView?
        private var pollTimer: Timer?
        private var completed = false

        init(onSuccess: @escaping () -> Void, isLoading: Binding<Bool>) {
            self.onSuccess = onSuccess
            self._isLoading = isLoading
        }

        func attach(_ web: WKWebView) {
            self.webView = web
            pollTimer?.invalidate()
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.checkCookies() }
            }
        }

        func stop() {
            pollTimer?.invalidate()
            pollTimer = nil
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            isLoading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading = false
            checkCookies()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            isLoading = false
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // Prevent Bilibili's "Open in Bilibili App" universal link / custom scheme redirect from hijacking web login.
            if let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme != "http" && scheme != "https" && scheme != "about" {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        private func checkCookies() {
            guard !completed, let store = webView?.configuration.websiteDataStore.httpCookieStore else { return }
            store.getAllCookies { [weak self] cookies in
                Task { @MainActor in
                    guard let self, !self.completed else { return }
                    var collected: [String: String] = [:]
                    let wanted: Set<String> = [
                        "SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5",
                        "sid", "buvid3", "buvid4", "b_nut"
                    ]
                    for ck in cookies where ck.domain.contains("bilibili.com") {
                        if wanted.contains(ck.name), !ck.value.isEmpty {
                            collected[ck.name] = ck.value
                        }
                    }
                    if let sess = collected["SESSDATA"], !sess.isEmpty, collected["bili_jct"] != nil {
                        self.completed = true
                        self.stop()
                        CookieJar.shared.set(collected)
                        self.onSuccess()
                    }
                }
            }
        }
    }
}

/// Renders a crisp high-contrast padded QR image and saves it to the iOS Photo Library.
@MainActor final class QRPhotoSaver: NSObject {
    static let shared = QRPhotoSaver()
    private var completion: ((Result<Void, Error>) -> Void)?

    func save(qrImage: UIImage, completion: @escaping (Result<Void, Error>) -> Void) {
        let size = CGSize(width: 600, height: 600)
        let renderer = UIGraphicsImageRenderer(size: size)
        let padded = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.cgContext.interpolationQuality = .none
            qrImage.draw(in: CGRect(x: 60, y: 60, width: 480, height: 480))
        }
        self.completion = completion
        UIImageWriteToSavedPhotosAlbum(padded, self, #selector(handleSave(_:didFinishSavingWithError:contextInfo:)), nil)
    }

    @objc private func handleSave(_ image: UIImage, didFinishSavingWithError error: Error?, contextInfo: UnsafeRawPointer?) {
        let cb = completion
        completion = nil
        if let error {
            cb?(.failure(error))
        } else {
            cb?(.success(()))
        }
    }

    static func openBilibiliApp() -> Bool {
        guard let url = URL(string: "bilibili://") else { return false }
        if UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
            return true
        }
        return false
    }
}
#endif
