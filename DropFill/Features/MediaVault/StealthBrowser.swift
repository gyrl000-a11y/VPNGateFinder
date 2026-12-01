import AVFoundation
import Network
import Observation
import SwiftData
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

/// 브라우저 프록시 설정 (WKWebsiteDataStore.proxyConfigurations)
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

/// 주소창 입력 → 이동할 주소 (주소 모양이면 바로 이동, 아니면 Google 검색)
enum AddressInput {
    static let home = URL(string: "https://www.google.com")!

    static func resolve(_ raw: String) -> URL? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let looksLikeURL = t.lowercased().hasPrefix("http") || (t.contains(".") && !t.contains(" "))
        if looksLikeURL, let u = SiteURL.normalize(t) { return u }
        var c = URLComponents(string: "https://www.google.com/search")
        c?.queryItems = [URLQueryItem(name: "q", value: t)]
        return c?.url
    }
}

/// 사파리·드랍필 브라우저와 완전히 분리된 비영구 브라우저 세션.
/// 광고·팝업·외부 앱 강제 이동을 막고, 영상 주소를 4중으로 찾아 보관함에 저장한다.
/// @Observable(화면 갱신) + ObservableObject(@StateObject로 웹뷰를 한 번만 만들기)
@MainActor
@Observable
final class StealthBrowserModel: NSObject, ObservableObject {
    var canGoBack = false
    var canGoForward = false
    var isLoading = false
    var progress = 0.0
    var title = ""
    var urlText = ""
    var detected: [DetectedMedia] = []
    var blockedPopups = 0
    var toast: String?
    /// 아래로 스크롤하면 주소창을 작은 버튼으로
    var compact = false
    var adblockOn = false
    /// 탭 전환 화면에 보일 마지막 모습
    var snapshot: UIImage?
    let id = UUID()
    /// 되살린 탭: 처음 볼 때 불러올 주소
    @ObservationIgnored var pendingURL: URL?
    /// 링크를 새 탭으로 (주소, 바로 그 탭으로 갈지)
    @ObservationIgnored var onOpenInNewTab: ((URL, Bool) -> Void)?
    @ObservationIgnored var onNavigated: (() -> Void)?

    /// 세션을 지우면 새 웹뷰로 바뀌므로 추적함
    private(set) var webView: WKWebView
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private var lastOffset: CGFloat = 0
    /// 영상 주소 → 찾은 프레임 (4단계 추출을 그 프레임 안에서 실행)
    @ObservationIgnored private var frames: [String: WKFrameInfo] = [:]
    /// 4단계 스트림 받는 중인 파일
    @ObservationIgnored private var streams: [String: (handle: FileHandle, bytes: Int64, progress: (Int64) -> Void)] = [:]
    let site: BookmarkSite?

    init(site: BookmarkSite?) {
        self.site = site
        webView = Self.makeWebView(userAgent: site?.customUserAgent)
        super.init()
        attach()
    }

