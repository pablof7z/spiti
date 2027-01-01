import UIKit
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import XCTest
@testable import Spiti
@testable import SpitiCore

final class CollaboratorColorTests: XCTestCase {
    func testSharedColorVectors() {
        let vectors: [(name: String, hash: UInt64, slot: Int, hue: Int, rgb: UInt32)] = [
            ("tts29",          0xfac844d74b4d1ebb,  1,  20, 0x7e4325),
            ("household",      0x351ec05e8db2f43a,  0,   6, 0x7e2e25),
            ("mosaico",        0x13fa5d15ad0d3e42, 10, 232, 0x25317e),
            ("work-organizer", 0x5115c793aa26f1f0,  6, 130, 0x257e34),
            ("codex",          0x2ffb778dfae54384, 12, 268, 0x4f257e),
            ("claude",         0x239194803edf98f7,  9, 214, 0x254c7e),
            ("digdig",         0xd25732a9a2b95581,  9, 214, 0x254c7e),
            ("spiti",          0x8b6b5e8adbd32936, 16, 340, 0x7e2543),
            ("Café",           0x48e8823acfa40d89, 11, 250, 0x34257e),
        ]

        for vector in vectors {
            let result = CollaboratorColor.hashAndHue(for: vector.name)
            XCTAssertEqual(result.hash, vector.hash, vector.name)
            XCTAssertEqual(result.slot, vector.slot, vector.name)
            XCTAssertEqual(result.hue, vector.hue, vector.name)
            assertColor(for: vector.name, rgb: vector.rgb)
        }
    }

    func testNormalizationTrimsASCIIWhitespaceAndComposesAfterASCIILowercasing() {
        let result = CollaboratorColor.hashAndHue(for: " \tCAFE\u{0301}\r\n")
        XCTAssertEqual(result.hash, 0x48e8823acfa40d89)
        XCTAssertEqual(result.slot, 11)
        XCTAssertEqual(result.hue, 250)

        XCTAssertEqual(CollaboratorColor.hashAndHue(for: "CafÉ").hash, 0x48e8a23acfa443e9)
        XCTAssertEqual(CollaboratorColor.hashAndHue(for: "\u{00a0}Café\u{00a0}").hash, 0xc00b2016437e2f89)
    }

    func testEmptyAndWhitespaceOnlyNamesUseFirstHue() {
        for name in ["", " \t\r\n"] {
            let result = CollaboratorColor.hashAndHue(for: name)
            XCTAssertEqual(result.hash, 0xcbf29ce484222325)
            XCTAssertEqual(result.slot, 0)
            XCTAssertEqual(result.hue, 6)
            assertColor(for: name, rgb: 0x7e2e25)
        }
    }

    private func assertColor(for name: String, rgb: UInt32, file: StaticString = #filePath, line: UInt = #line) {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        let color = CollaboratorColor.forName(name)
        XCTAssertTrue(color.getRed(&red, green: &green, blue: &blue, alpha: &alpha), name, file: file, line: line)
        XCTAssertEqual(red * 255, CGFloat((rgb >> 16) & 0xff), accuracy: 1, name, file: file, line: line)
        XCTAssertEqual(green * 255, CGFloat((rgb >> 8) & 0xff), accuracy: 1, name, file: file, line: line)
        XCTAssertEqual(blue * 255, CGFloat(rgb & 0xff), accuracy: 1, name, file: file, line: line)
        XCTAssertEqual(alpha, 1, name, file: file, line: line)
    }
}
