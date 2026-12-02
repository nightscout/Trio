import SwiftUI

struct IconImage: View {
    var icon: Icon_

    var body: some View {
        // Preview rendered from Resources/Icons/<name>.icon; namespaced so it can't clash with the icon itself.
        Image("app_icon_images/\(icon.rawValue)")
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(minHeight: 57, maxHeight: 1024)
            .clipShape(.rect(cornerRadius: 10))
            .shadow(radius: 10)
            .padding()
            .accessibilityHidden(true)
    }
}

#Preview {
    IconImage(icon: .primary)
}
