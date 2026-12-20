import Foundation
import JavaScriptCore
import MZCore

/// The site draws its banner with two scripts, from the clock and the calendar. This runs them without a browser.
nonisolated enum LiveSky {
    struct Frame: Codable, Equatable, Sendable {
        let width, height: Int
        let pixels: Data
        let hat: String?
        let backdrop: UInt32
    }

    /// The sky, and the same sky without a sun or moon that sits too high, drawn at the same moment.
    struct Pair: Codable, Equatable, Sendable {
        let sky: Frame
        let bare: Frame?
    }

    /// Rows of dither above the drawing that dissolve its top edge into the plain sky under the status bar.
    static let fade = 10

    private struct Source: Codable {
        var paths: [String] = []
        var scripts: [String] = []
        var hat: String?
    }

    private static let folder = URL.cachesDirectory.appending(path: "sky", directoryHint: .isDirectory)

    static func cached() -> Pair? { read("pair") }

    /// The bare sky leaves out a sun or moon whose top would sit within `bodyClearance` points of the top.
    @concurrent static func draw(html: Data?, width: CGFloat, height: CGFloat, bodyClearance: CGFloat, wordmark: CGRect) async -> Pair? {
        var source: Source = read("source") ?? Source()
        if let html, let page = String(data: html, encoding: .utf8), let fresh = try? await update(source, page) {
            source = fresh
            write(source, "source")
        }
        let now = Date.now
        guard let sky = run(source, width: width, height: height, clearance: 0, now: now, wordmark: wordmark).map(feather) else { return nil }
        let bare = run(source, width: width, height: height, clearance: bodyClearance / height, now: now, wordmark: wordmark).map(feather)
        let pair = Pair(sky: sky, bare: bare == sky ? nil : bare)
        if pair != cached() { write(pair, "pair") }
        return pair
    }

    /// Stars dot the top row, so its most common color is the sky. A median of five skips them when extending the row upward.
    private static func feather(_ frame: Frame) -> Frame {
        let w = frame.width, top = Array(frame.pixels.prefix(w * 4))
        let color = (0..<w).map { x in top[x * 4..<x * 4 + 3].reduce(0) { $0 << 8 | UInt32($1) } }
        var counts: [UInt32: Int] = [:]
        for c in color { counts[c, default: 0] += 1 }
        let backdrop = counts.max { $0.value < $1.value }!.key
        let smooth = (0..<w).map { x in
            let near = (max(0, x - 2)...min(w - 1, x + 2)).map { color[$0] }.sorted { brightness($0) < brightness($1) }
            return near[near.count / 2]
        }
        var pixels = Data(capacity: (frame.height + fade) * w * 4)
        for y in 0..<fade {
            for x in 0..<w {
                let c = covered(x, y, rows: fade, phase: 0) ? backdrop : smooth[x]
                pixels.append(contentsOf: [UInt8(c >> 16 & 255), UInt8(c >> 8 & 255), UInt8(c & 255), 255])
            }
        }
        pixels.append(frame.pixels)
        return Frame(width: w, height: frame.height + fade, pixels: pixels, hat: frame.hat, backdrop: backdrop)
    }

    /// A fade of `rows` as a mask in the sky color, to dissolve the drawing's top as the banner shrinks.
    /// `phase` is the row it starts on, so the pattern stays put on the drawing's grid as the fade moves down.
    static func veil(width: Int, rows: Int, phase: Int, color: UInt32) -> Data {
        var pixels = Data(capacity: rows * width * 4)
        for y in 0..<rows {
            for x in 0..<width {
                pixels.append(contentsOf: [UInt8(color >> 16 & 255), UInt8(color >> 8 & 255), UInt8(color & 255), covered(x, y, rows: rows, phase: phase) ? 255 : 0])
            }
        }
        return pixels
    }

    private static func covered(_ x: Int, _ y: Int, rows: Int, phase: Int) -> Bool {
        let bayer = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
        return Double(y + 1) / Double(rows + 1) <= (Double(bayer[((y + phase) & 3) * 4 + (x & 3)]) + 0.5) / 16
    }

    private static func brightness(_ c: UInt32) -> UInt32 { (c >> 16 & 255) + (c >> 8 & 255) + (c & 255) }

    /// Script paths carry a version, so an unchanged path never needs a download.
    private static func update(_ old: Source, _ page: String) async throws -> Source {
        let paths = page.matches(of: #/<script src="(/static/(?:landscape|sky)\.js[^"]*)"/#).map { String($0.1) }
        guard !paths.isEmpty else { return old }
        var new = Source(paths: paths, scripts: old.scripts)
        new.hat = page.firstMatch(of: #/(?s)<svg class="hat".*?</svg>/#).map { String($0.0) }
        guard paths != old.paths else { return new }
        new.scripts = []
        for path in paths { new.scripts.append(String(decoding: try await MZClient().load(path), as: UTF8.self)) }
        return new
    }

    private static func run(_ source: Source, width: CGFloat, height: CGFloat, clearance: CGFloat, now: Date, wordmark: CGRect) -> Frame? {
        guard !source.scripts.isEmpty, let js = JSContext() else { return nil }
        func box(_ r: CGRect) -> String {
            "({left:\(r.minX),top:\(r.minY),right:\(r.maxX),bottom:\(r.maxY),width:\(r.width),height:\(r.height)})"
        }
        js.evaluateScript("""
        var frame, christmas = false, window = this;
        const RealDate = Date, now = \(Int64(now.timeIntervalSince1970 * 1000));
        Date = class extends RealDate { constructor(...a) { super(...(a.length ? a : [now])) } static now() { return now } };
        function body(o, extra, rows) { return o.y - o.radius + extra < \(clearance) * rows ? Object.assign({}, o, {radius: -1, brightness: 0}) : o }
        const mast = {
          getBoundingClientRect: () => \(box(CGRect(x: 0, y: 0, width: width, height: height))),
          querySelector: () => ({getBoundingClientRect: () => \(box(wordmark))}),
          classList: {toggle(name, on) { if (name === 'christmas') christmas = on }}
        };
        const canvas = {width: 520, height: 52, parentElement: mast, getContext: () => context};
        const context = {
          canvas,
          createImageData: (width, height) => ({width, height, data: new Uint8ClampedArray(width * height * 4)}),
          putImageData(image) { frame = image }
        };
        const document = {hidden: false, documentElement: {}, querySelector: () => canvas, addEventListener() {}};
        const localStorage = {getItem: () => null, setItem() {}};
        const matchMedia = () => ({matches: true, addEventListener() {}});
        window.matchMedia = matchMedia;
        window.addEventListener = () => {};
        function setTimeout() { return 0 }
        function clearTimeout() {}
        class MutationObserver {
          constructor(run) { this.run = run }
          observe() { this.run() }
          disconnect() {}
        }
        """)
        for script in source.scripts {
            js.evaluateScript(script.replacingOccurrences(of: "= orbit(clock, left, right, extra);", with: "= body(orbit(clock, left, right, extra), extra, height);"))
        }
        guard js.exception == nil, let frame = js.evaluateScript("frame"), frame.isObject,
              let data = frame.forProperty("data"), let bytes = JSObjectGetTypedArrayBytesPtr(js.jsGlobalContextRef, data.jsValueRef, nil) else { return nil }
        let w = Int(frame.forProperty("width").toInt32()), h = Int(frame.forProperty("height").toInt32())
        guard w > 0, h > 0, JSObjectGetTypedArrayByteLength(js.jsGlobalContextRef, data.jsValueRef, nil) == w * h * 4 else { return nil }
        let isChristmas = js.evaluateScript("christmas").toBool()
        return Frame(width: w, height: h, pixels: Data(bytes: bytes, count: w * h * 4), hat: isChristmas ? source.hat : nil, backdrop: 0)
    }

    private static func read<T: Decodable>(_ name: String) -> T? {
        (try? Data(contentsOf: folder.appending(path: name))).flatMap { try? PropertyListDecoder().decode(T.self, from: $0) }
    }

    private static func write(_ value: some Encodable, _ name: String) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? encoder.encode(value).write(to: folder.appending(path: name), options: .atomic)
    }
}