    private static func makeWebView(userAgent: String?) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        // 앱을 닫아도 쿠키·캐시·로그인이 남는 브라우저 전용 저장소 (Supreme·Palace·사파리와는 분리)
        cfg.websiteDataStore = BrowserTabs.dataStore
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        // 화면 속 화면·잠금 화면 '지금 재생 중'으로 영상이 새어 나가지 않게
        cfg.allowsPictureInPictureMediaPlayback = false
        cfg.allowsAirPlayForMediaPlayback = false
        cfg.userContentController.addUserScript(WKUserScript(source: MediaPrivacy.mediaSessionBlocker, injectionTime: .atDocumentStart,
                                                             forMainFrameOnly: false, in: .page))
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = false
        // 감지 1: 모든 프레임(iframe 포함)에 문서 시작 때 후킹
        cfg.userContentController.addUserScript(WKUserScript(source: MediaSniffer.script, injectionTime: .atDocumentStart,
                                                             forMainFrameOnly: false, in: .page))
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.allowsBackForwardNavigationGestures = true
        // 시계·배터리 줄 아래에서 시작하고, 스크롤하면 그 밑까지 씀 (사파리처럼)
        wv.scrollView.contentInsetAdjustmentBehavior = .always
        if let ua = userAgent, !ua.isEmpty { wv.customUserAgent = ua }
        wv.isInspectable = false
        return wv
    }

    private func attach() {
        webView.navigationDelegate = self
        webView.uiDelegate = self
        let ucc = webView.configuration.userContentController
        ucc.add(WeakHandler(self), contentWorld: .page, name: MediaSniffer.handlerName)
        for world in [WKContentWorld.defaultClient, .page] {
            ucc.addScriptMessageHandler(WeakReplyHandler(self), contentWorld: world, name: "dfChunk")
        }
        observers = [
            webView.observe(\.canGoBack) { [weak self] w, _ in Task { @MainActor in self?.canGoBack = w.canGoBack } },
            webView.observe(\.canGoForward) { [weak self] w, _ in Task { @MainActor in self?.canGoForward = w.canGoForward } },
            webView.observe(\.isLoading) { [weak self] w, _ in Task { @MainActor in self?.isLoading = w.isLoading } },
            webView.observe(\.estimatedProgress) { [weak self] w, _ in Task { @MainActor in self?.progress = w.estimatedProgress } },
            webView.observe(\.title) { [weak self] w, _ in Task { @MainActor in self?.title = w.title ?? "" } },
            webView.observe(\.url) { [weak self] w, _ in Task { @MainActor in self?.urlText = w.url?.absoluteString ?? "" } },
            webView.scrollView.observe(\.contentOffset) { [weak self] sv, _ in
                let y = sv.contentOffset.y
                MainActor.assumeIsolated { self?.scrolled(to: y) }
            },
        ]
        Task {
            if let rules = await AdBlockRuleLoader.load() {
                webView.configuration.userContentController.add(rules)
                adblockOn = true
            }
        }
    }

    /// 손으로 아래로 넘길 때만 주소창을 접고, 위로 넘기거나 맨 위면 펼침
    private func scrolled(to y: CGFloat) {
        let dy = y - lastOffset
        lastOffset = y
        if y < 30 { if compact { compact = false }; return }
        let sv = webView.scrollView
        guard sv.isDragging || sv.isDecelerating else { return }
        if dy > 6 && !compact { compact = true } else if dy < -12 && compact { compact = false }
    }

    var host: String { webView.url?.host ?? (urlText.isEmpty ? "" : URL(string: urlText)?.host ?? "") }

    func load(_ url: URL) {
        pendingURL = nil
        detected = []
        frames = [:]
        webView.load(URLRequest(url: url))
    }

    func loadPendingIfNeeded() {
        if let u = pendingURL, webView.url == nil { load(u) }
    }

    /// 탭 전환 화면용 작은 스냅샷
    func captureSnapshot() {
        let cfg = WKSnapshotConfiguration()
        cfg.snapshotWidth = 360
        webView.takeSnapshot(with: cfg) { [weak self] img, _ in
            Task { @MainActor in if let img { self?.snapshot = img } }
        }
    }

    /// 아래 막대에 가려지는 만큼 페이지 끝을 더 스크롤할 수 있게
    func setBottomInset(_ h: CGFloat) {
        let sv = webView.scrollView
        guard abs(sv.contentInset.bottom - h) > 0.5 else { return }
        sv.contentInset.bottom = h
        sv.verticalScrollIndicatorInsets.bottom = h
    }

    func go(_ text: String) {
        if let u = AddressInput.resolve(text) { load(u) }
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
        frames = [:]
        blockedPopups = 0
        title = ""
        urlText = ""
        flash("세션을 지웠어요")
    }

    func flash(_ t: String) {
        toast = t
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            if toast == t { toast = nil }
        }
    }

    func cookies() async -> [HTTPCookie] {
        await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
    }

    /// 지금 브라우저 세션과 똑같은 Referer·Origin·User-Agent
    func sessionHeaders() async -> [String: String] {
        var h: [String: String] = [:]
        if let page = webView.url {
            h["Referer"] = page.absoluteString
            if let s = page.scheme, let host = page.host {
                h["Origin"] = page.port.map { "\(s)://\(host):\($0)" } ?? "\(s)://\(host)"
            }
        }
        if let ua = webView.customUserAgent, !ua.isEmpty {
            h["User-Agent"] = ua
        } else if let ua = try? await webView.evaluateJavaScript("navigator.userAgent") as? String {
            h["User-Agent"] = ua
        }
        return h
    }

    func frame(for m: DetectedMedia) -> WKFrameInfo? { frames[m.id] }

    /// 감지 3: 다운로드 버튼을 누르면 모든 프레임 + Shadow DOM을 다시 검색
    func rescan() {
        webView.evaluateJavaScript("window.__dfRescan && window.__dfRescan()", completionHandler: nil)
    }

    fileprivate func received(_ body: Any, frame: WKFrameInfo) {
        guard let d = body as? [String: Any], let items = d["items"] as? [[String: Any]] else { return }
        let pageTitle = (d["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? title
        for it in items {
            guard let s = it["u"] as? String, let u = URL(string: s) else { continue }
            let mime = it["m"] as? String ?? ""
            let w = it["w"] as? Int ?? 0, h = it["h"] as? Int ?? 0
            let source: DetectedMedia.Source = (it["s"] as? String) == "dom" ? .dom : .script
            add(DetectedMedia(url: u, kind: DetectedMedia.classify(u, mime: mime), pageTitle: pageTitle,
                              source: source, mime: mime, width: w, height: h,
                              poster: (it["p"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }), frame: frame)
        }
    }

    private func add(_ m: DetectedMedia, frame: WKFrameInfo?) {
        if let f = frame { frames[m.id] = f }
        if let i = detected.firstIndex(where: { $0.id == m.id }) {
            // 해상도를 나중에 알게 되면 갱신
            if m.width > 0 && detected[i].width == 0 { detected[i].width = m.width; detected[i].height = m.height }
            if detected[i].poster == nil, let p = m.poster { detected[i].poster = p }
            return
        }
        detected.insert(m, at: 0)   // 새로 찾은 영상이 위로
    }

    fileprivate func receivedChunk(_ body: Any) -> Bool {
        guard let d = body as? [String: Any], let job = d["job"] as? String, let b64 = d["data"] as? String,
              var s = streams[job], let data = Data(base64Encoded: b64) else { return false }
        do { try s.handle.write(contentsOf: data) } catch { return false }
        s.bytes += Int64(data.count)
        streams[job] = s
        s.progress(s.bytes)
        return true
    }
}

extension StealthBrowserModel: PageFetchBridge {
    /// 브라우저 세션으로 읽기. 격리된 스크립트 영역에서 먼저, 안 되면 페이지 영역에서 (blob: 주소용)
    private func call(_ body: String, args: [String: Any], frame: WKFrameInfo?) async throws -> [String: Any] {
        var lastError: Error = DownloadError.empty
        // 찾은 프레임 안에서 먼저, 그 프레임이 사라졌으면 메인 프레임에서
        let frameOptions: [WKFrameInfo?] = frame == nil ? [nil] : [frame, nil]
        for world in [WKContentWorld.defaultClient, .page] {
            for f in frameOptions {
                do {
                    let r = try await webView.callAsyncJavaScript(body, arguments: args, in: f, contentWorld: world)
                    if let d = r as? [String: Any] {
                        if d["ok"] as? Bool == true { return d }
                        lastError = DownloadError.http(d["status"] as? Int ?? 0)
                    }
                } catch {
                    lastError = DownloadError.other(error.localizedDescription)
                }
            }
        }
        throw lastError
    }

    func pageFetchSmall(_ url: URL, range: String?, frame: WKFrameInfo?) async throws -> Data {
        let d = try await call(MediaSniffer.fetchSmallFunction,
                               args: ["url": url.absoluteString, "range": range ?? ""], frame: frame)
        guard let b64 = d["data"] as? String, let data = Data(base64Encoded: b64) else { throw DownloadError.empty }
        return data
    }

    func pageStream(_ url: URL, frame: WKFrameInfo?, to file: URL, progress: @escaping (Int64) -> Void) async throws -> Int64 {
        try? FileManager.default.removeItem(at: file)
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        let job = UUID().uuidString
        streams[job] = (handle, 0, progress)
        defer {
            try? handle.close()
            streams[job] = nil
        }
        _ = try await call(MediaSniffer.streamFunction, args: ["url": url.absoluteString, "job": job], frame: frame)
        return streams[job]?.bytes ?? 0
    }
}

/// 스크립트 메시지 핸들러가 모델을 붙잡아 두지 않게
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: StealthBrowserModel?
    init(_ t: StealthBrowserModel) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        let frame = message.frameInfo
        MainActor.assumeIsolated { target?.received(body, frame: frame) }
    }
}

