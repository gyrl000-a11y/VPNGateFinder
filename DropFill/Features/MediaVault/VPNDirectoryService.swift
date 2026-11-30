import Foundation
import Network
import Observation

/// 공개 무료 VPN 서버 목록(VPN Gate 공식 공개 API) 조회 · 추천 · 접속 테스트.
/// 무료 사이드로드 앱은 시스템 VPN을 직접 켤 수 없어서, 고른 서버의 OpenVPN 설정 파일(.ovpn)을
/// OpenVPN Connect 같은 앱에 넘겨 연결한다.
struct VPNServer: Identifiable, Hashable, Sendable {
    var hostName: String
    var ip: String
    var score: Int
    var pingMs: Int
    var speedBps: Int
    var countryLong: String
    var countryShort: String
    var sessions: Int
    var uptimeMs: Int
    var configBase64: String

    var id: String { hostName + ip }
    var speedMbps: Double { Double(speedBps) / 1_000_000 }

    /// 국기 이모지 (국가 코드 → 지역 표시 문자)
    var flag: String {
        countryShort.uppercased().unicodeScalars.compactMap { UnicodeScalar(127_397 + $0.value) }
            .map(String.init).joined()
    }

    var config: String? {
        guard let d = Data(base64Encoded: configBase64, options: .ignoreUnknownCharacters) else { return nil }
        return String(data: d, encoding: .utf8)
    }

    /// 설정 안의 remote 주소·포트·프로토콜
    var endpoint: (host: String, port: UInt16, proto: String)? {
        guard let c = config else { return nil }
        var host: String?, port: UInt16?, proto = "tcp"
        for raw in c.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") || line.hasPrefix(";") { continue }
            let parts = line.split(separator: " ")
            if parts.first == "remote", parts.count >= 3 { host = String(parts[1]); port = UInt16(parts[2]) }
            if parts.first == "proto", parts.count >= 2 { proto = String(parts[1]) }
        }
        guard let host, let port else { return nil }
        return (host, port, proto)
    }
}

enum VPNSort: String, CaseIterable, Identifiable {
    case recommended = "추천순", speed = "속도순", ping = "저지연순", sessions = "접속자 적은순"
    var id: String { rawValue }
}

enum VPNGateParser {
    /// VPN Gate iPhone API CSV: *vpn_servers / #HostName,IP,Score,Ping,Speed,CountryLong,CountryShort,
    /// NumVpnSessions,Uptime,TotalUsers,TotalTraffic,LogType,Operator,Message,OpenVPN_ConfigData_Base64 / *
    static func parse(_ text: String) -> [VPNServer] {
        var out: [VPNServer] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.hasPrefix("*") || line.hasPrefix("#") || line.isEmpty { continue }
            let f = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 15, let b64 = f.last, !b64.isEmpty else { continue }
            out.append(VPNServer(hostName: f[0], ip: f[1], score: Int(f[2]) ?? 0, pingMs: Int(f[3]) ?? 0,
                                 speedBps: Int(f[4]) ?? 0, countryLong: f[5], countryShort: f[6],
                                 sessions: Int(f[7]) ?? 0, uptimeMs: Int(f[8]) ?? 0, configBase64: b64))
        }
        return out
    }

    /// 0~1 정규화
    static func norm(_ v: Double, _ lo: Double, _ hi: Double) -> Double { hi > lo ? (v - lo) / (hi - lo) : 1 }

    /// 응답 가능(Ping > 0, 속도 > 10 Mbps) 서버만, 속도 50% · 낮은 핑 30% · 적은 접속자 20%
    static func recommendScores(_ list: [VPNServer]) -> [String: Double] {
        let ok = list.filter { $0.pingMs > 0 && $0.speedMbps > 10 }
        guard !ok.isEmpty else { return [:] }
        let sp = ok.map(\.speedMbps), pi = ok.map { 1 / Double(max($0.pingMs, 1)) }, se = ok.map { 1 / Double(max($0.sessions, 1)) }
        var out: [String: Double] = [:]
        for s in ok {
            out[s.id] = norm(s.speedMbps, sp.min()!, sp.max()!) * 0.5
                + norm(1 / Double(max(s.pingMs, 1)), pi.min()!, pi.max()!) * 0.3
                + norm(1 / Double(max(s.sessions, 1)), se.min()!, se.max()!) * 0.2
        }
        return out
    }
}

@MainActor
@Observable
final class VPNDirectoryService {
    static let shared = VPNDirectoryService()
    static let apiURL = URL(string: "https://www.vpngate.net/api/iphone/")!

    enum Reach: Equatable { case unknown, testing, ok(Int), fail }

    private(set) var servers: [VPNServer] = []
    private(set) var scores: [String: Double] = [:]
    private(set) var loading = false
    private(set) var error: String?
    private(set) var updatedAt: Date?
    private(set) var reach: [String: Reach] = [:]

