import SwiftUI
import WebKit

// MARK: - 网页登录：内置 WKWebView 走 QQ 登录，登录完自动抓 cookie

/// 登录结果
struct LoginCapture {
    var uin: String = ""
    var skey: String = ""
    var openid: String = ""
    var accessToken: String = ""

    var isEmpty: Bool {
        uin.isEmpty && skey.isEmpty && openid.isEmpty && accessToken.isEmpty
    }

    /// 四项齐全才算完整
    var isComplete: Bool {
        !uin.isEmpty && !skey.isEmpty && !openid.isEmpty && !accessToken.isEmpty
    }

    var summary: String {
        var parts: [String] = []
        if !uin.isEmpty { parts.append("uin") }
        if !skey.isEmpty { parts.append("skey") }
        if !openid.isEmpty { parts.append("openid") }
        if !accessToken.isEmpty { parts.append("access_token") }
        return parts.isEmpty ? "无" : parts.joined(separator: "、")
    }
}

final class LoginWebModel: ObservableObject {
    @Published var status: String = "正在打开道聚城…"
    @Published var captured = LoginCapture()
    @Published var done = false

    /// 已捕获的 cookie 数量，用于 UI 提示
    @Published var cookieCount = 0

    weak var webView: WKWebView?

    /// 起始页：道聚城商城，未登录时会引导登录
    static let startURL = "https://daoju.qq.com/mall/"
}

struct LoginWebView: UIViewRepresentable {
    @ObservedObject var model: LoginWebModel

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()

        // 允许内联播放，避免某些页面白屏
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.customUserAgent = Self.mobileUA

        model.webView = webView
        webView.load(URLRequest(url: URL(string: LoginWebModel.startURL)!))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_1 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.1 Mobile/15E148 Safari/604.1"

    final class Coordinator: NSObject, WKNavigationDelegate {
        let model: LoginWebModel

        init(model: LoginWebModel) {
            self.model = model
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            model.status = "页面已加载，请在下方用 QQ 登录"
            harvest(from: webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            model.status = "加载失败：\(error.localizedDescription)"
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            // 常见于用户中途取消跳转，不视为致命错误
            model.status = "跳转中断：\(error.localizedDescription)"
        }

        /// 每次导航结束都扫一遍 cookie，登录成功后自然就能拿到
        private func harvest(from webView: WKWebView) {
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                var cap = LoginCapture()
                for c in cookies {
                    switch c.name {
                    case "uin":
                        // 道聚城的 uin 可能带前缀 o，统一规范化
                        let v = c.value
                        cap.uin = v.hasPrefix("o") ? v : (v.isEmpty ? v : "o\(v)")
                    case "skey":
                        if !c.value.isEmpty { cap.skey = c.value }
                    case "openid":
                        if !c.value.isEmpty { cap.openid = c.value }
                    case "access_token":
                        if !c.value.isEmpty { cap.accessToken = c.value }
                    default:
                        break
                    }
                }

                DispatchQueue.main.async {
                    self.model.cookieCount = cookies.count
                    self.model.captured = cap

                    if cap.isComplete {
                        self.model.status = "登录成功，已获取全部凭据"
                        self.model.done = true
                    } else if !cap.isEmpty {
                        self.model.status = "已获取：\(cap.summary)，继续登录以补齐其余项"
                    }
                }
            }
        }
    }
}

// MARK: - 登录页容器

struct LoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = LoginWebModel()
    let onDone: (LoginCapture) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 状态条
                HStack(spacing: 8) {
                    if model.done {
                        Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                    } else {
                        ProgressView().scaleEffect(0.7)
                    }
                    Text(model.status)
                        .font(.caption)
                        .foregroundColor(model.done ? .green : .secondary)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.06))

                LoginWebView(model: model)
                    .ignoresSafeArea(edges: .bottom)

                // 底部操作条
                HStack(spacing: 12) {
                    Button {
                        model.webView?.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(!(model.webView?.canGoBack ?? false))

                    Button {
                        model.webView?.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }

                    Spacer()

                    if model.captured.isEmpty {
                        Text("尚未捕获凭据")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    } else {
                        Text("已捕获：\(model.captured.summary)")
                            .font(.caption2)
                            .foregroundColor(model.done ? .green : .orange)
                            .lineLimit(1)
                    }

                    Spacer()

                    Button {
                        onDone(model.captured)
                        dismiss()
                    } label: {
                        Text(model.done ? "填入" : "用已捕获的")
                            .fontWeight(.semibold)
                    }
                    .disabled(model.captured.isEmpty)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.regularMaterial)
            }
            .navigationTitle("QQ 登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
