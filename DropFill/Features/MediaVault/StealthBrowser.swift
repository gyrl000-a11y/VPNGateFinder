import Network
import SwiftUI
import WebKit

/// 앱에 들어 있는 광고·추적·팝업 차단 규칙(Resources/adblock_rules.json) + 사용자 차단 도메인
enum AdBlockRuleLoader {
    static let identifier = "dropfill.adblock"
    private static let customKey = "adblockCustomDomains"

    static var customDomains: [String] {
        get { UserDefaults.standard.stringArray(forKey: customKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: customKey) }
    }

    static func bundledJSON() -> String? {
        guard let u = Bundle.main.url(forResource: "adblock_rules", withExtension: "json") else { return nil }
        return try? String(contentsOf: u, encoding: .utf8)
    }

    /// 도메인 하나 → 하위 도메인까지 막는 규칙 (WebKit 규칙은 | 를 지원하지 않아 도메인마다 한 개)
    static func rule(forDomain raw: String) -> [String: Any]? {
        let d = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
            .split(separator: "/").first.map(String.init) ?? ""
        guard !d.isEmpty, d.range(of: "^[a-z0-9.-]+$", options: .regularExpression) != nil else { return nil }
        let escaped = d.replacingOccurrences(of: ".", with: "\\.")
        return ["trigger": ["url-filter": "^https?://([a-z0-9-]+\\.)*\(escaped)[:/]"], "action": ["type": "block"]]
    }

    static func combinedJSON() -> String {
        var rules: [Any] = []
        if let s = bundledJSON(), let d = s.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: d) as? [Any] { rules = arr }
        rules += customDomains.compactMap(rule(forDomain:))
        let data = (try? JSONSerialization.data(withJSONObject: rules)) ?? Data("[]".utf8)
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    static func load() async -> WKContentRuleList? {
        try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: identifier, encodedContentRuleList: combinedJSON())
    }
}

/// 브라우저 프록시 설정 (iOS 17+ WKWebsiteDataStore.proxyConfigurations)
struct BrowserProxy: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable { case off, socks5, http }
    var kind: Kind = .off
    var host = ""
    var port = 1080

    private static let key = "browserProxy"
    static var saved: BrowserProxy {
        get {
            guard let d = UserDefaults.standard.data(forKey: key),
                  let v = try? JSONDecoder().decode(BrowserProxy.self, from: d) else { return BrowserProxy() }
            return v
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    var configuration: ProxyConfiguration? {
        guard kind != .off, !host.isEmpty, (1...65535).contains(port),
              let p = NWEndpoint.Port(rawValue: UInt16(port)) else { return nil }
        let ep = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: p)
        return kind == .socks5 ? ProxyConfiguration(socksv5Proxy: ep) : ProxyConfiguration(httpCONNECTProxy: ep)
    }
}

/// 사파리·드랍필 브라우저와 완전히 분리된 비영구 브라우저 세션.
/// 광고·팝업·외부 앱 강제 이동을 막고, 페이지의 영상 주소를 찾아 보관함에 저장할 수 있게 한다.
@MainActor
final class StealthBrowserModel: NSObject, ObservableObject {
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isLoading = false
    @Published var progress = 0.0
    @Published var title = ""
    @Published var urlText = ""
    @Published var detected: [DetectedMedia] = []
    @Published var blockedPopups = 0
    @Published var toast: String?

    private(set) var webView: WKWebView
    private var observers: [NSKeyValueObservation] = []
    let site: BookmarkSite?

    init(site: BookmarkSite?) {
        self.site = site
        webView = Self.makeWebView(userAgent: site?.customUserAgent)
        super.init()
        attach()
    }

