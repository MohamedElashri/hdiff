import AppKit
import SwiftUI

enum WelcomeTourStep: Hashable {
    case intro, example(WelcomeExample), integration

    static let destinations = WelcomeExample.allCases.map(Self.example) + [.integration]
    private static let steps = [Self.intro] + destinations

    var title: String {
        switch self {
        case .intro: "Welcome to hdiff"
        case let .example(example): example.title
        case .integration: "Integration"
        }
    }

    var icon: String {
        switch self {
        case .intro: "rectangle.split.2x1"
        case let .example(example): example.symbol
        case .integration: "terminal"
        }
    }

    var back: Self? { neighbor(-1) }
    var next: Self? { neighbor(1) }

    private func neighbor(_ offset: Int) -> Self? {
        guard let index = Self.steps.firstIndex(of: self), Self.steps.indices.contains(index + offset) else { return nil }
        return Self.steps[index + offset]
    }
}

struct WelcomeBrandMark: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct WelcomeTour: View {
    @Binding var step: WelcomeTourStep
    let openSample: (WelcomeExample) -> Void
    let showIntegration: () -> Void
    let finish: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { viewport in
                ScrollView {
                    Group {
                        switch step {
                        case .intro: introduction
                        case let .example(example): guide(for: example)
                        case .integration: integration
                        }
                    }
                    .padding(.horizontal, 23)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, minHeight: viewport.size.height)
                }
            }
            if step != .intro {
                Divider()
                footer
            }
        }
    }

    private var introduction: some View {
        VStack(spacing: 13) {
            WelcomeBrandMark(size: 112)
                .shadow(color: Color(nsColor: NSColor(srgbHex: 0x32244A)).opacity(0.22), radius: 12, y: 7)
                .padding(.bottom, 8)
            heading(step.title)
            description("Compare files, review Git changes, and resolve conflicts on your Mac.")
            primary("Continue") { advance() }
                .keyboardShortcut(.defaultAction)
                .padding(.top, 8)
        }
        .padding(.bottom, 24)
    }

    private func guide(for example: WelcomeExample) -> some View {
        VStack(spacing: 11) {
            heading(example.title)
            description(example.description)
            WelcomeSamplePreview(example: example)
                .frame(maxWidth: 476)
                .padding(.vertical, 5)
                .accessibilityHidden(true)
            primary("Open Sample") { openSample(example) }
                .accessibilityHint("Opens the \(example.title) sample")
        }
    }

    private var integration: some View {
        VStack(spacing: 11) {
            heading(step.title)
            description("Open comparisons from Git, scripts, and macOS automation.")
            VStack(alignment: .leading, spacing: 8) {
                Label("Terminal", systemImage: "terminal")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                Text("hdiffctl before.txt after.txt")
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(15)
            .background(.background, in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.1)) }
            .frame(maxWidth: 476)
            .padding(.vertical, 5)
            primary("View Integration", action: showIntegration)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button("Back") { if let previous = step.back { step = previous } }
                .buttonStyle(.bordered)
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                ForEach(WelcomeTourStep.destinations, id: \.self) { destination in
                    Button {
                        step = destination
                    } label: {
                        Image(systemName: destination.icon)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(destination == step ? Color.comparisonAccent : Color.secondary)
                            .frame(width: 27, height: 25)
                            .background(destination == step ? Color.comparisonAccent.opacity(0.16) : .clear,
                                        in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(destination.title)
                    .accessibilityLabel(destination.title)
                    .accessibilityAddTraits(destination == step ? .isSelected : [])
                    .accessibilityIdentifier("welcome-tour-\(destination.title)")
                }
            }
            Spacer(minLength: 0)
            Button(step.next == nil ? "Done" : "Continue") { advance() }
                .buttonStyle(.borderedProminent)
                .tint(Color(nsColor: NSColor(srgbHex: 0x6C43AB)))
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 15)
        .frame(height: 50)
        .background(.bar)
    }

    private func advance() {
        if let next = step.next { step = next }
        else { finish() }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 29, weight: .semibold)).tracking(-0.5)
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
    }

    private func description(_ value: String) -> some View {
        Text(value).font(.system(size: 13)).foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(Color(nsColor: NSColor(srgbHex: 0x6C43AB)))
    }
}

enum WelcomeSampleContent {
    static let releaseA = ["# Release Notes", "- Initial preview.", "- Review the draft.", "- Send to reviewers."]
    static let releaseB = ["# Release Notes", "- Public preview.", "- Review the finished draft.", "- Updated documentation.", "- Send to reviewers."]
    static let mergeBase = "Schedule for Friday"
    static let mergeA = "Schedule for Thursday"
    static let mergeB = "Schedule for Monday"
    static let notesA = "First draft"
    static let notesB = "Review the draft"
    static let notesWorking = "Review the revised draft"
}

enum WelcomeImageRevision: Equatable {
    case a, b

