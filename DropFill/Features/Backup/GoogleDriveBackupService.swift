import AuthenticationServices
import CryptoKit
import Foundation
import Observation
import Security
import SwiftData
import UIKit

/// 자동 백업 설정
@Model
final class BackupSettings {
    var googleDriveAutoBackupEnabled: Bool = false
    var lastBackupDate: Date?
    var driveFileID: String?
    var driveFolderID: String?
    var autoBackupIntervalHours: Int = 24

    init() {}
}

/// 키체인 (이 기기에서만, 첫 잠금 해제 뒤 접근)
enum SecureStore {
    private static let service = "app.personal.dropfill.backup"

    static func set(_ value: String?, for key: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service, kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        guard let v = value, let data = v.data(using: .utf8) else { return }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: key, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

/// Google Drive 전용 폴더(AppBackups)에 .vaultbak 자동 백업. 서버 없이 앱이 Drive REST API를 직접 부름.
/// 권한은 drive.file만: 이 앱이 만든 폴더·파일만 볼 수 있다.
@MainActor
@Observable
final class GoogleDriveBackupService: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = GoogleDriveBackupService()

    static let scope = "https://www.googleapis.com/auth/drive.file"
    static let folderName = "AppBackups"
    static let fileName = "DropFill.vaultbak"
    private static let clientKey = "googleClientID"
    /// 로그인 창이 끝날 때까지 붙잡아 둠
    @ObservationIgnored private var authSession: ASWebAuthenticationSession?

    private(set) var signedIn = SecureStore.get("refresh") != nil
    private(set) var busy = false
    var status: String?

    var clientID: String = UserDefaults.standard.string(forKey: "googleClientID") ?? "" {
        didSet {
            let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != clientID { clientID = trimmed; return }
            UserDefaults.standard.set(clientID, forKey: Self.clientKey)
        }
    }

    /// iOS용 OAuth 클라이언트의 리디렉션: com.googleusercontent.apps.<번호>:/oauthredirect
    var redirectScheme: String? {
        let id = clientID
        guard id.hasSuffix(".apps.googleusercontent.com") else { return nil }
        let prefix = id.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
        return "com.googleusercontent.apps." + prefix
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }

    // MARK: 로그인 (PKCE)

    nonisolated static func pkcePair() -> (verifier: String, challenge: String) {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let verifier = base64url(Data(bytes))
        let challenge = base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        return (verifier, challenge)
    }

    nonisolated static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func signIn() async {
        guard let scheme = redirectScheme else { status = "클라이언트 ID 형식이 맞지 않아요 (…apps.googleusercontent.com)"; return }
        let redirect = scheme + ":/oauthredirect"
        let (verifier, challenge) = Self.pkcePair()
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: clientID), .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: Self.scope),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "access_type", value: "offline"), .init(name: "prompt", value: "consent"),
        ]
        busy = true
        defer { busy = false }
        do {
            let callback: URL = try await withCheckedThrowingContinuation { cont in
                let s = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: scheme) { url, err in
                    if let url { cont.resume(returning: url) } else { cont.resume(throwing: err ?? URLError(.cancelled)) }
                }
                s.presentationContextProvider = self
                s.prefersEphemeralWebBrowserSession = true
                self.authSession = s
                s.start()
            }
            guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "code" })?.value else { status = "로그인이 취소됐어요"; return }
            let tok = try await token(["code": code, "client_id": clientID, "redirect_uri": redirect,
                                       "grant_type": "authorization_code", "code_verifier": verifier])
            SecureStore.set(tok.refresh, for: "refresh")
            signedIn = tok.refresh != nil
            status = signedIn ? "Google Drive에 연결됐어요" : "갱신 토큰을 못 받았어요. 다시 로그인해 주세요."
        } catch {
            if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { status = nil; return }
            status = "로그인 실패: \(error.localizedDescription)"
        }
    }

    func signOut() {
        SecureStore.set(nil, for: "refresh")
        SecureStore.set(nil, for: "access")
        signedIn = false
        status = "연결을 끊었어요"
    }

    private struct Token { var access: String; var refresh: String?; var expires: Date }

    private func token(_ form: [String: String]) async throws -> Token {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var c = URLComponents()
        c.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        req.httpBody = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let access = json["access_token"] as? String else {
            throw NSError(domain: "drive", code: 1, userInfo: [NSLocalizedDescriptionKey: (json["error_description"] as? String) ?? "토큰 오류"])
        }
        let exp = Date().addingTimeInterval((json["expires_in"] as? Double) ?? 3000)
        SecureStore.set(access, for: "access")
        UserDefaults.standard.set(exp.timeIntervalSince1970, forKey: "googleAccessExp")
        return Token(access: access, refresh: json["refresh_token"] as? String, expires: exp)
    }

    /// 만료 1분 전이면 갱신 토큰으로 자동 갱신
    private func accessToken() async throws -> String {
        let exp = UserDefaults.standard.double(forKey: "googleAccessExp")
        if let a = SecureStore.get("access"), Date().timeIntervalSince1970 < exp - 60 { return a }
        guard let r = SecureStore.get("refresh") else {
            signedIn = false
            throw NSError(domain: "drive", code: 2, userInfo: [NSLocalizedDescriptionKey: "Google 로그인이 필요해요"])
        }
        return try await token(["client_id": clientID, "refresh_token": r, "grant_type": "refresh_token"]).access
    }

    // MARK: Drive REST

    private func call(_ method: String, _ url: String, body: Data? = nil, contentType: String? = nil) async throws -> Data {
        var req = URLRequest(url: URL(string: url)!)
        req.httpMethod = method
        let bearer = try await accessToken()
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        if let ct = contentType { req.setValue(ct, forHTTPHeaderField: "Content-Type") }
        req.httpBody = body
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw NSError(domain: "drive", code: code, userInfo: [NSLocalizedDescriptionKey: "Drive 오류 (HTTP \(code))"])
        }
        return data
    }

    private func q(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(.init(charactersIn: "&+=?"))) ?? s }

    private func ensureFolder(_ settings: BackupSettings) async throws -> String {
        if let id = settings.driveFolderID { return id }
        let query = "name='\(Self.folderName)' and mimeType='application/vnd.google-apps.folder' and trashed=false"
        let found = try await call("GET", "https://www.googleapis.com/drive/v3/files?q=\(q(query))&fields=files(id)")
        if let files = (try? JSONSerialization.jsonObject(with: found) as? [String: Any])?["files"] as? [[String: Any]],
           let id = files.first?["id"] as? String {
            settings.driveFolderID = id
            return id
        }
        let meta = try JSONSerialization.data(withJSONObject: ["name": Self.folderName, "mimeType": "application/vnd.google-apps.folder"])
        let made = try await call("POST", "https://www.googleapis.com/drive/v3/files?fields=id", body: meta, contentType: "application/json")
        guard let id = (try? JSONSerialization.jsonObject(with: made) as? [String: Any])?["id"] as? String else {
            throw NSError(domain: "drive", code: 3, userInfo: [NSLocalizedDescriptionKey: "폴더를 만들지 못했어요"])
        }
        settings.driveFolderID = id
        return id
    }

    /// 있으면 덮어쓰기(PATCH), 없으면 새로 만들기(multipart POST)
    func upload(_ file: Data, settings: BackupSettings) async throws {
        if let id = settings.driveFileID {
            do {
                _ = try await call("PATCH", "https://www.googleapis.com/upload/drive/v3/files/\(id)?uploadType=media",
                                   body: file, contentType: "application/octet-stream")
                return
            } catch let e as NSError where e.code == 404 {
                settings.driveFileID = nil
            }
        }
        let folder = try await ensureFolder(settings)
        let boundary = "dropfill-" + UUID().uuidString
        var body = Data()
        let meta = try JSONSerialization.data(withJSONObject: ["name": Self.fileName, "parents": [folder]])
        body.append(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(meta)
        body.append(Data("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(file)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let made = try await call("POST", "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id",
                                  body: body, contentType: "multipart/related; boundary=\(boundary)")
        settings.driveFileID = (try? JSONSerialization.jsonObject(with: made) as? [String: Any])?["id"] as? String
    }

    /// AppBackups 폴더의 가장 최근 백업
    func latestBackup(settings: BackupSettings) async throws -> (id: String, modified: String, data: Data)? {
        let folder = try await ensureFolder(settings)
        let query = "'\(folder)' in parents and trashed=false"
        let list = try await call("GET", "https://www.googleapis.com/drive/v3/files?q=\(q(query))&orderBy=modifiedTime%20desc&pageSize=1&fields=files(id,modifiedTime)")
        guard let f = ((try? JSONSerialization.jsonObject(with: list) as? [String: Any])?["files"] as? [[String: Any]])?.first,
              let id = f["id"] as? String else { return nil }
        let data = try await call("GET", "https://www.googleapis.com/drive/v3/files/\(id)?alt=media")
        settings.driveFileID = id
        return (id, (f["modifiedTime"] as? String) ?? "", data)
    }

    // MARK: 자동 백업

    @ObservationIgnored private var debounce: Task<Void, Never>?

    /// 주요 기록을 추가하면 60초 뒤 (그동안 또 바뀌면 다시 60초) 백업
    func noteChange(_ container: ModelContainer?) {
        debounce?.cancel()
        debounce = Task {
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled { await autoBackupIfDue(container, force: true) }
        }
    }

    /// 앱이 앞에 있을 때: 자동 백업이 켜져 있고 주기가 지났으면 백업
    func autoBackupIfDue(_ container: ModelContainer?, force: Bool = false) async {
        guard !UITestMode.underTests, let container, !busy else { return }
        let ctx = container.mainContext
        guard let s = (try? ctx.fetch(FetchDescriptor<BackupSettings>()))?.first, s.googleDriveAutoBackupEnabled,
              signedIn, let pw = SecureStore.get("backupPassword") else { return }
        if !force, let last = s.lastBackupDate, Date().timeIntervalSince(last) < Double(s.autoBackupIntervalHours) * 3600 { return }
        await backupNow(context: ctx, settings: s, password: pw)
    }

    func backupNow(context ctx: ModelContext, settings s: BackupSettings, password: String) async {
        busy = true
        defer { busy = false }
        do {
            let file = try VaultBackupManager.makeBackup(context: ctx, password: password)
            try await upload(file, settings: s)
            s.lastBackupDate = Date()
            try? ctx.save()
            status = "Drive에 백업했어요 (\(ByteCountFormatter.string(fromByteCount: Int64(file.count), countStyle: .file)))"
        } catch {
            status = "백업 실패: \(error.localizedDescription)"
        }
    }

    func restoreLatest(context ctx: ModelContext, settings s: BackupSettings, password: String,
                       mode: VaultBackupManager.RestoreMode) async {
        busy = true
        defer { busy = false }
        do {
            guard let b = try await latestBackup(settings: s) else { status = "Drive에 백업이 없어요"; return }
            let p = try VaultBackupManager.restore(b.data, password: password, mode: mode, context: ctx)
            status = "복원했어요: 기록 \(p.recordCount)개 (\(b.modified.prefix(16).replacingOccurrences(of: "T", with: " ")) 백업)"
        } catch {
            status = "복원 실패: \(error.localizedDescription)"
        }
    }
}
