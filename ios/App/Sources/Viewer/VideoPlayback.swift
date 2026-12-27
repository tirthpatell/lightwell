import AVFoundation
import LightwellCore
import SwiftUI

/// The video on screen, as its controls and the slideshow see it.
@MainActor
@Observable
final class VideoPlayback {
    private(set) var itemID: String?
    private(set) var isPlaying = false
    private(set) var hasEnded = false
    private(set) var time = 0.0
    private(set) var duration = 0.0
    /// Why the video cannot be played, and for which one.
    private(set) var failure: (itemID: String, message: String)?

    @ObservationIgnored private var retry: (@MainActor () -> Void)?
    @ObservationIgnored private var failureObservation: NSKeyValueObservation?
    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var isScrubbing = false
    @ObservationIgnored private var resumesAfterScrubbing = false

    func attach(_ player: AVPlayer, itemID: String, duration: Double, retry: @escaping @MainActor () -> Void) {
        detach(self.itemID)
        failure = nil
        failureObservation = player.currentItem?.observe(\.status, options: [.initial, .new]) { @Sendable [weak self] item, _ in
            guard item.status == .failed else { return }
            let message = item.error?.localizedDescription ?? "The video could not be loaded."
            Task { @MainActor in
                guard let self, self.itemID == itemID else { return }
                self.fail(itemID, message: message, retry: retry)
            }
        }
        self.player = player
        self.itemID = itemID
        self.duration = duration
        refresh()
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 10),
            queue: .main
        ) { @Sendable [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated { self.refresh() }
        }
        statusObservation = player.observe(\.timeControlStatus) { @Sendable [weak self] _, _ in
            guard let self else { return }
            Task { @MainActor in self.refresh() }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { @Sendable [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated { self.hasEnded = true }
        }
    }

    /// Ignored when another video has taken over in the meantime.
    func detach(_ itemID: String?) {
        guard let player, self.itemID == itemID else { return }
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        statusObservation?.invalidate()
        failureObservation?.invalidate()
        failureObservation = nil
        (self.player, self.itemID, timeObserver, endObserver, statusObservation) = (nil, nil, nil, nil, nil)
        (isPlaying, hasEnded, isScrubbing) = (false, false, false)
    }

    func fail(_ itemID: String, message: String, retry: @escaping @MainActor () -> Void) {
        failure = (itemID, message)
        self.retry = retry
    }

    func clearFailure(of itemID: String) {
        if failure?.itemID == itemID { failure = nil }
    }

    func tryAgain() {
        failure = nil
        retry?()
    }

    func play() {
        if duration > 0, time >= duration - 0.1 { seek(to: 0) }
        hasEnded = false
        player?.play()
    }

    func togglePlayback() {
        if isPlaying { player?.pause() } else { play() }
    }

    func scrub(to seconds: Double) {
        hasEnded = false
        seek(to: seconds)
    }

    func scrubbingChanged(_ isActive: Bool) {
        isScrubbing = isActive
        if isActive {
            resumesAfterScrubbing = isPlaying
            player?.pause()
        } else if resumesAfterScrubbing {
            player?.play()
        }
    }

    private func seek(to seconds: Double) {
        time = seconds
        let tolerance = CMTime(value: 1, timescale: 10)
        player?.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: tolerance,
            toleranceAfter: tolerance
        )
    }

    private func refresh() {
        guard let player else { return }
        isPlaying = player.timeControlStatus != .paused
        if let length = player.currentItem?.duration.seconds, length.isFinite, length > 0 { duration = length }
        let current = player.currentTime().seconds
        if !isScrubbing, current.isFinite { time = max(0, current) }
    }

    // MARK: - Sound

    /// Videos are heard even when the phone is on silent.
    static func useVideoSound() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    static func useLivePhotoSound() {
        try? AVAudioSession.sharedInstance().setCategory(.soloAmbient, mode: .default)
    }

    /// Lets the music of other apps go on. Off the main thread, because it can take a moment.
    static func releaseSound() {
        Task.detached {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

/// Play, pause and scrub. The system player's own controls would lie under the viewer's bars.
struct VideoControlsBar: View {
    let playback: VideoPlayback

    var body: some View {
        HStack(spacing: 12) {
            Button {
                playback.togglePlayback()
            } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")

            Text(AssetDuration(seconds: playback.time).formattedBadge)
            Slider(
                value: Binding(
                    get: { min(playback.time, playback.duration) },
                    set: { playback.scrub(to: $0) }
                ),
                in: 0...max(playback.duration, 0.1)
            ) {
                Text("Position")
            } onEditingChanged: {
                playback.scrubbingChanged($0)
            }
            .accessibilityValue(AssetDuration(seconds: playback.time).formattedBadge)
            Text(AssetDuration(seconds: playback.duration).formattedBadge)
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .glassEffect()
        .padding(.horizontal, 16)
    }
}
