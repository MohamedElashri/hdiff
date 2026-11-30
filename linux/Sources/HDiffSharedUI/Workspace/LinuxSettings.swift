import Foundation
import SwiftCrossUI

struct NewComparisonPreferences: Equatable, Codable {
    enum Shelf: String, Codable, CaseIterable, CustomStringConvertible {
        case automatic = "Automatic", show = "Always Show", hide = "Hide"
        var description: String { rawValue }
    }

    var shelfPolicy: Shelf? = nil
    var effectiveShelfPolicy: Shelf { shelfPolicy ?? (shelf ? .automatic : .hide) }

    func showsShelf(for content: WorkspaceContent, items: [ShelfItem]) -> Bool {
        switch effectiveShelfPolicy {
        case .show: return true
        case .hide: return false
        case .automatic:
            if case .text = content { return true }
            return content.shelfSources != nil && items.count > 2
        }
    }
    var shelf = true
    var wrap = true
    var numbers = true
    var changes = true
    var collapse = false
    var layout = TextLayout.blocks

    var textOptions: TextTabOptions {
        TextTabOptions(layout: layout, shelf: effectiveShelfPolicy != .hide, changes: changes, numbers: numbers,
                       collapse: collapse, syntax: .automatic, wrap: wrap)
    }
}

struct ImageCanvasPreferences: Equatable, Codable, Sendable {
    enum Transparency: String, CaseIterable, Codable, Sendable, CustomStringConvertible {
        case checkerboard = "Checkerboard", appearance = "Follow Appearance", solid = "Solid Color"
        var description: String { rawValue }
    }
    var followsAppearance = true
    var background = 0.65
    var transparency = Transparency.appearance
    var checkerSize = 12.0
    var solidBrightness = 0.65
}

struct ComparisonColors: Equatable, Codable, Sendable {
    enum Preset: String, CaseIterable, CustomStringConvertible {
        case classic = "Classic", cool = "Cool", highContrast = "High Contrast"
        var description: String { rawValue }
        var colors: ComparisonColors {
            switch self {
            case .classic: ComparisonColors()
            case .cool: ComparisonColors(addition: 0x49a998, deletion: 0xdb796f, change: 0x8675ea, conflict: 0xd5a344)
            case .highContrast: ComparisonColors(addition: 0x24a859, deletion: 0xd64739, change: 0x1782ed,
                                                conflict: 0xee991d, intensity: 1)
            }
        }
    }
    var addition: UInt32 = 0x35b75f
    var deletion: UInt32 = 0xe86760
    var change: UInt32 = 0x438fe4
    var conflict: UInt32 = 0xdda333
    var intensity = 0.8
    var monochrome = false
    var usesClassic: Bool { self == Self() }

    func rgb(_ kind: DiffDocument.Row.Kind) -> UInt32 {
        if monochrome { return change }
        switch kind {
        case .added: return addition
        case .removed: return deletion
        case .modified, .same: return change
        }
    }
}

private struct LinuxCanvasPreferencesKey: EnvironmentKey {
    static let defaultValue = ImageCanvasPreferences()
}
private struct LinuxComparisonColorsKey: EnvironmentKey {
    static let defaultValue = ComparisonColors()
}

extension EnvironmentValues {
    var imageCanvasPreferences: ImageCanvasPreferences {
        get { self[LinuxCanvasPreferencesKey.self] }
        set { self[LinuxCanvasPreferencesKey.self] = newValue }
    }
    var comparisonColors: ComparisonColors {
        get { self[LinuxComparisonColorsKey.self] }
        set { self[LinuxComparisonColorsKey.self] = newValue }
    }
}

struct LinuxSettings: View {
    private enum Section: String, CaseIterable {
        case general = "General", text = "Text", images = "Images", folders = "Folders", colors = "Colors"
        case integration = "Integration", about = "About"
    }

    @Binding var appearance: TextAppearance
    @Binding var defaults: NewComparisonPreferences
    @Binding var images: ImageCanvasPreferences
    @Binding var colors: ComparisonColors
    @Binding var restoresWorkspace: Bool
    @Binding var useDesktopAppearance: Bool
    @Binding var dark: Bool
    @AppStorage("linuxStartAtWelcome") private var startAtWelcome = false
    @AppStorage("linuxNativeHDR") private var preferNativeHDR = false
    @AppStorage(ImageDocument.autoRegisterKey) private var autoRegister = false
    @State private var section = Section.general
    let palette: ComparisonPalette
    let canRestore: Bool
    let updates: LinuxUpdates
    @Binding var showingAbout: Bool
    let close: @MainActor @Sendable () -> Void

