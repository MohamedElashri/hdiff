import CGtk
import Foundation
import Gtk
import GtkBackend
import HDiffGtkSnapshot
import SwiftCrossUI

struct ImageScreen: View {
    let width: Double
    let palette: ComparisonPalette
    let watching: Bool
    let active: Bool
    let compact: Bool
    let inline: Bool
    @Binding var shelfItems: [ShelfItem]
    let compareFromShelf: @MainActor @Sendable (SourceInput, SourceInput) -> Void
    let fileHistory: (@MainActor @Sendable (String) -> Void)?
    @Environment(\.textAppearance) private var appearance
    @Environment(\.imageCanvasPreferences) private var canvasPreferences
    @Environment(\.comparisonColors) private var comparisonColors
    @Environment(\.workspaceShortcut) private var shortcut
    @Environment(\.workspaceTabOptions) private var tabOptions
    let mergeSources: MergeSources?
    let onKeep: @MainActor @Sendable (ImageMergeRecovery) -> Void
    let onComparison: @MainActor @Sendable (ComparisonPair, ImageLayout) -> Void
    let openCommit: @MainActor @Sendable (String, String) -> Void
    let mergeFiles: FileSnapshot?
    @State private var kept: Int?
    @State private var savedSide: Int?
    @State private var mergeDestination: String?
    @State private var gitContext: MergeGitContext?
    @State private var gitDetails: MergeGitCommit?
    @State private var canvas = ImageCanvasState()
    @State private var hdrCanvas = HDRCanvasState()
    @State private var pointer = ImageCanvasPointer()
    @State private var nativeTextures: [CanvasTexture]?
    @State private var saving = false
    @Environment(\.chooseFileSaveDestination) private var chooseFileSaveDestination
    @State private var document: ImageDocument
    @State private var layout = ImageLayout.twoUp
    @State private var side = 0
    @State private var dividers = SIMD2(0.5, 0.5)
    @State private var slanted = false
    @State private var zoomMode = ImageZoom.adaptive
    @State private var zoom = 1.0
    @State private var center = SIMD2(0.5, 0.5)
    @State private var blink = false
    @State private var blinkInterval: BlinkInterval? = .half
    @State private var adjustment: ImageAdjustment
    @State private var previews: [Raster?]
    @State private var request: UUID?
    @State private var showingRegistration = false
    @State private var showingOffset = false
    @State private var showingHDR = false
    @State private var showingInfo = false
    @State private var showingImageOptions = false
    @State private var showingShelf = false
    @AppStorage("linuxImageNavigator") private var showsNavigator = true
    @State private var navigatorPulse = 0
    @State private var navigatorAwake = false
    @State private var navigatorHovered = false
    @AppStorage("linuxImageOutlines") private var showsOutlines = false
    @State private var transparency = CanvasBackground.preferences
    @State private var offsetX = "0"
    @State private var offsetY = "0"
    @State private var automaticallyPositioned = false
    @State private var manuallyPositioned = false
    @AppStorage(ImageDocument.autoRegisterKey) private var autoRegister = false
    @AppStorage("linuxPreloadShelfImages") private var preloadShelfImages = false
    @State private var preloaded: [String: ImageDocument] = [:]
    @AppStorage("linuxNativeHDR") private var preferNativeHDR = false
    @State private var absolute = true
    @State private var maskOpacity = 1.0
    @State private var maskColor = MaskColor.magenta
    @State private var details: ImageDocument.Details
    @State private var mask: Raster?
    @State private var inspecting = false
    @State private var x = "0"
    @State private var y = "0"
    @State private var sample: ImageDocument.Details?
    @State private var samplingPoint: ImagePixel?
    @State private var locked = false
    @State private var pendingSample: SampleRequest?
    @State private var samplingTask: Task<Void, Never>?
    @State private var notice: String?

    private enum CanvasBackground: String, CaseIterable, CustomStringConvertible {
        case preferences = "Use Settings", light = "Light", dark = "Dark"
        var description: String { rawValue }
    }

    private enum MaskColor: String, CaseIterable, CustomStringConvertible, Sendable {
        case palette = "Change Color", magenta = "Magenta", cyan = "Cyan", amber = "Amber", white = "White"
        var description: String { rawValue }

        func rgb(_ palette: ComparisonColors) -> [UInt8] {
            switch self {
            case .palette: [16, 8, 0].map { UInt8(truncatingIfNeeded: palette.rgb(.modified) >> $0) }
            case .magenta: [230, 67, 142]
            case .cyan: [54, 207, 224]
            case .amber: [245, 182, 64]
            case .white: [255, 255, 255]
            }
        }
    }

    private let alignments = ["TopLeft", "Top", "TopRight", "Left", "Center", "Right", "BottomLeft", "Bottom", "BottomRight"]
    private enum BlinkInterval: Int, CaseIterable, CustomStringConvertible {
        case eighth = 125, quarter = 250, half = 500, one = 1000, two = 2000

        var description: String { "\(Double(rawValue) / 1000) s" }
    }