/// 4단계 조각 받기: 받았다고 답해야 JS가 다음 2MB를 보냄 (메모리가 쌓이지 않게)
private final class WeakReplyHandler: NSObject, WKScriptMessageHandlerWithReply {
    weak var target: StealthBrowserModel?
    init(_ t: StealthBrowserModel) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        let body = message.body
        MainActor.assumeIsolated {
            let ok = target?.receivedChunk(body) ?? false
            replyHandler(ok, ok ? nil : "write failed")
        }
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

    /// 감지 2: 응답 Content-Type이 영상·HLS면 후보에 추가
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let mime = response.response.mimeType?.lowercased() ?? ""
        if let u = response.response.url, mime.hasPrefix("video/") || mime.contains("mpegurl") {
            add(DetectedMedia(url: u, kind: DetectedMedia.classify(u, mime: mime), pageTitle: title,
                              source: .response, mime: mime), frame: nil)
            flash("영상을 찾았어요")
        }
        return .allow
    }

    /// 새 창(target=_blank): 사용자가 누른 링크는 앱 안 새 탭으로, 저절로 뜨는 팝업은 차단
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.navigationType == .linkActivated, let u = action.request.url {
            if let open = onOpenInNewTab { open(u, true) } else { webView.load(URLRequest(url: u)) }
        } else {
            blockedPopups += 1
            flash("팝업을 막았어요")
        }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        detected = []
        frames = [:]
    }

    /// 방문 기록 남기기 + 열린 탭 주소 저장
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let u = webView.url { BrowserHistory.shared.record(url: u, title: webView.title ?? "") }
        onNavigated?()
    }

    /// 링크를 길게 누르면: 사파리로 보내지 않고 앱 안에서 열기
    func webView(_ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
                 completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
        guard let url = elementInfo.linkURL else { completionHandler(nil); return }
        let config = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(title: url.host ?? "", children: [
                UIAction(title: "새 탭에서 열기", image: UIImage(systemName: "plus.square.on.square")) { _ in
                    self?.onOpenInNewTab?(url, true)
                },
                UIAction(title: "뒤에서 새 탭으로 열기", image: UIImage(systemName: "square.on.square")) { _ in
                    self?.onOpenInNewTab?(url, false)
                },
                UIAction(title: "이 탭에서 열기", image: UIImage(systemName: "arrow.right.square")) { _ in
                    self?.load(url)
                },
                UIAction(title: "링크 복사", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.url = url
                },
            ])
        }
        completionHandler(config)
    }
}

// MARK: - 화면

/// 스텔스 브라우저: 여러 탭 · 기본 Google · 아래 유리 주소창(스크롤하면 작은 버튼으로) · 방문 기록 · 즐겨찾기 · VPN
/// 위쪽 내비게이션 막대는 숨기고 웹을 화면 끝까지 쓴다.
struct StealthBrowserView: View {
    private let tabs = BrowserTabs.shared
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Query(sort: [SortDescriptor(\BookmarkSite.sortOrder), SortDescriptor(\BookmarkSite.title)]) private var sites: [BookmarkSite]
    private let vpn = VPNStatusMonitor.shared
    @Environment(\.scenePhase) private var phase
    @State private var held: URL?
    @State private var sheet: Sheet?
    @State private var address = ""
    @State private var confirmBurn = false
    /// ⋯ 더 보기 판 (시스템 Menu 대신 직접 그림)
    @State private var showMore = false
    @FocusState private var editing: Bool
    private let start: URL?
    private let startSite: BookmarkSite?

    enum Sheet: String, Identifiable { case media, favorites, vpn, tabs, history; var id: String { rawValue } }

    init(site: BookmarkSite? = nil, url: URL? = nil) {
        start = url
        startSite = site
    }

