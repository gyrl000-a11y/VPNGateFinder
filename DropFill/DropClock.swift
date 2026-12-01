import Foundation
import Observation
import SwiftUI

// MARK: - 서버 시간 (사이트 응답의 Date 헤더로 기기 시계 오차를 잼)

/// 순수 계산 (테스트 있음)
enum ServerTimeMath {
    /// sent·received: 요청을 보낸·응답을 받은 기기 시각, serverDate: 초 단위로 잘린 Date 헤더
    struct Sample: Equatable {
        var sent: Date
        var received: Date
        var serverDate: Date
    }

    /// 오프셋(서버 − 기기, 초)과 오차(±초).
    /// 서버가 헤더를 찍은 순간 τ는 [sent, received] 안이고, 그때 서버 시각은 [D, D+1) 안이므로
    /// 오프셋은 [D − received, D + 1 − sent]. 샘플마다 구간을 겹쳐 좁힌다.
    static func estimate(_ samples: [Sample]) -> (offset: TimeInterval, error: TimeInterval)? {
        let ok = samples.filter { $0.received >= $0.sent }
        guard !ok.isEmpty else { return nil }
        var lo = -Double.infinity, hi = Double.infinity
        for s in ok {
            lo = max(lo, s.serverDate.timeIntervalSince(s.received))
            hi = min(hi, s.serverDate.addingTimeInterval(1).timeIntervalSince(s.sent))
        }
        if lo <= hi { return ((lo + hi) / 2, (hi - lo) / 2) }
        // 구간이 안 겹치면 (서버 여러 대의 시계가 조금씩 다름) 가운데 값들의 중앙값
        let mids = ok.map { s -> Double in
            let mid = s.sent.addingTimeInterval(s.received.timeIntervalSince(s.sent) / 2)
            return s.serverDate.addingTimeInterval(0.5).timeIntervalSince(mid)
        }.sorted()
        let rtts = ok.map { $0.received.timeIntervalSince($0.sent) }.sorted()
        return (mids[mids.count / 2], 0.5 + rtts[rtts.count / 2] / 2)
    }

    /// HTTP Date 헤더 ("Sun, 06 Nov 1994 08:49:37 GMT").
    /// DateFormatter는 스레드 안전하지 않아 공유하지 않고 부를 때마다 만듦 (동기화 한 번에 6번뿐)
    static func parseHTTPDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: s.trimmingCharacters(in: .whitespaces))
    }
}

/// 매주 드랍 시각 (알림 설정과 같은 요일·시간)
enum DropSchedule {
    /// 시작 뒤 이 시간 동안은 '시작됨'으로 보여 줌
    static let startedWindow: TimeInterval = 10 * 60

    /// now 다음 드랍 시각
    static func next(after now: Date, weekday: Int, minutes: Int, calendar: Calendar = .current) -> Date? {
        var dc = DateComponents()
        dc.weekday = weekday
        dc.hour = minutes / 60
        dc.minute = minutes % 60
        dc.second = 0
        return calendar.nextDate(after: now, matching: dc, matchingPolicy: .nextTime)
    }

    enum Phase: Equatable {
        /// 남은 초
        case upcoming(TimeInterval)
        /// 시작 뒤 지난 초
        case started(TimeInterval)
    }

    static func phase(now: Date, weekday: Int, minutes: Int, calendar: Calendar = .current) -> Phase? {
        guard let next = next(after: now, weekday: weekday, minutes: minutes, calendar: calendar) else { return nil }
        if let prev = calendar.date(byAdding: .day, value: -7, to: next) {
            let since = now.timeIntervalSince(prev)
            if since >= 0 && since < startedWindow { return .started(since) }
        }
        return .upcoming(next.timeIntervalSince(now))
    }

    /// "2일 03:12:45" / "5:03:12" / "12:03" / "9.4초"
    static func format(_ remaining: TimeInterval) -> String {
        if remaining < 60 { return String(format: "%.1f초", max(0, remaining)) }
        let total = Int(remaining)
        let d = total / 86_400, h = (total % 86_400) / 3600, m = (total % 3600) / 60, s = total % 60
        if d > 0 { return String(format: "%d일 %02d:%02d:%02d", d, h, m, s) }
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }
}

/// 사이트별 서버 시각. 사이트를 열 때·10분마다 Date 헤더를 6번 읽어 오차를 맞춤
@MainActor
@Observable
final class ServerClock {
    static let shared = ServerClock()

    struct Sync: Equatable { var offset: TimeInterval; var error: TimeInterval; var at: Date }
    private(set) var syncs: [Site: Sync] = [:]
    private(set) var syncing: Set<Site> = []
    private(set) var failed: Set<Site> = []

