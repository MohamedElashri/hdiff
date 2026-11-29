import AppKit
import SwiftUI

enum ImageZoomMode: String, CaseIterable, Identifiable {
    case adaptive = "Adaptive", fit = "Fit", actual = "Actual Pixels", custom = "Custom"
    var id: Self { self }
}

struct ImageReview: View {
    let workspace: Workspace
    @Bindable var tab: WorkspaceTab
    let comparison: Comparison

    @Environment(\.displayScale) private var displayScale
    @Environment(\.comparisonTheme) private var comparisonTheme
    @AppStorage(ImagePreferenceKey.followsAppearance) private var canvasFollowsAppearance = true
    @AppStorage(ImagePreferenceKey.canvasBrightness) private var canvasBrightness = 0.55
    @AppStorage(ImagePreferenceKey.transparency) private var transparency = ImageTransparency.checkerboard
    @AppStorage(ImagePreferenceKey.checkerSize) private var checkerSize = 9.0
    @AppStorage(ImagePreferenceKey.solidBrightness) private var solidBrightness = 0.65
    @AppStorage("hdiff.image.navigator") private var showNavigator = true
    @AppStorage("hdiff.image.outlines") private var showOutlines = false
    @AppStorage("hdiff.image.autoRegister") private var autoRegister = false
    @ViewState private var images: [NativeImage] = []
    @ViewState private var bitmaps: [NSBitmapImageRep] = []
    @ViewState private var manualAlignment = false
    @ViewState private var alignmentWork: AlignmentWork?
    @ViewState private var projectedMask: ImageDetails?
    @ViewState private var rebuildingMask = false
    @ViewState private var tick = 0
    @ViewState private var navigatorRevision = 0
    @ViewState private var navigatorVisible = false
    @ViewState private var navigatorHover = false
    @ViewState private var sampling: CGPoint?
    @ViewState private var locked = false
    @ViewState private var zoomPercent = 100.0

    var body: some View {
        VStack(spacing: 0) {
            if tab.inspect {
                HSplitView {
                    canvases.frame(minWidth: 340)
                    PixelComparison(samples: samples, locked: $locked)
                }
            } else {
                canvases
            }
            Divider()
            footer
        }
        .task(id: tab.revision) {
            let data = comparison.images ?? []
            let revision = tab.revision
            let native = await Task.detached(priority: .userInitiated) {
                data.compactMap(NativeImage.init(data:))
            }.value
            guard !Task.isCancelled, tab.revision == revision else { return }
            images = native
            bitmaps = native.map { NSBitmapImageRep(cgImage: $0.image) }
            if native.count != data.count { tab.error = "Could not decode one of the comparison images." }
            sampling = nil
            locked = false
            prepareRegistration(for: revision)
        }
        .task(id: tab.blink && tab.imageMode == .oneUp ? tab.blinkInterval : nil) {
            while tab.blink && tab.imageMode == .oneUp {
                do { try await Task.sleep(for: .milliseconds(tab.blinkInterval)) } catch { return }
                tick += 1
            }
        }
        .task(id: navigatorRevision) {
            guard navigatorRevision > 0 else { return }
            navigatorVisible = true
            do { try await Task.sleep(for: .seconds(1.8)) } catch { return }
            navigatorVisible = false
        }
        .sheet(isPresented: $manualAlignment) {
            ImageAlignmentEditor(tab: tab) {
                markManualAdjustment()
                projection = nil
                workspace.updateImage(tab)
            }
        }
        .task(id: projectionMaskRequest) { await updateProjectionMask() }
        .onChange(of: tab.imageMode) { _, mode in
            if mode == .difference, projection == nil { workspace.updateImage(tab) }
        }
        .onChange(of: tab.absolute) { _, _ in
            if tab.imageMode == .difference, projection == nil { workspace.updateImage(tab) }
        }
        .onChange(of: workspace.changePalette) { previous, current in
            if projection == nil, tab.maskColor == .palette, tab.imageMode == .difference, previous.change != current.change {
                workspace.updateImage(tab)
            }
        }
        .onChange(of: tab.inspect) { _, active in
            if !active { locked = false; sampling = nil }
        }
    }

