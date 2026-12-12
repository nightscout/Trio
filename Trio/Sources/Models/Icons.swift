import SwiftUI
import UIKit

enum Icon_: String, CaseIterable, Identifiable {
    case primary = "trioBlack"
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

    var name: String {
        switch self {
        case .primary: String(localized: "Black", comment: "App icon name")
        case .liqglass: String(localized: "Liquid Glass", comment: "App icon name")
        case .trioWhiteShadow: String(localized: "White Shadow", comment: "App icon name")
        case .trioColorBG: String(localized: "Color", comment: "App icon name")
        case .trioWhite: String(localized: "White", comment: "App icon name")
        case .trioCircledNoBackground: String(localized: "Circle", comment: "App icon name")
        case .trio3D: String(localized: "3D", comment: "App icon name")
        case .wilford: String(localized: "Diabeetus", comment: "App icon name")
        case .catWithPod: String(localized: "Cat & Pod", comment: "App icon name")
        case .catWithPodWhite: String(localized: "Cat & Pod White", comment: "App icon name")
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
