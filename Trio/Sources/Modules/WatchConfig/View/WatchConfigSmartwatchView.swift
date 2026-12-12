import LoopKit
import LoopKitUI
import SwiftUI
import Swinject
import UIKit

/// A watch plugin's setup or settings, shown over the Watch screen.
enum SmartwatchSheet: Identifiable {
    case setup(identifier: String)
    case settings

    var id: String {
        switch self {
        case let .setup(identifier): "setup-\(identifier)"
        case .settings: "settings"
        }
    }
}

/// The Watch screen's rows for watch plugins such as Pebble. The sheet is attached
/// once, in `smartwatchSheets`, not to each row.
struct WatchConfigSmartwatchSections: View {
    let resolver: Resolver
    @Binding var sheet: SmartwatchSheet?

    private var host: SmartwatchHost { resolver.resolve(SmartwatchHost.self)! }

    var body: some View {
        let manager = host.smartwatchManager
        Section(
            header: Text(String(
                localized: "Third-Party Smartwatch",
                comment: "Watch screen: header of the section for watches other than Apple Watch"
            )),
            footer: Text(
                manager == nil
                    ? String(
                        localized: "Add a watch other than Apple Watch here. Apple Watch uses Trio's own watch app, above.",
                        comment: "Watch screen: footer while no third-party watch is added"
                    )
                    : String(
                        localized: "A watch other than Apple Watch: it shows your glucose and Trio's glucose alerts.",
                        comment: "Watch screen: footer once a third-party watch is added"
                    )
            )
        ) {
            if let manager {
                Button { sheet = .settings } label: {
                    row(title: manager.localizedTitle, image: manager.smallImage)
                }
            } else {
                ForEach(host.availableSmartwatchManagers, id: \.identifier) { descriptor in
                    Button { sheet = .setup(identifier: descriptor.identifier) } label: {
                        row(title: descriptor.localizedTitle, image: descriptor.image, subtitle: descriptor.subtitle)
                    }
                }
            }
        }
        .listRowBackground(Color.chart)
    }

    private func row(title: String, image: UIImage?, subtitle: String? = nil) -> some View {
        HStack(spacing: 12) {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 28, height: 28)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundColor(.primary)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundColor(.secondary)
                }
            }
            Spacer()
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundColor(.secondary)
        }
    }
}

extension View {
    /// Presents a watch plugin's setup or settings; counts `revision` up when a watch
    /// is added or removed.
    func smartwatchSheets(resolver: Resolver, sheet: Binding<SmartwatchSheet?>, revision: Binding<Int>) -> some View {
        let host = resolver.resolve(SmartwatchHost.self)!
        return self
            .sheet(item: sheet) { item in
                SmartwatchPluginSheet(close: { sheet.wrappedValue = nil }) {
                    switch item {
                    case let .setup(identifier): host.setupView(for: identifier)
                    case .settings: host.settingsView()
                    }
                }
                // The environment `SmartwatchManagerUI` lists.
                .environmentObject(host.displayGlucosePreference())
                .environment(\.colorPalette, .default)
                .environment(\.guidanceColors, LoopUIColorPalette.default.guidanceColors)
                .environment(\.glucoseTintColor, LoopUIColorPalette.default.glucoseTintColor)
                .environment(\.carbTintColor, LoopUIColorPalette.default.carbTintColor)
                .environment(\.insulinTintColor, LoopUIColorPalette.default.insulinTintColor)
                .environment(\.allowDebugFeatures, false)
                .interactiveDismissDisabled()
            }
            .onReceive(host.smartwatchManagerChanged.receive(on: DispatchQueue.main)) { _ in
                revision.wrappedValue += 1
            }
    }
}

/// The plugin's view, made once so its state survives redraws.
private struct SmartwatchPluginSheet: View {
    let close: () -> Void
    let makeView: @MainActor() -> AnyView?
    @State private var view: AnyView?
    @State private var isMade = false

    var body: some View {
        NavigationStack {
            if let view {
                view.environment(\.dismissAction, close)
            } else {
                // Unknown plugin or no watch: nothing to show.
                Color.clear.onAppear {
                    guard !isMade else { return }
                    isMade = true
                    view = makeView()
                    if view == nil { DispatchQueue.main.async(execute: close) }
                }
            }
        }
    }
}
