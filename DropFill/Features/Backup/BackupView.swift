import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct VaultBackupFile: FileDocument {
    static var readableContentTypes: [UTType] { [UTType(filenameExtension: VaultBackupManager.fileExtension) ?? .data, .data] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

/// 수동 로컬 암호화 백업·복원 (.vaultbak → 파일 앱). 클라우드 연동 없음.
struct BackupView: View {
    @Environment(\.modelContext) private var ctx
    var startRestore = false

    @State private var password = ""
    @State private var password2 = ""
    @State private var exportDoc: VaultBackupFile?
    @State private var importing = false
    @State private var pendingFile: Data?
    @State private var restorePassword = ""
    @State private var mode = VaultBackupManager.RestoreMode.merge
    @State private var message: String?
    @State private var working = false
    @State private var last: Date?

    private static let lastKey = "lastLocalBackup"
    static func lastBackupDate() -> Date? { UserDefaults.standard.object(forKey: lastKey) as? Date }

    @State private var reveal = false
    static let minLength = 6
    private var passwordOK: Bool { password.count >= Self.minLength && password == password2 }

    var body: some View {
        OLEDScroll {
            BentoCard {
                SectionHeaderRow(title: "백업 파일 만들기", term: "AES-GCM") {
                    StatusPill(text: last.map { "최근 " + $0.formatted(.dateTime.month().day().hour().minute()) } ?? "백업 없음",
                               color: last == nil ? AppTheme.neonAmber : AppTheme.neonGreen)
                }
                MicroCaption("주기·사이트·구간·히트맵·트레이너·컨디션·APEX 기록과 설정을 암호화해 파일 하나로 만들어요. 영상 파일은 빠져서 보통 1MB 미만이에요.")
                PasswordBox(placeholder: "백업 비밀번호 (\(Self.minLength)자 이상)", text: $password, reveal: $reveal)
                PasswordBox(placeholder: "한 번 더", text: $password2, reveal: $reveal)
                // 버튼이 왜 꺼져 있는지 바로 보이게
                if password.isEmpty {
                    MicroCaption("비밀번호를 정하면 버튼이 켜져요.")
                } else if password.count < Self.minLength {
                    MicroCaption("\(Self.minLength)자 이상이어야 해요 (지금 \(password.count)자).", color: AppTheme.neonAmber)
                } else if password != password2 {
                    MicroCaption(password2.isEmpty ? "아래 칸에 한 번 더 입력해 주세요." : "두 비밀번호가 달라요.", color: AppTheme.neonCrimson)
                } else {
                    MicroCaption("두 비밀번호가 같아요.", color: AppTheme.neonGreen)
                }
                PrimaryActionButton(title: working ? "만드는 중…" : "백업 파일 만들기", icon: "lock.doc", busy: working) { makeLocal() }
                    .disabled(!passwordOK || working)
                MicroCaption("비밀번호를 잊으면 복원할 수 없어요. 따로 적어 두세요.", color: AppTheme.neonAmber)
            }

            BentoCard {
                SectionHeaderRow("백업 파일에서 복원", term: "UUID 병합")
                MicroCaption("파일 앱에서 .vaultbak 파일을 고른 뒤 비밀번호와 복원 방식을 정해요.")
                PrimaryActionButton(title: "파일 고르기", icon: "arrow.down.doc", color: AppTheme.textPrimary, filled: false) {
                    importing = true
                }
            }

            MicroCaption("정기적으로 파일 앱에 백업해 두세요. 앱을 지우면 개인 탭 기록도 같이 지워져요.", color: AppTheme.textTertiary)
        }
        .navigationTitle("백업")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: Binding(get: { exportDoc != nil }, set: { if !$0 { exportDoc = nil } }),
                      document: exportDoc, contentType: .data, defaultFilename: VaultBackupManager.suggestedFileName) { r in
            if case .success = r {
                let now = Date()
                UserDefaults.standard.set(now, forKey: Self.lastKey)
                last = now
                message = "백업 파일을 저장했어요"
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .item]) { r in
            guard case .success(let url) = r else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            pendingFile = try? Data(contentsOf: url)
            if pendingFile == nil { message = "파일을 읽지 못했어요" }
        }
        .sheet(isPresented: Binding(get: { pendingFile != nil }, set: { if !$0 { pendingFile = nil } })) {
            restoreSheet
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("확인", role: .cancel) {}
        }
        .onAppear {
            last = Self.lastBackupDate()
            if startRestore && pendingFile == nil { importing = true }
        }
    }

    private var restoreSheet: some View {
        NavigationStack {
            OLEDScroll {
                BentoCard {
                    SectionHeaderRow("비밀번호")
                    PasswordBox(placeholder: "백업 비밀번호", text: $restorePassword, reveal: $reveal)
                }
                BentoCard {
                    SectionHeaderRow("복원 방식", term: "UUID 병합")
                    ForEach(VaultBackupManager.RestoreMode.allCases) { m in
                        Button { mode = m } label: {
                            HStack {
                                Image(systemName: mode == m ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(mode == m ? AppTheme.neonGreen : AppTheme.textTertiary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: m.title).font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                                    MicroCaption(m == .overwrite
                                                 ? "지금 기기의 개인 탭 기록을 모두 지우고 백업 내용으로 바꿔요."
                                                 : "지금 기록은 그대로 두고, 백업에만 있는 기록을 더해요.")
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                PrimaryActionButton(title: "복원", icon: "arrow.counterclockwise",
                                    color: mode == .overwrite ? AppTheme.neonCrimson : AppTheme.neonGreen) { restore() }
                    .disabled(restorePassword.isEmpty)
            }
            .navigationTitle("파일에서 복원")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { pendingFile = nil } }
            }
        }
        .presentationDetents([.large])
    }

    private func restore() {
        guard let f = pendingFile else { return }
        do {
            let p = try VaultBackupManager.restore(f, password: restorePassword, mode: mode, context: ctx)
            message = "복원했어요: 기록 \(p.recordCount)개"
            pendingFile = nil
            restorePassword = ""
        } catch {
            message = error.localizedDescription
        }
    }

    private func makeLocal() {
        working = true
        let pw = password
        Task {
            defer { working = false }
            do {
                exportDoc = VaultBackupFile(data: try VaultBackupManager.makeBackup(context: ctx, password: pw))
            } catch {
                message = "백업 실패: \(error.localizedDescription)"
            }
        }
    }
}

/// 비밀번호 칸: 글자가 잘 보이고(흰 점), 눈 버튼으로 확인 가능.
/// iOS '강력한 암호' 자동 제안(newPassword)은 사이드로드 앱에서 입력을 가로채는 일이 있어 쓰지 않음
struct PasswordBox: View {
    let placeholder: String
    @Binding var text: String
    @Binding var reveal: Bool

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if reveal {
                    TextField("", text: $text, prompt: Text(verbatim: placeholder).foregroundStyle(AppTheme.textTertiary))
                } else {
                    SecureField("", text: $text, prompt: Text(verbatim: placeholder).foregroundStyle(AppTheme.textTertiary))
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .textContentType(.oneTimeCode)
            .foregroundStyle(AppTheme.textPrimary)
            .font(.system(size: 16, weight: .medium))
            Button { reveal.toggle() } label: {
                Image(systemName: reveal ? "eye.slash" : "eye").foregroundStyle(AppTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(reveal ? "비밀번호 가리기" : "비밀번호 보기")
        }
        .padding(12)
        .background(AppTheme.bgElevated2, in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(AppTheme.borderHairline, lineWidth: 1) }
    }
}