    var top5: [VPNServer] {
        servers.filter { scores[$0.id] != nil }.sorted { scores[$0.id]! > scores[$1.id]! }.prefix(5).map { $0 }
    }

    func isRecommended(_ s: VPNServer) -> Bool { top5.contains(s) }

    func refresh() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            var r = URLRequest(url: Self.apiURL, timeoutInterval: 25)
            r.setValue("DropFill", forHTTPHeaderField: "User-Agent")
            let (d, resp) = try await URLSession.shared.data(for: r)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw DownloadError.http((resp as? HTTPURLResponse)?.statusCode ?? 0) }
            let text = String(decoding: d, as: UTF8.self)
            let list = await Task.detached { VPNGateParser.parse(text) }.value
            guard !list.isEmpty else { throw DownloadError.empty }
            servers = list
            scores = VPNGateParser.recommendScores(list)
            updatedAt = Date()
            reach = [:]
            for s in top5 { Task { await test(s) } }
        } catch {
            self.error = "서버 목록을 불러오지 못했어요 (\(error.localizedDescription))"
        }
    }

    func sorted(_ by: VPNSort, country: String?, query: String) -> [VPNServer] {
        var l = servers
        if let c = country { l = l.filter { $0.countryShort == c } }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            l = l.filter { $0.countryLong.lowercased().contains(q) || $0.hostName.lowercased().contains(q) || $0.ip.contains(q) }
        }
        switch by {
        case .recommended: return l.sorted { (scores[$0.id] ?? -1) > (scores[$1.id] ?? -1) }
        case .speed: return l.sorted { $0.speedBps > $1.speedBps }
        case .ping: return l.sorted { ($0.pingMs <= 0 ? Int.max : $0.pingMs) < ($1.pingMs <= 0 ? Int.max : $1.pingMs) }
        case .sessions: return l.sorted { $0.sessions < $1.sessions }
        }
    }

    var countries: [(code: String, name: String)] {
        var seen = Set<String>()
        return servers.compactMap { s in seen.insert(s.countryShort).inserted ? (s.countryShort, s.countryLong) : nil }
            .sorted { $0.name < $1.name }
    }

    /// 3초 안에 TCP 연결이 되는지 (UDP 설정이면 같은 서버의 443 포트로 확인)
    func test(_ s: VPNServer) async {
        reach[s.id] = .testing
        let ep = s.endpoint
        let host = ep?.host ?? s.ip
        let port = ep?.proto.hasPrefix("tcp") == true ? ep!.port : 443
        let ms = await Self.tcpPing(host: host, port: port)
        reach[s.id] = ms.map { .ok($0) } ?? .fail
    }

    nonisolated static func tcpPing(host: String, port: UInt16, timeout: Double = 3) async -> Int? {
        guard let p = NWEndpoint.Port(rawValue: port) else { return nil }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
        let start = Date()
        let once = OnceFlag()
        return await withCheckedContinuation { (c: CheckedContinuation<Int?, Never>) in
            conn.stateUpdateHandler = { st in
                switch st {
                case .ready:
                    if once.fire() { conn.cancel(); c.resume(returning: Int(Date().timeIntervalSince(start) * 1000)) }
                case .failed, .cancelled:
                    if once.fire() { conn.cancel(); c.resume(returning: nil) }
                default: break
                }
            }
            conn.start(queue: .global(qos: .utility))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if once.fire() { conn.cancel(); c.resume(returning: nil) }
            }
        }
    }

    /// OpenVPN Connect로 넘길 .ovpn 파일
    func ovpnFile(_ s: VPNServer) -> URL? {
        guard let c = s.config else { return nil }
        let proto = s.endpoint?.proto ?? "tcp"
        let name = "vpngate_\(s.countryShort)_\(s.hostName)_\(proto).ovpn"
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do { try c.write(to: u, atomically: true, encoding: .utf8) } catch { return nil }
        return u
    }
}

/// 연결 결과를 한 번만 돌려주기
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func fire() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

/// 사용자가 붙여 넣은 프록시 목록 (host:port 한 줄씩). 앱이 공개 프록시 목록을 긁어오지는 않는다.
struct ProxyCandidate: Identifiable, Hashable {
    var host: String
    var port: Int
    var id: String { "\(host):\(port)" }

    static func parseList(_ text: String) -> [ProxyCandidate] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0.isNewline || $0 == "," || $0 == " " }).compactMap { raw in
            var s = String(raw).trimmingCharacters(in: .whitespaces)
            if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
            let parts = s.split(separator: ":")
            guard parts.count == 2, let p = Int(parts[1]), (1...65535).contains(p), !parts[0].isEmpty else { return nil }
            let c = ProxyCandidate(host: String(parts[0]), port: p)
            return seen.insert(c.id).inserted ? c : nil
        }
    }
}