    @AppStorage("linuxKeepWelcomeWindow") private var keepWelcome = false
    @AppStorage("linuxPreloadShelfImages") private var preloadShelfImages = false
    @AppStorage("linuxFolderAppearance") private var folderAppearance = FolderAppearance()
    @AppStorage(FolderAppearance.confirmCopiesKey) private var confirmFolderCopies = true

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceHeading(title: "Settings", detail: section.rawValue, palette: palette) {
                Button("Done", action: close)
            }
            HStack(spacing: 5) {
                ForEach(Section.allCases, id: \.self) { tab in
                    Button(tab.rawValue) { section = tab }.disabled(section == tab)
                }
                Spacer(minLength: 0)
            }.padding(8)
            palette.rule.frame(height: 1)
            if section == .text {
                TextAppearanceSettings(appearance: $appearance, defaults: $defaults, palette: palette)
            } else if section == .about {
                LinuxAbout(updates: updates, palette: palette)
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 12) {
                        switch section {
                        case .general: general
                        case .images: imageSettings
                        case .folders: folderSettings
                        case .colors: colorSettings
                        case .integration: LinuxIntegrationPanel(palette: palette)
                        case .text, .about: Color.clear
                        }
                    }.padding(16).frame(width: 620)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: section) {
            let about = section == .about
            if showingAbout != about { showingAbout = about }
        }
        .background(palette.canvas)
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Appearance").font(.system(size: 14, weight: .semibold))
            Toggle("Follow Desktop Appearance", isOn: $useDesktopAppearance)
            Toggle("Dark Appearance", isOn: $dark).disabled(useDesktopAppearance)
            setting("File Shelf in New Comparisons") {
                Picker(of: NewComparisonPreferences.Shelf.allCases, selection: Binding {
                    defaults.effectiveShelfPolicy
                } set: { defaults.shelfPolicy = $0 }).frame(width: 170)
            }
            palette.rule.frame(height: 1)
            Text("Startup").font(.system(size: 14, weight: .semibold))
            Toggle("Open Welcome on a Fresh Launch", isOn: $startAtWelcome)
            Toggle("Keep Welcome Open in Its Own Window", isOn: $keepWelcome).disabled(!canRestore)
            Toggle("Reopen Comparisons and Merge Drafts", isOn: $restoresWorkspace).disabled(!canRestore)
            Text("Recovery stores paths, pasted text, and drafts locally.").font(.system(size: 11)).foregroundColor(palette.muted)
        }
    }

    private var folderSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Larger Folder Rows", isOn: $folderAppearance.largeRows)
            Toggle("Alternate Row Backgrounds", isOn: $folderAppearance.alternateRows)
            Toggle("Show Modification Dates", isOn: $folderAppearance.dates)
            Toggle("Confirm Staged Folder Copies", isOn: $confirmFolderCopies)
            setting("Expand Folders on Open") {
                Picker(of: FolderAppearance.Expansion.allCases, selection: Binding {
                    folderAppearance.expansion
                } set: { if let next = $0 { folderAppearance.expansion = next } }).frame(width: 170)
            }
        }
    }

    private var imageSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Follow Appearance for Canvas Background", isOn: $images.followsAppearance)
            setting("Canvas Background Brightness") { Slider(value: $images.background, in: 0...1).frame(width: 160) }
                .disabled(images.followsAppearance)
            setting("Transparency Background") {
                Picker(of: ImageCanvasPreferences.Transparency.allCases, selection: Binding {
                    images.transparency
                } set: { if let value = $0 { images.transparency = value } }).frame(width: 180)
            }
            if images.transparency == .checkerboard {
                setting("Checker Size") { Slider(value: $images.checkerSize, in: 4...40).frame(width: 160) }
            } else if images.transparency == .solid {
                setting("Solid Brightness") { Slider(value: $images.solidBrightness, in: 0...1).frame(width: 160) }
            }
            palette.rule.frame(height: 1)
            Toggle("Align Position on Open", isOn: $autoRegister)
            Toggle("Preload Adjacent Shelf Images", isOn: $preloadShelfImages)
            Toggle("Use Native HDR Output When Available", isOn: $preferNativeHDR)
        }
    }

    private var colorSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            setting("Preset") {
                Picker(of: ComparisonColors.Preset.allCases, selection: Binding {
                    ComparisonColors.Preset.allCases.first { $0.colors == colors }
                } set: { preset in
                    if let preset { colors = preset.colors }
                }).frame(width: 180)
            }
            colorField("Addition", value: $colors.addition)
            colorField("Deletion", value: $colors.deletion)
            colorField("Modification", value: $colors.change)
            colorField("Conflict", value: $colors.conflict)
            setting("Highlight Intensity") { Slider(value: $colors.intensity, in: 0...1).frame(width: 160) }
            Toggle("Use One Change Color", isOn: $colors.monochrome)
        }
    }

    private func colorField(_ name: String, value: Binding<UInt32>) -> some View {
        ColorSettingField(name: name, value: value, palette: palette)
    }

    private func setting<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13))
            Spacer(minLength: 8)
            control()
        }
    }
}

