import Darwin
import simd

/// The server escapes `<` and quotes in user text, so anchors can't be faked.
struct Scanner {
    let base: UnsafePointer<UInt8>
    var pos: Int
    let end: Int

    @inline(__always)
    subscript(_ i: Int) -> UInt8 { base[i] }

    func slice(_ from: Int, _ to: Int) -> Scanner { Scanner(base: base, pos: from, end: to) }

    @inline(__always)
    func find(_ needle: StaticString, from: Int, to: Int? = nil) -> Int? {
        Self.search(base, from, to ?? end, needle.utf8Start, needle.utf8CodeUnitCount)
    }

    /// `SIMD.min()` compiles to a scalar loop, 50 times slower than `simd_reduce_min`.
    static func search(_ base: UnsafePointer<UInt8>, _ from: Int, _ end: Int, _ needle: UnsafePointer<UInt8>, _ n: Int) -> Int? {
        var i = from
        let raw = UnsafeRawPointer(base)
        let first = SIMD16<UInt8>(repeating: needle[0]), last = SIMD16<UInt8>(repeating: needle[n - 1])
        @inline(__always) func miss(_ at: Int) -> SIMD16<UInt8> {
            (raw.loadUnaligned(fromByteOffset: at, as: SIMD16<UInt8>.self) ^ first)
                | (raw.loadUnaligned(fromByteOffset: at + n - 1, as: SIMD16<UInt8>.self) ^ last)
        }
        while i + 32 + n - 1 <= end {
            let a = miss(i), b = miss(i + 16)
            if simd_reduce_min(simd_min(a, b)) == 0 {
                if let k = firstZero(a, where: { memcmp(base + i + $0, needle, n) == 0 }) { return i + k }
                if let k = firstZero(b, where: { memcmp(base + i + 16 + $0, needle, n) == 0 }) { return i + 16 + k }
            }
            i += 32
        }
        while i + n <= end {
            if base[i] == needle[0], memcmp(base + i, needle, n) == 0 { return i }
            i += 1
        }
        return nil
    }

    @inline(__always)
    private static func firstZero(_ v: SIMD16<UInt8>, where confirm: (Int) -> Bool) -> Int? {
        let halves = unsafeBitCast(v, to: SIMD2<UInt64>.self), low: UInt64 = 0x7f7f_7f7f_7f7f_7f7f
        for half in 0..<2 {
            var zeros = ~(((halves[half] & low) &+ low) | halves[half] | low)
            while zeros != 0 {
                let k = half * 8 + zeros.trailingZeroBitCount / 8
                if confirm(k) { return k }
                zeros &= zeros - 1
            }
        }
        return nil
    }

    @inline(__always)
    func has(_ text: StaticString, at i: Int) -> Bool {
        let n = text.utf8CodeUnitCount
        return i >= 0 && i + n <= end && memcmp(base + i, text.utf8Start, n) == 0
    }

    func index(of byte: UInt8, from: Int) -> Int? {
        guard from < end, let p = memchr(base + from, Int32(byte), end - from) else { return nil }
        return UnsafePointer(p.assumingMemoryBound(to: UInt8.self)) - base
    }

    mutating func skip(_ needle: StaticString) -> Bool {
        guard let i = find(needle, from: pos) else { return false }
        pos = i + needle.utf8CodeUnitCount
        return true
    }

    mutating func require(_ needle: StaticString) throws(ParseError) {
        if !skip(needle) { throw .missing("\(needle)", offset: pos) }
    }

    mutating func take(until stop: StaticString) throws(ParseError) -> Range<Int> {
        guard let i = find(stop, from: pos) else { throw .missing("\(stop)", offset: pos) }
        defer { pos = i + stop.utf8CodeUnitCount }
        return pos..<i
    }

