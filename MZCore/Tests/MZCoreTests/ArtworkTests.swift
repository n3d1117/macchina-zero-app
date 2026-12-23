import Foundation
import Testing
@testable import MZCore

/// The expected drawings come from the site's own scripts, run with this generator in place of `Math.random`.
private final class Dice {
    private var state: UInt32 = 1
    func roll() -> Double {
        state = state &* 1103515245 &+ 12345
        return Double(state >> 8) / 16777216
    }
}

struct ArtworkTests {
    @Test func codes() throws {
        let code = "z" + String(repeating: "0123456789abcde0", count: 16), art = try #require(Artwork(code))
        #expect(art.code == code)
        #expect(art.avatar.pixels[1] == 0xff00_00d7)
        #expect(Artwork("z" + String(repeating: "f", count: 256)) == nil)
        #expect(Artwork("c" + String(repeating: "A", count: 256)) == nil)
        #expect(Artwork("x" + String(repeating: "0", count: 256)) == nil)
        #expect(Artwork("c0") == nil)
        #expect(Artwork("") == nil)
    }

    @Test func fillStopsAtOtherColors() {
        var art = Artwork(palette: .c64, cells: (0..<256).map { $0 % 16 == 8 ? 1 : 0 })
        art.fill(from: 0, with: 5)
        #expect(art.cells.count { $0 == 5 } == 128)
        #expect(art.cells[9] == 0)
        art.fill(from: 0, with: 5)
        #expect(art.cells.count { $0 == 5 } == 128)
    }

    @Test func fastDragsLeaveNoGaps() {
        #expect(Artwork.line(from: 0, to: 0).isEmpty)
        #expect(Artwork.line(from: 0, to: 3) == [1, 2, 3])
        #expect(Artwork.line(from: 0, to: 51) == [17, 34, 51])
        #expect(Artwork.line(from: 255, to: 0).last == 0)
    }

    @Test func portraitsMatchTheSite() {
        let dice = Dice(), drawn = Portrait.allCases.map { $0.draw(.c64, random: dice.roll).code } + [Portrait.face.draw(.spectrum, random: dice.roll).code]
        #expect(drawn == [
            "c7777777777777777777777666677777777776ccc666677777776666666666777776666666666667777667766666766777767777666777677776771076017767777777007700777777777a777777a7777777677777777677777776770077677777777757777577777777555577555577777555555555555777555555555555557",
            "cbbbbbbbbbbbbbbbbbbb5bbbbbbbb5bbbbbbdbbddddbbdbbbbbbbddddddddbbbbbbbddddddddddbbbbbddddddddddddbbbdd00dddddd00ddbbdd010dddd010ddbbdd000dddd000ddbbbdd00dddd00ddbbbbbddd0dd0dddbbbbbbbddd00dddbbbbbbbbbddddddbbbbbbbbbbb5555bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            "ceeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee2eeeeeeeeee2eeee22eeeeeeee22eeee2a22a22a22a2eeee2aa2a22a2aa2eeee2aa2a22a2aa2eeeeaaa10aa01aaaeeeeaaa00aa00aaaeee000aaa00aaa000eeeaaa110011aaaeee000a101101a000eeeeeaa1111aaeeeeeeeeee2222eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee",
            "c66666666666666666666666666666666666666666666666666666666666666666699911111199966699cccc111111996699cccc111111996691c10c111011196691c00c111001196691cccc001111196691111100111119666911111111119666666111aa1116666666666caac66666666666666666666666666666666666666",
            "c33333333333333333333333333333333333033333333033330aaa033330aaa0330aa1a0330a1aa030aaa77000077aaa030aa7a0770a7aa03330aaa0000aaa03333330a0000a03333330aaa0000aaa033330a1a0000a1a033330a77000077a0333330703333070333333300333300333333333333333333333333333333333333",
            "z444444444444444444444433334444444444355533334444444333333333344444333333333333444433aa33333a3344443aaaa333aaa344443aae0a30eaa34444aaa00aa00aaa44444a2aaaaaa2a4444443aaaaaaaa344444443aa00aa34444444441aaaa1444444441111aa111144444111111111111444111111111111114",
        ])
    }

    @Test func photosMatchTheSite() {
        var rgba = [UInt8](repeating: 255, count: 65536), tone = Pixelizer.Tone()
        for i in 0..<16384 {
            let x = i % 128, y = i / 128
            (rgba[4 * i], rgba[4 * i + 1], rgba[4 * i + 2]) = (UInt8(x * 2), UInt8(y * 2), UInt8(x * y & 255))
        }
        tone.dithers = true
        #expect(Pixelizer.draw(rgba, .c64, tone).code == "c000000606642444a006060666644444a00000606662444aa06066666662444aa6060606666444aaa0666666664444aaab666666b444aaaaabbbbbbcbccaaaaffbcbccccccccaffffcccccccccffffff15555553fffffff1f53535353333f7711333333333dd77771dd3ddddddddd7111ddddddddddd11111dddddddd11111111")
    }

    @Test func readsPhotoHeaders() throws {
        let png: [UInt8] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, 0, 0, 1, 0, 0, 0, 0, 8]
        let jpeg: [UInt8] = [0xff, 0xd8, 0xff, 0xe0, 0, 4, 1, 2, 0xff, 0xff, 0xc2, 0, 17, 8, 0, 9, 1, 2, 3, 0, 0, 0, 0, 0]
        #expect(try #require(Pixelizer.dimensions(png)) == (256, 8))
        #expect(try #require(Pixelizer.dimensions(jpeg)) == (258, 9))
        #expect(Pixelizer.dimensions(Array("GIF89a".utf8) + [UInt8](repeating: 0, count: 40)) == nil)
        #expect(Pixelizer.dimensions(jpeg.prefix(12)) == nil)
        #expect(Pixelizer.dimensions([0xff, 0xd8] + [UInt8](repeating: 0xff, count: 40)) == nil)
    }
}
