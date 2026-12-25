import SwiftUI
import UIKit

enum Icon_: String, CaseIterable, Identifiable {
    case trioBlack
    case liqglass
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

    var design: IconDesign {
        switch self {
        case .liqglass,
             .trio3D,
             .trioBlack,
             .trioCircledNoBackground,
             .trioColorBG,
             .trioWhite,
             .trioWhiteShadow: .trio
        case .catWithPod,
             .catWithPodWhite: .catWithPod
        case .wilford: .diabeetus
        }
    }

    var style: IconStyle {
        switch self {
        case .catWithPodWhite,
             .trioWhite,
             .wilford: .light
        case .trioBlack: .dark
        case .catWithPod,
             .trioColorBG: .color
        case .liqglass: .liquidGlass
        case .trioWhiteShadow: .shadow
        case .trioCircledNoBackground: .circle
        case .trio3D: .threeD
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

/// What an icon shows. The picker has one page for each design.
enum IconDesign: CaseIterable, Identifiable {
    case trio
    case catWithPod
    case diabeetus

    var id: Self { self }

    var name: String {
        switch self {
        case .trio: String(localized: "Trio", comment: "App icon design")
        case .catWithPod: String(localized: "Cat with Pod", comment: "App icon design")
        case .diabeetus: String(localized: "Diabeetus", comment: "App icon design")
        }
    }

    /// Its icons, in the order of the styles.
    var icons: [Icon_] { IconStyle.allCases.compactMap(icon(in:)) }

    /// The icon in `style`, or the design's first one where that style doesn't exist.
    func icon(preferring style: IconStyle) -> Icon_ { icon(in: style) ?? icons[0] }

    private func icon(in style: IconStyle) -> Icon_? {
        Icon_.allCases.first { $0.design == self && $0.style == style }
    }
}

/// The styles a design can come in, in the order the picker shows them.
enum IconStyle: CaseIterable {
    case light
    case dark
    case color
    case liquidGlass
    case shadow
    case circle
    case threeD

    var name: String {
        switch self {
        case .light: String(localized: "Light", comment: "App icon style")
        case .dark: String(localized: "Dark", comment: "App icon style")
        case .color: String(localized: "Color", comment: "App icon style")
        case .liquidGlass: String(localized: "Liquid Glass", comment: "App icon style")
        case .shadow: String(localized: "Shadow", comment: "App icon style")
        case .circle: String(localized: "Circle", comment: "App icon style")
        case .threeD: String(localized: "3D", comment: "App icon style")
        }
    }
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