    var body: some View {
        Group {
            if let m = tabs.current {
                page(m)
            } else {
                Color.black.onAppear { tabs.open() }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .background(AppTheme.bgBase)
        .onAppear(perform: open)
        .sheet(item: $sheet) { s in
            if let m = tabs.current {
                switch s {
                case .media: MediaSaveSheet(model: m)
                case .favorites: FavoritesSheet(current: m.webView.url, title: m.title) { u in sheet = nil; m.load(u) }
                case .vpn: VPNServerPickerSheet(onProxyChange: { BrowserTabs.applyProxy(); m.webView.reload() })
                case .tabs: TabSwitcherSheet()
                case .history: HistorySheet { u in sheet = nil; m.load(u) }
                }
            }
        }
        .confirmationDialog("방문 기록·쿠키·캐시·열린 탭을 모두 지울까요?", isPresented: $confirmBurn, titleVisibility: .visible) {
            Button("모두 지우기", role: .destructive) { Task { await tabs.burnEverything() } }
        }
        // 저장 완료는 앱 안 안내만 (잠금 화면·알림 센터에는 아무것도 안 남김)
        .onChange(of: RobustMediaDownloader.shared.unseenFinished) { old, new in
            if new > old { tabs.current?.flash("보관함에 저장했어요") }
        }
        .onChange(of: phase) { _, p in
            // VPN 앱을 켜고 돌아왔을 때 연결됐으면 미뤄 둔 사이트를 자동으로 연다
            if p == .active {
                vpn.refresh()
                if let h = held, vpn.isOn { held = nil; tabs.current?.load(h) }
            }
            if p == .background { tabs.persist() }
        }
    }

    private func open() {
        if let s = start {
            startSite?.lastVisitedAt = Date()
            if startSite?.requiresVPN == true && !vpn.isOn { held = s; if tabs.current == nil { tabs.open() } }
            else { tabs.open(s, site: startSite) }
        } else if tabs.current == nil {
            tabs.open()
        } else {
            tabs.current?.loadPendingIfNeeded()
        }
    }

    private func page(_ m: StealthBrowserModel) -> some View {
        WebContainer(view: m.webView)
            .id(ObjectIdentifier(m.webView))
            .ignoresSafeArea(.container, edges: [.top, .bottom])
            .overlay(alignment: .top) { StatusBarShade() }
            .overlay(alignment: .top) {
                if m.isLoading {
                    ProgressView(value: m.progress).progressViewStyle(.linear).tint(AppTheme.neonGreen)
                }
            }
            .overlay {
                if let h = held { vpnGate(h, m) }
            }
            .overlay(alignment: .top) {
                if let t = m.toast {
                    Text(verbatim: t).font(.footnote.weight(.semibold)).foregroundStyle(AppTheme.textPrimary)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.top, 10)
                        .transition(.opacity)
                }
            }
            // ⋯ 판이 열려 있으면 웹을 살짝 어둡게 덮고, 아무 데나 누르면 닫힘
            .overlay {
                if showMore {
                    Color.black.opacity(0.35).ignoresSafeArea()
                        .contentShape(.rect)
                        .onTapGesture { showMore = false }
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    if showMore { morePanel(m).transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity)) }
                    if editing { quickAccess(m).transition(.move(edge: .bottom).combined(with: .opacity)) }
                    if m.compact && !editing { compactBar(m) } else { addressBar(m) }
                }
                .padding(.bottom, 6)
            }
            .animation(.snappy, value: m.detected.count)
            .animation(.snappy, value: m.toast)
            .animation(.snappy(duration: 0.22), value: m.compact)
            .animation(.snappy(duration: 0.22), value: editing)
            .animation(.snappy(duration: 0.2), value: showMore)
            .onChange(of: m.compact, initial: true) { _, c in
                m.setBottomInset(c ? 64 : 126)
                if c { showMore = false }
            }
            .onChange(of: editing) { _, on in if on { showMore = false } }
    }

    // MARK: 아래 유리 주소창

    /// 접힌 상태: 주소만 보이는 작은 유리 캡슐 (누르면 펼침)
    private func compactBar(_ m: StealthBrowserModel) -> some View {
        Button { m.compact = false } label: {
            HStack(spacing: 6) {
                Image(systemName: m.webView.url?.scheme == "https" ? "lock.fill" : "globe")
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(AppTheme.neonAmber)
                Text(verbatim: m.host.replacingOccurrences(of: "www.", with: ""))
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(AppTheme.textPrimary).lineLimit(1)
                if !m.detected.isEmpty {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(AppTheme.neonViolet)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel("주소창 펼치기")
        .transition(.scale.combined(with: .opacity))
    }

    private func addressBar(_ m: StealthBrowserModel) -> some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: m.webView.url?.scheme == "https" ? "lock.fill" : "globe")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(AppTheme.neonAmber)
                    addressField(m)
                    if editing {
                        Button("취소") { editing = false }.foregroundStyle(AppTheme.textSecondary)
                    } else {
                        if m.adblockOn {
                            Image(systemName: "shield.lefthalf.filled").font(.system(size: 13))
                                .foregroundStyle(AppTheme.neonGreen).accessibilityLabel("광고 차단 켜짐")
                        }
                        Button { if m.isLoading { m.webView.stopLoading() } else { m.webView.reload() } } label: {
                            Image(systemName: m.isLoading ? "xmark" : "arrow.clockwise").foregroundStyle(AppTheme.textSecondary)
                        }
                        .accessibilityLabel("새로고침")
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 46)
                .glassEffect(.regular.interactive(), in: .capsule)
                // ⋯ 판이 떠 있는 동안 주소칸이 터치를 가로채지 않게
                .allowsHitTesting(!showMore)

                if !editing {
                    HStack(spacing: 0) {
                        barButton("chevron.left", "뒤로", enabled: m.canGoBack) { m.webView.goBack() }
                        barButton("chevron.right", "앞으로", enabled: m.canGoForward) { m.webView.goForward() }
                        // 즐겨찾기 버튼 하나: 목록을 열고, 그 안 '지금 페이지'에서 추가·해제. 지금 페이지가 즐겨찾기면 별을 채움
                        let fav = bookmark(m)?.isFavorite == true
                        barButton(fav ? "star.fill" : "star", fav ? "즐겨찾기 (지금 페이지 추가됨)" : "즐겨찾기",
                                  color: AppTheme.neonAmber) { sheet = .favorites }
                        barButton(vpn.isOn ? "checkmark.shield.fill" : "shield", "VPN 목록",
                                  color: vpn.isOn ? AppTheme.neonGreen : AppTheme.textPrimary) { sheet = .vpn }
                        if !m.detected.isEmpty {
                            barButton("arrow.down.circle.fill", "영상 저장 \(m.detected.count)개", color: AppTheme.neonViolet) {
                                m.rescan()
                                sheet = .media
                            }
                        }
                        Button { showMore = false; m.captureSnapshot(); sheet = .tabs } label: {
                            Text(verbatim: "\(tabs.tabs.count)")
                                .font(.system(size: 13, weight: .bold).monospacedDigit())
                                .frame(width: 24, height: 22)
                                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(AppTheme.textPrimary, lineWidth: 1.6) }
                                .frame(maxWidth: .infinity, minHeight: 36)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(AppTheme.textPrimary)
                        .accessibilityLabel("탭 \(tabs.tabs.count)개")
                        Button { showMore.toggle() } label: {
                            Image(systemName: showMore ? "xmark.circle.fill" : "ellipsis.circle").font(.system(size: 18, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 36).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(AppTheme.textPrimary)
                        .accessibilityLabel(showMore ? "더 보기 닫기" : "더 보기")
                    }
                    .frame(height: 44)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
            }
        }
        .padding(.horizontal, 12)
    }

    /// 주소칸: 포커스가 없을 땐 현재 주소(비어 있으면 안내 문구) 글자 하나만, 누르면 입력칸으로 바뀜.
    /// 입력칸은 포커스를 받으려고 늘 자리에 있지만 포커스가 없으면 완전히 숨겨서, 안내 문구·입력값·주소가 겹쳐 그려지지 않음
    private func addressField(_ m: StealthBrowserModel) -> some View {
        ZStack(alignment: .leading) {
            TextField("", text: $address,
                      prompt: Text(verbatim: "검색 또는 주소 입력").foregroundStyle(AppTheme.textTertiary))
                .focused($editing)
                .keyboardType(.webSearch)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .foregroundStyle(AppTheme.textPrimary)
                .font(.system(size: 16, weight: .medium))
                .onSubmit { m.go(address); editing = false }
                .onChange(of: editing) { _, on in
                    // 포커스가 들어오면 지금 주소를 채워 둠 (주소 글자를 눌러 들어오면 이미 채워져 있음)
                    if on { if address.isEmpty { address = m.urlText } } else { address = "" }
                }
                // 숨겨도 자리에 있어야 포커스를 줄 수 있음. 숨긴 동안 터치는 위의 주소 글자 버튼이 받음
                .opacity(editing ? 1 : 0)
                .accessibilityHidden(!editing)
            if !editing {
                Button {
                    address = m.urlText
                    editing = true
                } label: {
                    Text(verbatim: m.host.isEmpty ? "검색 또는 주소 입력" : m.host.replacingOccurrences(of: "www.", with: ""))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(m.host.isEmpty ? AppTheme.textTertiary : AppTheme.textPrimary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("주소 입력")
                .accessibilityValue(m.host)
            }
        }
        // 바뀔 때 교차 페이드로 두 글자가 잠깐 겹치지 않게 애니메이션 없이 한 번에 바꿈
        .transaction { $0.animation = nil }
    }

    /// ⋯ 더 보기 판. 예전 시스템 Menu는 '즐겨찾기' 항목이 아래 주소칸 바로 위에 겹쳐 떠서 눌러도 반응이 없었음
    /// (메뉴가 열린 상태를 앱이 알 수 없어 주소칸 터치를 막을 수도 없었음) → 앱이 직접 그리고, 떠 있는 동안 주소칸 터치를 막음.
    /// 메뉴 닫힘 애니메이션이 없으니 시트도 바로 띄움 (예전 0.4초 지연 불필요)
    private func morePanel(_ m: StealthBrowserModel) -> some View {
        VStack(spacing: 0) {
            moreRow("plus.square.on.square", "새 탭") { tabs.open() }
            Hairline()
            moreRow("star", "즐겨찾기", color: AppTheme.neonAmber) { sheet = .favorites }
            Hairline()
            moreRow("clock.arrow.circlepath", "방문 기록") { sheet = .history }
            Hairline()
            moreRow("flame", "기록·쿠키 모두 지우기", color: AppTheme.neonCrimson) { confirmBurn = true }
            Hairline()
            moreRow("rectangle.portrait.and.arrow.right", "브라우저 나가기") { tabs.persist(); dismiss() }
        }
        .padding(.vertical, 4)
        .frame(width: 250)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 12)
    }

    private func moreRow(_ icon: String, _ title: String, color: Color = AppTheme.textPrimary,
                         action: @escaping () -> Void) -> some View {
        Button {
            showMore = false
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 16, weight: .semibold)).frame(width: 22)
                Text(verbatim: title).font(.system(size: 16, weight: .medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(color)
            .padding(.horizontal, 16)
            .frame(minHeight: 46)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func barButton(_ icon: String, _ label: String, enabled: Bool = true, color: Color = AppTheme.textPrimary,
                           action: @escaping () -> Void) -> some View {
        Button {
            showMore = false
            action()
        } label: {
            Image(systemName: icon).font(.system(size: 18, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 36).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? color : AppTheme.textTertiary.opacity(0.5))
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    /// 주소창을 누르면 키보드 위에 뜨는 즐겨찾기 빠른 그리드 (1탭 접속)
    private func quickAccess(_ m: StealthBrowserModel) -> some View {
        let favs = [("Google", AddressInput.home)] + sites.sorted { ($0.isFavorite ? 0 : 1, $0.sortOrder) < ($1.isFavorite ? 0 : 1, $1.sortOrder) }
            .prefix(11).compactMap { s in s.url.map { (s.title.isEmpty ? ($0.host ?? "사이트") : s.title, $0) } }
        return VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "빠른 즐겨찾기 (1탭 접속)").font(.system(size: 14, weight: .bold)).foregroundStyle(AppTheme.textSecondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(Array(favs.enumerated()), id: \.offset) { _, f in
                    Button {
                        editing = false
                        m.load(f.1)
                    } label: {
                        VStack(spacing: 6) {
                            Text(verbatim: String(f.0.prefix(1)).uppercased())
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(AppTheme.neonAmber)
                                .frame(width: 44, height: 44)
                                .background(AppTheme.bgElevated2.opacity(0.8), in: .rect(cornerRadius: 12))
                            Text(verbatim: f.0).font(.system(size: 11, weight: .medium)).foregroundStyle(AppTheme.textPrimary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .padding(.horizontal, 12)
    }

    private func bookmark(_ m: StealthBrowserModel) -> BookmarkSite? {
        guard let u = m.webView.url else { return nil }
        return sites.first { $0.url.map { Self.sameSite($0, u) } ?? false }
    }

    static func sameSite(_ a: URL, _ b: URL) -> Bool {
        a.host?.lowercased().replacingOccurrences(of: "www.", with: "") == b.host?.lowercased().replacingOccurrences(of: "www.", with: "")
            && a.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == b.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func vpnGate(_ url: URL, _ m: StealthBrowserModel) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "network.slash").font(.system(size: 34)).foregroundStyle(AppTheme.textSecondary)
            Text(verbatim: "VPN이 꺼져 있어요").font(.system(size: 20, weight: .bold)).foregroundStyle(AppTheme.textPrimary)
            MicroCaption("이 사이트는 VPN을 켠 뒤 열도록 설정돼 있어요. VPN을 켜고 돌아오면 자동으로 열려요.")
                .multilineTextAlignment(.center)
            PrimaryActionButton(title: "VPN 서버 고르기", icon: "shield") { sheet = .vpn }
            PrimaryActionButton(title: "그냥 열기", color: AppTheme.textPrimary, filled: false) { held = nil; m.load(url) }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.bgBase)
    }
}

/// 열린 탭 목록: 눌러서 전환 · X로 닫기 · 새 탭
private struct TabSwitcherSheet: View {
    private let tabs = BrowserTabs.shared
    @Environment(\.dismiss) private var dismiss
    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(tabs.tabs, id: \.id) { t in
                        Button { tabs.select(t); dismiss() } label: { card(t) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
            .background(AppTheme.bgBase)
            .navigationTitle("탭 \(tabs.tabs.count)개")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("모두 닫기", role: .destructive) { tabs.closeAll(); tabs.open(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { tabs.open(); dismiss() } label: { Label("새 탭", systemImage: "plus") }
                }
            }
        }
        .presentationBackground(AppTheme.bgBase)
    }

    private func card(_ t: StealthBrowserModel) -> some View {
        let on = t.id == tabs.currentID
        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let s = t.snapshot {
                        Image(uiImage: s).resizable().scaledToFill()
                    } else {
                        AppTheme.bgElevated2.overlay {
                            Text(verbatim: String((t.host.isEmpty ? "새 탭" : t.host).prefix(1)).uppercased())
                                .font(.system(size: 34, weight: .bold)).foregroundStyle(AppTheme.neonAmber)
                        }
                    }
                }
                .frame(height: 180)
                .clipped()
                Button { tabs.close(t) } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white).frame(width: 28, height: 28)
                        .background(.black.opacity(0.6), in: .circle)
                }
                .buttonStyle(.plain)
                .padding(6)
                .accessibilityLabel("탭 닫기")
            }
            Text(verbatim: t.title.isEmpty ? (t.host.isEmpty ? "새 탭" : t.host) : t.title)
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(AppTheme.textPrimary).lineLimit(1)
                .padding(10)
        }
        .background(AppTheme.bgElevated, in: .rect(cornerRadius: 16))
        .clipShape(.rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(on ? AppTheme.neonAmber : AppTheme.borderHairline, lineWidth: on ? 2 : 1) }
    }
}

/// 방문 기록: 검색 · 날짜별 · 밀어서 지우기
private struct HistorySheet: View {
    let open: (URL) -> Void
    private let history = BrowserHistory.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var confirmClear = false

    private var groups: [(day: String, items: [BrowserHistory.Entry])] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = history.entries.filter { q.isEmpty || $0.title.lowercased().contains(q) || $0.url.lowercased().contains(q) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = "M월 d일 EEEE"
        var out: [(String, [BrowserHistory.Entry])] = []
        for e in list.prefix(500) {
            let d = Calendar.current.isDateInToday(e.date) ? "오늘" : Calendar.current.isDateInYesterday(e.date) ? "어제" : f.string(from: e.date)
            if out.last?.0 == d { out[out.count - 1].1.append(e) } else { out.append((d, [e])) }
        }
        return out.map { (day: $0.0, items: $0.1) }
    }

    var body: some View {
        NavigationStack {
            List {
                if history.entries.isEmpty {
                    Text(verbatim: "아직 방문 기록이 없어요.").foregroundStyle(AppTheme.textSecondary)
                }
                ForEach(groups, id: \.day) { g in
                    Section(g.day) {
                        ForEach(g.items) { e in
                            Button { if let u = URL(string: e.url) { open(u) } } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: e.title.isEmpty ? e.url : e.title).foregroundStyle(AppTheme.textPrimary).lineLimit(1)
                                    Text(verbatim: (URL(string: e.url)?.host ?? e.url) + " · " + e.date.formatted(date: .omitted, time: .shortened))
                                        .font(.caption).foregroundStyle(AppTheme.textSecondary).lineLimit(1)
                                }
                            }
                            .swipeActions { Button("삭제", role: .destructive) { history.remove(e) } }
                        }
                    }
                }
            }
            .oledBackground()
            .searchable(text: $query, prompt: "기록 검색")
            .navigationTitle("방문 기록")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } }
                ToolbarItem(placement: .destructiveAction) {
                    Button("모두 지우기", role: .destructive) { confirmClear = true }.disabled(history.entries.isEmpty)
                }
            }
            .confirmationDialog("방문 기록을 모두 지울까요?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("모두 지우기", role: .destructive) { history.clear() }
            }
        }
        .presentationBackground(AppTheme.bgBase)
    }
}