    mutating func integer() throws(ParseError) -> Int {
        var i = pos, value = 0
        let negative = i < end && base[i] == UInt8(ascii: "-")
        if negative { i += 1 }
        let first = i
        while i < end, case let d = base[i] &- 48, d < 10, i - first < 18 {
            value = value * 10 + Int(d)
            i += 1
        }
        if i == first || i < end && base[i] &- 48 < 10 { throw .missing("number", offset: pos) }
        pos = i
        return negative ? -value : value
    }

    func text(_ r: Range<Int>) -> String {
        let bytes = UnsafeBufferPointer(start: base + r.lowerBound, count: r.count)
        guard !r.isEmpty, memchr(bytes.baseAddress!, 0x26, r.count) != nil else { return String(decoding: bytes, as: UTF8.self) }
        return String(unsafeUninitializedCapacity: r.count) { out in
            var i = r.lowerBound, n = 0
            while i < r.upperBound {
                if base[i] == 0x26, let (scalar, length) = entity(at: i, limit: r.upperBound) {
                    for byte in UTF8.encode(scalar)! { out[n] = byte; n += 1 }
                    i += length
                } else {
                    out[n] = base[i]; n += 1; i += 1
                }
            }
            return n
        }
    }

    @inline(__always)
    func entity(at i: Int, limit: Int) -> (Unicode.Scalar, Int)? {
        let left = limit - i
        func word(_ s: StaticString) -> Bool { left >= s.utf8CodeUnitCount && memcmp(base + i, s.utf8Start, s.utf8CodeUnitCount) == 0 }
        if left > 3, base[i + 1] == UInt8(ascii: "#") {
            var j = i + 2, value: UInt32 = 0
            let hex = base[j] | 0x20 == UInt8(ascii: "x")
            if hex { j += 1 }
            let first = j
            while j < limit, j - first < 7 {
                let c = base[j], d = c &- 48, h = (c | 0x20) &- 97
                if d < 10 { value = value * (hex ? 16 : 10) + UInt32(d) }
                else if hex, h < 6 { value = value * 16 + UInt32(h) + 10 }
                else { break }
                j += 1
            }
            guard j > first, j < limit, base[j] == UInt8(ascii: ";"), let scalar = Unicode.Scalar(value) else { return nil }
            return (scalar, j + 1 - i)
        }
        if word("&amp;") { return ("&", 5) }
        if word("&lt;") { return ("<", 4) }
        if word("&gt;") { return (">", 4) }
        if word("&quot;") { return ("\"", 6) }
        return nil
    }

    func date(_ r: Range<Int>) -> Int? {
        var s = slice(r.lowerBound, r.upperBound)
        guard let day = try? s.integer(), s.pos + 9 <= s.end else { return nil }
        s.pos += 1
        let key = UInt32(base[s.pos]) << 16 | UInt32(base[s.pos + 1]) << 8 | UInt32(base[s.pos + 2])
        let month: Int
        switch key {
        case 0x4a616e: month = 1
        case 0x466562: month = 2
        case 0x4d6172: month = 3
        case 0x417072: month = 4
        case 0x4d6179: month = 5
        case 0x4a756e: month = 6
        case 0x4a756c: month = 7
        case 0x417567: month = 8
        case 0x536570: month = 9
        case 0x4f6374: month = 10
        case 0x4e6f76: month = 11
        case 0x446563: month = 12
        default: return nil
        }
        s.pos += 4
        guard let year = try? s.integer(), (1970...9999).contains(year) else { return nil }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let length = month == 2 ? (leap ? 29 : 28) : [4, 6, 9, 11].contains(month) ? 30 : 31
        guard (1...length).contains(day) else { return nil }
        var seconds = 0
        if s.has(", ", at: s.pos) {
            s.pos += 2
            guard let hour = try? s.integer(), (0..<24).contains(hour), s.has(":", at: s.pos) else { return nil }
            s.pos += 1
            guard let minute = try? s.integer(), (0..<60).contains(minute) else { return nil }
            seconds = hour * 3600 + minute * 60
        }
        let y = month <= 2 ? year - 1 : year, era = y / 400, yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let days = era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468
        return days * 86400 + seconds
    }
}