private struct ColorSettingField: View {
    let name: String
    @Binding var value: UInt32
    let palette: ComparisonPalette
    @State private var hex = ""

    private var parsed: UInt32? {
        let input = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        return input.count == 6 ? UInt32(input, radix: 16) : nil
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(name).font(.system(size: 13))
            Spacer(minLength: 8)
            RoundedRectangle(cornerRadius: 4).fill(color(value)).frame(width: 25, height: 23)
            TextField("#RRGGBB", text: $hex).frame(width: 104)
            Button("Apply") { if let parsed { value = parsed } }.disabled(parsed == nil || parsed == value)
        }
        .onAppear { hex = String(format: "#%06X", value) }
        .onChange(of: value) { hex = String(format: "#%06X", value) }
    }
}

struct LinuxIntegrationPanel: View {
    let palette: ComparisonPalette
    @State private var notice: String?
    private var command: URL? {
        var root = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        while root.path != "/" {
            let candidate = root.appendingPathComponent("linux/hdelta")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
            root.deleteLastPathComponent()
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Command Line Tool").font(.system(size: 14, weight: .semibold))
            Text(command?.path ?? "hdelta").font(.system(size: 12, design: .monospaced)).textSelectionEnabled()
            HStack(spacing: 8) {
                Button("Copy Command Path") { copyText(command?.path ?? "hdelta") }
                Button("Copy Git Configuration") { copyText(gitConfiguration) }
                Button("Copy Mercurial Configuration") { copyText(mercurialConfiguration) }
            }
            palette.rule.frame(height: 1)
            Text("Desktop").font(.system(size: 14, weight: .semibold))
            HStack(spacing: 8) {
                Button("Install Desktop Launcher") { run("install-desktop", wait: true) }.disabled(command == nil)
                Button("Launch Tray Companion") { run("companion", wait: false) }.disabled(command == nil)
            }
            if let notice { Text(notice).font(.system(size: 11)).foregroundColor(palette.muted) }
        }
    }

    private var gitConfiguration: String {
        let tool = shellQuote(command?.path ?? "hdelta")
        let diff = tool + " git-diff \"$LOCAL\" \"$REMOTE\""
        let merge = tool + " git-merge \"$BASE\" \"$LOCAL\" \"$REMOTE\" \"$MERGED\""
        return "git config difftool.hdiff.cmd \(shellQuote(diff))\ngit config mergetool.hdiff.cmd \(shellQuote(merge))\ngit config mergetool.hdiff.trustExitCode true\n"
    }

    private var mercurialConfiguration: String {
        "[merge-tools]\nhdiff.executable = \(command?.path ?? "hdelta")\nhdiff.args = git-merge $base $local $other $output\nhdiff.gui = True\nhdiff.premerge = False\n"
    }

    private func shellQuote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private func run(_ action: String, wait: Bool) {
        guard let command else { return }
        Task { @MainActor in
            do {
                try await Task.detached(priority: .utility) {
                    let process = Process()
                    process.executableURL = command
                    process.arguments = [action]
                    process.standardOutput = FileHandle.nullDevice
                    process.standardError = FileHandle.nullDevice
                    try process.run()
                    if wait {
                        process.waitUntilExit()
                        guard process.terminationStatus == 0 else { throw Core.Failure(message: "The desktop helper could not complete the action.") }
                    }
                }.value
                notice = wait ? "Desktop launcher installed." : "Started the tray companion."
            } catch { notice = error.localizedDescription }
        }
    }
}
