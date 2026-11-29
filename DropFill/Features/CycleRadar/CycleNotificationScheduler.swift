import Foundation
import UserNotifications

/// 주기 전환일 로컬 알림. 생리 시작일을 기록하거나 설정을 바꿀 때마다 다시 예약한다.
enum CycleNotificationScheduler {
    static let prefix = "cycle."
    static let hour = 9

    struct Event: Equatable {
        var id: String
        var date: Date
        var title: String
        var body: String
    }

    private static func md(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = "M월 d일"
        return f.string(from: d)
    }

    /// 지금 이후의 전환일 (이번 주기 + 다음 주기). 판정 보류면 가임·저위험 알림은 만들지 않는다
    static func events(periods: [CycleCalculator.Period], stats s: CycleStats, pmsAlertDaysBefore: Int,
                       now: Date = Date()) -> [Event] {
        guard let last = periods.map(\.start).max() else { return [] }
        let cal = CycleCalculator.calendar
        var out: [Event] = []
        let sd = Int(s.stdDev.rounded(.up))

        for k in 0..<2 {
            let start = CycleCalculator.add(k * s.avgCycle, to: last)
            func day(_ d: Int) -> Date {
                let base = CycleCalculator.add(d - 1, to: start)
                return cal.date(bySettingHour: hour, minute: 0, second: 0, of: base) ?? base
            }
            let nextStart = CycleCalculator.add(s.avgCycle, to: start)

            if !s.withheld {
                let fEnd = CycleCalculator.add(s.fertileEnd - 1, to: start)
                out.append(Event(id: "\(prefix)\(k).fertile", date: day(s.fertileStart),
                                 title: "가임기 고위험 구간 시작",
                                 body: "오늘부터 \(md(fEnd))까지 임신 가능성이 높은 구간이에요. 캘린더 계산이라 오차가 있어요."))
                out.append(Event(id: "\(prefix)\(k).low", date: day(s.fertileEnd + 1),
                                 title: "황체기 저위험 구간 진입 — 컨디션 관리 시작",
                                 body: "다음 생리 예정일(\(md(nextStart))) 전까지 상대적으로 위험이 낮은 구간이에요. 피임을 보장하지는 않아요."))
            }
            if pmsAlertDaysBefore >= 0 {
                let n = pmsAlertDaysBefore
                out.append(Event(id: "\(prefix)\(k).pms", date: day(s.pmsStart - n),
                                 title: n == 0 ? "PMS 예상 구간 시작" : "PMS D-\(n) 주의",
                                 body: "\(md(CycleCalculator.add(s.pmsStart - 1, to: start)))부터 PMS 증상이 나타날 수 있어요."))
            }
            out.append(Event(id: "\(prefix)\(k).period", date: day(s.avgCycle),
                             title: "예상 생리 시작일 D-1",
                             body: "예상일 \(md(nextStart))" + (sd > 0 ? " (±\(sd)일)" : "")))
        }
        return out.filter { $0.date > now }.sorted { $0.date < $1.date }
    }

    static func reschedule(periods: [CycleCalculator.Period], stats: CycleStats, enabled: Bool, pmsAlertDaysBefore: Int) {
        let c = UNUserNotificationCenter.current()
        c.getPendingNotificationRequests { reqs in
            let old = reqs.map(\.identifier).filter { $0.hasPrefix(prefix) }
            c.removePendingNotificationRequests(withIdentifiers: old)
            guard enabled else { return }
            for e in events(periods: periods, stats: stats, pmsAlertDaysBefore: pmsAlertDaysBefore) {
                let content = UNMutableNotificationContent()
                content.title = e.title
                content.body = e.body
                content.sound = .default
                content.threadIdentifier = "cycle"
                let comps = CycleCalculator.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: e.date)
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                c.add(UNNotificationRequest(identifier: e.id, content: content, trigger: trigger))
            }
        }
    }
}