/// 즐겨찾기: 카테고리 필터 · 드래그 순서 변경 · 탭하면 지금 브라우저에서 열기
private struct FavoritesSheet: View {
    let current: URL?
    let title: String
    let open: (URL) -> Void
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Query(sort: [SortDescriptor(\BookmarkSite.sortOrder), SortDescriptor(\BookmarkSite.title)]) private var sites: [BookmarkSite]
    @State private var category = "전체"

    private var categories: [String] {
        ["전체", "즐겨찾기"] + Array(Set(sites.map { $0.category }.filter { !$0.isEmpty })).sorted()
    }

    private var shown: [BookmarkSite] {
        switch category {
        case "전체": return sites
        case "즐겨찾기": return sites.filter(\.isFavorite)
        default: return sites.filter { $0.category == category }
        }
    }

    /// 지금 보고 있는 페이지의 저장된 항목
    private var currentSite: BookmarkSite? {
        guard let u = current else { return nil }
        return sites.first { $0.url.map { StealthBrowserView.sameSite($0, u) } ?? false }
    }

    /// 지금 페이지 즐겨찾기 추가·해제 (예전 주소창 ★ 버튼 기능)
    private func toggleCurrent(_ u: URL) {
        if let b = currentSite {
            b.isFavorite.toggle()
        } else {
            let b = BookmarkSite(title: title.isEmpty ? (u.host ?? "사이트") : title, urlString: u.absoluteString)
            b.isFavorite = true
            b.sortOrder = (sites.map(\.sortOrder).max() ?? 0) + 1
            ctx.insert(b)
        }
        try? ctx.save()
    }

