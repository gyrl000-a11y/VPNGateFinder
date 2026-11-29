import Foundation
import Network
import UIKit

/// VPN 터널이 켜져 있는지 감지. 무료 사이드로드는 NetworkExtension 권한이 없어서
/// 앱이 VPN을 직접 켜지는 못하고, 설치된 VPN 앱이나 단축어를 열어 준다.
@MainActor
final class VPNStatusMonitor: ObservableObject {
    static let shared = VPNStatusMonitor()

    @Published private(set) var isOn = false
    private let monitor = NWPathMonitor()

    private static let launchKey = "vpnLaunchURL"

    /// 사용자가 정한 VPN 켜기 주소 (예: 단축어 실행 링크, VPN 앱 URL 스킴)
    var launchURLString: String {
        get { UserDefaults.standard.string(forKey: Self.launchKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: Self.launchKey); objectWillChange.send() }
    }

    init() {
        isOn = Self.detect()
        monitor.pathUpdateHandler = { _ in
            Task { @MainActor in VPNStatusMonitor.shared.refresh() }
        }
        monitor.start(queue: DispatchQueue(label: "vpn.monitor"))
    }

    func refresh() { isOn = Self.detect() }

    /// 시스템 프록시 설정의 __SCOPED__ 목록에 터널 인터페이스(utun/ipsec/ppp/tap/tun)가 있으면 VPN 사용 중
    nonisolated static func detect() -> Bool {
        guard let cf = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
              let scoped = cf["__SCOPED__"] as? [String: Any] else { return false }
        return scoped.keys.contains { isTunnel($0) }
    }

    nonisolated static func isTunnel(_ name: String) -> Bool {
        ["utun", "ipsec", "ppp", "tap", "tun"].contains { name.lowercased().hasPrefix($0) }
    }

    /// 단축어 이름만 적으면 단축어 실행 링크로 바꿔 줌
    nonisolated static func launchURL(from s: String) -> URL? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if t.contains("://") || t.hasSuffix(":") { return URL(string: t) }
        var c = URLComponents(string: "shortcuts://run-shortcut")
        c?.queryItems = [URLQueryItem(name: "name", value: t)]
        return c?.url
    }

    func launchVPN() {
        guard let u = Self.launchURL(from: launchURLString) else { return }
        UIApplication.shared.open(u)
    }
}
