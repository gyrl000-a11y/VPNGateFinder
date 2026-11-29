import SwiftData
import SwiftUI

/// 개인 탭: 잠금 뒤에 있는 개인 기능 모음. 기능이 늘면 여기 줄이 추가된다.
struct PrivateHubView: View {
    @ObservedObject private var lock = PrivacyLock.shared

    var body: some View {
        if let container = PrivateStore.container {
            NavigationStack {
                List {
                    Section {
                        NavigationLink { CycleDashboardView() } label: { CycleSummaryRow() }
                    } footer: {
                        Text("개인 탭의 기록은 이 기기 안에만 저장되고 iCloud 백업에서도 빠져요. 앱을 나가면 다시 잠겨요.")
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
        } else {
            ContentUnavailableView("저장소를 열 수 없어요", systemImage: "exclamationmark.triangle",
                                   description: Text("기기 잠금을 푼 상태에서 앱을 다시 열어 주세요."))
        }
    }
}
