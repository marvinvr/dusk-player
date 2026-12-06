import Foundation
import Testing
@testable import Dusk

/// EA-07 (docs/accounts/equal-accounts-plan.md §4.3, "Product name in copy").
/// With only Plex signed in every string reads exactly as before; the
/// literals below are the pre-EA-07 strings and must not be edited to make a
/// test pass. With Plex and Jellyfin together no message names one product
/// for both.
@MainActor
@Suite("Product names in copy")
struct ProductNameCopyTests {
    private let plex = AccountProducts(names: ["Plex"])
    private let jellyfin = AccountProducts(names: ["Jellyfin"])
    private let mixed = AccountProducts(names: ["Plex", "Jellyfin"])
    private let signedOut = AccountProducts(names: [])

    // MARK: - AccountProducts

    @Test func productsAreListedOnceInRosterOrder() {
        let products = AccountProducts(names: ["Jellyfin", "Plex", "Jellyfin"])
        #expect(products.names == ["Jellyfin", "Plex"])
        #expect(products.sole == nil)
        #expect(products.joined == "Jellyfin and Plex")
        #expect(products.driving == "Jellyfin")
    }

    @Test func twoAccountsOfOneProductShareIt() {
        let products = AccountProducts(names: ["Jellyfin", "Jellyfin"])
        #expect(products.sole == "Jellyfin")
        #expect(products.joined == "Jellyfin")
    }

    @Test func signedOutNamesNoProduct() {
        #expect(signedOut.sole == nil)
        #expect(signedOut.joined == nil)
        #expect(signedOut.driving == nil)
    }

    @Test func rowsGiveTheDrivingAccountsProduct() {
        func row(_ id: String, _ product: String, driving: Bool) -> AccountRow {
            AccountRow(id: id, userName: nil, productName: product, serverName: nil,
                       isDriving: driving, needsSignIn: false, managesOnlineAccount: false)
        }
        let products = AccountProducts(rows: [
            row("jellyfin-a", "Jellyfin", driving: false),
            row("plex", "Plex", driving: true),
        ])
        #expect(products.names == ["Jellyfin", "Plex"])
        #expect(products.driving == "Plex")
    }

    // MARK: - Plex alone reads as before