    var body: some View {
        NavigationStack {
            List {
                if let u = current {
                    let fav = currentSite?.isFavorite == true
                    Section {
                        HStack(spacing: 12) {
                            Image(systemName: fav ? "star.fill" : "star")
                                .font(.headline).foregroundStyle(AppTheme.neonAmber)
                                .frame(width: 34, height: 34)
                                .background(AppTheme.bgElevated2, in: .rect(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: title.isEmpty ? (u.host ?? u.absoluteString) : title)
                                    .foregroundStyle(AppTheme.textPrimary).lineLimit(1)
                                Text(verbatim: u.host ?? u.absoluteString).font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary).lineLimit(1)
                            }
                            Spacer()
                            Button { toggleCurrent(u) } label: {
                                Text(verbatim: fav ? "해제" : "추가").font(.subheadline.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .tint(AppTheme.neonAmber)
                            .accessibilityLabel(fav ? "지금 페이지 즐겨찾기 해제" : "지금 페이지 즐겨찾기 추가")
                        }
                        .listRowBackground(AppTheme.bgElevated)
                    } header: {
                        Text(verbatim: "지금 페이지")
                    }
                }
                Section {
                    ChipPicker(options: categories, selection: $category, title: { $0 }, color: AppTheme.neonAmber)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
                Section {
                    ForEach(shown) { s in
                        Button { if let u = s.url { open(u) } } label: {
                            HStack(spacing: 12) {
                                Text(verbatim: String(s.title.prefix(1)).uppercased())
                                    .font(.headline).foregroundStyle(AppTheme.neonAmber)
                                    .frame(width: 34, height: 34)
                                    .background(AppTheme.bgElevated2, in: .rect(cornerRadius: 9))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: s.title.isEmpty ? s.urlString : s.title)
                                        .foregroundStyle(AppTheme.textPrimary).lineLimit(1)
                                    Text(verbatim: s.url?.host ?? s.urlString).font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary).lineLimit(1)
                                }
                                Spacer()
                                if s.isFavorite { Image(systemName: "star.fill").foregroundStyle(AppTheme.neonAmber) }
                            }
                        }
                        .listRowBackground(AppTheme.bgElevated)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { ctx.delete(s); try? ctx.save() } label: { Label("삭제", systemImage: "trash") }
                        }
                        .swipeActions(edge: .leading) {
                            Button { s.isFavorite.toggle(); try? ctx.save() } label: {
                                Label(s.isFavorite ? "해제" : "즐겨찾기", systemImage: s.isFavorite ? "star.slash" : "star")
                            }
                            .tint(AppTheme.neonAmber)
                        }
                    }
                    .onMove { from, to in
                        var arr = shown
                        arr.move(fromOffsets: from, toOffset: to)
                        for (i, s) in arr.enumerated() { s.sortOrder = i }
                        try? ctx.save()
                    }
                } footer: {
                    MicroCaption(sites.isEmpty
                                 ? "아직 없어요. 위 '지금 페이지'의 추가를 눌러 넣어요."
                                 : "길게 눌러 끌면 순서가 바뀌어요. 왼쪽으로 밀면 삭제, 오른쪽으로 밀면 즐겨찾기.")
                }
            }
            .oledBackground()
            .navigationTitle("즐겨찾기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { SiteDirectoryView() } label: { Text(verbatim: "관리") }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(AppTheme.bgBase)
    }
}