    private static func makeWebView(userAgent: String?) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        let store = WKWebsiteDataStore.nonPersistent()
        if let p = BrowserProxy.saved.configuration { store.proxyConfigurations = [p] }
        cfg.websiteDataStore = store
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = false
        cfg.userContentController.addUserScript(WKUserScript(source: mediaProbeJS, injectionTime: .atDocumentStart,
                                                             forMainFrameOnly: false, in: .page))
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.allowsBackForwardNavigationGestures = true
        if let ua = userAgent, !ua.isEmpty { wv.customUserAgent = ua }
        wv.isInspectable = false
        return wv
    }

    private func attach() {
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.configuration.userContentController.add(WeakHandler(self), contentWorld: .page, name: "dfMedia")
        observers = [
            webView.observe(\.canGoBack) { [weak self] w, _ in Task { @MainActor in self?.canGoBack = w.canGoBack } },
            webView.observe(\.canGoForward) { [weak self] w, _ in Task { @MainActor in self?.canGoForward = w.canGoForward } },
            webView.observe(\.isLoading) { [weak self] w, _ in Task { @MainActor in self?.isLoading = w.isLoading } },
            webView.observe(\.estimatedProgress) { [weak self] w, _ in Task { @MainActor in self?.progress = w.estimatedProgress } },
            webView.observe(\.title) { [weak self] w, _ in Task { @MainActor in self?.title = w.title ?? "" } },
            webView.observe(\.url) { [weak self] w, _ in Task { @MainActor in self?.urlText = w.url?.absoluteString ?? "" } },
        ]
        Task {
            if let rules = await AdBlockRuleLoader.load() {
                webView.configuration.userContentController.add(rules)
            }
        }
    }

    func load(_ url: URL) {
        detected = []
        webView.load(URLRequest(url: url))
    }

    func go(_ text: String) {
        if let u = SiteURL.normalize(text) { load(u) }
    }

    /// 세션 완전 소거: 쿠키·캐시·기록을 모두 버리고 새 세션으로
    func burn() {
        let old = webView
        old.stopLoading()
        old.configuration.websiteDataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                      modifiedSince: .distantPast) {}
        webView = Self.makeWebView(userAgent: site?.customUserAgent)
        observers = []
        attach()
        detected = []
        blockedPopups = 0
        title = ""
        urlText = ""
        objectWillChange.send()
        flash("세션을 지웠어요")
    }

    func flash(_ t: String) {
        toast = t
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if toast == t { toast = nil }
        }
    }

    func cookies() async -> [HTTPCookie] {
        await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
    }

    fileprivate func received(_ body: Any) {
        guard let d = body as? [String: Any], let list = d["urls"] as? [String] else { return }
        var seen = Set(detected.map(\.id))
        for s in list {
            guard let u = URL(string: s, relativeTo: webView.url)?.absoluteURL, !seen.contains(u.absoluteString) else { continue }
            let lower = u.absoluteString.lowercased()
            let kind: DetectedMedia.Kind
            if u.scheme == "blob" { kind = .blob }
            else if lower.contains(".m3u8") { kind = .hls }
            else if lower.contains(".mp4") || lower.contains(".m4v") || lower.contains(".mov") || lower.contains(".webm") { kind = .mp4 }
            else { kind = .mp4 }
            detected.append(DetectedMedia(url: u, kind: kind, pageTitle: title))
            seen.insert(u.absoluteString)
        }
    }

    /// <video>·<source>·fetch/XHR에서 영상 주소를 찾아 앱에 알림
    static let mediaProbeJS = """
    (function(){
      if (window.__dfMedia) return; window.__dfMedia = true;
      var sent = {};
      function post(list){
        var out = [];
        list.forEach(function(u){ if (u && !sent[u]) { sent[u] = 1; out.push(u); } });
        if (out.length) try { window.webkit.messageHandlers.dfMedia.postMessage({urls: out}); } catch(e) {}
      }
      function isMedia(u){ return /\\.(m3u8|mp4|m4v|mov|webm)(\\?|#|$)/i.test(u); }
      function scan(){
        var list = [];
        document.querySelectorAll('video, video source, source[type^="video"]').forEach(function(v){
          [v.currentSrc, v.src, v.getAttribute && v.getAttribute('src')].forEach(function(s){ if (s) list.push(String(s)); });
        });
        post(list);
      }
      var of = window.fetch;
      if (of) window.fetch = function(i, o){
        try { var u = (typeof i === 'string') ? i : (i && i.url); if (u && isMedia(u)) post([new URL(u, location.href).href]); } catch(e) {}
        return of.apply(this, arguments);
      };
      var oo = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(m, u){
        try { if (u && isMedia(String(u))) post([new URL(String(u), location.href).href]); } catch(e) {}
        return oo.apply(this, arguments);
      };
      document.addEventListener('play', scan, true);
      document.addEventListener('loadedmetadata', scan, true);
      new MutationObserver(function(){ scan(); }).observe(document.documentElement, {childList: true, subtree: true});
      setInterval(scan, 3000);
    })();
    """
}

/// 스크립트 메시지 핸들러가 모델을 붙잡아 두지 않게
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: StealthBrowserModel?
    init(_ t: StealthBrowserModel) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        Task { @MainActor in self.target?.received(body) }
    }
}

extension StealthBrowserModel: WKNavigationDelegate, WKUIDelegate {
    /// http/https/about/blob/data 외의 주소(다른 앱 강제 실행)는 막음
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let scheme = action.request.url?.scheme?.lowercased() ?? ""
        if ["http", "https", "about", "blob", "data"].contains(scheme) { return .allow }
        blockedPopups += 1
        flash("다른 앱으로 이동을 막았어요")
        return .cancel
    }

    /// 새 창(window.open, target=_blank): 사용자가 누른 링크만 같은 화면에서 열고 나머지는 차단
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.navigationType == .linkActivated, let u = action.request.url {
            webView.load(URLRequest(url: u))
        } else {
            blockedPopups += 1
            flash("팝업을 막았어요")
        }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        detected = []
    }
}

/// 비영구 브라우저 화면
struct StealthBrowserView: View {
    @StateObject private var m: StealthBrowserModel
    @ObservedObject private var vpn = VPNStatusMonitor.shared
    @ObservedObject private var downloader = VaultDownloader.shared
    @Environment(\.scenePhase) private var phase
    @State private var held: URL?
    @State private var showMedia = false
    @State private var editingAddress = false
    @State private var address = ""
    private let start: URL?

