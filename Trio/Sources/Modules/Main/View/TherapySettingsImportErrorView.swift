import SwiftUI

extension Main {
    /// Shown at launch when the therapy settings of an earlier version could not be imported.
    struct TherapySettingsImportErrorView: View {
        /// What stopped the import, as the import reported it.
        let cause: String
        /// Opens the way out: reviewing, completing and confirming the therapy settings.
        let onSetUp: () -> Void
        let onConfirm: () -> Void

        private let versionNumber = Bundle.main.releaseVersionNumber ?? String(localized: "Unknown")

        var body: some View {
            ZStack(alignment: .bottom) {
                LinearGradient(
                    gradient: Gradient(colors: [Color.bgDarkBlue, Color.bgDarkerDarkBlue]),
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()

                ScrollView {
                    VStack {
                        Spacer().frame(maxHeight: 20)

                        Image(.trioCircledNoBackground)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 80, height: 80)
                            .shadow(color: Color.white.opacity(0.1), radius: 5, x: 0, y: 0)

                        Text("Trio v\(versionNumber)")
                            .fontWeight(.heavy)
                            .foregroundStyle(Color(red: 148 / 255, green: 102 / 255, blue: 234 / 255))
                            .padding(.vertical)

                        Spacer().frame(maxHeight: 20)

                        VStack(alignment: .leading, spacing: 20) {
                            Text("Therapy settings could not be imported").font(.title3).bold()

                            Text(
                                "Trio could not take over your basal rates, carb ratios, insulin sensitivities and glucose targets from the previous version."
                            )
                            .multilineTextAlignment(.leading)

                            BulletPoint(cause)

                            VStack(alignment: .leading, spacing: 10) {
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(Color.bgDarkBlue, Color.orange)
                                        .symbolRenderingMode(.palette)
                                    Text("Trio is not looping.").foregroundStyle(Color.orange)
                                }.bold()

                                Text("No automated insulin delivery takes place and the bolus calculator is unavailable.")
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.orange, lineWidth: 2)
                            )
                            .padding(.bottom)
                        }
                        .padding(.horizontal, 24)
                        .foregroundStyle(.white)
                    }
                }
                .padding(.bottom, 140)

                VStack(spacing: 12) {
                    Button(action: onSetUp) {
                        Text("Set Up Therapy Settings")
                            .containerRelativeFrame(.horizontal) { width, _ in width - 60 }
                            .frame(height: 50)
                            .background(
                                Capsule()
                                    .fill(Color.blue)
                            )
                            .foregroundColor(Color.white)
                    }

                    Button(action: onConfirm) {
                        Text("Not Now")
                            .containerRelativeFrame(.horizontal) { width, _ in width - 60 }
                            .frame(height: 50)
                            .foregroundColor(Color.white)
                    }
                }.padding(.bottom)
            }
        }
    }
}

struct TherapySettingsImportErrorView_Previews: PreviewProvider {
    static var previews: some View {
        Main.TherapySettingsImportErrorView(
            cause: "The therapy settings file settings/carb_ratios.json does not hold valid therapy settings.",
            onSetUp: {},
            onConfirm: {}
        )
    }
}