    private struct SampleRequest: Equatable {
        let point: ImagePixel
        let adjustment: ImageAdjustment
        let revision: UUID
    }

    init(document: ImageDocument, width: Double, palette: ComparisonPalette, active: Bool, watching: Bool = false,
         compact: Bool = false, inline: Bool = false,
         mergeSources: MergeSources? = nil, initialLayout: ImageLayout? = nil, recovery: ImageMergeRecovery? = nil,
         shelfItems: Binding<[ShelfItem]> = Binding { [] } set: { _ in },
         compareFromShelf: @escaping @MainActor @Sendable (SourceInput, SourceInput) -> Void = { _, _ in },
         fileHistory: (@MainActor @Sendable (String) -> Void)? = nil,
         onKeep: @escaping @MainActor @Sendable (ImageMergeRecovery) -> Void = { _ in },
         onComparison: @escaping @MainActor @Sendable (ComparisonPair, ImageLayout) -> Void = { _, _ in },
         openCommit: @escaping @MainActor @Sendable (String, String) -> Void = { _, _ in }) {
        self.mergeSources = mergeSources
        _shelfItems = shelfItems
        self.compareFromShelf = compareFromShelf
        self.fileHistory = fileHistory
        self.onKeep = onKeep
        self.onComparison = onComparison
        self.openCommit = openCommit
        self.mergeFiles = recovery?.files ?? mergeSources?.files
        _kept = State(wrappedValue: recovery?.kept.flatMap { (0...1).contains($0) ? $0 : nil })
        _savedSide = State(wrappedValue: recovery?.saved.flatMap { (0...1).contains($0) ? $0 : nil })
        _mergeDestination = State(wrappedValue: recovery?.destination)
        _layout = State(wrappedValue: initialLayout ?? .twoUp)
        _document = State(wrappedValue: document)
        _details = State(wrappedValue: document.placement)
        _adjustment = State(wrappedValue: ImageAdjustment(offset: document.automaticOffset ?? .zero,
                                                         exposure: document.hdr ? 0 : nil))
        _automaticallyPositioned = State(wrappedValue: document.automaticOffset != nil)
        _previews = State(wrappedValue: document.hdrPreviews)
        self.width = width
        self.palette = palette
        self.active = active
        self.watching = watching
        self.compact = compact
        self.inline = inline
    }

