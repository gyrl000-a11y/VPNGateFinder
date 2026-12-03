import AVFoundation
import MediaPlayer
import Observation
import UIKit
import WebKit

/// 스피커 무음 안전장치: 이어폰이 아니면 보관함·세로 피드를 무음으로 시작
@MainActor
@Observable
final class SpeakerGuard {
    static let shared = SpeakerGuard()
    static let key = "media.muteOnSpeaker"

    /// 켜면(기본) 스피커로 나갈 때 무조건 무음으로 시작
    var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: Self.key) } }
    /// 지금 소리가 이어폰(유선·블루투스)으로만 나가는지
    private(set) var headphones: Bool

    @ObservationIgnored private var token: NSObjectProtocol?

    private init() {
        enabled = UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true
        headphones = Self.isPrivate(ports: AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType))
        token = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                       object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func refresh() {
        let h = Self.isPrivate(ports: AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType))
        if h != headphones { headphones = h }
    }

    /// 새로 재생을 시작할 때 무음이어야 하는지
    var startMuted: Bool { Self.shouldMute(enabled: enabled, headphones: headphones) }

    nonisolated static func shouldMute(enabled: Bool, headphones: Bool) -> Bool { enabled && !headphones }

    /// 출력이 모두 이어폰일 때만 true (스피커·에어플레이·차량은 false)
    nonisolated static func isPrivate(ports: [AVAudioSession.Port]) -> Bool {
        let ok: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP]
        return !ports.isEmpty && ports.allSatisfy { ok.contains($0) }
    }
}

/// 잠금 화면·제어 센터 '지금 재생 중'에 보관함·피드·스텔스 브라우저가 절대 뜨지 않게
@MainActor
enum MediaPrivacy {
    /// 보관함 플레이어·세로 피드를 열 때: 다른 앱 소리와 섞이는(mixWithOthers) 세션으로 재생.
    /// 섞이는 세션은 iOS가 '지금 재생 중' 앱으로 잡지 않는다.
    static func prepareVaultPlayback() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? s.setActive(true)
        clearNowPlaying()
        HapticCoachEngine.shared.recoverAfterAudioSessionChange()
    }

    /// 잠금 화면 정보와 원격 버튼(재생·멈춤·건너뛰기)을 비움
    static func clearNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        let c = MPRemoteCommandCenter.shared()
        let cmds: [MPRemoteCommand] = [c.playCommand, c.pauseCommand, c.togglePlayPauseCommand, c.nextTrackCommand,
                    c.previousTrackCommand, c.skipForwardCommand, c.skipBackwardCommand, c.changePlaybackPositionCommand]
        for cmd in cmds {
            cmd.removeTarget(nil)
            cmd.isEnabled = false
        }
    }

    /// 앱이 비활성(제어 센터·앱 전환기)·백그라운드로 갈 때: 웹 영상 멈춤 + 정보 지움.
    /// 백그라운드면 웹 재생을 막아 두고, 대기열 유지·트레이너 소리가 없을 때만 오디오 세션을 끔.
    static func leaveForeground(background: Bool) {
        for t in webTabs {
            t.webView.pauseAllMediaPlayback(completionHandler: nil)
            if background { t.webView.setAllMediaPlaybackSuspended(true, completionHandler: nil) }
        }
        clearNowPlaying()
        guard background else { return }
        // 화면들이 플레이어를 멈출 시간을 조금 준 뒤 끔 (재생 중이면 세션이 꺼지지 않음)
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard UIApplication.shared.applicationState == .background,
                  !KeepAlive.isRunning, !AudioPulseCoach.shared.isRunning else { return }
            clearNowPlaying()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private static var webTabs: [StealthBrowserModel] { BrowserTabs.isCreated ? BrowserTabs.shared.tabs : [] }

    static func enterForeground() {
        for t in webTabs { t.webView.setAllMediaPlaybackSuspended(false, completionHandler: nil) }
    }

    /// 스텔스 브라우저 페이지가 Media Session으로 잠금 화면 정보를 올리지 못하게 (모든 프레임, 문서 시작 때)
    static let mediaSessionBlocker = """
    (function(){try{var ms=navigator.mediaSession;if(!ms)return;
    Object.defineProperty(ms,'metadata',{configurable:true,get:function(){return null},set:function(){}});
    ms.setActionHandler=function(){};ms.setPositionState=function(){};
    }catch(e){}})();
    """
}