/// 감지된 영상 후보: 썸네일·파일 이름·화질을 보고 골라 저장. 화질 좋은 것 위로, 같으면 새로 찾은 것 위로
private struct MediaSaveSheet: View {
    let model: StealthBrowserModel
    private let downloader = RobustMediaDownloader.shared
    @Environment(\.dismiss) private var dismiss
    /// 카드가 알아낸 화질(세로 픽셀)·용량 → 정렬에 씀
    @State private var quality: [String: Int] = [:]
    @State private var sizes: [String: Int64] = [:]

    private var sorted: [DetectedMedia] {
        model.detected.sorted { a, b in
            let qa = quality[a.id] ?? a.height, qb = quality[b.id] ?? b.height
            if qa != qb { return qa > qb }
            let sa = sizes[a.id] ?? 0, sb = sizes[b.id] ?? 0
            if sa != sb { return sa > sb }
            return a.detectedAt > b.detectedAt
        }
    }

    var body: some View {
        NavigationStack {
            OLEDScroll {
                MicroCaption("화질이 좋은 영상이 위에 와요. 광고와 본편이 섞여 있으면 길이·용량이 큰 쪽이 보통 본편이에요.")
                ForEach(sorted) { d in
                    MediaCandidateCard(media: d,
                                       isNew: Date().timeIntervalSince(d.detectedAt) < 20,
                                       reportQuality: { quality[d.id] = $0 },
                                       reportSize: { sizes[d.id] = $0 }) { variant in
                        Task {
                            let c = await model.cookies()
                            let h = await model.sessionHeaders()
                            downloader.download(d, variant: variant, cookies: c, headers: h, bridge: model, frame: model.frame(for: d))
                            model.flash("보관함에 저장 중")
                            dismiss()
                        }
                    }
                }
                if model.detected.isEmpty {
                    MicroCaption("아직 찾은 영상이 없어요. 영상을 한 번 재생한 뒤 다시 열어 보세요.")
                }
                MicroCaption("저장한 영상은 앱 안 보관함에만 들어가요(사진첩·iCloud 백업 제외). 본인이 저장할 권한이 있는 영상만 저장하세요. DRM(FairPlay 등)이 걸린 영상은 저장되지 않아요.",
                             color: AppTheme.textTertiary)
            }
            .navigationTitle("페이지의 영상 \(model.detected.count)개")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(AppTheme.bgBase)
    }
}

/// 후보 하나: 썸네일(포스터 또는 영상 첫 장면) · 파일 이름 · 형식·화질·용량 · HLS 화질 고르기
private struct MediaCandidateCard: View {
    let media: DetectedMedia
    let isNew: Bool
    let reportQuality: (Int) -> Void
    let reportSize: (Int64) -> Void
    let save: (HLSPlaylist.Variant?) -> Void
    @State private var info: String?
    @State private var variants: [HLSPlaylist.Variant] = []
    @State private var picked: HLSPlaylist.Variant?
    @State private var thumb: UIImage?
    @State private var resolution: String?