    @ViewBuilder
    private var canvases: some View {
        if images.count != 2 {
            LoadingView(text: "Loading images…")
        } else if tab.imageMode == .twoUp && tab.imageVertical {
            VSplitView {
                canvas(side: 0).frame(minHeight: 110)
                canvas(side: 1).frame(minHeight: 110)
            }
        } else if tab.imageMode == .twoUp {
            HSplitView {
                canvas(side: 0).frame(minWidth: 130)
                canvas(side: 1).frame(minWidth: 130)
            }
        } else {
            canvas(side: tab.imageMode == .oneUp && tab.blink ? tick % 2 : tab.imageSide)
        }
    }

    private var imageOptions: some View {
        Menu {
                Picker("Alignment", selection: Binding(get: { tab.alignment }, set: chooseAnchor)) {
                    ForEach(ImageAlignment.allCases) { Text($0.title).tag($0) }
                }
                Divider()
                Button("Align Position") { registerImages() }
                    .disabled(aligning || images.count != 2)
                Button("Align Perspective") { registerPerspective() }
                    .disabled(aligning || images.count != 2)
                Toggle("Align Position on Open", isOn: $autoRegister)
                Button("Adjust Image Offset…") { manualAlignment = true }
                Button("Reset Registration") {
                    markManualAdjustment()
                    projection = nil
                    tab.imageShiftX = 0
                    tab.imageShiftY = 0
                    workspace.updateImage(tab)
                }.disabled(projection == nil && tab.imageShiftX == 0 && tab.imageShiftY == 0)
                Divider()
                Toggle("Show Navigator", isOn: $showNavigator)
                Toggle("Show Image Outlines", isOn: $showOutlines)
                Picker("Transparency Background", selection: $tab.imageBackground) {
                    Text("Use Settings").tag(0)
                    Text("Light").tag(1)
                    Text("Dark").tag(2)
                }
                if tab.imageMode == .difference {
                    Divider()
                    ForEach(ImageMaskColor.allCases) { option in
                        Button(option.rawValue, systemImage: tab.maskColor == option ? "checkmark" : "circle.fill") {
                            tab.maskColor = option
                            if projection == nil { workspace.updateImage(tab) }
                        }
                    }
                }
        } label: { Image(systemName: "gearshape").accessibilityLabel("Image Options") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Image Options")
    }

    private var footer: some View {
        HStack(spacing: 8) {
            layoutControls
            imageOptions
            Spacer(minLength: 4)
            if tab.imageMode == .difference, !maskBusy, let info = activeMask,
               let changed = info.changed, let compared = info.compared, compared > 0 {
                Text((Double(changed) / Double(compared)).formatted(.percent.precision(.fractionLength(2))) + " changed")
                    .foregroundStyle(.secondary).font(.caption).monospacedDigit()
            }
            Button("Zoom Out", systemImage: "minus") { setZoom(zoomPercent / 1.25) }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
            Slider(value: Binding(get: { log2(zoomPercent / 100) }, set: { setZoom(pow(2, $0) * 100) }),
                   in: -4...5).frame(width: 85).accessibilityLabel("Zoom")
            Button("Zoom In", systemImage: "plus") { setZoom(zoomPercent * 1.25) }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
            Text((zoomPercent / 100).formatted(.percent.precision(.fractionLength(zoomPercent < 10 ? 1 : 0))))
                .font(.caption.monospacedDigit()).frame(minWidth: 43)
            Picker("Zoom Mode", selection: $tab.imageZoomMode) {
                ForEach(ImageZoomMode.allCases.filter { $0 != .custom || tab.imageZoomMode == .custom }) {
                    Text($0.rawValue).tag($0)
                }
            }.labelsHidden().fixedSize().help("Zoom mode")
        }
        .padding(.horizontal, 10)
        .frame(height: 31)
        .comparisonBar()
        .onChange(of: tab.imageZoomMode) { _, mode in
            if mode == .adaptive || mode == .fit { tab.imageCenter = CGPoint(x: 0.5, y: 0.5) }
            navigatorRevision += 1
        }
    }

    @ViewBuilder
    private var layoutControls: some View {
        switch tab.imageMode {
        case .twoUp:
            Picker("Orientation", selection: $tab.imageVertical) {
                Image(systemName: "rectangle.split.2x1").accessibilityLabel("Side by Side").tag(false)
                Image(systemName: "rectangle.split.1x2").accessibilityLabel("Stacked").tag(true)
            }.labelsHidden().pickerStyle(.segmented).frame(width: 72)
        case .oneUp, .difference:
            Picker("Image", selection: $tab.imageSide) { Text("A").tag(0); Text("B").tag(1) }
                .labelsHidden().pickerStyle(.segmented).frame(width: 60)
            if tab.imageMode == .oneUp {
                Toggle(isOn: $tab.blink) {
                    Image(systemName: tab.blink ? "pause.fill" : "play.fill").accessibilityLabel("Blink")
                }.toggleStyle(.button)
                Picker("Blink Interval", selection: $tab.blinkInterval) {
                    ForEach([125, 250, 500, 1000, 2000], id: \.self) { interval in
                        Text("\(Double(interval) / 1000, format: .number) s").tag(interval)
                    }
                }.labelsHidden().fixedSize().help("Blink interval")
            } else {
                Picker("Difference Rendition", selection: $tab.absolute) {
                    Text("Absolute").tag(true)
                    Text("Proportional").tag(false)
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 162)
                Slider(value: $tab.opacity, in: 0...1).frame(maxWidth: 68).help("Difference opacity")
                if maskBusy { ProgressView().controlSize(.mini) }
            }
        case .split:
            Menu("Splitter") {
                Button("Centered") { setSplit(0.5, 0.5) }
                Button("Slant Right") { setSplit(0.25, 0.75) }
                Button("Slant Left") { setSplit(0.75, 0.25) }
                Button("Show A") { setSplit(1, 1) }
                Button("Show B") { setSplit(0, 0) }
                Divider()
                Button("Swap Sides") { tab.imageSide = 1 - tab.imageSide }
            }.fixedSize()
        }
    }

    private var offsets: [[Int]] {
        projection == nil ? tab.imageInfo?.offsets ?? comparison.offsets ?? [[0, 0], [0, 0]] : [[0, 0], [0, 0]]
    }

    private var pixels: [Int] { projection?.referenceSize ?? tab.imageInfo?.size ?? comparison.size ?? [1, 1] }

    private var dimensions: [[Int]] {
        if let projection { return [projection.referenceSize, projection.referenceSize] }
        return comparison.dimensions ?? [pixels, pixels]
    }

    private var activeMask: ImageDetails? { projection == nil ? tab.imageInfo : projectedMask }
    private var maskBusy: Bool { projection == nil ? tab.imageBusy : rebuildingMask }

    private func displayPicture(_ side: Int) -> Image {
        if side == 1, let projection {
            return Image(decorative: projection.image, scale: 1)
                .allowedDynamicRange(images[side].extendedRange ? .high : .standard)
        }
        return images[side].picture
    }

    private struct ProjectionMaskRequest: Equatable {
        let warp: [Double]
        let absolute: Bool
        let color: [UInt8]
    }

    private var projectionMaskRequest: ProjectionMaskRequest? {
        guard tab.imageMode == .difference, let projection else { return nil }
        return ProjectionMaskRequest(warp: projection.inverse, absolute: tab.absolute,
                                     color: tab.maskColor.rgb(palette: workspace.changePalette))
    }

    private func updateProjectionMask() async {
        projectedMask = nil
        guard let request = projectionMaskRequest, let pair = tab.pair else {
            rebuildingMask = false
            return
        }
        rebuildingMask = true
        defer { if !Task.isCancelled { rebuildingMask = false } }
        do {
            let info: ImageDetails = try await Core.request("image", [
                "pair": try Core.encoded(pair), "alignment": ImageAlignment.topLeft.rawValue,
                "mask": request.absolute, "color": request.color, "warp": request.warp,
            ])
            if !Task.isCancelled { projectedMask = info }
        } catch {
            if !Task.isCancelled { tab.error = error.localizedDescription }
        }
    }

    private func canvas(side: Int) -> some View {
        GeometryReader { proxy in
            let geometry = ImageViewport(bounds: proxy.size, pixels: pixels, displayScale: displayScale,
                                         zoom: tab.imageZoom, mode: tab.imageZoomMode, center: tab.imageCenter)
            ZStack(alignment: .topLeading) {
                if canvasFollowsAppearance {
                    Color(nsColor: comparisonTheme?.canvas ?? .underPageBackgroundColor)
                } else {
                    Color(white: canvasBrightness)
                }
                picture(side: side, geometry: geometry)
                    .allowsHitTesting(false)
                interactiveCanvas(geometry: geometry)
                if tab.imageMode == .split { splitControls(geometry.bounds) }
                if tab.imageMode == .twoUp {
                    Text(side == 0 ? "A" : "B").font(.caption.weight(.semibold)).padding(5)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                        .padding(8).allowsHitTesting(false)
                }
                if showNavigator, geometry.overflow {
                    navigator(side: side, geometry: geometry)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .accessibilityHidden(!navigatorVisible && !navigatorHover)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .onChange(of: geometry.percent, initial: true) { _, percent in
                if tab.imageMode != .twoUp || side == 0 { zoomPercent = percent }
            }
        }
    }

    private func picture(side: Int, geometry: ImageViewport) -> some View {
        ZStack(alignment: .topLeading) {
            imageLayer(side, geometry: geometry)
            if tab.imageMode == .split {
                imageLayer(1 - side, geometry: geometry)
                    .clipShape(ImageSplitMask(top: tab.splitTop, bottom: tab.splitBottom))
            }
            if tab.imageMode == .difference, !maskBusy, let data = activeMask?.mask,
               let mask = NSImage(data: data) {
                Image(nsImage: mask).resizable().interpolation(.none)
                    .frame(width: geometry.image.width, height: geometry.image.height)
                    .opacity(tab.opacity * (tab.maskColor == .palette ? workspace.changePalette.intensity : 1))
                    .offset(x: geometry.image.minX, y: geometry.image.minY)
            }
        }
        .frame(width: geometry.bounds.width, height: geometry.bounds.height, alignment: .topLeading)
    }

    private func imageLayer(_ side: Int, geometry: ImageViewport) -> some View {
        let offset = offsets[side]
        let width = CGFloat(dimensions[side][0]) * geometry.scale
        let height = CGFloat(dimensions[side][1]) * geometry.scale
        return ZStack {
            ImageBackdrop(style: tab.imageBackground, transparency: transparency,
                          checkerSize: checkerSize, solidBrightness: solidBrightness)
            displayPicture(side).resizable()
                .interpolation(geometry.scale * displayScale >= 2 ? .none : .medium)
            if showOutlines { Rectangle().strokeBorder(.secondary, lineWidth: 1) }
        }
        .frame(width: width, height: height)
        .offset(x: geometry.image.minX + CGFloat(offset[0]) * geometry.scale,
                y: geometry.image.minY + CGFloat(offset[1]) * geometry.scale)
        .frame(width: geometry.bounds.width, height: geometry.bounds.height, alignment: .topLeading)
    }

    private func interactiveCanvas(geometry: ImageViewport) -> some View {
        ImagePointerSurface { point in
            guard tab.inspect, !locked else { return }
            sampling = point.flatMap(geometry.pixel)
        } click: { point in
            guard tab.inspect, let pixel = geometry.pixel(point) else { return }
            sampling = pixel
            locked.toggle()
        } pan: { x, y in
            tab.imageCenter = geometry.panned(x: x, y: y)
            navigatorRevision += 1
        } zoom: { magnification in
            setZoom(geometry.percent * exp(magnification))
        }
    }

    private func splitControls(_ size: CGSize) -> some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: size.width * tab.splitTop, y: 0))
                path.addLine(to: CGPoint(x: size.width * tab.splitBottom, y: size.height))
            }.stroke(.white.opacity(0.88), lineWidth: 1).shadow(radius: 2).allowsHitTesting(false)
            splitHandle(top: true, size: size)
            splitHandle(top: false, size: size)
        }.coordinateSpace(name: "splitCanvas")
    }

    private func splitHandle(top: Bool, size: CGSize) -> some View {
        let fraction = top ? tab.splitTop : tab.splitBottom
        return Capsule().fill(.regularMaterial)
            .overlay { Image(systemName: "arrow.left.and.right").font(.system(size: 10, weight: .semibold)) }
            .frame(width: 26, height: 18)
            .overlay { Capsule().strokeBorder(.gray.opacity(0.45)) }
            .position(x: min(max(13, size.width * fraction), max(13, size.width - 13)), y: top ? 10 : size.height - 10)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("splitCanvas")).onChanged { value in
                let position = min(max(value.location.x / max(1, size.width), 0), 1)
                if top { tab.splitTop = position } else { tab.splitBottom = position }
            })
            .accessibilityLabel(top ? "Top splitter handle" : "Bottom splitter handle")
            .accessibilityAdjustableAction { action in
                let increment = action == .increment ? 0.05 : -0.05
                let position = min(max(fraction + increment, 0), 1)
                if top { tab.splitTop = position } else { tab.splitBottom = position }
            }
    }

    private func navigator(side: Int, geometry: ImageViewport) -> some View {
        let visible = navigatorVisible || navigatorHover
        let thumbnailScale = min(114.0 / Double(pixels[0]), 80.0 / Double(pixels[1]))
        let width = Double(pixels[0]) * thumbnailScale
        let height = Double(pixels[1]) * thumbnailScale
        let view = geometry.visibleFraction
        return ZStack(alignment: .topLeading) {
            Color(nsColor: .windowBackgroundColor)
            displayPicture(side).resizable()
                .frame(width: Double(dimensions[side][0]) * thumbnailScale,
                       height: Double(dimensions[side][1]) * thumbnailScale)
                .offset(x: Double(offsets[side][0]) * thumbnailScale, y: Double(offsets[side][1]) * thumbnailScale)
            Rectangle().fill(.yellow.opacity(0.16)).overlay { Rectangle().strokeBorder(.yellow, lineWidth: 1.5) }
                .frame(width: view.width * width, height: view.height * height)
                .offset(x: view.minX * width, y: view.minY * height)
        }
        .frame(width: width, height: height)
        .clipped()
        .overlay { Rectangle().strokeBorder(.secondary.opacity(0.5)) }
        .shadow(radius: 5)
        .opacity(visible ? 1 : 0.001)
        .animation(.easeInOut(duration: 0.2), value: visible)
        .contentShape(Rectangle())
        .onHover { navigatorHover = $0 }
        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
            tab.imageCenter = geometry.clamp(CGPoint(x: value.location.x / width, y: value.location.y / height))
            navigatorRevision += 1
        })
        .padding(10)
        .accessibilityLabel("Image Navigator")
    }

    private var samples: [ImagePixelSample?] {
        guard let point = sampling, bitmaps.count == 2 else { return [nil, nil] }
        return (0...1).map { side in
            let samplePoint: CGPoint
            if side == 1, let projection {
                guard let mapped = projection.sourcePoint(point) else { return nil }
                samplePoint = mapped
            } else {
                samplePoint = CGPoint(x: Int(point.x) - offsets[side][0],
                                      y: Int(point.y) - offsets[side][1])
            }
            return ImagePixelSample(image: images[side], bitmap: bitmaps[side],
                                    x: Int(samplePoint.x), y: Int(samplePoint.y))
        }
    }

    private struct AlignmentWork {
        let revision: UUID
        let id = UUID()
    }

    private var aligning: Bool { alignmentWork?.revision == tab.revision }
    private var projection: ImageProjection? {
        get { tab.imageRegistration.revision == tab.revision ? tab.imageRegistration.projection : nil }
        nonmutating set { tab.imageRegistration.projection = newValue }
    }

    private func prepareRegistration(for revision: UUID) {
        guard tab.imageRegistration.revision != revision else { return }
        tab.imageRegistration.revision = revision
        projection = nil
        if tab.imageRegistration.automaticOffset {
            tab.imageShiftX = 0
            tab.imageShiftY = 0
            tab.imageRegistration.automaticOffset = false
            workspace.updateImage(tab)
        }
        if autoRegister, !tab.imageRegistration.manuallyAdjusted {
            registerImages(automatic: true)
        }
    }

    private func markManualAdjustment() {
        alignmentWork = nil
        tab.imageRegistration.manuallyAdjusted = true
        tab.imageRegistration.automaticOffset = false
    }

    private func chooseAnchor(_ alignment: ImageAlignment) {
        let reset = tab.imageRegistration.automaticOffset
        markManualAdjustment()
        if reset { tab.imageShiftX = 0; tab.imageShiftY = 0 }
        projection = nil
        tab.alignment = alignment
        workspace.updateImage(tab)
    }

    private func anchoredShift(_ offset: [Int]) -> [Int] {
        let rank = ImageAlignment.allCases.firstIndex(of: tab.alignment) ?? 4
        let sx = (images[0].width - images[1].width) * (rank % 3)
        let sy = (images[0].height - images[1].height) * (rank / 3)
        return [offset[0] - sx / 2, offset[1] - sy / 2]
    }

    private func registerImages(automatic: Bool = false) {
        guard images.count == 2, !aligning else { return }
        if !automatic { markManualAdjustment() }
        let images = images
        let work = AlignmentWork(revision: tab.revision)
        alignmentWork = work
        Task {
            let offset = await Task.detached(priority: .userInitiated) {
                ImageProjection.move(images[0], images[1])
            }.value
            guard alignmentWork?.id == work.id, tab.revision == work.revision else { return }
            alignmentWork = nil
            guard let offset else {
                if !automatic { tab.notice = "Could not align these images by translation." }
                return
            }
            let shift = anchoredShift(offset)
            if automatic, abs(shift[0]) > images[0].width / 4 || abs(shift[1]) > images[0].height / 4 { return }
            if automatic, shift == [0, 0] { return }
            projection = nil
            tab.imageRegistration.automaticOffset = automatic
            tab.imageShiftX = min(16_384, max(-16_384, shift[0]))
            tab.imageShiftY = min(16_384, max(-16_384, shift[1]))
            workspace.updateImage(tab)
        }
    }

    private func registerPerspective() {
        guard images.count == 2, !aligning else { return }
        markManualAdjustment()
        let images = images
        let work = AlignmentWork(revision: tab.revision)
        alignmentWork = work
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                ImageProjection.register(images[0], images[1])
            }.value
            guard alignmentWork?.id == work.id, tab.revision == work.revision else { return }
            alignmentWork = nil
            guard let result else { tab.notice = "Could not align these images by perspective."; return }
            projection = result
            sampling = nil
        }
    }

    private func setZoom(_ value: Double) {
        tab.imageZoom = min(max(value, 6.25), 3200) / 100
        tab.imageZoomMode = .custom
        navigatorRevision += 1
    }

    private func setSplit(_ top: Double, _ bottom: Double) {
        tab.splitTop = top
        tab.splitBottom = bottom
    }
}

