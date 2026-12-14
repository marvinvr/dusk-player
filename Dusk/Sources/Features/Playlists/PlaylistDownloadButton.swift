#if !os(tvOS)
import SwiftUI

/// The playlist hero's Download button: queues every movie, episode and video
/// in the playlist as its own download (`DownloadManager.queuePlaylistDownload`),
/// skipping what cannot be downloaded or is already on the device. Drawn like
/// the detail pages' icon-only `DownloadActionButton`; pausing and deleting
/// stay in Downloads, since the items are separate downloads.
struct PlaylistDownloadButton: View {
    @Environment(DownloadManager.self) private var downloadManager
    @State private var isStarting = false
    @State private var isShowingQualitySelection = false

    let items: [MediaItem]

    #if os(macOS)
    @Environment(\.detailHeroMacControlSize) private var macControlSize
    #endif
    @Environment(\.detailHeroStretchesSecondaryButtons) private var stretchesInHero

    var body: some View {
        let state = downloadManager.playlistDownloadState(items: items)
        if DownloadsFeature.isVisible, state.hasDownloadableItems {
            Button {
                handleTap(state)
            } label: {
                label(state)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(state.status == .failed && state.itemsToQueue.isEmpty ? Color.red : Color.primary)
                    .contentShape(Capsule())
            }
            .detailHeroNativeSecondaryButtonStyle()
            .accessibilityLabel(title(state))
            .disabled(isStarting || state.isDeleting)
            .sheet(isPresented: $isShowingQualitySelection) {
                DownloadQualitySelectionSheet(
                    qualities: qualities(state),
                    conversionKind: state.itemsToQueue.first.map(downloadManager.downloadConversionKind(for:)) ?? .serverJob
                ) { quality, _ in
                    isShowingQualitySelection = false
                    start(quality: quality)
                }
            }
        }
    }

    @ViewBuilder
    private func label(_ state: PlaylistDownloadState) -> some View {
        #if os(macOS)
        let glyphGrowth: CGFloat = macControlSize == .extraLarge ? 4 : 0
        icon(state)
            .font(.system(size: 13 + glyphGrowth / 2, weight: .semibold))
            .frame(
                width: detailHeroMacSecondaryGlyphBox + glyphGrowth,
                height: detailHeroMacSecondaryGlyphBox + glyphGrowth
            )
            .help(title(state))
        #else
        icon(state)
            .frame(minWidth: 24, maxWidth: stretchesInHero ? .infinity : nil, minHeight: 32)
        #endif
    }

    @ViewBuilder
    private func icon(_ state: PlaylistDownloadState) -> some View {
        if isStarting || state.isDeleting {
            ProgressView()
                .controlSize(.small)
                .tint(Color.primary)
        } else if !state.itemsToQueue.isEmpty {
            Image(systemName: "arrow.down.circle")
        } else {
            switch state.status {
            case .queued, .preparing:
                Image(systemName: "clock")
            case .downloading:
                CircularProgressView(progress: state.progress)
                    .frame(width: 16, height: 16)
            case .paused:
                Image(systemName: "pause.circle")
            case .completed:
                Image(systemName: "checkmark.circle.fill")
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
            case .cancelled, nil:
                Image(systemName: "arrow.down.circle")
            }
        }
    }

    private func title(_ state: PlaylistDownloadState) -> String {
        if isStarting { return "Starting Download" }
        if !state.itemsToQueue.isEmpty { return "Download Playlist" }
        return switch state.status {
        case .queued: "Queued"
        case .preparing: "Preparing"
        case .downloading: "\(Int((state.progress * 100).rounded()))%"
        case .paused: "Paused"
        case .completed: "Downloaded"
        case .failed: "Download Failed"
        case .cancelled, nil: "Download Playlist"
        }
    }

    /// The first queued item's server decides (a playlist lives on one);
    /// each item still falls back to Original if its server cannot convert.
    private func qualities(_ state: PlaylistDownloadState) -> [DownloadQuality] {
        state.itemsToQueue.first.map(downloadManager.downloadQualities(for:)) ?? [.original]
    }

    private func handleTap(_ state: PlaylistDownloadState) {
        // Everything is queued or saved: nothing to start.
        guard !isStarting, !state.itemsToQueue.isEmpty else { return }
        if qualities(state).count > 1 {
            isShowingQualitySelection = true
        } else {
            start(quality: nil)
        }
    }

    private func start(quality: DownloadQuality?) {
        isStarting = true
        Task {
            await downloadManager.queuePlaylistDownload(items: items, quality: quality)
            isStarting = false
        }
    }
}
#endif