    @ObservationIgnored private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.timeoutIntervalForRequest = 5
        c.httpShouldUsePipelining = true
        return URLSession(configuration: c)
    }()

    func now(for site: Site) -> Date { Date().addingTimeInterval(syncs[site]?.offset ?? 0) }

    func syncIfNeeded(_ site: Site) {
        if let s = syncs[site], Date().timeIntervalSince(s.at) < 600 { return }
        Task { await sync(site) }
    }

    func sync(_ site: Site) async {
        guard !UITestMode.underTests, !syncing.contains(site) else { return }
        syncing.insert(site)
        defer { syncing.remove(site) }
        let url = SettingsStore.shared.home(for: site)
        var samples: [ServerTimeMath.Sample] = []
        for i in 0..<6 {
            // 소수점 아래가 고르게 퍼지게 0.27초씩 띄움 (구간이 더 좁아짐)
            if i > 0 { try? await Task.sleep(for: .milliseconds(270)) }
            var req = URLRequest(url: url)
            req.httpMethod = "HEAD"
            let sent = Date()
            guard let r = try? await session.data(for: req), let http = r.1 as? HTTPURLResponse else { continue }
            let received = Date()
            if let h = http.value(forHTTPHeaderField: "Date"), let d = ServerTimeMath.parseHTTPDate(h) {
                samples.append(.init(sent: sent, received: received, serverDate: d))
            }
        }
        if let e = ServerTimeMath.estimate(samples) {
            syncs[site] = Sync(offset: e.offset, error: e.error, at: Date())
            failed.remove(site)
        } else {
            failed.insert(site)
        }
    }
}

// MARK: - 화면: Supreme·Palace 위 띠 아래 카운트다운

/// 알림을 켠 사이트에서 드랍 24시간 전 ~ 시작 10분 뒤까지 보여 줌. 누르면 서버 시간 다시 맞춤
struct DropCountdownBar: View {
    let site: Site
    private let settings = SettingsStore.shared
    private let clock = ServerClock.shared

    static func visible(site: Site, now: Date = Date()) -> Bool {
        let a = SettingsStore.shared.alarm(for: site)
        guard a.enabled, let p = DropSchedule.phase(now: now, weekday: a.weekday, minutes: a.minutes) else { return false }
        if case .upcoming(let r) = p { return r <= 86_400 }
        return true
    }

    /// 10분 안으로 남았거나 시작됨 → 막대를 접어도 계속 보여 줌
    static func urgent(site: Site, now: Date = Date()) -> Bool {
        let a = SettingsStore.shared.alarm(for: site)
        guard a.enabled, let p = DropSchedule.phase(now: now, weekday: a.weekday, minutes: a.minutes) else { return false }
        if case .upcoming(let r) = p { return r <= 600 }
        return true
    }

    var body: some View {
        let a = settings.alarm(for: site)
        // 1분 넘게 남으면 1초마다, 그 안이면 0.1초마다 다시 그림
        TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 1)) { _ in
            let coarse = DropSchedule.phase(now: clock.now(for: site), weekday: a.weekday, minutes: a.minutes)
            if case .upcoming(let r)? = coarse, r < 90 {
                TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 0.1)) { _ in row(a) }
            } else {
                row(a)
            }
        }
        .task(id: site) { clock.syncIfNeeded(site) }
    }

    @ViewBuilder
    private func row(_ a: DropAlarmSetting) -> some View {
        let phase = DropSchedule.phase(now: clock.now(for: site), weekday: a.weekday, minutes: a.minutes)
        let started: Bool = { if case .started? = phase { return true }; return false }()
        let color = started ? AppTheme.neonCrimson : site.accent
        Button { Task { await clock.sync(site) } } label: {
            HStack(spacing: 8) {
                Image(systemName: started ? "flame.fill" : "timer")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(color)
                Text(verbatim: label(phase))
                    .font(.system(size: 15, weight: .heavy).monospacedDigit())
                    .foregroundStyle(AppTheme.textPrimary)
                    .contentTransition(.numericText())
                Spacer(minLength: 4)
                Text(verbatim: accuracyText)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .glassEffect(.regular.tint(color.opacity(0.18)), in: .capsule)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
        .accessibilityLabel("드랍 카운트다운. 눌러서 서버 시간 다시 맞추기")
    }

    private func label(_ p: DropSchedule.Phase?) -> String {
        switch p {
        case .upcoming(let r)?: return "드랍까지 " + DropSchedule.format(r)
        case .started(let s)?: return "드랍 시작 +" + DropSchedule.format(s)
        case nil: return "드랍 시간 계산 불가"
        }
    }

    private var accuracyText: String {
        if clock.syncing.contains(site) { return "서버 시간 맞추는 중" }
        guard let s = clock.syncs[site] else {
            return clock.failed.contains(site) ? "기기 시계 기준" : "서버 시간 확인 전"
        }
        let diff = s.offset
        let sign = diff >= 0 ? "+" : "−"
        return String(format: "서버 ±%.1f초 · 기기 %@%.1f초", s.error, sign, abs(diff))
    }
}