private struct ImageViewport {
    let bounds: CGSize
    let scale: Double
    let displayScale: Double
    let image: CGRect

    init(bounds: CGSize, pixels: [Int], displayScale: Double, zoom: Double, mode: ImageZoomMode, center: CGPoint) {
        self.bounds = bounds
        self.displayScale = displayScale
        let fit = max(0.001, min((bounds.width - 24) / Double(max(pixels[0], 1)),
                                 (bounds.height - 24) / Double(max(pixels[1], 1))))
        let actual = 1 / displayScale
        scale = switch mode {
        case .adaptive: min(actual, fit)
        case .fit: fit
        case .actual: actual
        case .custom: actual * zoom
        }
        let width = Double(pixels[0]) * scale
        let height = Double(pixels[1]) * scale
        image = CGRect(x: Self.origin(center.x, available: bounds.width, extent: width),
                       y: Self.origin(center.y, available: bounds.height, extent: height),
                       width: width, height: height)
    }

    var percent: Double { scale * displayScale * 100 }
    var overflow: Bool { image.width > bounds.width || image.height > bounds.height }

    var visibleFraction: CGRect {
        let viewport = CGRect(origin: .zero, size: bounds).intersection(image)
        return CGRect(x: (viewport.minX - image.minX) / image.width, y: (viewport.minY - image.minY) / image.height,
                      width: viewport.width / image.width, height: viewport.height / image.height)
    }

