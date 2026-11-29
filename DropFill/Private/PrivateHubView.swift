import SwiftData
import SwiftUI

/// 개인 탭: 잠금 뒤에 있는 개인 기능 모음
struct PrivateHubView: View {
    @ObservedObject private var lock = PrivacyLock.shared

    var body: some View {
        if let container = PrivateStore.container {
            NavigationStack {
                List {
                    Section {
                        NavigationLink { CycleDashboardView() } label: { CycleSummaryRow() }
                    }
                    Section {
                        NavigationLink { LibidoSyncDashboardView() } label: {
                            HubRow(icon: "gauge.with.needle", title: "컨디션", subtitle: "에너지 비축 · 최적 구간 · 솔로 기록")
                        }
                        NavigationLink { TrainerDashboardView() } label: {
                            HubRow(icon: "waveform.path", title: "트레이너", subtitle: "케겔 · 역케겔 · 엣징 5+1")
                        }
                    }
                    Section {
                        NavigationLink { SoftLockGate { SiteDirectoryView() } } label: {
                            HubRow(icon: "safari", title: "사이트", subtitle: "격리 브라우저 · 광고 차단 · VPN 확인")
                        }
                        NavigationLink { SoftLockGate { VaultListView() } } label: {
                            VaultSummaryRow()
                        }
                    }
                    Section {
                    } footer: {
                        Text("개인 탭의 기록과 영상은 이 기기 안에만 저장되고 iCloud 백업에서도 빠져요. 앱을 나가면 다시 잠겨요.")
                    }
                }
                .navigationTitle("개인")
                .toolbar {
                    if lock.lockEnabled {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { lock.lock() } label: { Image(systemName: "lock") }
                                .accessibilityLabel("지금 잠그기")
                        }
                    }
                }
            }
            .modelContainer(container)
            .onAppear { VaultIntake.connect(container) }
        } else {
            ContentUnavailableView("저장소를 열 수 없어요", systemImage: "exclamationmark.triangle",
                                   description: Text("기기 잠금을 푼 상태에서 앱을 다시 열어 주세요."))
        }
    }
}

struct HubRow: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tint).frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct VaultSummaryRow: View {
    @Query private var items: [VaultMediaItem]
    @Query private var clips: [MediaClip]
    var body: some View {
        HubRow(icon: "film.stack", title: "보관함",
               subtitle: items.isEmpty ? "저장한 영상 없음" : "영상 \(items.count)개 · 구간 \(clips.count)개")
    }
}

/// 내려받기가 끝난 영상을 보관함에 기록
@MainActor
enum VaultIntake {
    static func connect(_ container: ModelContainer) {
        VaultDownloader.shared.onFinished = { name, isHLS, media in
            let ctx = container.mainContext
            let title = media.pageTitle.isEmpty ? (media.url.host ?? "영상") : media.pageTitle
            let item = VaultMediaItem(title: title, localFileName: name, isHLS: isHLS)
            item.sourceSiteName = media.url.host
            item.sourceURL = media.url.absoluteString
            ctx.insert(item)
            try? ctx.save()
            Task { await VaultFiles.finalize(item); try? ctx.save() }
        }
    }
}
