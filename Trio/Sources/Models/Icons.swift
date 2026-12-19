import SwiftUI
import UIKit

enum Icon_: String, CaseIterable, Identifiable {
    case trioBlack
    case liqglass
    case liqglassRainbow
    case gummyClusters
    case trioWhiteShadow
    case trioColorBG
    case trioWhite
    case trioCircledNoBackground
    case trio3D
    case wilford = "diabeetus"
    case catWithPod
    case catWithPodWhite = "catWithPodWhiteBG"
    var id: String { rawValue }

    var image: Image { Image("app_icon_images/\(rawValue)") }

    var name: String {
        switch self {
        case .trioBlack: String(localized: "Black", comment: "App icon name")
        case .liqglass: String(localized: "Liquid Glass", comment: "App icon name")
        case .liqglassRainbow: String(localized: "Liquid Glass Rainbow", comment: "App icon name")
        case .gummyClusters: String(localized: "Gummy Clusters", comment: "App icon name")
        case .trioWhiteShadow: String(localized: "White Shadow", comment: "App icon name")
        case .trioColorBG: String(localized: "Color", comment: "App icon name")
        case .trioWhite: String(localized: "White", comment: "App icon name")
        case .trioCircledNoBackground: String(localized: "Circle", comment: "App icon name")
        case .trio3D: String(localized: "3D", comment: "App icon name")
        case .wilford: String(localized: "Diabeetus", comment: "App icon name")
        case .catWithPod: String(localized: "Cat with Pod", comment: "App icon name")
        case .catWithPodWhite: String(localized: "Cat with Pod White", comment: "App icon name")
        }
    }

    /// Made in the dynamic Icon Composer format: from iOS 26 it follows the Home Screen look (Default, Dark, Tinted,
    /// Clear). The picker tags its family as dynamic.
    var supportsDynamic: Bool {
        switch self {
        case .gummyClusters,
             .liqglass,
             .liqglassRainbow: true
        default: false
        }
    }

    /// Made for a release of Trio. The picker tags its family as a release icon.
    var isReleaseIcon: Bool { self == .gummyClusters }

    /// The style within its family, e.g. "Shadow" for White Shadow.
    var variantName: String {
        switch self {
        case .catWithPod,
             .liqglass,
             .trioBlack,
             .trioWhite: String(localized: "Standard", comment: "App icon style")
        case .trioWhiteShadow: String(localized: "Shadow", comment: "App icon style")
        case .trioCircledNoBackground: String(localized: "Circle", comment: "App icon style")
        case .trio3D: String(localized: "3D", comment: "App icon style")
        case .catWithPodWhite: String(localized: "White", comment: "App icon style")
        case .liqglassRainbow: String(localized: "Rainbow", comment: "App icon style")
        case .gummyClusters,
             .trioColorBG,
             .wilford: name
        }
    }

    /// The icon chosen at build time with APP_ICON (CFBundlePrimaryIcon). The system shows it when no alternate icon
    /// is set, so it can be any of the icons, not only trioBlack.
    static let primary: Icon_ = {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let name = (icons?["CFBundlePrimaryIcon"] as? [String: Any])?["CFBundleIconName"] as? String
        return name.flatMap(Icon_.init(rawValue:)) ?? .trioBlack
    }()
}

/// Icons of one design in different styles: the picker shows each family as one row and its styles to choose from.
enum IconFamily: CaseIterable, Identifiable {
    case liquidGlass
    case gummyClusters
    case dark
    case light
    case color
    case catWithPod
    case diabeetus

    var id: Self { self }

    var name: String {
        switch self {
        case .liquidGlass: String(localized: "Liquid Glass", comment: "App icon family")
        case .gummyClusters: String(localized: "Gummy Clusters", comment: "App icon family")
        case .dark: String(localized: "Trio Dark", comment: "App icon family")
        case .light: String(localized: "Trio Light", comment: "App icon family")
        case .color: String(localized: "Trio Color", comment: "App icon family")
        case .catWithPod: String(localized: "Cat with Pod", comment: "App icon family")
        case .diabeetus: String(localized: "Diabeetus", comment: "App icon family")
        }
    }

    /// Its styles, in the order the picker shows them.
    var icons: [Icon_] {
        switch self {
        case .liquidGlass: [.liqglass, .liqglassRainbow]
        case .gummyClusters: [.gummyClusters]
        case .dark: [.trioBlack, .trioCircledNoBackground, .trio3D]
        case .light: [.trioWhite, .trioWhiteShadow]
        case .color: [.trioColorBG]
        case .catWithPod: [.catWithPod, .catWithPodWhite]
        case .diabeetus: [.wilford]
        }
    }

    var supportsDynamic: Bool { icons.contains(where: \.supportsDynamic) }
    var isReleaseIcon: Bool { icons.contains(where: \.isReleaseIcon) }
}

@MainActor final class Icons: ObservableObject {
    @Published private(set) var appIcon: Icon_

    init() {
        appIcon = UIApplication.shared.alternateIconName.flatMap(Icon_.init(rawValue:)) ?? .primary
    }

    func setAlternateAppIcon(icon: Icon_) {
        guard icon != appIcon else { return }
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(icon == .primary ? nil : icon.rawValue)
                appIcon = icon
            } catch {
                warning(.ui, "Changing the app icon failed", error: error)
            }
        }
    }
}