    func clamp(_ center: CGPoint) -> CGPoint {
        let halfX = min(0.5, bounds.width / (2 * image.width))
        let halfY = min(0.5, bounds.height / (2 * image.height))
        return CGPoint(x: min(max(center.x, halfX), 1 - halfX), y: min(max(center.y, halfY), 1 - halfY))
    }

    func panned(x: Double, y: Double) -> CGPoint {
        clamp(CGPoint(x: (bounds.width / 2 - image.minX - x) / image.width,
                      y: (bounds.height / 2 - image.minY - y) / image.height))
    }

    func pixel(_ point: CGPoint) -> CGPoint? {
        guard image.contains(point) else { return nil }
        return CGPoint(x: floor((point.x - image.minX) / scale), y: floor((point.y - image.minY) / scale))
    }

    private static func origin(_ center: CGFloat, available: CGFloat, extent: CGFloat) -> CGFloat {
        if extent <= available { return (available - extent) / 2 }
        return min(0, max(available - extent, available / 2 - center * extent))
    }
}

private struct ImageSplitMask: Shape {
    let top: Double
    let bottom: Double

    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.width * top, y: 0))
            path.addLine(to: CGPoint(x: rect.maxX, y: 0))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.width * bottom, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

private struct ImageBackdrop: View {
    let style: Int
    let transparency: ImageTransparency
    let checkerSize: Double
    let solidBrightness: Double
    @Environment(\.colorScheme) private var colorScheme

