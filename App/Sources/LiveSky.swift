import Foundation
import JavaScriptCore
import MZCore

/// The site draws its banner with two scripts, from the clock and the calendar. This runs them without a browser.
nonisolated enum LiveSky {
    struct Frame: Codable, Equatable, Sendable {
        let width, height: Int
        let pixels: Data
        let hat: String?
    }

    private struct Source: Codable {
        var paths: [String] = []
        var scripts: [String] = []
        var hat: String?
    }

    private static let folder = URL.cachesDirectory.appending(path: "sky", directoryHint: .isDirectory)

    static func cached() -> Frame? { read("frame") }

    @concurrent static func draw(html: Data?, width: CGFloat, height: CGFloat, wordmark: CGRect) async -> Frame? {
        var source: Source = read("source") ?? Source()
        if let html, let page = String(data: html, encoding: .utf8), let fresh = try? await update(source, page) {
            source = fresh
            write(source, "source")
        }
        guard let frame = run(source, width: width, height: height, wordmark: wordmark) else { return nil }
        if frame != cached() { write(frame, "frame") }
        return frame
    }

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

    private static func run(_ source: Source, width: CGFloat, height: CGFloat, wordmark: CGRect) -> Frame? {
        guard !source.scripts.isEmpty, let js = JSContext() else { return nil }
        func box(_ r: CGRect) -> String {
            "({left:\(r.minX),top:\(r.minY),right:\(r.maxX),bottom:\(r.maxY),width:\(r.width),height:\(r.height)})"
        }
        js.evaluateScript("""
        var frame, christmas = false, window = this;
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
        for script in source.scripts { js.evaluateScript(script) }
        guard js.exception == nil, let frame = js.evaluateScript("frame"), frame.isObject,
              let data = frame.forProperty("data"), let bytes = JSObjectGetTypedArrayBytesPtr(js.jsGlobalContextRef, data.jsValueRef, nil) else { return nil }
        let w = Int(frame.forProperty("width").toInt32()), h = Int(frame.forProperty("height").toInt32())
        guard w > 0, h > 0, JSObjectGetTypedArrayByteLength(js.jsGlobalContextRef, data.jsValueRef, nil) == w * h * 4 else { return nil }
        let isChristmas = js.evaluateScript("christmas").toBool()
        return Frame(width: w, height: h, pixels: Data(bytes: bytes, count: w * h * 4), hat: isChristmas ? source.hat : nil)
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
