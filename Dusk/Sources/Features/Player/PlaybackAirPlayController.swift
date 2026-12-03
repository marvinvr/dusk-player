import Foundation
import Observation

#if os(iOS)
import AVFoundation
import AVKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#endif

/// Observes the system media route selected for Dusk's long-form video audio
/// session. The coordinator uses this signal to replace VLC-only/direct-play
/// sources with an AVPlayer-compatible Plex HLS stream before handing video to
/// an AirPlay receiver.
///
/// Only a receiver that shows video counts as selected. With a HomePod the
/// system routes the audio there and the video stays on this device; see
/// `AirPlayReceiverClassifier`.
@MainActor @Observable
final class PlaybackAirPlayController {
    private(set) var isAirPlayRouteSelected = false
    private(set) var routeDisplayName: String?
    @ObservationIgnored var routeSelectionDidChange: (@MainActor (Bool) -> Void)?
    /// The engine now playing.
    @ObservationIgnored var currentEngine: (@MainActor () -> (any PlaybackEngine)?)?
    /// Whether a player is open, so a route is worth classifying.
    @ObservationIgnored var isPlaybackPresented: (@MainActor () -> Bool)?

    #if os(iOS)
    @ObservationIgnored nonisolated(unsafe) private var routeChangeObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var classifier = AirPlayReceiverClassifier()
    @ObservationIgnored private var probe: AirPlayVideoProbe?
    /// The engine last told about a video receiver. An engine that starts after
    /// the verdict arrived still has to hear about it once.
    @ObservationIgnored private weak var notifiedEngine: (any PlaybackEngine)?

    init() {
        refreshRoute()
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshRoute()
            }
        }
    }

    deinit {
        monitorTask?.cancel()
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
    }

    func refreshRoute() {
        let airPlayOutput = AVAudioSession.sharedInstance().currentRoute.outputs.first {
            $0.portType == .airPlay
        }
        let port = airPlayOutput.map { AirPlayReceiverClassifier.Port(uid: $0.uid, name: $0.portName) }
        if port != classifier.port {
            probe = nil
            notifiedEngine = nil
        }
        classifier.routeChanged(to: port)
        routeDisplayName = port?.name
        publishSelection()
        startMonitoringIfNeeded()
    }

    /// Whether playback that is about to start goes to a video receiver. Waits
    /// briefly when an AirPlay route has not been classified yet; a receiver
    /// that answers later takes over through `routeSelectionDidChange`.
    func resolveVideoReceiver() async -> Bool {
        refreshRoute()
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while classifier.receiver == .undetermined,
              ProcessInfo.processInfo.systemUptime < deadline,
              !Task.isCancelled {
            observeReceiver()
            try? await Task.sleep(for: .milliseconds(100))
        }
        return isAirPlayRouteSelected
    }

    private func startMonitoringIfNeeded() {
        guard monitorTask == nil, classifier.port != nil, isPlaybackPresented?() == true else { return }
        monitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self,
                  self.classifier.port != nil, self.isPlaybackPresented?() == true {
                self.observeReceiver()
                try? await Task.sleep(for: .milliseconds(250))
            }
            self?.probe = nil
            self?.monitorTask = nil
        }
    }

    private func observeReceiver() {
        let engine = currentEngine?()
        let isExternal: Bool?
        if let engine, engine.supportsExternalPlayback {
            // The session's own player is the better witness, and two players
            // must not compete for the receiver.
            probe = nil
            isExternal = engine.isExternalPlaybackActive ? true : (engine.state == .playing ? false : nil)
        } else if classifier.receiver == .video {
            probe = nil
            isExternal = nil
        } else {
            if probe == nil, classifier.receiver == .undetermined {
                probe = AirPlayVideoProbe()
            }
            isExternal = probe?.isExternalPlaybackActive
            // Keeps running after an audio-only verdict until its clip ends:
            // a sleeping Apple TV can take longer than that to answer.
            if probe?.isFinished == true, classifier.receiver == .audioOnly { probe = nil }
        }
        classifier.observe(isExternal: isExternal, at: ProcessInfo.processInfo.systemUptime)
        publishSelection()

        switch classifier.receiver {
        case .video:
            if let engine, engine !== notifiedEngine {
                notifiedEngine = engine
                routeSelectionDidChange?(true)
            }
        case .audioOnly:
            engine?.adaptBufferingToAudioRoute()
        case .none, .undetermined:
            break
        }
    }

    private func publishSelection() {
        let selected = classifier.receiver == .video
        guard selected != isAirPlayRouteSelected else { return }
        isAirPlayRouteSelected = selected
        if !selected {
            notifiedEngine = nil
            routeSelectionDidChange?(false)
        }
    }
    #else
    init() {}

    func refreshRoute() {}
    func resolveVideoReceiver() async -> Bool { false }
    #endif
}

