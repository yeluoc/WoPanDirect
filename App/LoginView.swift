import SwiftUI
import WebKit

/// 用 WKWebView 打开联通云盘登录页，登录后从 localStorage 里取出 token 与 clientId。
/// 这样不需要在 App 里自己实现短信登录，也不用把密码交给 App。
struct LoginView: UIViewRepresentable {

    let onToken: (String, String?) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        if let url = URL(string: "https://pan.wo.cn/login") {
            webView.load(URLRequest(url: url))
        }
        context.coordinator.startPolling(webView)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let parent: LoginView
        private var timer: Timer?
        private var done = false

        init(_ parent: LoginView) { self.parent = parent }

        func startPolling(_ webView: WKWebView) {
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self, weak webView] _ in
                guard let self, let webView, !self.done else { return }
                let js = """
                (function(){
                  var t = localStorage.getItem('token') || localStorage.getItem('accessToken') || sessionStorage.getItem('token');
                  var c = localStorage.getItem('clientId') || sessionStorage.getItem('clientId');
                  return JSON.stringify({token: t || '', clientId: c || ''});
                })()
                """
                webView.evaluateJavaScript(js) { result, _ in
                    guard let json = result as? String,
                          let data = json.data(using: .utf8),
                          let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
                    let token = (dict["token"] as? String) ?? ""
                    let clientId = (dict["clientId"] as? String) ?? ""
                    guard !token.isEmpty else { return }
                    self.done = true
                    self.timer?.invalidate()
                    self.parent.onToken(token, clientId.isEmpty ? nil : clientId)
                }
            }
        }

        deinit { timer?.invalidate() }
    }
}