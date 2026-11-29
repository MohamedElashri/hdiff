import SwiftUI

enum ImagePreferenceKey {
    static let followsAppearance = "hdiff.image.canvasFollowsAppearance"
    static let canvasBrightness = "hdiff.image.canvasBrightness"
    static let transparency = "hdiff.image.transparency"
    static let checkerSize = "hdiff.image.checkerSize"
    static let solidBrightness = "hdiff.image.solidBrightness"
}

enum ImageTransparency: String, CaseIterable, Identifiable {
    case checkerboard = "Checkerboard", appearance = "Follow Appearance", solid = "Solid Color"
    var id: Self { self }
}

struct ImagePreferences: View {
    @AppStorage(ImagePreferenceKey.followsAppearance) private var followsAppearance = true
    @AppStorage(ImagePreferenceKey.canvasBrightness) private var canvasBrightness = 0.55
    @AppStorage(ImagePreferenceKey.transparency) private var transparency = ImageTransparency.checkerboard
    @AppStorage(ImagePreferenceKey.checkerSize) private var checkerSize = 9.0
    @AppStorage(ImagePreferenceKey.solidBrightness) private var solidBrightness = 0.65

    var body: some View {
        Form {
            Section("Canvas") {
                Toggle("Follow Appearance", isOn: $followsAppearance)
                Slider(value: $canvasBrightness, in: 0...1) { Text("Background Brightness") }
                    .disabled(followsAppearance)
            }
            Section("Transparency") {
                Picker("Background", selection: $transparency) {
                    ForEach(ImageTransparency.allCases) { Text($0.rawValue).tag($0) }
                }
                if transparency == .checkerboard {
                    Stepper("Checker Size: \(Int(checkerSize)) pt", value: $checkerSize, in: 4...40)
                } else if transparency == .solid {
                    Slider(value: $solidBrightness, in: 0...1) { Text("Solid Brightness") }
                }
            }
        }
        .formStyle(.grouped)
    }
}
