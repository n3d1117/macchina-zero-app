public struct ThreadStream: ~Copyable {
    public private(set) var header: ThreadHeader?
    private var buffer: [UInt8] = []
    private var parser: PageParser?
    private var pending: Int?
    private var searched = 0
    private var depth = 0
    private var finished = false

    public init() {}

    public mutating func feed(_ chunk: some Sequence<UInt8>) throws(ParseError) -> [Comment] {
        buffer.append(contentsOf: chunk)
        guard !finished else { return [] }
        guard !buffer.isEmpty else { return [] }
        let bytes = buffer
        let result = bytes.withUnsafeBufferPointer { b -> Result<[Comment], ParseError> in
            do throws(ParseError) { return .success(try advance(b)) } catch { return .failure(error) }
        }
        return try result.get()
    }

    public func viewer() throws(ParseError) -> Viewer { try MZParser.viewer(buffer) }

    public func finish() throws(ParseError) {
        if !finished { throw MZParser.rules(buffer).map(ParseError.rules) ?? .missing("end of comments", offset: buffer.count) }
    }

    private mutating func advance(_ bytes: UnsafeBufferPointer<UInt8>) throws(ParseError) -> [Comment] {
        var p = parser ?? PageParser(bytes)
        parser = nil
        defer { parser = p }
        p.rebase(bytes, at: 0)
        if header == nil {
            let marker: StaticString = "<section class=\"comments\""
            guard let list = p.s.find(marker, from: searched) else {
                searched = max(0, bytes.count - marker.utf8CodeUnitCount)
                return []
            }
            header = try p.threadHeader()
            searched = list
        }
        var done: [Comment] = []
        let start = PageParser.commentStart
        while true {
            let edge = p.nextEdge(from: searched)
            if let next = edge.comment {
                if let from = pending {
                    done.append(try p.comment(from, next, depth: depth))
                    depth = p.nextDepth(after: p.s.pos, next, depth)
                }
                pending = next
                searched = next + start.utf8CodeUnitCount
            } else if let end = edge.close {
                if let from = pending { done.append(try p.comment(from, end, depth: depth)) }
                finished = true
                return done
            } else {
                searched = max(searched, bytes.count - start.utf8CodeUnitCount)
                return done
            }
        }
    }
}