    init(site: BookmarkSite?, url: URL?) {
        _m = StateObject(wrappedValue: StealthBrowserModel(site: site))
        start = url
    }

    var body: some View {
        WebContainer(view: m.webView)
            .id(ObjectIdentifier(m.webView))
            .overlay(alignment: .top) {
                if m.isLoading {
                    ProgressView(value: m.progress).progressViewStyle(.linear).tint(.accentColor)
                }
            }
            .overlay {
                if let h = held { vpnGate(h) }
            }
            .overlay(alignment: .top) {
                if let t = m.toast {
                    Text(t).font(.footnote.weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.top, 10)
                        .transition(.opacity)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { toolbar }
            .navigationTitle(m.title.isEmpty ? (m.site?.title ?? "브라우저") : m.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) { m.burn(); if let s = start { m.load(s) } } label: {
                        Image(systemName: "flame")
                    }
                    .accessibilityLabel("세션 완전 소거")
                }
            }
            .sheet(isPresented: $showMedia) { MediaSaveSheet(model: m) }
            .alert("주소 열기", isPresented: $editingAddress) {
                TextField("example.com", text: $address)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                Button("취소", role: .cancel) {}
                Button("열기") { m.go(address) }
            }
            .animation(.snappy, value: m.detected.count)
            .animation(.snappy, value: m.toast)
            .onAppear { open() }
            .onChange(of: phase) { _, p in
                // VPN 앱을 켜고 돌아왔을 때 연결됐으면 미뤄 둔 사이트를 자동으로 연다
                if p == .active {
                    vpn.refresh()
                    if let h = held, vpn.isOn { held = nil; m.load(h) }
                }
            }
    }

    private func open() {
        guard let s = start, m.urlText.isEmpty else { return }
        m.site?.lastVisitedAt = Date()
        if m.site?.requiresVPN == true && !vpn.isOn { held = s } else { m.load(s) }
    }

    private func vpnGate(_ url: URL) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "network.slash").font(.system(size: 34)).foregroundStyle(.secondary)
            Text("우회 미연결 상태").font(.title3.weight(.semibold))
            Text("이 사이트는 VPN을 켠 뒤 열도록 설정돼 있어요. VPN을 켜고 돌아오면 자동으로 열려요.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            GlassEffectContainer(spacing: 10) {
                VStack(spacing: 10) {
                    Button {
                        vpn.launchVPN()
                    } label: {
                        Label("무료 VPN 켜기", systemImage: "lock.shield").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(VPNStatusMonitor.launchURL(from: vpn.launchURLString) == nil)
                    Button { held = nil; m.load(url) } label: {
                        Text("그냥 열기").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                }
                .controlSize(.large)
            }
            if VPNStatusMonitor.launchURL(from: vpn.launchURLString) == nil {
                Text("개인 탭 → 사이트 → 설정에서 VPN 켜기 단축어나 앱 주소를 정하면 버튼이 켜져요.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }

    private var toolbar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    navButton("chevron.left", "뒤로", enabled: m.canGoBack) { m.webView.goBack() }
                    navButton("chevron.right", "앞으로", enabled: m.canGoForward) { m.webView.goForward() }
                    navButton(m.isLoading ? "xmark" : "arrow.clockwise", "새로고침") {
                        if m.isLoading { m.webView.stopLoading() } else { m.webView.reload() }
                    }
                    navButton("character.cursor.ibeam", "주소 입력") { address = m.urlText; editingAddress = true }
                }
                .padding(.horizontal, 4)
                .frame(height: 48)
                .glassEffect(.regular.interactive(), in: .capsule)

                if !m.detected.isEmpty {
                    Button { showMedia = true } label: {
                        Label("로컬 저장", systemImage: "arrow.down.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(height: 48)
                    }
                    .glassEffect(.regular.tint(.accentColor).interactive(), in: .capsule)
                    .foregroundStyle(.white)
                    .transition(.scale.combined(with: .opacity))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func navButton(_ icon: String, _ label: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 17, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.5))
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

/// 찾은 영상 목록 → 보관함에 저장
private struct MediaSaveSheet: View {
    @ObservedObject var model: StealthBrowserModel
    @ObservedObject private var downloader = VaultDownloader.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.detected) { d in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(d.url.lastPathComponent.isEmpty ? d.url.host ?? "영상" : d.url.lastPathComponent)
                                    .lineLimit(1)
                                Text(d.kind == .hls ? "HLS 스트림" : d.kind == .blob ? "스트리밍(MSE) · 저장 불가" : "MP4 파일")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("저장") {
                                Task {
                                    let c = await model.cookies()
                                    downloader.download(d, cookies: c, userAgent: model.webView.customUserAgent,
                                                        referer: model.webView.url)
                                    model.flash("보관함에 저장 중")
                                    dismiss()
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(!d.canSave)
                        }
                    }
                } footer: {
                    Text("저장한 영상은 앱 안 보관함에만 들어가요(사진첩·iCloud 백업 제외). 저작권이 있는 영상은 본인이 저장할 권한이 있는 것만 저장하세요. DRM이 걸린 영상은 저장되지 않아요.")
                }
            }
            .navigationTitle("페이지의 영상")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
