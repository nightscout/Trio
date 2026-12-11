import SwiftUI

/// An icon preview at Home Screen size, with a ring and a checkmark while it is the current icon.
struct IconImage: View {
    let icon: Icon_
    let isSelected: Bool

    var body: some View {
        icon.image
            .resizable()
            .scaledToFit()
            .frame(width: 64, height: 64)
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 19, style: .continuous)
                        .strokeBorder(Color.blue, lineWidth: 2.5)
                        .padding(-5)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color.white, Color.blue)
                        .background(Circle().fill(Color(.systemBackground)).padding(-2))
                        .offset(x: 6, y: 6)
                }
            }
            .accessibilityHidden(true)
    }
}

#Preview {
    HStack(spacing: 30) {
        IconImage(icon: .primary, isSelected: true)
        IconImage(icon: .liqglass, isSelected: false)
    }
}
