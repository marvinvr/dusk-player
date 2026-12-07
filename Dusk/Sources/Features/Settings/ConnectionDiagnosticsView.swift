import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// What the last connection selection saw, per server: every candidate URL,
/// how it answered, its latency, and which one won. Deliberately plain — it is
/// a support tool ("tell me what your phone sees"), reached from the bottom of
/// Server Priority. URLs never carry the token.
struct ConnectionDiagnosticsView: View {
    @Environment(MediaService.self) private var media
    @Environment(ServerConnectionCoordinator.self) private var connections
    @State private var isTesting = false
    @State private var didCopy = false

    private var pool: ServerPool { media.pool }

    private var serverIDs: [String] {
        pool.priorityOrderedIdentifiers.filter { pool.state(for: $0) != .disabled }
    }

    private var reportText: String {
        serverIDs.map { serverID in
            let state = Self.stateText(pool.state(for: serverID))
            guard let report = pool.reports[serverID] else {
                return "\(pool.displayName(for: serverID)): \(state), no selection recorded yet"
            }
            return "State: \(state)\n" + report.text
        }
        .joined(separator: "\n\n")
    }

    var body: some View {
        content
            .duskSettingsPageBackground()
            .duskNavigationTitle("Connection Diagnostics")
            .duskNavigationBarTitleDisplayModeInline()
    }

    private func testAll() {
        guard !isTesting else { return }
        isTesting = true
        Task {
            await pool.diagnoseAll()
            isTesting = false
        }
    }

    private func reselect() {
        guard !isTesting else { return }
        isTesting = true
        Task {
            await connections.refresh(trigger: "Diagnostics re-select")
            isTesting = false
        }
    }

    // MARK: - iOS

    #if !os(tvOS)
    private var content: some View {
        SettingsList {
            Section {
                #if os(macOS)
                // Push buttons in one row: plain rows did not read as buttons.
                HStack(spacing: 8) {
                    Button("Test Every Connection", action: testAll)
                    Button("Re-select Now", action: reselect)
                    Button(didCopy ? "Copied" : "Copy Report") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(reportText, forType: .string)
                        didCopy = true
                    }
                    if isTesting {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                // SettingsList draws its buttons as plain rows.
                .buttonStyle(.bordered)
                .disabled(isTesting)
                #else
                Button("Test Every Connection", action: testAll)
                Button("Re-select Now", action: reselect)
                Button(didCopy ? "Copied" : "Copy Report") {
                    UIPasteboard.general.string = reportText
                    didCopy = true
                }
                if isTesting {
                    HStack {
                        ProgressView()
                        Text("Probing…").foregroundStyle(Color.duskTextSecondary)
                    }
                }
                #endif
            }
            .duskSettingsRowBackground()

            ForEach(serverIDs, id: \.self) { serverID in
                Section {
                    if let report = pool.reports[serverID] {
                        Text("\(report.trigger) · \(report.startedAt.formatted(date: .omitted, time: .standard)) · \(Self.milliseconds(report.duration))")
                            .font(.caption)
                            .foregroundStyle(Color.duskTextSecondary)
                        ForEach(report.entries) { entry in
                            DiagnosticsEntryRow(entry: entry)
                        }
                    } else {
                        Text("No selection recorded yet this launch.")
                            .foregroundStyle(Color.duskTextSecondary)
                    }
                } header: {
                    Text("\(pool.displayName(for: serverID)) · \(Self.stateText(pool.state(for: serverID), compact: true))")
                        .foregroundStyle(Color.duskTextSecondary)
                }
                .duskSettingsRowBackground()
            }
        }
        .duskSettingsScrollBackgroundHidden()
    }
    #endif

    // MARK: - tvOS

    #if os(tvOS)
    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TVSettingsMetrics.sectionSpacing) {
                TVSettingsPageTitle("Connection Diagnostics")
                TVSettingsSection(title: "Connections") {
                    TVSettingsActionRow(title: "Test Every Connection", isLoading: isTesting, action: testAll)
                    Rectangle()
                        .fill(Color.duskTextSecondary.opacity(0.16))
                        .frame(height: 1)
                    TVSettingsActionRow(title: "Re-select Now", action: reselect)
                }

                ForEach(serverIDs, id: \.self) { serverID in
                    TVSettingsSection(
                        title: "\(pool.displayName(for: serverID)) · \(Self.stateText(pool.state(for: serverID), compact: true))"
                    ) {
                        if let report = pool.reports[serverID] {
                            Text("\(report.trigger) · \(report.startedAt.formatted(date: .omitted, time: .standard)) · \(Self.milliseconds(report.duration))")
                                .font(DuskFont.TV.caption)
                                .foregroundStyle(Color.duskTextSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8)
                            ForEach(report.entries) { entry in
                                TVFocusableDiagnosticsRow {
                                    DiagnosticsEntryRow(entry: entry)
                                }
                            }
                        } else {
                            TVFocusableDiagnosticsRow {
                                Text("No selection recorded yet this launch.")
                                    .font(DuskFont.TV.rowValue)
                                    .foregroundStyle(Color.duskTextSecondary)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 980, alignment: .leading)
            .padding(.horizontal, 60)
            .padding(.top, 48)
            .padding(.bottom, 88)
        }
    }
    #endif

    // MARK: - Copy

    static func milliseconds(_ seconds: TimeInterval) -> String {
        "\(Int((seconds * 1000).rounded())) ms"
    }

    static func stateText(_ state: ServerConnectionState, compact: Bool = false) -> String {
        switch state {
        case .idle: "Idle"
        case .connecting: "Connecting"
        case let .connected(connection):
            compact ? "Connected" : "Connected · \(connection.baseURL.absoluteString)"
        case .unauthorized: "Token rejected"
        case let .offline(reason): "Offline · \(reason)"
        case .disabled: "Off"
        }
    }
}

#if os(tvOS)
/// A read-only row that takes focus only so the page can scroll to it; it
/// shows the Settings rows' focus band so focus never goes invisible.
private struct TVFocusableDiagnosticsRow<Content: View>: View {
    @ViewBuilder let content: Content
    @FocusState private var isFocused: Bool

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .focusable()
            .focused($isFocused)
            // The Settings rows' focus band.
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.duskTextPrimary.opacity(isFocused ? 0.20 : 0))
                    .padding(.vertical, 4)
                    .padding(.horizontal, -TVSettingsMetrics.rowBandOutset)
            }
            .animation(.easeOut(duration: 0.18), value: isFocused)
    }
}
#endif

private struct DiagnosticsEntryRow: View {
    let entry: ConnectionReport.Entry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(entry.isChosen ? Color.duskTextPrimary : Color.duskTextSecondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.url.absoluteString)
                    .font(DuskFont.metadata(ios: .footnote).monospaced())
                    .foregroundStyle(Color.duskTextPrimary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text("\(entry.locality.label) · \(entry.isSecure ? "https" : "http") · \(entry.source.label) · \(entry.outcome.summary)")
                    .font(DuskFont.caption(ios: .caption))
                    .foregroundStyle(Color.duskTextSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        if entry.isChosen { return "checkmark.circle.fill" }
        switch entry.outcome {
        case .reachable: return "circle"
        case .skipped: return "minus.circle"
        default: return "xmark.circle"
        }
    }
}