    private var dark: Bool { colorScheme == .dark }

    var body: some View {
        if style != 0 {
            Color(white: style == 1 ? 0.91 : 0.14)
        } else if transparency == .appearance {
            Color(white: dark ? 0.15 : 0.91)
        } else if transparency == .solid {
            Color(white: solidBrightness)
        } else {
            let tile = max(4, min(40, checkerSize))
            let image = NSImage(size: NSSize(width: tile * 2, height: tile * 2), flipped: false) { rect in
                NSColor(white: dark ? 0.29 : 0.67, alpha: 1).setFill()
                rect.fill()
                NSColor(white: dark ? 0.38 : 0.79, alpha: 1).setFill()
                NSRect(x: 0, y: 0, width: tile, height: tile).fill()
                NSRect(x: tile, y: tile, width: tile, height: tile).fill()
                return true
            }
            Rectangle().fill(ImagePaint(image: Image(nsImage: image)))
        }
    }
}

private struct ImagePointerSurface: NSViewRepresentable {
    var hover: (CGPoint?) -> Void
    var click: (CGPoint) -> Void
    var pan: (Double, Double) -> Void
    var zoom: (Double) -> Void

    func makeNSView(context: Context) -> PointerView { PointerView() }

    func updateNSView(_ view: PointerView, context: Context) {
        view.hover = hover
        view.click = click
        view.pan = pan
        view.zoom = zoom
    }
}

