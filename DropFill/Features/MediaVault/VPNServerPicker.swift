import SwiftUI
import UIKit

/// VPN 서버 목록 · 추천 TOP 5 · 접속 테스트 · .ovpn 원탭 전달 + 인앱 프록시
struct VPNServerPickerSheet: View {
    /// 프록시를 바꾸면 브라우저가 새 세션으로 다시 열리게
    var onProxyChange: (() -> Void)? = nil

    private let svc = VPNDirectoryService.shared
    @Bindable private var vpn = VPNStatusMonitor.shared
    @Environment(\.dismiss) private var dismiss
    @State private var sort = VPNSort.recommended
    @State private var country: String?
    @State private var query = ""
    @State private var share: ShareItem?
    @State private var proxy = BrowserProxy.saved
    @State private var pasted = ""
    @State private var proxyTests: [String: Int?] = [:]
    @State private var testingProxies = false

    var body: some View {
        NavigationStack {
            OLEDScroll {
                HStack {
                    StatusPill(text: vpn.isOn ? "VPN 연결됨" : "VPN 꺼짐", color: vpn.isOn ? AppTheme.neonGreen : AppTheme.textTertiary, dot: true)
                    if BrowserProxy.saved.configuration != nil {
                        StatusPill(text: "프록시 사용 중", color: AppTheme.neonAmber, dot: true)
                    }
                    Spacer()
                }
                topCard
                allCard
                proxyCard
                launchCard
            }
            .navigationTitle("VPN 서버")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("닫기") { dismiss() } } }
            .task { if svc.servers.isEmpty { await svc.refresh() } }
            .sheet(item: $share) { s in ActivityView(items: [s.url]).ignoresSafeArea() }
        }
        .presentationBackground(AppTheme.bgBase)
    }

    // MARK: 추천

    private var topCard: some View {
        BentoCard {
            SectionHeaderRow(title: "무료 VPN 서버 자동 추천 TOP 5", term: "VPN") {
                Button { Task { await svc.refresh() } } label: {
                    Text(verbatim: svc.loading ? "불러오는 중" : "새로고침")
                        .font(.system(size: 13, weight: .bold)).foregroundStyle(AppTheme.neonCyan)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(AppTheme.neonCyan.opacity(0.15), in: .capsule)
                }
                .buttonStyle(.plain)
                .disabled(svc.loading)
            }
            MicroCaption("속도 빠르고 · 핑 낮고 · 접속자 적은 서버를 점수로 골라요 (속도 50% · 핑 30% · 접속자 20%).")
            if let e = svc.error { MicroCaption(e, color: AppTheme.neonCrimson) }
            if svc.loading && svc.servers.isEmpty { ProgressView().frame(maxWidth: .infinity) }
            ForEach(Array(svc.top5.enumerated()), id: \.element.id) { i, s in
                serverRow(s, rank: i + 1)
            }
            if let t = svc.updatedAt {
                MicroCaption("VPN Gate 공개 목록 · \(t.formatted(date: .omitted, time: .shortened)) 기준 · 서버 \(svc.servers.count)개",
                             color: AppTheme.textTertiary)
            }
        }
    }

    private func serverRow(_ s: VPNServer, rank: Int?) -> some View {
        let reach = svc.reach[s.id] ?? .unknown
        let highlight = rank == 1
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(verbatim: "\(s.flag) \(s.countryLong)").font(.system(size: 16, weight: .bold)).foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1)
                if let rank { StatusPill(text: "추천 \(rank)위", color: AppTheme.neonGreen) }
                Spacer()
                Button {
                    if let u = svc.ovpnFile(s) { share = ShareItem(url: u) }
                } label: {
                    Text(verbatim: "연결").font(.system(size: 14, weight: .bold)).foregroundStyle(AppTheme.neonCyan)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(AppTheme.neonCyan.opacity(0.15), in: .capsule)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(s.countryLong) 서버 연결")
            }
            Text(verbatim: "\(s.hostName) · 속도 \(Int(s.speedMbps)) Mbps · 핑 \(s.pingMs)ms · 접속자 \(s.sessions)명")
                .font(.system(size: 13)).foregroundStyle(AppTheme.textSecondary).lineLimit(1).minimumScaleFactor(0.8)
            HStack(spacing: 6) {
                switch reach {
                case .unknown:
                    Button("접속 테스트") { Task { await svc.test(s) } }.font(.system(size: 12, weight: .semibold))
                case .testing:
                    ProgressView().controlSize(.mini)
                    Text(verbatim: "확인 중").font(AppTheme.caption).foregroundStyle(AppTheme.textSecondary)
                case .ok(let ms):
                    Circle().fill(AppTheme.neonGreen).frame(width: 7, height: 7)
                    Text(verbatim: "접속 양호 · \(ms)ms").font(AppTheme.caption).foregroundStyle(AppTheme.neonGreen)
                case .fail:
                    Circle().fill(AppTheme.neonCrimson).frame(width: 7, height: 7)
                    Text(verbatim: "응답 없음").font(AppTheme.caption).foregroundStyle(AppTheme.neonCrimson)
                }
            }
        }
        .padding(12)
        .background(AppTheme.bgElevated2, in: .rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(highlight ? AppTheme.neonGreen.opacity(0.6) : .clear, lineWidth: 1) }
    }

    // MARK: 전체 목록

    private var allCard: some View {
        BentoCard {
            SectionHeaderRow("전체 서버 검색")
            TextField("국가·호스트·IP 검색", text: $query)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(12).background(AppTheme.bgElevated2, in: .rect(cornerRadius: 12))
            ChipPicker(options: VPNSort.allCases, selection: $sort, title: { $0.rawValue }, color: AppTheme.neonCyan)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    countryChip(nil, "전체")
                    ForEach(svc.countries, id: \.code) { c in countryChip(c.code, c.name) }
                }
            }
            .scrollIndicators(.hidden)
            let list = svc.sorted(sort, country: country, query: query)
            ForEach(list.prefix(40)) { s in serverRow(s, rank: nil) }
            if list.count > 40 { MicroCaption("상위 40개만 보여요. 국가나 검색어로 좁혀 보세요.", color: AppTheme.textTertiary) }
            MicroCaption("'연결'을 누르면 서버 설정 파일(.ovpn)을 OpenVPN Connect 앱으로 보내요. 앱에서 가져오기 → 연결을 누르고 돌아오면 브라우저가 이어서 열려요. (무료 사이드로드 앱은 시스템 VPN을 직접 켤 수 없어요)")
        }
    }

    private func countryChip(_ code: String?, _ name: String) -> some View {
        let on = country == code
        return Button { country = code } label: {
            Text(verbatim: code.map { "\(VPNServer.flagFor($0)) \(name)" } ?? name)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .foregroundStyle(on ? Color.black : AppTheme.textPrimary)
                .background(on ? AppTheme.neonCyan : AppTheme.bgElevated2, in: .capsule)
        }
        .buttonStyle(.plain)
    }

    // MARK: 인앱 프록시

    private var proxyCard: some View {
        BentoCard(accent: AppTheme.neonAmber) {
            SectionHeaderRow(title: "인앱 프록시 (앱 전환 없이)", term: "프록시") {
                EmptyView()
            }
            StatusPill(text: "HTTPS 사이트 열람 전용 — 로그인·개인정보 입력 금지", color: AppTheme.neonAmber, icon: "exclamationmark.triangle.fill")
            MicroCaption("이 앱 브라우저의 접속만 프록시를 거쳐요. 무료 공개 프록시는 운영자가 오가는 내용을 볼 수 있어요.")
            ChipPicker(options: BrowserProxy.Kind.allCases, selection: $proxy.kind,
                       title: { $0 == .off ? "끔" : $0 == .socks5 ? "SOCKS5" : "HTTPS(CONNECT)" }, color: AppTheme.neonAmber)
            if proxy.kind != .off {
                FieldRow(title: "서버 주소", text: $proxy.host, placeholder: "예: 203.0.113.5", keyboard: .URL)
                Hairline()
                FieldRow(title: "포트", text: Binding(get: { String(proxy.port) }, set: { proxy.port = Int($0) ?? proxy.port }),
                         placeholder: "1080", keyboard: .numberPad)
            }
            HStack(spacing: 10) {
                PrimaryActionButton(title: proxy.kind == .off ? "프록시 끄기" : "적용", color: AppTheme.neonAmber) { applyProxy() }
                    .disabled(proxy.kind != .off && proxy.configuration == nil)
            }
            Hairline()
            Text(verbatim: "프록시 목록 붙여넣기").font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
            MicroCaption("가진 목록(주소:포트 한 줄씩)을 붙여 넣으면 3초 안에 응답하는지 한꺼번에 확인해요. 앱이 공개 프록시 목록을 알아서 긁어 오지는 않아요.")
            FieldBox(placeholder: "203.0.113.5:1080\n198.51.100.7:8080", text: $pasted, lines: 2...6, keyboard: .URL)
            PrimaryActionButton(title: testingProxies ? "확인 중…" : "응답 확인", icon: "bolt.horizontal", color: AppTheme.textPrimary,
                                filled: false, busy: testingProxies) { testPasted() }
                .disabled(testingProxies || ProxyCandidate.parseList(pasted).isEmpty)
            ForEach(ProxyCandidate.parseList(pasted).sorted { latency($0.id) < latency($1.id) }) { c in
                HStack {
                    Text(verbatim: c.id).font(.system(size: 14, design: .monospaced)).foregroundStyle(AppTheme.textPrimary)
                    Spacer()
                    if let r = proxyTests[c.id] {
                        if let ms = r {
                            Text(verbatim: "\(ms)ms").font(AppTheme.caption).foregroundStyle(AppTheme.neonGreen)
                            Button("사용") {
                                proxy.host = c.host
                                proxy.port = c.port
                                if proxy.kind == .off { proxy.kind = .socks5 }
                                applyProxy()
                            }
                            .font(.system(size: 13, weight: .bold))
                        } else {
                            Text(verbatim: "응답 없음").font(AppTheme.caption).foregroundStyle(AppTheme.neonCrimson)
                        }
                    }
                }
            }
        }
    }

    private func latency(_ id: String) -> Int { (proxyTests[id] ?? nil) ?? 99_999 }

    private func applyProxy() {
        BrowserProxy.saved = proxy
        onProxyChange?()
    }

    private func testPasted() {
        let list = ProxyCandidate.parseList(pasted)
        testingProxies = true
        proxyTests = [:]
        Task {
            await withTaskGroup(of: (String, Int?).self) { g in
                for c in list.prefix(60) {
                    g.addTask { (c.id, await VPNDirectoryService.tcpPing(host: c.host, port: UInt16(c.port))) }
                }
                for await (id, ms) in g { proxyTests[id] = .some(ms) }
            }
            testingProxies = false
        }
    }

    // MARK: VPN 앱 켜기

    private var launchCard: some View {
        BentoCard {
            SectionHeaderRow("VPN 켜기 단축 버튼")
            FieldBox(placeholder: "단축어 이름 또는 VPN 앱 주소 (예: someapp://)", text: $vpn.launchURLString)
            MicroCaption("WARP·Proton VPN 같은 앱을 쓰면 그 앱의 주소나 'VPN 켜기' 단축어 이름을 적어 두세요. 아래 버튼으로 바로 켜요.")
            PrimaryActionButton(title: "VPN 앱 열기", icon: "arrow.up.forward.app", color: AppTheme.neonGreen) { vpn.launchVPN() }
                .disabled(VPNStatusMonitor.launchURL(from: vpn.launchURLString) == nil)
        }
    }
}

extension VPNServer {
    static func flagFor(_ code: String) -> String {
        code.uppercased().unicodeScalars.compactMap { UnicodeScalar(127_397 + $0.value) }.map(String.init).joined()
    }
}

struct ShareItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// 공유 시트 (OpenVPN Connect로 .ovpn 보내기)
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
