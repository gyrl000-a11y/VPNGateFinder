import Foundation
import Observation
import UIKit
import WebKit

/// 방문 기록 (앱을 닫아도 남음). Application Support/Browser/history.json
@MainActor
@Observable
final class BrowserHistory {
    static let shared = BrowserHistory()

    struct Entry: Codable, Identifiable, Hashable {
        var id = UUID()
        var url: String
        var title: String
        var date: Date
    }

    private(set) var entries: [Entry] = []
    static let maxEntries = 3000

    nonisolated private static var fileURL: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Browser", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("history.json")
    }

    init() {
        if let d = try? Data(contentsOf: Self.fileURL), let v = try? JSONDecoder().decode([Entry].self, from: d) { entries = v }
    }

    func record(url: URL, title: String) {
        guard let scheme = url.scheme, scheme == "http" || scheme == "https" else { return }
        let s = url.absoluteString
        // 같은 페이지를 연달아 열면 제목·시간만 갱신
        if let first = entries.first, first.url == s {
            entries[0].title = title.isEmpty ? first.title : title
            entries[0].date = Date()
        } else {
            entries.insert(Entry(url: s, title: title, date: Date()), at: 0)
            if entries.count > Self.maxEntries { entries.removeLast(entries.count - Self.maxEntries) }
        }
        save()
    }

    func remove(_ e: Entry) { entries.removeAll { $0.id == e.id }; save() }
    func clear() { entries = []; save() }

    private func save() {
        let snapshot = entries
        Task.detached(priority: .utility) {
            if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: BrowserHistory.fileURL, options: .atomic) }
        }
    }
}

/// 브라우저 탭 묶음. 앱을 쓰는 동안 하나만 있고, 탭 주소는 다음 실행 때 되살린다.
@MainActor
@Observable
final class BrowserTabs {
    static let shared = BrowserTabs()
    static let maxTabs = 12
    private static let saveKey = "browser.tabs"
    private static let selectedKey = "browser.selected"

    private(set) var tabs: [StealthBrowserModel] = []
    var currentID: UUID?

    var current: StealthBrowserModel? { tabs.first { $0.id == currentID } ?? tabs.first }

    /// 탭마다 같은 저장소를 쓴다: 쿠키·캐시·로그인이 앱을 닫아도 유지 (편의 우선)
    static let dataStore: WKWebsiteDataStore = {
        let id = UUID(uuidString: "6F1D2C3B-4A59-4E7D-9B21-0D5A7C3E8F10")!
        let store = WKWebsiteDataStore(forIdentifier: id)
        if let p = BrowserProxy.saved.configuration { store.proxyConfigurations = [p] }
        return store
    }()

    /// 한 번이라도 만들어졌는지 (백그라운드 처리 때 괜히 웹뷰를 만들지 않게)
    private(set) static var isCreated = false

    init() {
        Self.isCreated = true
        let saved = UserDefaults.standard.stringArray(forKey: Self.saveKey) ?? []
        for s in saved.prefix(Self.maxTabs) {
            let m = makeModel()
            m.pendingURL = URL(string: s)
            tabs.append(m)
        }
        let sel = UserDefaults.standard.integer(forKey: Self.selectedKey)
        currentID = tabs.indices.contains(sel) ? tabs[sel].id : tabs.first?.id
    }

    private func makeModel(site: BookmarkSite? = nil) -> StealthBrowserModel {
        let m = StealthBrowserModel(site: site)
        m.onOpenInNewTab = { [weak self] url, focus in self?.open(url, focus: focus) }
        m.onNavigated = { [weak self] in self?.persist() }
        return m
    }

    /// 새 탭 (주소가 없으면 Google)
    @discardableResult
    func open(_ url: URL? = nil, site: BookmarkSite? = nil, focus: Bool = true) -> StealthBrowserModel {
        if tabs.count >= Self.maxTabs, let oldest = tabs.first(where: { $0.id != currentID }) { close(oldest) }
        let m = makeModel(site: site)
        let index = tabs.firstIndex { $0.id == currentID }.map { $0 + 1 } ?? tabs.count
        tabs.insert(m, at: min(index, tabs.count))
        m.load(url ?? AddressInput.home)
        if focus { currentID = m.id } else { current?.flash("새 탭에서 열었어요") }
        persist()
        return m
    }

    func select(_ m: StealthBrowserModel) {
        current?.captureSnapshot()
        currentID = m.id
        m.loadPendingIfNeeded()
        persist()
    }

    func close(_ m: StealthBrowserModel) {
        m.webView.stopLoading()
        let i = tabs.firstIndex { $0.id == m.id }
        tabs.removeAll { $0.id == m.id }
        if currentID == m.id {
            let next = i.map { min($0, tabs.count - 1) } ?? 0
            currentID = tabs.indices.contains(next) ? tabs[next].id : nil
            current?.loadPendingIfNeeded()
        }
        persist()
    }

    func closeAll() {
        tabs.forEach { $0.webView.stopLoading() }
        tabs = []
        currentID = nil
        persist()
    }

    /// 열린 탭 주소 저장 (다음 실행 때 되살림)
    func persist() {
        let urls = tabs.compactMap { ($0.webView.url ?? $0.pendingURL)?.absoluteString }
        UserDefaults.standard.set(urls, forKey: Self.saveKey)
        UserDefaults.standard.set(tabs.firstIndex { $0.id == currentID } ?? 0, forKey: Self.selectedKey)
    }

    /// 쿠키·캐시·기록 전부 지우고 탭 하나만 남김
    func burnEverything() async {
        await Self.dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        BrowserHistory.shared.clear()
        closeAll()
        open()
    }

    /// 프록시를 바꾸면 저장소에 바로 반영
    static func applyProxy() {
        dataStore.proxyConfigurations = BrowserProxy.saved.configuration.map { [$0] } ?? []
    }
}