#if os(iOS)
/// Plays a silent black clip on an AVPlayer of its own to learn whether the
/// AirPlay route takes video. VLCKit sessions have no AVPlayer to ask, and
/// `isExternalPlaybackActive` says nothing until a video item plays. A HomePod
/// leaves the clip on this device, where no view shows it.
@MainActor
private final class AirPlayVideoProbe {
    private let player: AVPlayer?
    private let layer: AVPlayerLayer?

    init() {
        guard let url = Bundle.main.url(forResource: "AirPlayProbe", withExtension: "mp4") else {
            player = nil
            layer = nil
            return
        }
        let player = AVPlayer(url: url)
        player.allowsExternalPlayback = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.actionAtItemEnd = .pause
        layer = AVPlayerLayer(player: player)
        self.player = player
        player.play()
    }

    var isExternalPlaybackActive: Bool { player?.isExternalPlaybackActive ?? false }

    var isFinished: Bool {
        guard let item = player?.currentItem else { return false }
        return item.status == .failed || item.currentTime().seconds >= 29
    }
}
#endif

#if os(iOS)
/// SwiftUI wrapper around Apple's system-owned route picker. The system keeps
/// discovery, authorization, route naming, and connection UI authoritative;
/// Dusk only asks it to prioritize video-capable receivers.
///
/// The picker is deliberately glyph-less: both tints are clear so it renders
/// nothing and acts purely as the control surface underneath the symbol
/// `PlayerAirPlayControl` draws. See that view for why.
struct PlayerAirPlayRoutePicker: UIViewRepresentable {
    let isActive: Bool

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = true
        picker.backgroundColor = .clear
        applyAppearance(to: picker)
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context: Context) {
        applyAppearance(to: picker)
    }

    /// `AVRoutePickerView` has an intrinsic size of its own. Left to report it,
    /// the representable can both grow the stack it sits in and end up with a
    /// touch target that no longer matches the circle Dusk draws around it, so
    /// take the proposal instead.
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: AVRoutePickerView,
        context: Context
    ) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 44, height: 44))
    }

    private func applyAppearance(to picker: AVRoutePickerView) {
        picker.tintColor = .clear
        picker.activeTintColor = .clear
        picker.accessibilityLabel = isActive ? "Change AirPlay Device" : "AirPlay"
    }
}

/// Dusk's AirPlay button face: the app's own symbol with the system route
/// picker invisibly on top, so a tap still opens the system route sheet.
///
/// `AVRoutePickerView` lays its glyph out on its own metrics rather than
/// centering it in whatever size it is given, which leaves the symbol sitting
/// visibly high in a 44pt circle, at a weight that never matches the Close,
/// Picture in Picture, and zoom symbols beside it. Drawing the symbol here is
/// what gets both right, and the system view remains the actual control, so
/// discovery, route naming, and connection UI all stay Apple's.
struct PlayerAirPlayControl: View {
    let isActive: Bool
    var symbolFont: Font = .title3.weight(.semibold)

    var body: some View {
        ZStack {
            Image(systemName: "airplayvideo")
                .font(symbolFont)
                .foregroundStyle(.white)
                .accessibilityHidden(true)

            PlayerAirPlayRoutePicker(isActive: isActive)
        }
    }
}
#endif
