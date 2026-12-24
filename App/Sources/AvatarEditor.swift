import ImageIO
import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
#if os(iOS)
import UIKit.UIGestureRecognizerSubclass
#endif
import ZeroKitCore

/// The site's 16 × 16 avatar editor.
final class AvatarEditor {
    enum Tool: String, CaseIterable {
        case pencil, fill, pick

        var title: String { self == .pencil ? "Pen" : self == .fill ? "Fill" : "Pick" }
        var icon: Icon { self == .pencil ? .pencil : self == .fill ? .fill : .pick }
        var label: String { self == .pencil ? "Pencil" : self == .fill ? "Flood fill" : "Pick color" }
    }

    /// A photo being framed. Its center and size are in the image's pixels.
    private struct Crop {
        let photo: Photo
        let texture: any MTLTexture
        let before: Artwork
        var center: CGPoint
        var side: CGFloat { min(photo.size.width, photo.size.height) / zoom }
        var zoom: CGFloat = 1

        mutating func clamp() {
            center.x = min(max(center.x, side / 2), photo.size.width - side / 2)
            center.y = min(max(center.y, side / 2), photo.size.height - side / 2)
        }
    }

    private static let history = 64
    private static let zooms: ClosedRange<Float> = 1...6
    private let name: String
    private let device: any MTLDevice
    private(set) var stored: String
    private var fallback: Artwork
    private var original: Artwork
    private(set) var art: Artwork
    private var undos: [Artwork] = []
    private var redos: [Artwork] = []
    private var ink = 0
    private var tool = Tool.pencil
    private var isMirrored = false
    private var cursor = 119
    private var stroke: Artwork?
    private var crop: Crop?
    private var tone = Pixelizer.Tone()
    private var isStale = false
    private var thumbs: [Artwork]
    private var textures: [String: (art: Artwork, texture: any MTLTexture)] = [:]
    /// Changes with every photo picked and every cancel, so a slow one can't replace what came after.
    private var ticket = 0
    var message: String? { didSet { if message != oldValue { resized() } } }
    var isSaving = false { didSet { settle() } }

    let easel = Easel()
    private let zoomer = UISlider(), light = UISlider(), contrast = UISlider()
    var views: [UIView] { [easel, zoomer, light, contrast] }
    var changed: () -> Void = {}
    /// The editor's height depends on its message and on whether it is framing a photo.
    var resized: () -> Void = {}
    var pick: () -> Void = {}
    var framed: () -> Void = {}
    var save: () -> Void = {}
    var close: () -> Void = {}

    init(name: String, drawing: AccountPage.Drawing, device: any MTLDevice) {
        (self.name, self.device, stored, fallback) = (name, device, drawing.stored, drawing.original)
        let art = Artwork(drawing.stored) ?? drawing.original
        (original, self.art) = (art, art)
        thumbs = Portrait.allCases.map { $0.draw(art.palette) }
        easel.began = { [weak self] in self?.began($0) }
        easel.moved = { [weak self] in self?.moved($0, from: $1) }
        easel.pinched = { [weak self] in
            guard let self, let crop else { return }
            zoomer.value = Float(crop.zoom * $0)
            reframe()
        }
        easel.ended = { [weak self] in self?.finishStroke() }
        for (slider, range, value, label) in [(zoomer, Self.zooms, 1, "Zoom"), (light, -40...40, Float(tone.light), "Light"), (contrast, 50...200, Float(tone.contrast), "Contrast")] {
            slider.minimumValue = range.lowerBound
            slider.maximumValue = range.upperBound
            slider.value = value
            #if os(iOS)
            slider.minimumTrackTintColor = .theme(\.active)
            slider.addAction(UIAction { [weak self] _ in self?.reframe() }, for: .valueChanged)
            #else
            slider.trackFillColor = .theme(\.active)
            slider.changed = { [weak self] in self?.reframe() }
            #endif
            slider.name(label)
            slider.isHidden = true
        }
    }

    // MARK: Drawing

    var isDirty: Bool { art != original }
    var isCropping: Bool { crop != nil }
    var canUndo: Bool { !undos.isEmpty && crop == nil && !isSaving }
    var canRedo: Bool { !redos.isEmpty && crop == nil && !isSaving }

    /// The member has read that the avatar changed elsewhere, so a reload may save over it.
    var isWarned = false

    /// Takes what the site has now, and keeps a drawing in progress with the avatar it started from.
    func rebase(_ drawing: AccountPage.Drawing) {
        let isDirty = isDirty || crop != nil
        guard !isDirty || isWarned || drawing.stored == stored else { return }
        isWarned = false
        (stored, fallback) = (drawing.stored, drawing.original)
        original = Artwork(stored) ?? fallback
        if !isDirty, crop == nil {
            restore(original)
            (undos, redos) = ([], [])
        }
        changed()
    }