    var body: some View {
        BentoCard(accent: isNew ? AppTheme.neonGreen : (media.kind == .hls ? AppTheme.neonViolet : nil)) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    AppTheme.bgElevated2
                    if let thumb {
                        Image(uiImage: thumb).resizable().scaledToFill()
                    } else {
                        Image(systemName: media.kind == .hls ? "play.rectangle.on.rectangle" : "film")
                            .foregroundStyle(AppTheme.textTertiary)
                    }
                }
                .frame(width: 96, height: 64)
                .clipShape(.rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        if isNew { StatusPill(text: "새로", color: AppTheme.neonGreen) }
                        Text(verbatim: media.displayName)
                            .font(AppTheme.label).foregroundStyle(AppTheme.textPrimary).lineLimit(2)
                    }
                    if !media.pageTitle.isEmpty && media.pageTitle != media.displayName {
                        Text(verbatim: media.pageTitle).font(AppTheme.caption).foregroundStyle(AppTheme.textSecondary).lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        StatusPill(text: media.formatLabel, color: media.kind == .hls ? AppTheme.neonViolet : AppTheme.neonCyan)
                        if let r = resolution ?? media.resolutionLabel { StatusPill(text: r, color: AppTheme.textSecondary) }
                    }
                    MicroCaption(info ?? "확인 중…")
                }
                Spacer(minLength: 0)
            }
            if variants.count > 1 {
                ChipPicker(options: variants, selection: Binding(get: { picked ?? variants[0] }, set: { picked = $0 }),
                           title: { v in v.resolution.map { "\($0.split(separator: "x").last ?? "")p" } ?? "\(v.bandwidth / 1000)k" })
            }
            PrimaryActionButton(title: "보관함에 저장", icon: "arrow.down.circle.fill", color: AppTheme.neonGreen) { save(picked) }
        }
        .task { await probe() }
        .task { await loadThumb() }
    }

    private func loadThumb() async {
        // 1) 페이지가 준 포스터 이미지
        if let p = media.poster, let res = try? await URLSession.shared.data(from: p), let img = UIImage(data: res.0) {
            thumb = img.preparingThumbnail(of: CGSize(width: 240, height: 160)) ?? img
            return
        }
        // 2) 일반 영상 파일은 첫 장면을 뽑아 봄 (HLS·blob은 못 뽑음)
        guard media.kind == .file else { return }
        let asset = AVURLAsset(url: media.url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 240, height: 240)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 5, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 5, preferredTimescale: 600)
        if let cg = try? await gen.image(at: CMTime(seconds: 2, preferredTimescale: 600)).image {
            thumb = UIImage(cgImage: cg)
        }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let size = try? await track.load(.naturalSize) {
            let h = Int(abs(size.height)), w = Int(abs(size.width))
            if h > 0 { resolution = "\(w)×\(h)"; reportQuality(min(w, h)) }
        }
    }

    private func probe() async {
        switch media.kind {
        case .blob:
            info = "브라우저 안 데이터 · 4단계(브라우저 강제 추출)로 바로 받아요"
        case .file:
            var r = URLRequest(url: media.url, timeoutInterval: 8)
            r.httpMethod = "HEAD"
            if let res = try? await URLSession.shared.data(for: r), let h = res.1 as? HTTPURLResponse,
               h.expectedContentLength > 0 {
                info = "예상 용량 " + ByteCountFormatter.string(fromByteCount: h.expectedContentLength, countStyle: .file)
                reportSize(h.expectedContentLength)
            } else {
                info = "용량 알 수 없음 (받으면서 확인)"
            }
            if media.height > 0 { reportQuality(media.height) }
        case .hls:
            guard let res = try? await URLSession.shared.data(from: media.url),
                  let text = String(data: res.0, encoding: .utf8), text.contains("#EXTM3U") else {
                info = "재생목록을 바로 못 읽음 · 저장할 때 브라우저 세션으로 다시 시도해요"
                return
            }
            let pl = HLSPlaylist.parse(text, base: media.url)
            if pl.isMaster {
                variants = pl.sortedVariants
                picked = variants.first
                if let top = variants.first, top.height > 0 {
                    resolution = "최대 \(top.height)p"
                    reportQuality(top.height)
                }
                info = "화질 \(variants.count)가지 · 가장 높은 화질이 기본"
            } else {
                let min = Int(pl.totalDuration / 60), sec = Int(pl.totalDuration) % 60
                info = "길이 \(min)분 \(sec)초 · 조각 \(pl.segments.count)개" + (pl.usesDRM ? " · DRM 보호" : "")
                reportSize(Int64(pl.totalDuration))
            }
        }
    }
}
