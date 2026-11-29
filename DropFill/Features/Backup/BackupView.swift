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

/// 암호화 백업·복원 + Google Drive 자동 백업
struct BackupView: View {
    @Environment(\.modelContext) private var ctx
    @Query private var rows: [BackupSettings]
    @ObservedObject private var drive = GoogleDriveBackupService.shared

    @State private var password = ""
    @State private var password2 = ""
    @State private var exportDoc: VaultBackupFile?
    @State private var importing = false
    @State private var pendingFile: Data?
    @State private var restorePassword = ""
    @State private var mode = VaultBackupManager.RestoreMode.merge
    @State private var message: String?
    @State private var working = false
    @State private var drivePassword = ""
    @State private var driveRestore = false

    private var settings: BackupSettings? { rows.first }
    private var passwordOK: Bool { password.count >= 8 && password == password2 }

    var body: some View {
        Form {
            Section {
                SecureField("백업 비밀번호 (8자 이상)", text: $password).textContentType(.newPassword)
                SecureField("한 번 더", text: $password2).textContentType(.newPassword)
                Button {
                    makeLocal()
                } label: {
                    Label(working ? "만드는 중…" : "백업 파일 만들기", systemImage: "lock.doc")
                }
                .disabled(!passwordOK || working)
                Button { importing = true } label: { Label("백업 파일에서 복원", systemImage: "arrow.down.doc") }
            } header: {
                Text("파일로 백업")
            } footer: {
                Text("주기·사이트·구간·히트맵·트레이너·컨디션 기록과 설정을 AES-GCM으로 암호화한 .vaultbak 파일 하나로 만들어 파일 앱에 저장해요. 영상 파일은 빠져서 보통 1MB 미만이에요. 비밀번호를 잊으면 복원할 수 없어요.")
            }

            Section {
                TextField("iOS OAuth 클라이언트 ID", text: Binding(get: { drive.clientID }, set: { drive.clientID = $0 }), axis: .vertical)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.footnote.monospaced())
                if drive.signedIn {
                    Toggle("자동 백업", isOn: Binding(get: { settings?.googleDriveAutoBackupEnabled ?? false }, set: { on in
                        if on && SecureStore.get("backupPassword") == nil && !passwordOK {
                            message = "위에 백업 비밀번호를 먼저 정해 주세요."
                            return
                        }
                        if on && passwordOK { SecureStore.set(password, for: "backupPassword") }
                        settings?.googleDriveAutoBackupEnabled = on
                        try? ctx.save()
                    }))
                    if settings?.googleDriveAutoBackupEnabled == true {
                        Picker("주기", selection: Binding(get: { settings?.autoBackupIntervalHours ?? 24 },
                                                          set: { settings?.autoBackupIntervalHours = $0 })) {
                            Text("6시간").tag(6)
                            Text("12시간").tag(12)
                            Text("24시간").tag(24)
                            Text("3일").tag(72)
                        }
                    }
                    Button { backupToDrive() } label: { Label("지금 Drive에 백업", systemImage: "icloud.and.arrow.up") }
                        .disabled(drive.busy || (!passwordOK && SecureStore.get("backupPassword") == nil))
                    Button { driveRestore = true } label: { Label("Drive에서 최신 백업 복원", systemImage: "icloud.and.arrow.down") }
                        .disabled(drive.busy)
                    Button("연결 끊기", role: .destructive) { drive.signOut() }
                } else {
                    Button {
                        Task { await drive.signIn() }
                    } label: {
                        Label("Google 계정 연결", systemImage: "person.badge.key")
                    }
                    .disabled(drive.redirectScheme == nil || drive.busy)
                }
                if let s = drive.status { Text(s).font(.footnote).foregroundStyle(.secondary) }
                if let last = settings?.lastBackupDate {
                    LabeledContent("마지막 백업", value: last.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier: "ko_KR"))))
                }
            } header: {
                Text("Google Drive 자동 백업")
            } footer: {
                Text("drive.file 권한만 써서 이 앱이 만든 AppBackups 폴더의 암호화 파일만 다뤄요. Drive 앱에서도 백업 파일과 수정 시각을 볼 수 있어요. 자동 백업은 앱이 열려 있을 때 주기가 지나면, 그리고 기록을 추가하고 60초 뒤에 해요.\n\n클라이언트 ID는 Google Cloud Console(무료) → API 및 서비스 → 사용자 인증 정보 → OAuth 클라이언트 ID(iOS)에서 만들어요. Drive API를 켜고, OAuth 동의 화면을 '프로덕션'으로 게시해야 로그인이 7일 뒤에 풀리지 않아요.")
            }
        }
        .navigationTitle("백업")
        .fileExporter(isPresented: Binding(get: { exportDoc != nil }, set: { if !$0 { exportDoc = nil } }),
                      document: exportDoc, contentType: .data, defaultFilename: VaultBackupManager.suggestedFileName) { r in
            if case .success = r { message = "백업 파일을 저장했어요" }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .item]) { r in
            guard case .success(let url) = r else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            pendingFile = try? Data(contentsOf: url)
            if pendingFile == nil { message = "파일을 읽지 못했어요" }
        }
        .sheet(isPresented: Binding(get: { pendingFile != nil }, set: { if !$0 { pendingFile = nil } })) {
            restoreSheet(title: "파일에서 복원") {
                guard let f = pendingFile else { return }
                do {
                    let p = try VaultBackupManager.restore(f, password: restorePassword, mode: mode, context: ctx)
                    message = "복원했어요: 기록 \(p.recordCount)개"
                    pendingFile = nil
                } catch {
                    message = error.localizedDescription
                }
            }
        }
        .sheet(isPresented: $driveRestore) {
            restoreSheet(title: "Drive에서 복원") {
                guard let s = settings else { return }
                let pw = restorePassword
                driveRestore = false
                Task { await drive.restoreLatest(context: ctx, settings: s, password: pw, mode: mode) }
            }
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("확인", role: .cancel) {}
        }
        .onAppear {
            if rows.isEmpty { ctx.insert(BackupSettings()); try? ctx.save() }
        }
    }

    private func restoreSheet(title: String, run: @escaping () -> Void) -> some View {
        NavigationStack {
            Form {
                SecureField("백업 비밀번호", text: $restorePassword)
                Picker("방식", selection: $mode) {
                    ForEach(VaultBackupManager.RestoreMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                Section {
                } footer: {
                    Text(mode == .overwrite ? "지금 기기의 개인 탭 기록을 모두 지우고 백업 내용으로 바꿔요."
                         : "지금 기록은 그대로 두고, 백업에만 있는 기록을 추가해요.")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("취소") { pendingFile = nil; driveRestore = false }
                }
                ToolbarItem(placement: .confirmationAction) { Button("복원") { run() }.disabled(restorePassword.isEmpty) }
            }
        }
        .presentationDetents([.medium])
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

    private func backupToDrive() {
        guard let s = settings else { return }
        let pw = passwordOK ? password : (SecureStore.get("backupPassword") ?? "")
        if passwordOK && s.googleDriveAutoBackupEnabled { SecureStore.set(password, for: "backupPassword") }
        Task { await drive.backupNow(context: ctx, settings: s, password: pw) }
    }
}