    /// The unsaved drawing, without a photo that is still being framed.
    var draft: Artwork? { [crop?.before ?? art].first { $0 != original } }

    func saved(_ art: Artwork) {
        stored = art == fallback ? "" : art.code
        original = art
        (undos, redos) = ([], [])
    }

    func resume(_ draft: Artwork, replacing stored: String) {
        self.stored = stored
        commit { restore(draft) }
    }

    private func restore(_ art: Artwork) {
        let isOther = art.palette != self.art.palette
        self.art = art
        if isOther { paletteChanged() }
    }

    private func paletteChanged() {
        ink = min(ink, art.palette.colors.count - 1)
        thumbs = Portrait.allCases.map { $0.draw(art.palette) }
        resized()
    }

    private func commit(_ change: () -> Void) {
        let before = art
        change()
        remember(before)
    }

    private func remember(_ before: Artwork) {
        defer { changed() }
        guard before != art else { return }
        undos.append(before)
        if undos.count > Self.history { undos.removeFirst() }
        redos = []
    }

    func undo() { step(&undos, &redos) }
    func redo() { step(&redos, &undos) }

    private func step(_ from: inout [Artwork], _ to: inout [Artwork]) {
        guard crop == nil, stroke == nil, !isSaving, let art = from.popLast() else { return }
        to.append(self.art)
        restore(art)
        changed()
    }

    private func mark(_ i: Int) {
        guard tool != .pick else {
            ink = Int(art.cells[i])
            tool = .pencil
            return
        }
        for j in isMirrored ? [i, i ^ 15] : [i] {
            if tool == .fill { art.fill(from: j, with: UInt8(ink)) } else { art.cells[j] = UInt8(ink) }
        }
    }

    private func cell(_ point: CGPoint) -> Int {
        func index(_ v: CGFloat) -> Int { min(15, max(0, Int(v / easel.bounds.width * 16))) }
        return index(point.y) * 16 + index(point.x)
    }

    private var isLine = false

    private func began(_ point: CGPoint) {
        guard crop == nil else { return }
        stroke = art
        isLine = tool == .pencil
        cursor = cell(point)
        mark(cursor)
        changed()
    }

    private func moved(_ point: CGPoint, from last: CGPoint) {
        if crop != nil {
            crop!.center.x -= (point.x - last.x) / easel.bounds.width * crop!.side
            crop!.center.y -= (point.y - last.y) / easel.bounds.width * crop!.side
            crop!.clamp()
            isStale = true
            return changed()
        }
        guard stroke != nil, isLine, case let end = cell(point), end != cursor else { return }
        for i in Artwork.line(from: cursor, to: end) { mark(i) }
        cursor = end
        changed()
    }

    private func finishStroke() {
        guard let before = stroke else { return }
        stroke = nil
        remember(before)
    }

    // MARK: Photo

