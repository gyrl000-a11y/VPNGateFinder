import SwiftUI
import UIKit

/// 앱과 키보드가 같이 쓰는 클립보드 기록 (화면용)
@MainActor
@Observable
final class ClipModel {
    static let shared = ClipModel()
    let store = ClipStore.makeDefault(isExtension: false)
    private(set) var data = ClipData()
    var toast: String?

    init() { reload() }

    func reload() { data = store.load() }

    /// 앱이 앞으로 올 때 호출: 클립보드가 바뀌었으면 저장
    func captureOnActivate() {
        guard !UITestMode.underTests else { reload(); return }   // 테스트 중엔 붙여넣기 확인창이 뜨지 않게
        store.captureIfChanged()
        reload()
    }

    func add(_ text: String) {
        let ok = store.add(text)
        reload()
        flash(ok ? "저장했어요" : "저장 안 함 (빈 값이거나 민감해 보이는 값)")
    }

    func copy(_ item: ClipItem) {
        store.copyToPasteboard(item)
        reload()
        flash("복사했어요")
    }

    func remove(_ item: ClipItem) { store.remove(item.id); reload() }
    func togglePin(_ item: ClipItem) { store.togglePin(item.id); reload() }
    func clearUnpinned() { store.clearUnpinned(); reload() }

    func setAutoSave(_ on: Bool) { store.update { $0.autoSave = on }; reload() }
    func setSkipSensitive(_ on: Bool) { store.update { $0.skipSensitive = on }; reload() }

    private func flash(_ t: String) {
        toast = t
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if self.toast == t { self.toast = nil }
        }
    }
}

struct ClipboardView: View {
    private let m = ClipModel.shared
    @State private var query = ""
    @State private var confirmClear = false

    private var filtered: [ClipItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? m.data.items : m.data.items.filter { $0.text.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        List {
            Section {
                // 시스템 붙여넣기 버튼: 누를 때는 확인창 없이 지금 클립보드를 저장 (위쪽 막대에선 모양이 깨져서 목록 맨 위로)
                PasteButton(payloadType: String.self) { strings in
                    Task { @MainActor in m.add(strings.joined(separator: "\n")) }
                }
                .buttonBorderShape(.capsule)
                .tint(AppTheme.neonCyan)
                .labelStyle(.titleAndIcon)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("clip.paste")
                if filtered.isEmpty {
                    Text(query.isEmpty ? "아직 저장된 기록이 없어요. 무언가 복사한 뒤 이 앱이나 DropFill Clip 키보드를 열면 저장돼요."
                                       : "검색 결과가 없어요.")
                        .foregroundStyle(.secondary)
                }
                ForEach(filtered) { item in
                    Button { m.copy(item) } label: { row(item) }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { m.remove(item) } label: { Label("삭제", systemImage: "trash") }
                            Button { m.togglePin(item) } label: {
                                Label(item.pinned ? "고정 해제" : "고정", systemImage: item.pinned ? "pin.slash" : "pin")
                            }
                            .tint(.orange)
                        }
                }
            } header: {
                Text("기록 \(m.data.items.count)/\(ClipStore.maxItems) · 누르면 복사")
            } footer: {
                Text("50개를 넘으면 고정하지 않은 오래된 것부터 지워져요. 고정은 왼쪽으로 밀어서 해요.")
            }

            Section {
                Toggle("앱·키보드를 열 때 자동 저장", isOn: Binding(get: { m.data.autoSave }, set: { m.setAutoSave($0) }))
                Toggle("카드번호·통관부호처럼 보이면 저장 안 함",
                       isOn: Binding(get: { m.data.skipSensitive }, set: { m.setSkipSensitive($0) }))
                Button("고정 안 한 기록 모두 지우기", role: .destructive) { confirmClear = true }
            } header: {
                Text("설정")
            } footer: {
                Text("기록은 이 기기 안(앱과 키보드가 같이 쓰는 폴더)에만 저장되고, 밖으로 보내지 않아요. 비밀번호 관리자가 '숨김'으로 표시해 복사한 값은 읽지 않아요."
                     + (m.store.isShared ? "" : "\n\n⚠️ 지금은 키보드와 저장 공간이 연결되지 않았어요. 앱을 다시 설치하면 연결돼요."))
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. 설정 → 일반 → 키보드 → 키보드 → 새로운 키보드 추가 → DropFill Clip")
                    Text("2. 추가한 DropFill Clip을 눌러 '전체 접근 허용' 켜기 (클립보드를 읽고 기록 폴더를 쓰는 데 필요)")
                    Text("3. 아무 입력칸에서 🌐 키를 눌러 DropFill Clip으로 바꾸면, 방금 복사한 내용이 저장되고 기록을 눌러 바로 입력할 수 있어요.")
                    Text("4. 이 앱을 열 때 '붙여넣기 허용' 창이 계속 뜨면: 설정 → 앱 → DropFill → 다른 앱에서 붙여넣기 → 허용")
                }
                .font(.footnote)
            } header: {
                Text("키보드 설정 방법")
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("iOS는 🌐 키를 누를 때마다 켜 둔 키보드를 차례로 돌아서, 이 키보드만 건너뛰게 할 수는 없어요. 대신:")
                    Text("· 🌐 키를 길게 누르면 목록이 떠요. 한국어·English를 바로 고르면 클립보드 키보드를 거치지 않아요.")
                    Text("· 키보드 순서를 한국어 → English → DropFill Clip으로 두면(설정 → 일반 → 키보드 → 키보드 → 편집) 한→영은 한 번에 넘어가요.")
                    Text("· 지나가야 할 땐 클립보드 키보드의 🌐도 같은 왼쪽 아래 자리에 있어서 같은 곳을 두 번 빠르게 누르면 돼요.")
                }
                .font(.footnote)
            } header: {
                Text("한영 전환할 때 거슬리면")
            }
        }
        .oledBackground()
        .searchable(text: $query, prompt: "기록 검색")
        .navigationTitle("클립보드 기록")
        .overlay(alignment: .bottom) {
            if let t = m.toast {
                Text(t)
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 12)
            }
        }
        .confirmationDialog("고정 안 한 기록을 모두 지울까요?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("모두 지우기", role: .destructive) { m.clearUnpinned() }
        }
        .onAppear { m.reload() }
    }

    private func row(_ item: ClipItem) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if item.pinned {
                Image(systemName: "pin.fill").foregroundStyle(.orange).font(.caption)
            }
            if item.isImage, let u = m.store.imageURL(item.thumbFile), let img = UIImage(contentsOfFile: u.path) {
                Image(uiImage: img).resizable().scaledToFill()
                    .frame(width: 56, height: 56).clipShape(.rect(cornerRadius: 8))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: item.preview).lineLimit(3).font(.body)
                Text(item.date, style: .relative).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}
