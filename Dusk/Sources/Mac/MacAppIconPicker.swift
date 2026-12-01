#if os(macOS)
import SwiftUI

/// Settings › General › App Icon: the Mac picker for the alternate icons,
/// with the same groups, access rules and copy as the iOS picker
/// (`AppIconPickerGroup`). The pick shows in the Dock while Dusk is open
/// (`MacDockIcon`). Selection uses the system accent ring, like the Mac's
/// own pickers; no brand tint. Locked icons open the supporter sheet.
struct MacAppIconPicker: View {
    /// The one honest line about where a Mac app icon shows.
    static let dockNote = "On the Mac, the icon shows in the Dock while Dusk is open."

    @Environment(SupporterStore.self) private var store
    @Environment(AnalyticsClient.self) private var analytics: AnalyticsClient?
    @AppStorage(DuskAppIcon.macSelectionDefaultsKey) private var storedIcon: String?
    @State private var showsSupporter = false

    private static let tileSize: CGFloat = 64
    private let columns = [GridItem(.adaptive(minimum: 84), spacing: 12, alignment: .top)]

    private var currentIcon: DuskAppIcon { DuskAppIcon.macSelection(from: storedIcon) }

    var body: some View {
        Form {
            ForEach(AppIconPickerGroup.allCases) { group in
                Section {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                        ForEach(group.icons) { icon in
                            tile(for: icon)
                        }
                    }
                    .padding(.vertical, 6)
                } header: {
                    Text(group.title)
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(group.footnote(for: store))
                        if group == AppIconPickerGroup.allCases.last {
                            Text(Self.dockNote)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("App Icon")
        .task {
            analytics?.record(AnalyticsEvent(.supporterIconPickerOpened))
        }
        .sheet(isPresented: $showsSupporter) {
            SupporterView(context: .settings)
        }
    }

    private func tile(for icon: DuskAppIcon) -> some View {
        let isSelected = currentIcon == icon
        let isLocked = !store.isUnlocked(icon)
        let shape = RoundedRectangle(cornerRadius: Self.tileSize * 0.225, style: .continuous)

        return Button {
            if isLocked {
                showsSupporter = true
            } else {
                Task { await AppIconPickerGroup.apply(icon, analytics: analytics) }
            }
        } label: {
            VStack(spacing: 6) {
                Image(icon.previewImageName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: Self.tileSize, height: Self.tileSize)
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                    }
                    .padding(3)
                    .overlay {
                        // The system selection treatment: an accent ring
                        // around the tile, like System Settings' pickers.
                        if isSelected {
                            RoundedRectangle(cornerRadius: Self.tileSize * 0.225 + 3, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 2.5)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if isLocked {
                            // Same badge as the iOS picker: white on a dark
                            // disc reads on light and dark artwork.
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(5)
                                .background(Color.black.opacity(0.55), in: Circle())
                                .padding(5)
                        }
                    }

                Text(icon.displayName)
                    .font(.caption)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isLocked ? "\(icon.displayName) — unlock by supporting Dusk" : icon.displayName)
        .accessibilityLabel("\(icon.displayName) app icon")
        .accessibilityValue(isLocked ? "Locked" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
#endif
