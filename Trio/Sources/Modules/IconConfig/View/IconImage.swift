import SwiftUI

/// An icon preview, at Home Screen size by default, with a ring and a checkmark while it is the current icon.
struct IconImage: View {
    let icon: Icon_
    let isSelected: Bool
    var size: CGFloat = 64

    var body: some View {
        icon.image
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                        .strokeBorder(Color.blue, lineWidth: 2.5)
                        .padding(-5)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: size * 0.31))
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
        IconImage(icon: .trioBlack, isSelected: true)
        IconImage(icon: .liqglass, isSelected: false, size: 44)
    }
}
