import SwiftUI

/// The app icon variants offered as a supporter perk. The raw value is stable
/// and only used for identity; the alternate icon name must match both the
/// iOS Icon Composer bundle basename and the tvOS layered image stack in
/// `AppIconsTV.xcassets` (`scripts/generate_tv_alternate_icons.py`), each
/// registered in project.yml (`ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`).
///
/// Access comes in three steps: the primary icon is free, the classic
/// alternates come with an active subscription or a tip from Generous up, and
/// Velvet/Emerald/Gilded/Sapphire only with an active subscription. `SupporterStore`
/// switches back to the primary icon when a subscription lapses.
///
/// The Mac has no alternate-icon API: the choice is stored in UserDefaults
/// and `MacDockIcon` draws it as the Dock icon while Dusk runs (Finder and a
/// closed app keep the bundle icon). Same access rules as iOS.
enum DuskAppIcon: String, CaseIterable, Identifiable {
    case dusk
    case dawn
    case midnight
    case neon
    case mono
    case aurora
    case goldenHour
    case velvet
    case emerald
    case gilded
    case sapphire

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .dusk: "Dusk"
        case .dawn: "Dawn"
        case .midnight: "Midnight"
        case .neon: "Neon"
        case .mono: "Mono"
        case .aurora: "Aurora"
        case .goldenHour: "Golden Hour"
        case .velvet: "Velvet"
        case .emerald: "Emerald"
        case .gilded: "Gilded"
        case .sapphire: "Sapphire"
        }
    }

    /// Name passed to `setAlternateIconName`; nil selects the primary icon.
    var alternateIconName: String? {
        switch self {
        case .dusk: nil
        case .dawn: "DuskIconDawn"
        case .midnight: "DuskIconMidnight"
        case .neon: "DuskIconNeon"
        case .mono: "DuskIconMono"
        case .aurora: "DuskIconAurora"
        case .goldenHour: "DuskIconGoldenHour"
        case .velvet: "DuskIconVelvet"
        case .emerald: "DuskIconEmerald"
        case .gilded: "DuskIconGilded"
        case .sapphire: "DuskIconSapphire"
        }
    }

    /// Bundled preview rendered by the icon generator; shown in the picker and
    /// the supporter sheet's perk showcase on every platform, and drawn as the
    /// Dock icon on the Mac (`MacDockIcon`).
    var previewImageName: String {
        switch self {
        case .dusk: "IconPreviewDusk"
        case .dawn: "IconPreviewDawn"
        case .midnight: "IconPreviewMidnight"
        case .neon: "IconPreviewNeon"
        case .mono: "IconPreviewMono"
        case .aurora: "IconPreviewAurora"
        case .goldenHour: "IconPreviewGoldenHour"
        case .velvet: "IconPreviewVelvet"
        case .emerald: "IconPreviewEmerald"
        case .gilded: "IconPreviewGilded"
        case .sapphire: "IconPreviewSapphire"
        }
    }

    /// The launch splash logo in this icon's colours: `LaunchLogo` itself for
    /// the primary icon, the others derived from each icon's mark by
    /// `scripts/generate_launch_logo_variants.py`.
    var launchLogoImageName: String {
        guard let alternateIconName else { return "LaunchLogo" }
        return alternateIconName.replacingOccurrences(of: "DuskIcon", with: "LaunchLogo")
    }

    /// The icon on the Home Screen right now, whose logo the launch splash
    /// shows. Reads the system's applied icon, not the picker's selection or
    /// the supporter state, so it already reflects a revert after a lapsed
    /// subscription (and keeps the old icon until that revert actually went
    /// through).
    @MainActor
    static var applied: DuskAppIcon { current }

    /// Only the primary icon is free; every alternate is a supporter perk.
    var requiresSupporter: Bool { self != .dusk }

    /// Exclusive to an active subscription; no tip unlocks these.
    var requiresSubscription: Bool {
        switch self {
        case .velvet, .emerald, .gilded, .sapphire: true
        default: false
        }
    }

    /// The primary icon and the classic alternates (an active subscription, or
    /// a tip from Generous up).
    static var supporterIcons: [DuskAppIcon] { allCases.filter { !$0.requiresSubscription } }

    /// Icons that only stay unlocked while a subscription is active.
    static var subscriptionIcons: [DuskAppIcon] { allCases.filter(\.requiresSubscription) }

    func isUnlocked(hasIconAccess: Bool, hasActiveSubscription: Bool) -> Bool {
        if requiresSubscription { return hasActiveSubscription }
        return !requiresSupporter || hasIconAccess
    }

    /// The Mac's picked icon (raw value); absent means the default. Only the
    /// Mac reads it; unconditional so the unit tests cover the decoding.
    static let macSelectionDefaultsKey = "macAppIcon"

    /// Reads a stored Mac selection; unknown or missing values are the default.
    static func macSelection(from rawValue: String?) -> DuskAppIcon {
        rawValue.flatMap(DuskAppIcon.init(rawValue:)) ?? .dusk
    }

    /// Mac launch: the icon the Dock shows before the first entitlement read.
    /// A pick the cached entitlements no longer cover shows the default but
    /// stays stored until a real read reverts it.
    static func dockIconAtLaunch(stored: DuskAppIcon, shouldRevert: (DuskAppIcon) -> Bool) -> DuskAppIcon {
        shouldRevert(stored) ? .dusk : stored
    }

    @MainActor
    static var current: DuskAppIcon {
        #if os(macOS)
        return macSelection(from: UserDefaults.standard.string(forKey: macSelectionDefaultsKey))
        #else
        guard let activeName = UIApplication.shared.alternateIconName else { return .dusk }
        return allCases.first { $0.alternateIconName == activeName } ?? .dusk
        #endif
    }

    @MainActor
    static func select(_ icon: DuskAppIcon) async throws {
        #if os(macOS)
        if icon == .dusk {
            UserDefaults.standard.removeObject(forKey: macSelectionDefaultsKey)
        } else {
            UserDefaults.standard.set(icon.rawValue, forKey: macSelectionDefaultsKey)
        }
        MacDockIcon.show(icon)
        #else
        guard UIApplication.shared.supportsAlternateIcons else { return }
        guard UIApplication.shared.alternateIconName != icon.alternateIconName else { return }
        try await UIApplication.shared.setAlternateIconName(icon.alternateIconName)
        #endif
    }
}