private final class PointerView: NSView {
    var hover: ((CGPoint?) -> Void)?
    var click: ((CGPoint) -> Void)?
    var pan: ((Double, Double) -> Void)?
    var zoom: ((Double) -> Void)?
    private var area: NSTrackingArea?
    private var dragged = false

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        self.area = area
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) { hover?(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { hover?(nil) }
    override func mouseDown(with event: NSEvent) { dragged = false }
    override func mouseDragged(with event: NSEvent) {
        dragged = true
        pan?(event.deltaX, event.deltaY)
    }
    override func mouseUp(with event: NSEvent) {
        if !dragged { click?(convert(event.locationInWindow, from: nil)) }
    }
    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.option) || !event.hasPreciseScrollingDeltas {
            zoom?(event.scrollingDeltaY / 40)
        } else {
            pan?(event.scrollingDeltaX, event.scrollingDeltaY)
        }
    }
    override func magnify(with event: NSEvent) { zoom?(event.magnification) }
}

enum ImageMaskColor: String, CaseIterable, Identifiable {
    case palette = "Change Color", magenta = "Magenta", cyan = "Cyan", amber = "Amber", white = "White"
    var id: Self { self }
    func rgb(palette: ChangePalette) -> [UInt8] {
        switch self {
        case .palette:
            [16, 8, 0].map { UInt8((palette.change >> $0) & 255) }
        case .magenta: [230, 67, 142]
        case .cyan: [54, 207, 224]
        case .amber: [245, 182, 64]
        case .white: [255, 255, 255]
        }
    }
}

private struct ImageAlignmentEditor: View {
    let apply: () -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var x: Int
    @ViewState private var y: Int
    let tab: WorkspaceTab

    init(tab: WorkspaceTab, apply: @escaping () -> Void) {
        self.tab = tab
        self.apply = apply
        _x = ViewState(initialValue: tab.imageShiftX)
        _y = ViewState(initialValue: tab.imageShiftY)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Image B Offset").font(.headline)
            LabeledContent("Horizontal pixels") { TextField("X", value: $x, format: .number).frame(width: 80) }
            LabeledContent("Vertical pixels") { TextField("Y", value: $y, format: .number).frame(width: 80) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    tab.imageShiftX = min(max(x, -16_384), 16_384)
                    tab.imageShiftY = min(max(y, -16_384), 16_384)
                    apply()
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 280)
    }
}