    nonisolated struct Photo: Sendable {
        struct Problem: Error { let message: String }

        let size: CGSize
        fileprivate let image: CGImage
        /// Smaller copies, so that every frame of a drag reads about as many pixels at any zoom.
        fileprivate let samples: [CGImage]

        /// Turns down what the site would, in its words.
        @concurrent static func read(_ data: Data) async throws(Problem) -> Photo {
            guard data.count <= 12 * 1024 * 1024 else { throw Problem(message: "Choose a file smaller than 12 MB.") }
            guard let (width, height) = Pixelizer.dimensions(data) else { throw Problem(message: "Choose a valid PNG or JPEG.") }
            guard max(width, height) <= 16384, width * height <= 25_000_000 else { throw Problem(message: "Choose a smaller photo, up to 25 megapixels.") }
            let long = max(width, height), short = min(width, height)
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: min(long, (long * 1536 + short - 1) / short)]
            guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).flatMap({ flat($0) })
            else { throw Problem(message: "Could not read that photo. Try a different PNG or JPEG.") }
            return Photo(size: CGSize(width: image.width, height: image.height), image: image, samples: [256, 512, 1024].compactMap { flat(image, short: $0) })
        }

        /// Decoded, over white like the site's canvas.
        private nonisolated static func flat(_ image: CGImage, short: Int = .max) -> CGImage? {
            let scale = min(1, CGFloat(short) / CGFloat(min(image.width, image.height)))
            let rect = CGRect(x: 0, y: 0, width: max(1, (CGFloat(image.width) * scale).rounded()), height: max(1, (CGFloat(image.height) * scale).rounded()))
            guard let c = CGContext(data: nil, width: Int(rect.width), height: Int(rect.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            c.setFillColor(gray: 1, alpha: 1)
            c.fill(rect)
            c.interpolationQuality = .high
            c.draw(image, in: rect)
            return c.makeImage()
        }

        func texture(_ device: any MTLDevice) -> (any MTLTexture)? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: image.width, height: image.height, mipmapped: false)
            guard let bytes = image.dataProvider?.data, let texture = device.makeTexture(descriptor: descriptor) else { return nil }
            texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0, withBytes: CFDataGetBytePtr(bytes), bytesPerRow: image.bytesPerRow)
            return texture
        }

        /// The framed square at the size the pixelizer reads.
        fileprivate func samples(_ frame: CGRect) -> [UInt8] {
            let side = Pixelizer.side, sample = samples.first { CGFloat($0.width) / size.width * frame.width >= 250 } ?? samples.last ?? image
            return [UInt8](unsafeUninitializedCapacity: side * side * 4) { buffer, count in
                count = side * side * 4
                let c = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                let scale = CGFloat(side) / frame.width
                c.setFillColor(gray: 1, alpha: 1)
                c.fill(CGRect(x: 0, y: 0, width: side, height: side))
                c.interpolationQuality = .high
                c.draw(sample, in: CGRect(x: -frame.minX * scale, y: CGFloat(side) - (size.height - frame.minY) * scale, width: size.width * scale, height: size.height * scale))
            }
        }
    }

    func reading() -> Int {
        ticket += 1
        message = "Reading photo…"
        return ticket
    }

    func open(_ photo: Result<Photo, Photo.Problem>, for ticket: Int) {
        guard ticket == self.ticket, !isSaving else { return }
        finishStroke()
        switch photo {
        case .success(let photo):
            guard let texture = photo.texture(device) else { return }
            let before = crop?.before ?? art
            crop = Crop(photo: photo, texture: texture, before: before, center: CGPoint(x: photo.size.width / 2, y: photo.size.height / 2))
            tone = Pixelizer.Tone()
            (zoomer.value, light.value, contrast.value) = (1, Float(tone.light), Float(tone.contrast))
            isStale = true
            message = nil
            settle()
            framed()
        case .failure(let problem):
            if crop != nil { finishCrop(false) }
            message = problem.message
            UIAccessibility.post(notification: .announcement, argument: problem.message)
        }
    }

    private func reframe() {
        guard crop != nil else { return }
        crop!.zoom = CGFloat(zoomer.value)
        crop!.clamp()
        (tone.light, tone.contrast) = (Double(light.value.rounded()), Double(contrast.value.rounded()))
        isStale = true
        changed()
    }

    /// Redraws the framed photo at most once a frame.
    func develop() {
        guard isStale else { return }
        isStale = false
        guard let crop else { return }
        let frame = CGRect(x: crop.center.x - crop.side / 2, y: crop.center.y - crop.side / 2, width: crop.side, height: crop.side)
        art = Pixelizer.draw(crop.photo.samples(frame), art.palette, tone)
    }

    /// Keeping the drawing is a single step to undo.
    private func finishCrop(_ accept: Bool) {
        guard let before = crop?.before else { return }
        if accept { develop() }
        isStale = false
        crop = nil
        if accept { remember(before) } else { restore(before) }
        settle()
    }

    private func settle() {
        easel.crops = crop != nil
        easel.isUserInteractionEnabled = !isSaving
        for slider in [zoomer, light, contrast] {
            slider.isHidden = crop == nil
            slider.isEnabled = !isSaving
        }
        resized()
    }

    // MARK: Actions

    /// What a save sends, or nil when nothing changed.
    func finished() -> Artwork? {
        ticket += 1
        finishStroke()
        finishCrop(true)
        return isDirty ? art : nil
    }

    func cancel() {
        ticket += 1
        finishStroke()
        finishCrop(false)
        restore(original)
        (undos, redos) = ([], [])
        message = nil
        close()
    }

    func tap(_ id: String) {
        guard !isSaving else { return }
        finishStroke()
        let parts = id.split(separator: ".")
        guard parts.count > 1 else { return }
        let n = parts.count > 2 ? Int(parts[2]) ?? 0 : 0
        switch parts[1] {
        case "tool": tool = Tool(rawValue: String(parts[2])) ?? tool
        case "mirror": isMirrored.toggle()
        case "undo": undo()
        case "redo": redo()
        case "clear": commit { art.cells = [UInt8](repeating: UInt8(ink), count: 256) }
        case "palette":
            let next = Artwork.Palette.allCases[n], before = art
            guard next != art.palette else { return }
            ink = Int(art.palette.map(to: next)[ink])
            art.convert(to: next)
            paletteChanged()
            if crop == nil { remember(before) } else { isStale = true }
        case "ink":
            guard crop == nil else { return }
            ink = n
            if tool == .pick { tool = .pencil }
        case "create":
            let before = art
            while art == before { art = Portrait.allCases[n].draw(art.palette) }
            thumbs[n] = art
            remember(before)
        case "import": pick()
        case "dither":
            tone.dithers.toggle()
            isStale = true
        case "default": commit { restore(fallback) }
        case "cancel": cancel()
        case "discard": finishCrop(false)
        case "use": finishCrop(true)
        case "save": save()
        case "paint": commit { mark(cursor) }
        case "move":
            let (dx, dy) = [(1, 0), (-1, 0), (0, -1), (0, 1)][n]
            cursor = min(15, max(0, cursor % 16 + dx)) + 16 * min(15, max(0, cursor / 16 + dy))
        default: break
        }
        changed()
    }

    /// VoiceOver paints one square at a time, as the site's arrow keys do.
    func menu(for id: String) -> Menu? {
        guard id == "art.canvas", crop == nil, UIAccessibility.isVoiceOverRunning else { return nil }
        return Menu(items: [.tap("art.paint", title: tool == .pick ? "Pick This Color" : tool == .fill ? "Fill" : "Paint", symbol: "paintbrush"), .tap("art.move.0", title: "Move Right", symbol: "arrow.right"),
                            .tap("art.move.1", title: "Move Left", symbol: "arrow.left"), .tap("art.move.2", title: "Move Up", symbol: "arrow.up"), .tap("art.move.3", title: "Move Down", symbol: "arrow.down")])
    }

    // MARK: Layout

    private struct Frames {
        struct Button {
            let id, title: String
            var rect: CGRect
        }

        var box = CGRect.zero, canvas = CGRect.zero, preview = CGRect.zero, small = CGRect.zero, importer = CGRect.zero, dither = CGRect.zero, actions = CGRect.zero
        var tools: [Button] = [], history: [Button] = [], palettes: [Button] = [], creatures: [Button] = [], controls: [Button] = []
        var inks: [CGRect] = [], lines: [CGRect] = [], sliders: [(view: UISlider, title: String, rect: CGRect)] = []
        var generate: CGFloat = 0, hint: CGFloat = 0
        var name = ""
        var text = Ink()
    }

    private var frames = Frames()
    /// Text and controls grow with Dynamic Type for as long as the site's rows still fit.
    private var k: CGFloat = 1
    var height: CGFloat { frames.box.maxY + 3 }

    func layout(x: CGFloat, width: CGFloat, zoom: Zoom) {
        var f = Frames()
        let outer = min(max(368, 368 * zoom.icon(1)), width), left = x + ((width - outer) / 2).rounded()
        k = max(0.9, min(zoom.icon(1), (outer - 22) / 272))
        let k = k, mono = 12 * k, line = 12 * 1.2 * k + 16
        let side = (min(outer - 26, 288 * k) / 16).rounded(.down) * 16, start = left + ((outer - side) / 2).rounded()
        func wide(_ title: String) -> CGFloat { Fonts.width(title, .monoMedium, mono) }
        var y: CGFloat = 13

        if crop == nil {
            let titles = Tool.allCases.map { ("art.tool." + $0.rawValue, $0.title) } + [("art.mirror", "Mirror")], widths = titles.map { 12 + 15 * k + wide($0.1) }
            let gap = (side - widths.reduce(0, +)) / 3
            var at = start
            for (n, (id, title)) in titles.enumerated() {
                f.tools.append(.init(id: id, title: title, rect: CGRect(x: at, y: y, width: widths[n], height: line)))
                at += widths[n] + gap
            }
            y += line
            f.lines.append(CGRect(x: start, y: y, width: side, height: 1))
            y += 11
        } else {
            y += 6
            f.text.texts.append(StoryRow.Text(string: "Drag to frame your photo", x: start, baseline: y + 15.5 * k, role: .bold, size: 14 * k, tone: .ink))
            y += 21 * k + 10
        }
        f.canvas = CGRect(x: start, y: y.rounded(), width: side, height: side)
        y = f.canvas.maxY + 4
        if crop == nil {
            let undo = 8 + wide("↶ Undo"), redo = 8 + wide("↷ Redo"), clear = 8 + wide("Clear")
            f.history = [.init(id: "art.undo", title: "↶ Undo", rect: CGRect(x: start, y: y, width: undo, height: line)), .init(id: "art.redo", title: "↷ Redo", rect: CGRect(x: start + undo + 6, y: y, width: redo, height: line)),
                         .init(id: "art.clear", title: "Clear", rect: CGRect(x: start + side - clear, y: y, width: clear, height: line))]
            y += line
        } else {
            slider(zoomer, "Zoom", &f, x: start, y: &y, width: side)
        }
        y += 6
        let preview = (crop == nil ? 36 : 80) * k, small = 30 * k, row = max(38 * k, preview)
        f.preview = CGRect(x: start, y: y + (row - preview) / 2, width: preview, height: preview)
        f.small = CGRect(x: start + side - small, y: y + (row - small) / 2, width: small, height: small)
        f.name = Fonts.fit(name, .semibold, 14 * k, in: f.small.minX - f.preview.maxX - 24)
        y += row + 4
        var at = start
        for (n, title) in ["C64", "ZX Spectrum"].enumerated() {
            let w = 24 + wide(title)
            f.palettes.append(.init(id: "art.palette.\(n)", title: title, rect: CGRect(x: at, y: y, width: w, height: line)))
            at += w + 6
        }
        y += line
        f.lines.append(CGRect(x: start, y: y, width: side, height: 1))
        y += 11
        let swatch = (side - 35) / 8
        for n in art.palette.colors.indices { f.inks.append(CGRect(x: start + CGFloat(n % 8) * (swatch + 5), y: y + CGFloat(n / 8) * (swatch + 5), width: swatch, height: swatch)) }
        y += swatch * 2 + 5
        if crop == nil {
            y += 16
            f.generate = y + 10.5 * k
            f.hint = start + 10 + Fonts.width("Generate", .bold, 14 * k)
            y += 21 * k + 6
            let cell = (side - 16) / 5
            for (n, creature) in Portrait.allCases.enumerated() {
                f.creatures.append(.init(id: "art.create.\(n)", title: creature.rawValue, rect: CGRect(x: start + CGFloat(n) * (cell + 4), y: y, width: cell, height: 10 + (38 + 5 + 14.5) * k)))
            }
            y += 22 + 57.5 * k
            f.importer = CGRect(x: start, y: y, width: side, height: 14.4 * k + 22)
            y = f.importer.maxY + 6
            var flow = Flow(Zoom(text: k))
            flow.y = y
            flow.line([Markdown.Span(text: "PNG or JPG · 12 MB max. Photos stay on this device.")], x: start, width: side, tone: .muted, size: 12, leading: 18)
            f.text.texts += flow.ink.texts
            y = flow.y
        } else {
            y += 6
            slider(light, "Light", &f, x: start, y: &y, width: side)
            slider(contrast, "Contrast", &f, x: start, y: &y, width: side)
            f.dither = CGRect(x: start, y: y, width: 28 + 10 + Fonts.width("Dither", .medium, 13 * k), height: 36 * k)
            y += 36 * k
        }
        y += 12
        if let message {
            var flow = Flow(Zoom(text: k))
            flow.y = y
            flow.line([Markdown.Span(text: message)], x: left + 19, width: outer - 38, tone: .voted, size: 14, leading: 21)
            f.text.texts += flow.ink.texts
            f.text.plain = message
            y = flow.y + 12
        }
        let submit = 14.4 * k + 20, top = y
        let (first, second) = crop == nil ? (("art.default", "Restore default"), ("art.cancel", "Cancel")) : (("art.discard", "Cancel crop"), ("art.use", "Edit pixels"))
        let last = 16 + wide("Save avatar"), middle = 8 + wide(second.1), right = left + outer - 11, center = y + 11 + submit / 2
        f.controls = [.init(id: first.0, title: first.1, rect: CGRect(x: left + 11, y: center - line / 2, width: 4 + wide(first.1), height: line)),
                      .init(id: second.0, title: second.1, rect: CGRect(x: right - last - 5 - middle, y: center - line / 2, width: middle, height: line)),
                      .init(id: "art.save", title: "Save avatar", rect: CGRect(x: right - last, y: center - submit / 2, width: last, height: submit))]
        y += submit + 21
        f.box = CGRect(x: left, y: 0, width: outer, height: y + 1)
        f.actions = CGRect(x: left + 1, y: top, width: outer - 2, height: y - top)
        frames = f
    }

    private func slider(_ view: UISlider, _ title: String, _ f: inout Frames, x: CGFloat, y: inout CGFloat, width: CGFloat) {
        let label = Fonts.width(title, .medium, 13 * k) + 10
        f.sliders.append((view, title, CGRect(x: x + label, y: y + 2, width: width - label, height: 32)))
        f.text.texts.append(StoryRow.Text(string: title, x: x, baseline: y + 18 + 4.6 * k, role: .medium, size: 13 * k, tone: .ink))
        y += 36
    }

    /// Moves the views that take touches over what is drawn.
    func place(y: CGFloat) {
        func set(_ view: UIView, _ frame: CGRect) { if view.frame != frame { view.frame = frame } }
        set(easel, frames.canvas.offsetBy(dx: 0, dy: y))
        for (view, _, rect) in frames.sliders { set(view, rect.offsetBy(dx: 0, dy: y)) }
    }

    // MARK: Painting

    private func texture(_ slot: String, _ art: Artwork) -> (any MTLTexture)? {
        if let ready = textures[slot], ready.art == art { return ready.texture }
        let side = Avatar.side, descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
        // A new texture each time, as the last frames may still be reading the old one.
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0, withBytes: art.avatar.pixels, bytesPerRow: side * 4)
        textures[slot] = (art, texture)
        return texture
    }

    private func round(_ slot: String, _ art: Artwork, _ rect: CGRect, _ pen: Pen) {
        guard let texture = texture(slot, art) else { return }
        pen.ctx.addIconSprite(rect, texture: texture, nearestSampling: true, layer: pen.layer)
        ring(rect.insetBy(dx: -0.5, dy: -0.5), radius: rect.width / 2, pen.theme.paper, 1, pen, .cards)
    }

    /// Covers a square outside its circle.
    private func ring(_ rect: CGRect, radius: CGFloat, _ color: Color, _ opacity: Float, _ pen: Pen, _ layer: RenderLayer) {
        let reach = radius * 0.5
        pen.ctx.addRect(CGRect(x: rect.midX - radius - reach, y: rect.midY - radius - reach, width: (radius + reach) * 2, height: (radius + reach) * 2), radiusPt: Float(radius + reach),
                        fill: .zero, border: color, borderWidthPt: Float(reach), opacity: opacity, clipPt: rect, layer: layer)
    }

    private func button(_ button: Frames.Button, _ pen: Pen, dy: CGFloat, label: String, icon: Icon? = nil, inset: CGFloat = 4, isPressed: Bool? = nil, isEnabled: Bool = true) {
        var pen = pen
        let theme = pen.theme, rect = button.rect.offsetBy(dx: 0, dy: dy), color = isPressed == true ? theme.ink : theme.active
        if isPressed == true {
            pen.fill(rect, theme.highlight)
            pen.fill(CGRect(x: rect.minX, y: rect.maxY - 3, width: rect.width, height: 3), Theme.sun)
        }
        if !isEnabled { pen.alpha *= 0.45 }
        var x = rect.minX + inset
        if let icon {
            pen.icon(icon, 15 * k, at: CGPoint(x: x + 7.5 * k, y: rect.midY), color)
            x += 15 * k + 4
        }
        pen.text(button.title, x: x, middle: rect.midY, .monoMedium, 12 * k, color)
        pen.hit(button.id, rect.insetBy(dx: 0, dy: -5), role: isPressed == nil ? .button : .toggle, label: label, z: 2, isInteractive: isEnabled, radius: 0, isSelected: isPressed ?? false)
    }

    func draw(_ pen: Pen, y: CGFloat) {
        let theme = pen.theme, f = frames, colors = art.palette.colors, names = art.palette.names, box = f.box.offsetBy(dx: 0, dy: y)
        guard box.maxY > -pen.margin, box.minY < pen.ctx.viewportPt.height + pen.margin else { return }
        func move(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: 0, dy: y) }
        pen.fill(box.offsetBy(dx: 3, dy: 3), theme.line)
        pen.fill(box, theme.border)
        pen.fill(box.insetBy(dx: 1, dy: 1), theme.paper)
        pen.fill(move(f.actions), theme.tint)
        pen.fill(CGRect(x: f.actions.minX, y: y + f.actions.minY, width: f.actions.width, height: 1), theme.line)
        for line in f.lines { pen.fill(move(line), theme.line) }
        pen.ink(f.text, dy: y)
        if let message { pen.hit("art.message", CGRect(x: box.minX, y: y + f.actions.minY - 40, width: box.width, height: 40), role: .staticText, label: message, isInteractive: false) }

        for (n, tool) in Tool.allCases.enumerated() where n < f.tools.count { button(f.tools[n], pen, dy: y, label: tool.label, icon: tool.icon, isPressed: tool == self.tool) }
        if let mirror = f.tools.last { button(mirror, pen, dy: y, label: "Mirror strokes", icon: .mirror, isPressed: isMirrored) }
        for (n, item) in f.history.enumerated() { button(item, pen, dy: y, label: ["Undo", "Redo", "Clear"][n], isEnabled: [canUndo, canRedo, true][n]) }
        for (n, item) in f.palettes.enumerated() { button(item, pen, dy: y, label: item.title + " palette", inset: 12, isPressed: Artwork.Palette.allCases[n] == art.palette) }

        drawCanvas(pen, move(f.canvas), names)
        round("preview", art, move(f.preview), pen)
        round("preview", art, move(f.small), pen)
        pen.text(f.name, x: f.preview.maxX + 12, middle: y + f.preview.midY, .semibold, 14 * k, theme.ink)
        pen.hit("art.preview", move(f.preview.union(f.small)), role: .image, label: "Avatar preview", isInteractive: false)

        for (n, rect) in f.inks.enumerated() where n < colors.count {
            let rect = move(rect), isSelected = n == ink && crop == nil
            pen.ctx.addRect(rect.insetBy(dx: -1, dy: -1), fill: Color(0x19163c), opacity: 0.13 * pen.alpha)
            if isSelected {
                pen.fill(rect, theme.ink)
                pen.fill(rect.insetBy(dx: 2, dy: 2), Color(0xffffff))
                pen.fill(rect.insetBy(dx: 4, dy: 4), Color(0x111111))
                pen.fill(rect.insetBy(dx: 5, dy: 5), Color(colors[n]))
            } else {
                pen.fill(rect, Color(colors[n]))
            }
            pen.hit("art.ink.\(n)", rect.insetBy(dx: -2.5, dy: -2.5), label: names[n], z: 2, isInteractive: crop == nil, highlights: false, isSelected: isSelected)
        }

        if crop == nil { drawSources(pen, y) } else {
            let row = move(f.dither), box = CGRect(x: row.minX, y: row.midY - 9, width: 18, height: 18)
            pen.fill(box, tone.dithers ? theme.active : theme.border)
            if tone.dithers { pen.icon(.check, 14, at: CGPoint(x: box.midX, y: box.midY), theme.paper) } else { pen.fill(box.insetBy(dx: 1, dy: 1), theme.paper) }
            pen.text("Dither", x: box.maxX + 10, middle: row.midY, .medium, 13 * k, theme.ink)
            pen.hit("art.dither", row.insetBy(dx: -6, dy: 0), role: .toggle, label: "Dither", value: tone.dithers ? "on" : "off", z: 2, radius: 4)
        }

        for item in f.controls.dropLast() { button(item, pen, dy: y, label: item.title, inset: item.id == "art.default" || item.id == "art.discard" ? 0 : 4, isEnabled: !isSaving) }
        guard let submit = f.controls.last else { return }
        var ready = pen
        let rect = move(submit.rect), isEnabled = isDirty && !isSaving
        ready.alpha *= isEnabled ? 1 : 0.45
        ready.fill(CGRect(x: rect.maxX, y: rect.minY + 2, width: 2, height: rect.height), theme.ink)
        ready.fill(CGRect(x: rect.minX + 2, y: rect.maxY, width: rect.width - 2, height: 2), theme.ink)
        ready.fill(rect, theme.active)
        ready.text(submit.title, x: rect.minX + 8, middle: rect.midY, .monoMedium, 12 * k, theme.paper)
        ready.hit(submit.id, rect.insetBy(dx: 0, dy: -4), label: submit.title, value: isEnabled ? nil : "dimmed", z: 2, isInteractive: isEnabled, radius: 0, tint: theme.paper)
    }

    private func drawCanvas(_ pen: Pen, _ rect: CGRect, _ names: [String]) {
        let ctx = pen.ctx
        pen.fill(rect.insetBy(dx: -1, dy: -1), pen.theme.border)
        if let crop {
            let scale = rect.width / crop.side
            pen.fill(rect, Color(0xffffff))
            ctx.addIconSprite(CGRect(x: rect.minX - (crop.center.x - crop.side / 2) * scale, y: rect.minY - (crop.center.y - crop.side / 2) * scale, width: crop.photo.size.width * scale, height: crop.photo.size.height * scale),
                              texture: crop.texture, clipPt: rect, layer: pen.layer)
        } else if let texture = texture("canvas", art) {
            ctx.addIconSprite(rect, texture: texture, nearestSampling: true, layer: pen.layer)
            let step = rect.width / 16, line = Color(0x88879c)
            for i in 1..<16 {
                let at = CGFloat(i) * step - 0.5
                ctx.addRect(CGRect(x: rect.minX, y: rect.minY + at, width: rect.width, height: 1), fill: line, opacity: 0.4, layer: .cards)
                ctx.addRect(CGRect(x: rect.minX + at, y: rect.minY, width: 1, height: rect.height), fill: line, opacity: 0.4, layer: .cards)
            }
        }
        ring(rect, radius: rect.width / 2, Color(0x141032), 0.62, pen, .cardOverlays)
        if crop != nil { return pen.hit("art.canvas", rect, role: .image, label: "Drag to frame your photo", highlights: false) }
        if UIAccessibility.isVoiceOverRunning {
            let step = rect.width / 16, cell = CGRect(x: rect.minX + CGFloat(cursor % 16) * step, y: rect.minY + CGFloat(cursor / 16) * step, width: step, height: step)
            for (inset, color) in [(CGFloat(0), Color(0x000000)), (1.5, Color(0xffffff))] {
                ctx.addRect(cell.insetBy(dx: inset, dy: inset), fill: .zero, border: color, borderWidthPt: 1.5, layer: .cardOverlays)
            }
        }
        pen.hit("art.canvas", rect, role: .image, label: "16 by 16 drawing", value: "Row \(cursor / 16 + 1), column \(cursor % 16 + 1), \(names[Int(art.cells[cursor])])", highlights: false)
    }

    private func drawSources(_ pen: Pen, _ y: CGFloat) {
        let theme = pen.theme, f = frames, x = f.canvas.minX
        pen.text("Generate", x: x, middle: y + f.generate, .bold, 14 * k, theme.ink)
        pen.text("Tap again to reroll", x: f.hint, middle: y + f.generate, .regular, 12 * k, theme.muted)
        for (n, item) in f.creatures.enumerated() {
            let rect = item.rect.offsetBy(dx: 0, dy: y), side = 38 * k, w = pen.ctx.atlas.measureWidth(text: item.title, role: .medium, sizePt: 12 * k)
            round("thumb.\(n)", thumbs[n], CGRect(x: rect.midX - side / 2, y: rect.minY + 5, width: side, height: side), pen)
            pen.text(item.title, x: rect.midX - w / 2, middle: rect.minY + 10 + side + 7.25 * k, .medium, 12 * k, theme.active)
            pen.hit(item.id, rect, label: "Generate " + item.title.lowercased(), z: 2, radius: 0)
        }
        let rect = f.importer.offsetBy(dx: 0, dy: y), title = "Import a photo", dash: CGFloat = 3
        var at: CGFloat = 0
        while at < rect.width {
            for edge in [rect.minY, rect.maxY - 1] { pen.fill(CGRect(x: rect.minX + at, y: edge, width: min(dash, rect.width - at), height: 1), theme.active) }
            at += dash * 2
        }
        at = 0
        while at < rect.height {
            for edge in [rect.minX, rect.maxX - 1] { pen.fill(CGRect(x: edge, y: rect.minY + at, width: 1, height: min(dash, rect.height - at)), theme.active) }
            at += dash * 2
        }
        pen.centered(title, x: rect.midX, middle: rect.midY, 12 * k, theme.active)
        pen.hit("art.import", rect, label: title, z: 2, radius: 0)
    }
}