    var body: some View {
        VStack(spacing: 0) {
            if compact {
                HStack(spacing: 4) {
                    ForEach(ImageLayout.allCases, id: \.self) { mode in
                        Button(mode.rawValue) { select(mode) }.disabled(layout == mode)
                    }
                    if layout == .oneUp || layout == .difference {
                        Button("A") { showSide(0) }.disabled(side == 0)
                        Button("B") { showSide(1) }.disabled(side == 1)
                    }
                    Spacer(minLength: 0)
                }.padding(4)
                imageCanvas
                if let notice { WorkspaceNotice(message: notice, palette: palette) { self.notice = nil } }
            } else {
            WorkspaceHeading(title: displayNames.joined(separator: " | "),
                             detail: document.dimensions.map { "\($0[0]) × \($0[1])" }.joined(separator: " | "),
                             palette: palette) {
                ControlPill(palette: palette) {
                    ForEach(ImageLayout.allCases, id: \.self) { mode in
                        ChromeButton(title: mode.rawValue, icon: mode.icon, palette: palette, active: layout == mode) {
                            if layout != mode { select(mode) }
                        }
                    }
                }
                ControlPill(palette: palette) {
                    if !inline, mergeSources == nil, document.pair.sources != nil {
                        ChromeButton(title: "File Shelf", icon: .shelf, palette: palette, active: showingShelf) { showingShelf.toggle() }
                    }
                    ChromeButton(title: "Files Info", icon: .info, palette: palette, active: showingInfo) { showingInfo.toggle() }
                    ChromeButton(title: "Pixel Comparison", icon: .eyedropper, palette: palette, active: inspecting) { inspecting.toggle() }
                }
                ChromeButton(title: "Image Options", icon: .settings, palette: palette, active: showingImageOptions) {
                    showingImageOptions.toggle()
                }
            }
            if !inline, showingShelf, mergeSources == nil, let sources = document.pair.sources {
                FileShelf(items: $shelfItems, sources: sources, width: width, palette: palette, type: "Image",
                          acceptsChanges: request == nil, assign: { assign($0, side: $1) },
                          compare: compareFromShelf, history: fileHistory, reportError: { notice = $0 })
                palette.rule.frame(height: 1)
            }
            WorkspaceSourceBar(names: displayNames, width: width, palette: palette, directories: false,
                               enabled: !inline && document.pair.sources != nil && mergeSources == nil) { side, path in
                replace(side, with: path)
            }
            palette.rule.frame(height: 1)
            if let gitContext {
                MergeGitContextBar(context: gitContext, details: $gitDetails, palette: palette, open: openCommit)
            }
            if showingInfo {
                FileComparisonPanel(request: .init(names: document.names, pair: document.pair,
                    revision: document.revision, dimensions: document.dimensions, extended: document.extended),
                    palette: palette) { showingInfo = false }
                palette.rule.frame(height: 1)
            }
            if showingImageOptions { imageOptions }
            if inspecting && width >= 775 {
                HStack(spacing: 0) {
                    imageCanvas.accessibleName("Image Comparison Canvas")
                    palette.rule.frame(width: 1)
                    inspector.frame(width: 280)
                }
            } else {
                imageCanvas.accessibleName("Image Comparison Canvas")
                if inspecting { inspector.frame(height: 188) }
            }
            if showingRegistration { registrationControls }
            if showingHDR, document.hdr { hdrControls }
            if let notice { WorkspaceNotice(message: notice, palette: palette) { self.notice = nil } }
            palette.rule.frame(height: 1)
            controls
            if mergeSources != nil {
                palette.rule.frame(height: 1)
                HStack(spacing: 8) {
                    Button(kept == 0 ? "Keeping A" : "Keep A") { keep(0) }
                    Button(kept == 1 ? "Keeping B" : "Keep B") { keep(1) }
                    Spacer(minLength: 0)
                    Button("Save Merged Copy…") { beginSave(asCopy: true) }.disabled(kept == nil || saving)
                    Button("Save Image") { beginSave() }.disabled(kept == nil || saving)
                }
                .padding(.horizontal, 8)
                .frame(height: 36)
            }
            }
        }
        .taskWhilePageVisible(id: preloadRequest) { await preloadNeighbors() }
        .onFileChanges(watching && appearance.refreshOnChanges ? document.files : nil) { load(document.pair) }
        .onAppear {
            if !compact && !inline { showingShelf = tabOptions?.wrappedValue.shelfVisible ?? false }
            if inline { onComparison(document.pair, layout) }
            if preferNativeHDR, document.hdr, CanvasTexture.supportsNativeHDR {
                apply(adjustment, native: true)
            } else if layout == .difference, mask == nil {
                apply(adjustment, layout: .difference)
            }
        }
        .onChange(of: showingShelf) { if !compact && !inline { tabOptions?.wrappedValue.shelfVisible = showingShelf } }
        .task(id: navigatorPulse) {
            guard navigatorPulse > 0 else { return }
            navigatorAwake = true
            do { try await Task.sleep(for: .milliseconds(1800)) } catch { return }
            navigatorAwake = false
        }
        .onChange(of: layout) { if mergeSources == nil { onComparison(document.pair, layout) } }
        .onChange(of: document.revision) { if mergeSources == nil { onComparison(document.pair, layout) } }
        .onChange(of: inspecting) { if !inspecting { clearSample() } }
        .onChange(of: comparisonColors.rgb(.modified)) {
            if layout == .difference, maskColor == .palette { apply(adjustment) }
        }
        .task(id: mergeSources?.output ?? mergeDestination) {
            guard let output = mergeSources?.output ?? mergeDestination else { gitContext = nil; return }
            let context = await Task.detached(priority: .utility) {
                MergeGitContext.read(output: URL(fileURLWithPath: output))
            }.value
            if !Task.isCancelled { gitContext = context }
        }
        .onChange(of: shortcut) {
            guard let shortcut else { return }
            switch shortcut.action {
            case let .layout(index):
                if ImageLayout.allCases.indices.contains(index) { select(ImageLayout.allCases[index]) }
            case let .imageSide(value): showSide(value)
            case .save: if kept != nil && !saving { beginSave() }
            case .saveCopy: if kept != nil && !saving { beginSave(asCopy: true) }
            case .showShelf: showingShelf = true
            case .pixelLock: if inspecting && samplingPoint != nil { locked.toggle() }
            default: break
            }
        }
        .onDisappear {
            pointer.handle = nil
            samplingTask?.cancel()
        }
        .taskWhilePageVisible(id: active && blink && layout == .oneUp ? blinkInterval : nil) {
            guard active, blink, layout == .oneUp, let blinkInterval else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(blinkInterval.rawValue)) } catch { return }
                if !Task.isCancelled { side = 1 - side }
            }
        }
    }

    private var displayNames: [String] {
        guard let sources = document.pair.sources else { return document.names }
        return sources.enumerated().map { side, source in
            shelfItems.first { $0.source == source }?.displayName ?? document.names[side]
        }
    }

    private var drawingConfiguration: ImageDrawingConfiguration {
        var preferences = canvasPreferences
        if transparency != .preferences {
            preferences.transparency = .solid
            preferences.solidBrightness = transparency == .light ? 0.92 : 0.17
        }
        return ImageDrawingConfiguration(
            images: document.images.enumerated().map { previews[$0.offset] ?? $0.element },
            details: details, mask: layout == .difference ? mask : nil,
            layout: layout, side: side, dividers: dividers, slanted: slanted, zoomMode: zoomMode, zoom: zoom,
            center: center, sample: inspecting ? samplingPoint : nil, dark: palette.dark,
            preferences: preferences, maskOpacity: maskOpacity * (maskColor == .palette ? comparisonColors.intensity : 1),
            showsNavigator: showsNavigator, navigatorVisible: navigatorAwake || navigatorHovered, showsOutlines: showsOutlines
        )
    }

    private var imageOptions: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Button(showsNavigator ? "Hide Navigator" : "Show Navigator") { showsNavigator.toggle() }
                Button(showsOutlines ? "Hide Image Outlines" : "Show Image Outlines") { showsOutlines.toggle() }
                Text("Transparency").font(.system(size: 11)).foregroundColor(palette.muted)
                Picker(of: CanvasBackground.allCases,
                       selection: Binding { transparency } set: { if let option = $0 { transparency = option } })
                    .frame(width: 110)
                if layout == .difference {
                    Text("Difference Color").untruncatedLabel().font(.system(size: 11))
                        .frame(width: 92).foregroundColor(palette.muted)
                    Picker(of: MaskColor.allCases, selection: Binding { maskColor } set: { option in
                        if let option { apply(adjustment, color: option) }
                    }).frame(width: 124).disabled(request != nil)
                }
                Spacer(minLength: 0)
                Button("Close") { showingImageOptions = false }
            }
            .padding(6)
            if layout == .split {
                HStack(spacing: 7) {
                    Button("Centered") { setSplit(0.5, 0.5) }
                    Button("Slant Right") { setSplit(0.25, 0.75) }
                    Button("Slant Left") { setSplit(0.75, 0.25) }
                    Button("Show A") { showFullSplitSide(0) }
                    Button("Show B") { showFullSplitSide(1) }
                    Button("Swap Sides") { side = 1 - side }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6).padding(.bottom, 6)
            }
            palette.rule.frame(height: 1)
        }
        .background(palette.card)
    }

    private func setSplit(_ top: Double, _ bottom: Double) {
        dividers = SIMD2(top, bottom)
        slanted = top != bottom
    }

    private func showFullSplitSide(_ value: Int) {
        let fraction = side == value ? 1.0 : 0.0
        setSplit(fraction, fraction)
    }

    @ViewBuilder
    private var imageCanvas: some View {
        let configuration = drawingConfiguration
        if let nativeTextures {
            HDRCanvas(canvasState: hdrCanvas, pointer: pointer)
                .inspect(.beforeUpdate) { _ in
                    pointer.handle = handlePointer
                    hdrCanvas.snapshot = { snapshot, width, height, scale in
                        configuration.snapshot(snapshot, textures: nativeTextures, overlay: configuration.mask?.texture,
                                               width: width, height: height, displayScale: scale)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ImageDrawing(canvas: canvas, pointer: pointer)
                .inspect(.beforeUpdate) { _ in
                    // The GTK adapter keeps the original representable value at this view node.
                    canvas.configuration = configuration
                    pointer.handle = handlePointer
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func keep(_ chosen: Int) {
        kept = chosen
        checkpointMerge()
    }

    private func checkpointMerge() {
        guard let mergeSources, let mergeFiles else { return }
        onKeep(ImageMergeRecovery(sources: mergeSources, files: mergeFiles, kept: kept, saved: savedSide, destination: mergeDestination))
    }

    private func beginSave(asCopy: Bool = false) {
        guard let sources = mergeSources, let side = kept else { return }
        if !asCopy, let path = sources.output ?? mergeDestination {
            save(side, to: path, sources: sources, asCopy: false)
            return
        }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            if let url = await chooseFileSaveDestination(title: asCopy ? "Save Merged Copy" : "Save Image",
                                                        defaultFileName: sources.names[side]),
               kept == side {
                save(side, to: url.path, sources: sources, asCopy: asCopy)
            }
        }
    }

    private func save(_ chosen: Int, to path: String, sources: MergeSources, asCopy: Bool) {
        do {
            if asCopy { try sources.checkCopyDestination(path, primary: mergeDestination) }
            let _: Core.Empty = try Core.call("save_input", ["path": path, "input": chosen == 0 ? sources.a : sources.b])
            if !asCopy {
                if sources.output == nil { mergeDestination = path }
                savedSide = chosen
                checkpointMerge()
            }
            notice = "Saved \(path)"
        } catch { notice = error.localizedDescription }
    }

    private var controls: some View {
        HStack(spacing: 7) {
            if layout == .oneUp || layout == .difference {
                Button { showSide(0) } label: { Text("A").untruncatedLabel().frame(width: 14) }
                    .disabled(side == 0 && !blink)
                Button { showSide(1) } label: { Text("B").untruncatedLabel().frame(width: 14) }
                    .disabled(side == 1 && !blink)
                if layout == .oneUp {
                    Button { blink.toggle() } label: {
                        Text(blink ? "Stop Blink" : "Blink").untruncatedLabel().frame(width: 62)
                    }
                    Picker(of: BlinkInterval.allCases, selection: $blinkInterval).frame(width: 82).help("Blink Interval")
                }
            }
            if layout == .split {
                Button {
                    slanted.toggle()
                    if slanted { dividers.y = dividers.x }
                } label: {
                    Text(slanted ? "Straight Split" : "Slanted Split").untruncatedLabel().frame(width: 82)
                }
                if slanted {
                    Slider(value: Binding { dividers.x } set: { dividers.x = $0 }, in: 0...1)
                        .frame(width: 60).help("Top Splitter")
                    Slider(value: Binding { dividers.y } set: { dividers.y = $0 }, in: 0...1)
                        .frame(width: 60).help("Bottom Splitter")
                } else {
                    Slider(value: Binding { dividers.x } set: { dividers.x = $0 }, in: 0...1)
                        .frame(width: 84).help("Splitter")
                }
            }
            if layout == .difference {
                Button(absolute ? "Absolute" : "Proportional") { changeMask() }
                Slider(value: $maskOpacity, in: 0...1).frame(width: 65).help("Difference Opacity")
                if let changed = details.changed, let compared = details.compared {
                    Text("\(changed) of \(compared) pixels changed").font(.system(size: 11))
                }
            }
            Spacer(minLength: 4)
            Button("Registration") {
                showingHDR = false
                showingRegistration.toggle()
            }
            if document.hdr {
                Button("HDR Preview") {
                    showingRegistration = false
                    showingHDR.toggle()
                }
            }
            Picker(of: alignments, selection: Binding { adjustment.alignment } set: { setAlignment($0) })
                .frame(width: 110)
                .disabled(request != nil)
            Slider(value: Binding { log2(zoom) } set: { setZoom(pow(2, $0)) }, in: -4...5)
                .frame(width: 84).help("Zoom")
            Text(zoomMode == .custom ? "\(Int((zoom * 100).rounded()))%" : "")
                .untruncatedLabel().font(.system(size: 11)).frame(width: 36)
            Picker(of: ImageZoom.allCases,
                   selection: Binding { zoomMode } set: { mode in if let mode { setZoomMode(mode) } })
                .frame(width: 116).help("Zoom Mode")
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
    }

    private var inspector: some View {
        ImagePixelInspector(document: document, sample: sample, palette: palette, hasPoint: samplingPoint != nil,
                            inspectingDisabled: request != nil, locked: $locked, x: $x, y: $y) {
            inspectPixel()
        }
    }

    private var registrationControls: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Button("Align Position") { register(perspective: false) }.disabled(request != nil)
                Button("Align Perspective") { register(perspective: true) }.disabled(request != nil)
                Button("Adjust Offset…") {
                    offsetX = String(adjustment.offset.x)
                    offsetY = String(adjustment.offset.y)
                    showingOffset.toggle()
                }
                Button("Reset Registration") { resetRegistration() }
                    .disabled(request != nil || (adjustment.warp == nil && adjustment.offset == .zero))
                Toggle("Align Position on Open", isOn: $autoRegister)
                Spacer(minLength: 0)
                if request != nil {
                    Text("Updating image…").font(.system(size: 11))
                } else if adjustment.warp != nil {
                    Text("Perspective aligned").font(.system(size: 11))
                } else if adjustment.offset != .zero {
                    Text("B offset \(adjustment.offset.x), \(adjustment.offset.y) px").font(.system(size: 11))
                }
            }
            if showingOffset {
                HStack(spacing: 5) {
                    Text("B Offset X").untruncatedLabel().font(.system(size: 12))
                    TextField("X", text: $offsetX).frame(width: 72)
                    Text("Y").untruncatedLabel().font(.system(size: 12))
                    TextField("Y", text: $offsetY).frame(width: 72)
                    Button("Apply Offset") { applyOffset() }.disabled(request != nil)
                    Button("Cancel") { showingOffset = false }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(6)
    }

    private var hdrControls: some View {
        HStack(spacing: 7) {
            if CanvasTexture.supportsNativeHDR {
                Toggle("Native HDR Output", isOn: Binding { nativeTextures != nil } set: { enabled in
                    apply(adjustment, native: enabled)
                }).disabled(request != nil)
            }
            Toggle("Tone Map HDR Preview", isOn: Binding {
                adjustment.exposure != nil
            } set: { enabled in
                var next = adjustment
                next.exposure = enabled ? 0 : nil
                apply(next)
            }).disabled(request != nil || nativeTextures != nil)
            Button { changeExposure(-0.5) } label: {
                Text("−").untruncatedLabel().frame(width: 18)
            }.disabled(request != nil || (adjustment.exposure ?? -4) <= -4)
            Text(adjustment.exposure.map { String(format: "%+.1f EV", $0) } ?? "Exposure")
                .untruncatedLabel().font(.system(size: 12)).frame(width: 76)
            Button { changeExposure(0.5) } label: {
                Text("+").untruncatedLabel().frame(width: 18)
            }.disabled(request != nil || (adjustment.exposure ?? 4) >= 4)
            Spacer(minLength: 0)
            Text(nativeTextures == nil ? "HDR values are retained for comparison" : "Linear HDR sent to the Wayland renderer")
                .font(.system(size: 11)).foregroundColor(palette.muted)
        }
        .padding(6)
    }

    private func handlePointer(_ input: ImageCanvasInput) {
        let drawing = drawingConfiguration
        let viewport = drawing.viewport(width: input.width, height: input.height, scale: input.displayScale,
                                        at: input.event == HDIFF_CANVAS_DRAG_BEGIN || input.event == HDIFF_CANVAS_MOVE ||
                                            input.event == HDIFF_CANVAS_CLICK ? input.point : nil)
        switch input.event {
        case HDIFF_CANVAS_MOVE:
            let overNavigator = drawing.navigatorTarget(at: input.point, width: input.width, height: input.height,
                                                        scale: input.displayScale) != nil
            if navigatorHovered != overNavigator { navigatorHovered = overNavigator }
            guard inspecting, !locked else { return }
            if !overNavigator,
               let point = viewport.pixel(at: input.point) { queueSample(point) } else { clearSample() }
        case HDIFF_CANVAS_LEAVE:
            if navigatorHovered { navigatorHovered = false }
            if !locked { clearSample() }
        case HDIFF_CANVAS_CLICK:
            if let (viewport, rect) = drawing.navigatorTarget(at: input.point, width: input.width, height: input.height,
                                                               scale: input.displayScale) {
                center = viewport.centered(at: (input.point - rect.origin) / rect.size)
                return
            }
            guard inspecting, drawing.splitter(at: input.point, width: input.width, height: input.height) == nil,
                  let point = viewport.pixel(at: input.point) else { return }
            locked.toggle()
            queueSample(point)
        case HDIFF_CANVAS_DRAG_BEGIN:
            if let (viewport, rect) = drawing.navigatorTarget(at: input.point, width: input.width, height: input.height,
                                                               scale: input.displayScale) {
                pointer.drag = .navigator(viewport, rect, input.point)
            } else if let handle = drawing.splitter(at: input.point, width: input.width, height: input.height) {
                pointer.drag = .divider(handle, input.point.x)
            } else {
                pointer.drag = .image(viewport)
            }
        case HDIFF_CANVAS_DRAG:
            switch pointer.drag {
            case let .image(original): center = original.panned(input.point); navigatorPulse += 1
            case let .divider(handle, start):
                dividers[handle] = min(max((start + input.point.x) / max(1, input.width), 0), 1)
            case let .navigator(original, rect, start):
                center = original.centered(at: (start + input.point - rect.origin) / rect.size)
                navigatorPulse += 1
            case nil: break
            }
        case HDIFF_CANVAS_PAN:
            center = viewport.panned(input.point)
            navigatorPulse += 1
        case HDIFF_CANVAS_ZOOM:
            setZoom(viewport.scale * input.displayScale * input.point.x)
        default: break
        }
    }

    private func setZoom(_ value: Double) {
        zoom = min(max(value, 1 / 16), 32)
        zoomMode = .custom
        navigatorPulse += 1
    }

    private func setZoomMode(_ mode: ImageZoom) {
        zoomMode = mode
        if mode == .adaptive || mode == .fit { center = SIMD2(0.5, 0.5) }
        if mode != .custom { zoom = 1 }
        navigatorPulse += 1
    }

    private func showSide(_ value: Int) {
        blink = false
        side = value
    }

    private func inspectPixel() {
        guard let x = Int(x), let y = Int(y), x >= 0, y >= 0,
              x < details.size[0], y < details.size[1] else {
            notice = "Enter a pixel inside the aligned image canvas."
            return
        }
        locked = true
        queueSample(ImagePixel(x: x, y: y))
    }

    private func clearSample() {
        if locked { locked = false }
        if samplingPoint != nil { samplingPoint = nil }
        if pendingSample != nil { pendingSample = nil }
        if sample != nil { sample = nil }
    }

    private func queueSample(_ point: ImagePixel) {
        guard request == nil else { return }
        let next = SampleRequest(point: point, adjustment: adjustment, revision: document.revision)
        guard next != pendingSample else { return }
        samplingPoint = point
        x = String(point.x)
        y = String(point.y)
        sample = nil
        pendingSample = next
        guard samplingTask == nil else { return }
        samplingTask = Task { @MainActor in
            defer { samplingTask = nil }
            // Coalesce pointer motion and decode at most one image pair at a time.
            while let job = pendingSample {
                do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
                guard pendingSample == job else { continue }
                let pair = document.pair
                let pixel = [job.point.x, job.point.y]
                let adjustment = job.adjustment
                do {
                    let details = try await Task.detached(priority: .utility) {
                        try ImageDocument.details(pair, adjustment: adjustment, point: pixel)
                    }.value
                    guard !Task.isCancelled else { return }
                    guard pendingSample == job else { continue }
                    sample = details
                    notice = nil
                    return
                } catch {
                    if pendingSample == job { notice = error.localizedDescription; return }
                }
            }
        }
    }

    private func select(_ mode: ImageLayout) {
        guard request == nil, mode != layout else { return }
        if mode == .difference {
            apply(adjustment, layout: mode)
        } else {
            layout = mode
        }
    }

    private func setAlignment(_ next: String?) {
        guard let next, next != adjustment.alignment, request == nil else { return }
        var candidate = adjustment
        candidate.alignment = next
        candidate.warp = nil
        if automaticallyPositioned { candidate.offset = .zero }
        markManual()
        apply(candidate)
    }

    private func markManual() {
        manuallyPositioned = true
        automaticallyPositioned = false
    }

    private func applyOffset() {
        guard let x = Int(offsetX.trimmingCharacters(in: .whitespaces)),
              let y = Int(offsetY.trimmingCharacters(in: .whitespaces)),
              (-16_384...16_384).contains(x), (-16_384...16_384).contains(y) else {
            notice = "Enter whole-pixel offsets between −16384 and 16384."
            return
        }
        var next = adjustment
        next.warp = nil
        next.offset = SIMD2(x, y)
        markManual()
        showingOffset = false
        apply(next)
    }

    private func resetRegistration() {
        var next = adjustment
        next.offset = .zero
        next.warp = nil
        markManual()
        apply(next)
    }

    private func changeExposure(_ delta: Double) {
        guard let stops = adjustment.exposure else { return }
        var next = adjustment
        next.exposure = min(4, max(-4, stops + delta))
        apply(next)
    }

    private func register(perspective: Bool) {
        guard request == nil else { return }
        let images = document.images.enumerated().compactMap { index, image in
            (document.hdrPreviews[index] ?? image).registrationRaster()
        }
        guard images.count == 2 else {
            notice = "Could not prepare image previews for registration."
            return
        }
        markManual()
        let revision = document.revision
        let id = UUID()
        request = id
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                if perspective { return ImageFeatureRegistration.perspective(images[0], images[1]) }
                return ImageTranslation.estimate(images[0], images[1])?.map(Double.init)
            }.value
            guard request == id, document.revision == revision else { return }
            request = nil
            guard let result else {
                notice = "Could not align these images by \(perspective ? "perspective" : "position")."
                return
            }
            var next = adjustment
            if perspective {
                next.warp = result
                next.offset = .zero
            } else {
                let rank = alignments.firstIndex(of: next.alignment) ?? 4
                let dimensions = document.dimensions
                let anchor = SIMD2((dimensions[0][0] - dimensions[1][0]) * (rank % 3) / 2,
                                   (dimensions[0][1] - dimensions[1][1]) * (rank / 3) / 2)
                let offset = SIMD2(Int(result[0]) - anchor.x, Int(result[1]) - anchor.y)
                guard abs(offset.x) <= 16_384, abs(offset.y) <= 16_384 else {
                    notice = "Alignment exceeds the supported image offset."
                    return
                }
                next.warp = nil
                next.offset = offset
            }
            apply(next)
        }
    }

    private func changeMask() {
        apply(adjustment, mask: !absolute)
    }

    private func apply(_ next: ImageAdjustment, layout mode: ImageLayout? = nil, mask nextMask: Bool? = nil,
                       color nextColor: MaskColor? = nil, native: Bool? = nil) {
        guard request == nil else { return }
        let id = UUID()
        request = id
        let revision = document.revision
        let pair = document.pair
        let mode = mode ?? layout
        let absolute = nextMask ?? absolute
        let color = nextColor ?? maskColor
        let rgb = color.rgb(comparisonColors)
        let newPreviews = next.exposure != adjustment.exposure || next.warp != adjustment.warp
        let render = newPreviews && (next.warp != nil || (next.exposure != nil && next.exposure != 0))
        let renderLinear = (native ?? (nativeTextures != nil)) && (nativeTextures == nil || newPreviews)
        Task { @MainActor in
            defer { if request == id { request = nil } }
            do {
                let (result, raster, rendered) = try await Task.detached(priority: .userInitiated) {
                    let result = try ImageDocument.details(pair, adjustment: next, absolute: mode == .difference ? absolute : nil,
                                                           color: mode == .difference ? rgb : nil,
                                                           render: render, renderLinear: renderLinear)
                    return (result, try result.mask.map(Raster.init), try result.rendered?.map { try $0.map(Raster.init) })
                }.value
                guard request == id, document.revision == revision else { return }
                if renderLinear {
                    guard let linear = result.linearRendered, linear.count == 2 else {
                        throw Core.Failure(message: "The engine did not return two HDR textures.")
                    }
                    nativeTextures = try linear.map(CanvasTexture.init)
                } else if native == false {
                    nativeTextures = nil
                }
                if let native { preferNativeHDR = native }
                if newPreviews {
                    previews = rendered ?? (next.exposure != nil ? document.hdrPreviews : [nil, nil])
                }
                details = result
                mask = raster
                adjustment = next
                layout = mode
                self.absolute = absolute
                maskColor = color
                clearSample()
                notice = nil
            } catch {
                if request == id { notice = error.localizedDescription }
            }
        }
    }

    private func replace(_ side: Int, with path: String) {
        assign(.file(path), side: side)
    }

    private func assign(_ input: SourceInput, side: Int) {
        guard let inputs = document.pair.sources else { return }
        let pair = inputs.assigningComparisonSide(input, to: side)
        load(.inputs(pair[0], pair[1]))
    }

    private struct PreloadRequest: Equatable {
        let a: String
        let b: String
        let paths: [String]
    }

    private var preloadRequest: PreloadRequest? {
        guard active, !compact, preloadShelfImages, !autoRegister, mergeSources == nil,
              let pair = document.pair.sources, let a = pair[0].path, let b = pair[1].path else { return nil }
        return PreloadRequest(a: a, b: b, paths: shelfItems.compactMap { $0.source.path })
    }

    private func preloadNeighbors() async {
        guard let job = preloadRequest, let index = job.paths.firstIndex(of: job.b) else {
            preloaded = [:]
            return
        }
        let neighbors = [index - 1, index + 1].filter { job.paths.indices.contains($0) }
            .map { job.paths[$0] }.filter { $0 != job.a && $0 != job.b }
        preloaded = [:]
        for path in neighbors {
            if Task.isCancelled { return }
            let result = await Task.detached(priority: .background) { () -> ImageDocument? in
                guard [job.a, path].allSatisfy({ file in
                    guard let attributes = try? FileManager.default.attributesOfItem(atPath: file),
                          (attributes[.type] as? FileAttributeType) == .typeRegular,
                          let size = (attributes[.size] as? NSNumber)?.intValue else { return false }
                    return size <= 1_048_576
                }) else { return nil }
                let pair = ComparisonPair.inputs(.file(job.a), .file(path))
                guard case let .image(image) = try? WorkspaceContent.compare(pair, autoRegisterImages: false),
                      image.dimensions.allSatisfy({ $0[0] * $0[1] <= 1_000_000 }) else { return nil }
                return image
            }.value
            if !Task.isCancelled, preloadRequest == job { preloaded[path] = result }
        }
    }

    private struct LoadedImage: Sendable {
        let document: ImageDocument
        let adjustment: ImageAdjustment
        let details: ImageDocument.Details
        let mask: Raster?
        let rendered: [Raster?]?
    }

    private func load(_ pair: ComparisonPair) {
        let register = autoRegister && !manuallyPositioned
        var startingAdjustment = adjustment
        startingAdjustment.warp = nil
        if automaticallyPositioned { startingAdjustment.offset = .zero }
        let candidateAdjustment = startingAdjustment
        let wasHDR = document.hdr
        let difference = layout == .difference
        let absoluteMask = difference ? absolute : nil
        let tint = difference ? maskColor.rgb(comparisonColors) : nil
        let cached: ImageDocument?
        if let inputs = pair.sources, inputs[0].path == preloadRequest?.a, let path = inputs[1].path, !register {
            cached = preloaded[path]
        } else { cached = nil }
        let ticket = UUID()
        request = ticket
        Task {
            defer { if request == ticket { request = nil } }
            do {
                let loaded = try await Task.detached(priority: .userInitiated) {
                    let next: ImageDocument
                    if let cached, let files = cached.files, files.current() == files { next = cached }
                    else if case let .image(image) = try WorkspaceContent.compare(pair, autoRegisterImages: register) {
                        next = image
                    } else { throw Core.Failure(message: "Choose an image file.") }
                    var candidate = candidateAdjustment
                    if let offset = next.automaticOffset { candidate.offset = offset }
                    if next.hdr && !wasHDR { candidate.exposure = 0 }
                    if !next.hdr { candidate.exposure = nil }
                    let result = try ImageDocument.details(next.pair, adjustment: candidate,
                                                           absolute: absoluteMask, color: tint,
                                                           render: candidate.exposure != nil && candidate.exposure != 0)
                    return LoadedImage(document: next, adjustment: candidate, details: result,
                                       mask: try result.mask.map(Raster.init),
                                       rendered: try result.rendered?.map { try $0.map(Raster.init) })
                }.value
                guard request == ticket else { return }
                let next = loaded.document
                if let previous = document.pair.sources, let inputs = next.pair.sources, previous != inputs {
                    shelfItems = ShelfItem.including(previous + inputs, in: shelfItems)
                }
                request = nil
                document = next
                adjustment = loaded.adjustment
                automaticallyPositioned = next.automaticOffset != nil
                details = loaded.details
                mask = loaded.mask
                previews = loaded.rendered ?? (loaded.adjustment.exposure != nil ? next.hdrPreviews : [nil, nil])
                nativeTextures = nil
                if preferNativeHDR, next.hdr, CanvasTexture.supportsNativeHDR {
                    apply(loaded.adjustment, native: true)
                }
                clearSample()
                notice = nil
            } catch { if request == ticket { notice = error.localizedDescription } }
        }
    }
}
