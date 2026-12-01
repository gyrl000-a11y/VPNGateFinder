import AVFoundation

/// 재생 '의도'(사용자가 재생을 눌렀는지)와 AVPlayer의 실제 상태를 나눠서 다루는 순수 계산.
/// 화면 버튼은 실제 상태를 따르고, 준비가 늦게 끝나도 의도가 남아 있으면 그때 다시 재생한다. (테스트 있음)
enum PlaybackSync {
    /// 화면에 보일 재생 상태
    enum Display: Equatable {
        /// 실제로 재생 중 → 일시정지 버튼
        case playing
        /// 재생하려고 준비·버퍼링 중 → 일시정지 버튼 + 불러오는 중 표시
        case loading
        /// 멈춤 → 재생 버튼
        case paused
    }

    nonisolated static func display(wantsPlay: Bool, status: AVPlayer.TimeControlStatus) -> Display {
        switch status {
        case .playing: return .playing
        case .waitingToPlayAtSpecifiedRate: return wantsPlay ? .loading : .paused
        case .paused: return .paused
        @unknown default: return .paused
        }
    }

    /// 재생 버튼을 눌렀을 때 다음 의도: 화면에 재생 중(또는 준비 중)으로 보이면 멈추고, 아니면 재생
    nonisolated static func toggledIntent(_ shown: Display) -> Bool { shown == .paused }

    /// 아이템 준비·탐색이 끝난 시점에 play()를 다시 넣어야 하는지
    /// (재생 의도가 있는데 아이템이 준비됐고 아직 실제로 재생 중이 아닐 때만)
    nonisolated static func needsKick(wantsPlay: Bool, itemReady: Bool, status: AVPlayer.TimeControlStatus) -> Bool {
        wantsPlay && itemReady && status != .playing
    }

    /// 실제로 재생 중이던 플레이어가 우리가 멈추지 않았는데 멈춤(파일 끝·시스템 중단) → 재생 의도를 내려야 함
    nonisolated static func externallyStopped(wasPlaying: Bool, wantsPlay: Bool, status: AVPlayer.TimeControlStatus) -> Bool {
        wasPlaying && wantsPlay && status == .paused
    }
}