#if os(iOS)
/// Takes the touches over the drawing before the page can scroll or swipe back with them.
final class Easel: UIView {
    var began: (CGPoint) -> Void = { _ in }
    var moved: (CGPoint, CGPoint) -> Void = { _, _ in }
    /// How much two fingers have spread since the last call.
    var pinched: (CGFloat) -> Void = { _ in }
    var ended: () -> Void = {}
    var crops = false

    init() {
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        addGestureRecognizer(Brush(target: nil, action: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    private final class Brush: UIGestureRecognizer {
        private var fingers: [UITouch] = []
        private var easel: Easel? { view as? Easel }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let easel else { return }
            if fingers.isEmpty, let scroll = easel.superview as? UIScrollView, scroll.isDragging || scroll.isDecelerating { return state = .failed }
            for touch in touches {
                guard fingers.count < (easel.crops ? 2 : 1) else {
                    ignore(touch, for: event)
                    continue
                }
                fingers.append(touch)
                if fingers.count == 1 {
                    state = .began
                    easel.began(touch.location(in: easel))
                }
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let easel, let first = fingers.first else { return }
            state = .changed
            if fingers.count == 2 {
                func spread(_ point: (UITouch) -> CGPoint) -> CGFloat { hypot(point(fingers[0]).x - point(fingers[1]).x, point(fingers[0]).y - point(fingers[1]).y) }
                func middle(_ point: (UITouch) -> CGPoint) -> CGPoint { CGPoint(x: (point(fingers[0]).x + point(fingers[1]).x) / 2, y: (point(fingers[0]).y + point(fingers[1]).y) / 2) }
                let now = { (touch: UITouch) in touch.location(in: easel) }, before = { (touch: UITouch) in touches.contains(touch) ? touch.previousLocation(in: easel) : touch.location(in: easel) }
                easel.moved(middle(now), middle(before))
                easel.pinched(spread(now) / max(1, spread(before)))
            } else if touches.contains(first) {
                var last = first.previousLocation(in: easel)
                for touch in event.coalescedTouches(for: first) ?? [first] {
                    let point = touch.preciseLocation(in: easel)
                    easel.moved(point, last)
                    last = point
                }
            }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches, .ended) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches, .cancelled) }

        private func lift(_ touches: Set<UITouch>, _ end: State) {
            fingers.removeAll { touches.contains($0) }
            if fingers.isEmpty { state = end }
        }

        override func reset() {
            super.reset()
            fingers = []
            easel?.ended()
        }
    }
}
#endif