    @Test func plexAloneKeepsTodaysStrings() {
        #expect(ActorDetailView.emptyMessage(product: plex.sole)
            == "This actor doesn't have any movies or shows available in your connected Plex library.")
        #expect(LiveTVRootContent.unavailableMessage(product: plex.sole)
            == "Set up a tuner and program guide on this Plex server, or add an IPTV source in Settings, to watch live channels.")
        #expect(PlaybackCoordinator.sharePlaySignInMessage(product: plex.sole)
            == "Sign in to Plex to join this SharePlay activity.")
        #expect(PlaybackCoordinator.sharePlayNoAccessMessage(product: plex.sole, title: "Dune")
            == "This Plex account doesn’t have access to the server hosting Dune.")
        #expect(SearchRootContent.prompt(products: plex) == "Search Plex")
        #expect(SearchRootContent.noResultsMessage(products: plex, query: "dune", includesSeerr: false)
            == "Nothing in Plex matches “dune”.")
        #expect(SearchRootContent.noResultsMessage(products: plex, query: "dune", includesSeerr: true)
            == "Nothing in Plex or Seerr matches “dune”.")
        #expect(HiddenLibrariesSettingsView.footer(products: plex)
            == "Switched-off libraries are hidden here and in other Plex apps.")
        #expect(LibraryOrderSettingsView.footer(products: plex)
            == "Other Plex apps use this order too.")
        #expect(LibraryOrderSettingsViewModel.loadErrorMessage(product: plex.sole)
            == "Couldn't load your library order from Plex.")
        #expect(LibraryOrderSettingsViewModel.saveErrorMessage(product: plex.sole)
            == "Couldn't save your libraries to your Plex account. They keep their current order and visibility.")
        #expect(ServerAvailabilityStateView.unreachableMessage(product: plex.sole)
            == "Dusk can't reach any of your Plex servers right now.")
        #expect(SiriPlaybackService.chooseProfileMessage(product: plex.driving)
            == "Choose your Plex profile in Dusk first.")
        #expect(SiriPlaybackService.allDisabledMessage(product: plex.sole)
            == "All your Plex servers are switched off in Dusk’s settings.")
        #expect(SiriPlaybackService.unreachableMessage(product: plex.sole)
            == "Dusk can’t reach your Plex server right now.")
    }

    @Test func plexDownloadErrorsKeepTodaysStrings() {
        func message(_ error: Error) -> String {
            DownloadManager.downloadErrorMessage(for: error, product: "Plex")
        }
        #expect(message(MediaServiceError.unauthorized)
            == "Plex authentication expired. Sign in again, then retry the download.")
        #expect(message(MediaServiceError.noServerConnected) == "No Plex server is connected.")
        #expect(message(MediaServiceError.httpError(statusCode: 503))
            == "The Plex server rejected the download with HTTP 503.")
        #expect(message(URLError(.cannotConnectToHost)) == "Could not reach the Plex server.")
    }

    // MARK: - Jellyfin alone names Jellyfin

    @Test func jellyfinAloneNamesJellyfin() {
        #expect(SearchRootContent.prompt(products: jellyfin) == "Search Jellyfin")
        #expect(LibraryOrderSettingsViewModel.loadErrorMessage(product: jellyfin.sole)
            == "Couldn't load your library order from Jellyfin.")
        #expect(DownloadManager.downloadErrorMessage(for: MediaServiceError.noServerConnected, product: "Jellyfin")
            == "No Jellyfin server is connected.")
    }

    // MARK: - Plex and Jellyfin together

    @Test func mixedRosterNamesBothOrNeither() {
        #expect(ActorDetailView.emptyMessage(product: mixed.sole)
            == "This actor doesn't have any movies or shows available in your connected libraries.")
        #expect(LiveTVRootContent.unavailableMessage(product: mixed.sole)
            == "Set up a tuner and program guide on one of your servers, or add an IPTV source in Settings, to watch live channels.")
        #expect(PlaybackCoordinator.sharePlayNoAccessMessage(product: mixed.sole, title: "Dune")
            == "You don’t have access to the server hosting Dune.")
        #expect(SearchRootContent.prompt(products: mixed) == "Search Plex and Jellyfin")
        #expect(SearchRootContent.noResultsMessage(products: mixed, query: "dune", includesSeerr: false)
            == "Nothing in your libraries matches “dune”.")
        #expect(SearchRootContent.noResultsMessage(products: mixed, query: "dune", includesSeerr: true)
            == "Nothing in your libraries or Seerr matches “dune”.")
        #expect(HiddenLibrariesSettingsView.footer(products: mixed)
            == "Switched-off libraries are hidden here and in other Plex and Jellyfin apps.")
        #expect(LibraryOrderSettingsView.footer(products: mixed)
            == "Other Plex and Jellyfin apps use this order too.")
        #expect(LibraryOrderSettingsViewModel.loadErrorMessage(product: mixed.sole)
            == "Couldn't load your library order.")
        #expect(LibraryOrderSettingsViewModel.saveErrorMessage(product: mixed.sole)
            == "Couldn't save your libraries. They keep their current order and visibility.")
        #expect(ServerAvailabilityStateView.unreachableMessage(product: mixed.sole)
            == "Dusk can't reach any of your servers right now.")
        #expect(SiriPlaybackService.allDisabledMessage(product: mixed.sole)
            == "All your servers are switched off in Dusk’s settings.")
        #expect(SiriPlaybackService.unreachableMessage(product: mixed.sole)
            == "Dusk can’t reach your servers right now.")
    }

    // MARK: - Signed out

    @Test func signedOutCopyNamesNoProduct() {
        #expect(PlaybackCoordinator.sharePlaySignInMessage(product: signedOut.sole)
            == "Sign in to join this SharePlay activity.")
        #expect(SearchRootContent.prompt(products: signedOut) == "Search")
        #expect(SiriPlaybackService.signInMessage == "Open Dusk and sign in first.")
        #expect(SiriPlaybackService.chooseProfileMessage(product: signedOut.driving)
            == "Choose your profile in Dusk first.")
    }
}
