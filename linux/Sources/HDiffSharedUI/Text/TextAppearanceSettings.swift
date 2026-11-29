import SwiftCrossUI

struct TextAppearanceSettings: View {
    @Binding var appearance: TextAppearance
    @Binding var defaults: NewComparisonPreferences
    @AppStorage("linuxExternalTextEditor") private var editor = DesktopFiles.TextEditor.system
    let palette: ComparisonPalette

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Comparison").font(.system(size: 14, weight: .semibold))
                    VStack(alignment: .leading, spacing: 12) {
                        row("Automatically refresh after external edits") {
                            Toggle("", isOn: $appearance.refreshOnChanges).labelsHidden()
                        }
                        row("Highlight syntax automatically") {
                            Toggle("", isOn: $appearance.syntax).labelsHidden()
                        }
                        row("Automatic Syntax Coloring Limit") {
                            Picker(of: TextAppearance.ColoringLimit.allCases.map(\.title), selection: Binding {
                                appearance.syntaxThreshold.title
                            } set: { value in
                                if let limit = TextAppearance.ColoringLimit.allCases.first(where: { $0.title == value }) {
                                    appearance.syntaxThreshold = limit
                                }
                            })
                            .frame(width: 158)
                            .disabled(!appearance.syntax)
                        }
                        row("Syntax Theme") {
                            Picker(of: TextAppearance.Theme.allCases.map(\.rawValue), selection: Binding {
                                appearance.theme.rawValue
                            } set: { value in
                                if let value, let theme = TextAppearance.Theme(rawValue: value) { appearance.theme = theme }
                            })
                            .frame(width: 158)
                        }
                        row("Use syntax theme background in comparisons") {
                            Toggle("", isOn: $appearance.tintEditor).labelsHidden()
                        }
                        row("Tint comparison windows with the syntax theme") {
                            Toggle("", isOn: $appearance.tintWindow).labelsHidden()
                        }
                    }
                    .padding(12)
                    .background { RoundedRectangle(cornerRadius: 7).fill(palette.card) }
                    Text("Default Layout").font(.system(size: 14, weight: .semibold))
                    VStack(spacing: 10) {
                        row("Layout") {
                            Picker(of: TextLayout.allCases.map(\.rawValue), selection: Binding {
                                defaults.layout.rawValue
                            } set: { if let value = $0.flatMap(TextLayout.init(rawValue:)) { defaults.layout = value } })
                            .frame(width: 158)
                        }
                        row("Wrap Lines") { Toggle("", isOn: $defaults.wrap).labelsHidden() }
                        row("Show Line Numbers") { Toggle("", isOn: $defaults.numbers).labelsHidden() }
                        row("Show Change List") { Toggle("", isOn: $defaults.changes).labelsHidden() }
                        row("Collapse Unchanged Lines") { Toggle("", isOn: $defaults.collapse).labelsHidden() }
                    }
                    .padding(12)
                    .background { RoundedRectangle(cornerRadius: 7).fill(palette.card) }
                    Text("Text").font(.system(size: 14, weight: .semibold))
                    VStack(alignment: .leading, spacing: 12) {
                        row("Font") {
                            Picker(of: CodeFont.families, selection: Binding {
                                CodeFont.families.contains(appearance.fontFamily) ? appearance.fontFamily : TextAppearance.systemFamily
                            } set: { value in
                                if let value { appearance.fontFamily = value }
                            })
                            .frame(width: 190)
                        }
                        row("Font size") { stepper($appearance.fontSize, range: 9...32) }
                        row("Line spacing") { stepper($appearance.lineSpacing, range: 0...12) }
                        row("Tab width") { stepper($appearance.tabWidth, range: 2...12, unit: " spaces") }
                        row("External Editor") {
                            Picker(of: DesktopFiles.TextEditor.allCases, selection: Binding { editor } set: {
                                if let option = $0 { editor = option }
                            }).frame(width: 190)
                        }
                    }
                    .padding(12)
                    .background { RoundedRectangle(cornerRadius: 7).fill(palette.card) }
                }
                .padding(16)
                .frame(width: 625)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.canvas)
    }

    private func row<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13))
            Spacer(minLength: 10)
            control()
        }
    }

    private func stepper(_ value: Binding<Int>, range: ClosedRange<Int>, unit: String = " pt") -> some View {
        HStack(spacing: 6) {
            Button { value.wrappedValue -= 1 } label: {
                Text("−").untruncatedLabel().frame(width: 15)
            }
            .disabled(value.wrappedValue <= range.lowerBound)
            Text("\(value.wrappedValue)\(unit)").untruncatedLabel().frame(width: 66)
            Button { value.wrappedValue += 1 } label: {
                Text("+").untruncatedLabel().frame(width: 15)
            }
            .disabled(value.wrappedValue >= range.upperBound)
        }
    }
}
