#if os(macOS)
import SwiftUI

/// The main window's source list: Home, the content destinations in the
/// user's library order, then Downloads. Search is the sidebar's search field
/// (`MacRootView`), not a row. System sizes and stock section headers.
struct MacSidebar: View {
    let contentDestinations: [MainTabItem]
    let showsDownloads: Bool
    @Binding var selection: MainTabItem

    var body: some View {
        List(selection: optionalSelection) {
            Section {
                row(.home)
            }

            if !contentDestinations.isEmpty {
                Section("Library") {
                    ForEach(contentDestinations) { destination in
                        row(destination)
                    }
                }
            }

            if showsDownloads {
                Section("On This Mac") {
                    row(.downloads)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 300)
    }

    /// Monochrome icons in the title's color (white in Dark, the label color in
    /// Light), whether the window is key or not; the selection highlight stays
    /// the system's. The default sidebar icon is a vibrant fill that all but
    /// vanished over the glass sidebar in an inactive window.
    private func row(_ destination: MainTabItem) -> some View {
        Label {
            Text(destination.title)
        } icon: {
            Image(systemName: destination.systemImage)
                .foregroundStyle(.primary)
        }
        .tag(destination)
    }

    /// `List` selection is optional; the shell always has a destination, so a
    /// deselect (a click on empty space) keeps the current one.
    private var optionalSelection: Binding<MainTabItem?> {
        Binding(
            get: { selection },
            set: { newValue in
                if let newValue {
                    selection = newValue
                }
            }
        )
    }
}
#endif
