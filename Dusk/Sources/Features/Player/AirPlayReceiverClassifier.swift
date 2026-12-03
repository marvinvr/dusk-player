import Foundation

/// Decides whether the selected AirPlay route shows video (Apple TV, AirPlay
/// TV) or only plays audio (HomePod, AirPlay speaker).
///
/// The audio session reports every AirPlay receiver as the same `.airPlay`
/// port, and no public API exposes what the receiver can do. The only signal is
/// whether an AVPlayer that is playing video actually goes external, so the
/// answer arrives a moment after the route does.
struct AirPlayReceiverClassifier {
    struct Port: Equatable {
        let uid: String
        let name: String
    }

    enum Receiver: Equatable {
        case none
        /// An AirPlay route nothing is known about yet. Treated as local.
        case undetermined
        case audioOnly
        case video
    }

    /// A player can report the previous receiver's state for a moment after a
    /// route change, so "external" only counts once it lasts.
    static let videoSettleTime: TimeInterval = 1
    /// How long a player may take to go external before the route counts as
    /// audio only. Later evidence for video still wins.
    static let audioOnlySettleTime: TimeInterval = 5

    private(set) var port: Port?
    private(set) var receiver: Receiver = .none
    private var evidence: (isExternal: Bool, since: TimeInterval)?

    mutating func routeChanged(to port: Port?) {
        guard port != self.port else { return }
        self.port = port
        receiver = port == nil ? .none : .undetermined
        evidence = nil
    }

    /// - Parameter isExternal: what a playing AVPlayer reports, or nil when no
    ///   player can tell right now. Nil keeps the verdict, so it survives the
    ///   engine swap of the AirPlay handoff.
    mutating func observe(isExternal: Bool?, at time: TimeInterval) {
        guard port != nil, let isExternal else {
            evidence = nil
            return
        }
        if evidence?.isExternal != isExternal {
            evidence = (isExternal, time)
        }
        guard let since = evidence?.since else { return }
        if isExternal, time - since >= Self.videoSettleTime {
            receiver = .video
        } else if !isExternal, time - since >= Self.audioOnlySettleTime {
            receiver = .audioOnly
        }
    }
}