extension SupporterStore {
    func isUnlocked(_ icon: DuskAppIcon) -> Bool {
        icon.isUnlocked(hasIconAccess: hasIconAccess, hasActiveSubscription: hasActiveSubscription)
    }
}

/// The App Icon picker's two groups, shared by the iOS sheet and the Mac
/// Settings picker so both say the same thing about access.
enum AppIconPickerGroup: CaseIterable, Identifiable {
    case supporter
    case exclusives

    var id: Self { self }

    var title: String {
        switch self {
        case .supporter: "Supporter Icons"
        case .exclusives: "Subscriber Exclusives"
        }
    }

    var icons: [DuskAppIcon] {
        switch self {
        case .supporter: DuskAppIcon.supporterIcons
        case .exclusives: DuskAppIcon.subscriptionIcons
        }
    }

    @MainActor
    func footnote(for store: SupporterStore) -> String {
        let subscribed = "Included with your subscription. If it ends, Dusk switches back to the default icon."
        switch self {
        case .supporter:
            if store.hasIconTip {
                return "Thanks for supporting Dusk — these came with your tip and are yours to keep."
            }
            if store.hasActiveSubscription { return subscribed }
            return "Alternate icons come with an active subscription or a Generous tip or bigger. Everything else in Dusk stays free."
        case .exclusives:
            return store.hasActiveSubscription
                ? subscribed
                : "Velvet, Emerald, Gilded and Sapphire unlock while a Dusk Supporter subscription is active. Tips don't include them."
        }
    }

    /// Applies an unlocked icon from a picker and records it.
    @MainActor
    static func apply(_ icon: DuskAppIcon, analytics: AnalyticsClient?) async {
        analytics?.record(AnalyticsEvent(.supporterIconApplied, [
            "icon": .string(icon.rawValue)
        ]))
        try? await DuskAppIcon.select(icon)
    }
}