    @MainActor var artwork: NSImage {
        let offset: CGFloat = self == .a ? 0 : 22
        let color = self == .a ? NSColor(srgbHex: 0x6352CF) : NSColor(srgbHex: 0x4F7DE0)
        return NSImage(size: NSSize(width: 460, height: 270), flipped: false) { rect in
            NSColor(srgbHex: 0x171C2B).setFill()
            rect.fill()
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: 53 + offset, y: 48, width: 297, height: 171), xRadius: 15, yRadius: 15).fill()
            NSColor.white.withAlphaComponent(0.74).setFill()
            NSBezierPath(ovalIn: NSRect(x: 92 + offset, y: 81, width: 97, height: 97)).fill()
            return true
        }
    }
}

private struct WelcomeSamplePreview: View {
    let example: WelcomeExample
    @Environment(\.comparisonPalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            Label(sampleName, systemImage: example.symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 11).frame(height: 28)
                .background(Color(nsColor: .controlBackgroundColor))
            Divider()
            switch example {
            case .text: textPreview
            case .merge: mergePreview
            case .images: imagePreview
            case .folders: folderPreview
            case .git: changesetPreview
            case .history: historyPreview
            }
        }
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.13)) }
    }

    private var sampleName: String {
        switch example {
        case .text: "Release Notes.md"
        case .merge: "Release Schedule"
        case .images: "Artboards"
        case .folders: "Documentation"
        case .git: "Sample Repository"
        case .history: "Notes.md"
        }
    }

    private var textPreview: some View {
        split {
            column("A") {
                ForEach(WelcomeSampleContent.releaseA.indices, id: \.self) { index in
                    line(WelcomeSampleContent.releaseA[index], kind: index == 1 || index == 2 ? .removed : .same)
                }
            }
        } right: {
            column("B") {
                ForEach(WelcomeSampleContent.releaseB.indices, id: \.self) { index in
                    line(WelcomeSampleContent.releaseB[index], kind: (1...3).contains(index) ? .added : .same)
                }
            }
        }
    }

    private var mergePreview: some View {
        VStack(spacing: 0) {
            split {
                column("Local") { line(WelcomeSampleContent.mergeA, kind: .modified) }
            } right: {
                column("Incoming") { line(WelcomeSampleContent.mergeB, kind: .modified) }
            }
            Divider()
            column("Base") { line(WelcomeSampleContent.mergeBase) }
        }
    }

    private var imagePreview: some View {
        split {
            column("Artboard A.png") { artboard(.a) }
        } right: {
            column("Artboard B.png") { artboard(.b) }
        }
    }

    private var folderPreview: some View {
        split {
            column("Folder A") {
                item("Documentation", icon: "folder.fill")
                item("Readme.txt", icon: "doc.text", kind: .modified).padding(.leading, 12)
            }
        } right: {
            column("Folder B") {
                item("Documentation", icon: "folder.fill")
                item("Readme.txt", icon: "doc.text", kind: .modified).padding(.leading, 12)
                item("Reference.txt", icon: "doc.badge.plus", kind: .added)
            }
        }
    }

    private var changesetPreview: some View {
        split {
            column("Working Copy") {
                item("Notes.md", icon: "doc.text", kind: .modified)
                item("Checklist.txt", icon: "doc.badge.plus", kind: .added)
            }
        } right: {
            column("Notes.md") {
                line("# Notes")
                line(WelcomeSampleContent.notesB, kind: .removed)
                line(WelcomeSampleContent.notesWorking, kind: .added)
            }
        }
    }

    private var historyPreview: some View {
        split {
            column("Notes.md") {
                line("# Notes")
                line(WelcomeSampleContent.notesA, kind: .removed)
                line(WelcomeSampleContent.notesB, kind: .added)
            }
        } right: {
            column("File History") {
                item("Prepare review draft", icon: "clock.arrow.circlepath", kind: .modified)
                item("Add first draft", icon: "clock")
            }
        }
    }

    private func split<Left: View, Right: View>(@ViewBuilder left: () -> Left, @ViewBuilder right: () -> Right) -> some View {
        HStack(alignment: .top, spacing: 0) {
            left().frame(maxWidth: .infinity, alignment: .leading)
            right().frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay { Rectangle().fill(.primary.opacity(0.10)).frame(width: 1).allowsHitTesting(false) }
    }

    private func column<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                .lineLimit(1).padding(.horizontal, 4)
            content()
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ value: String, kind: ChangeKind = .same) -> some View {
        Text(value)
            .font(.system(size: 10, design: .monospaced)).lineLimit(1).truncationMode(.tail)
            .padding(.horizontal, 5).frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
            .background(kind == .same ? .clear : Color(nsColor: palette.color(kind)).opacity(0.17),
                        in: RoundedRectangle(cornerRadius: 2))
    }

    private func item(_ title: String, icon: String, kind: ChangeKind = .same) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).foregroundStyle(Color(nsColor: palette.color(kind)))
            Text(title).lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 4)
        .frame(height: 17)
    }

    private func artboard(_ revision: WelcomeImageRevision) -> some View {
        Image(nsImage: revision.artwork)
            .resizable().scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}
