import Foundation

/// The products ("Plex", "Jellyfin") of the signed-in accounts, for copy that
/// is about Dusk's libraries as a whole rather than one server.
///
/// One product: the copy names it, as it always has ("Search Plex"). Several:
/// it names both where that reads naturally ("Search Plex and Jellyfin") and
/// uses neutral wording otherwise ("your servers"). Copy about one server
/// names that server's product instead (`MediaService.productName(forServer:)`).
struct AccountProducts: Equatable, Sendable {
    /// Each product once, in roster order. Empty while signed out.
    let names: [String]
    /// The driving account's product: its Switch User and profile picker.
    let driving: String?

    init(names: [String], driving: String? = nil) {
        var seen = Set<String>()
        self.names = names.filter { seen.insert($0).inserted }
        self.driving = driving ?? self.names.first
    }

    init(rows: [AccountRow]) {
        self.init(
            names: rows.map(\.productName),
            driving: rows.first(where: \.isDriving)?.productName
        )
    }

    /// The one product every signed-in account belongs to; nil while signed
    /// out and when the accounts are of different products.
    var sole: String? { names.count == 1 ? names[0] : nil }

    /// "Plex", "Plex and Jellyfin"; nil while signed out. Joined by hand, not
    /// `ListFormatter`, so the sentence around it stays in one language.
    var joined: String? {
        switch names.count {
        case 0: nil
        case 1: names[0]
        case 2: "\(names[0]) and \(names[1])"
        default: "\(names.dropLast().joined(separator: ", ")) and \(names[names.count - 1])"
        }
    }
}

extension MediaService {
    /// The products of the signed-in accounts (`AccountProducts`).
    var accountProducts: AccountProducts {
        AccountProducts(rows: accountRows)
    }
}
