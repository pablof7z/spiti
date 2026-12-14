import UIKit
import XCTest
@testable import Spiti

final class CollaboratorColorTests: XCTestCase {
    func testSharedColorVectors() {
        let vectors: [(name: String, hash: UInt64, hue: Int, rgb: UInt32)] = [
            ("tts29",          0xfac844d74b4d1ebb, 307, 0xbd28ac),
            ("household",      0x351ec05e8db2f43a,  90, 0x73bd28),
            ("mosaico",        0x13fa5d15ad0d3e42,  82, 0x87bd28),
            ("work-organizer", 0x5115c793aa26f1f0, 312, 0xbd28a0),
            ("codex",          0x2ffb778dfae54384, 156, 0x28bd82),
            ("claude",         0x239194803edf98f7, 135, 0x28bd4d),
            ("digdig",         0xd25732a9a2b95581, 297, 0xb628bd),
            ("spiti",          0x8b6b5e8adbd32936, 358, 0xbd282d),
            ("Café",           0x48e8823acfa40d89, 353, 0xbd283a),
        ]

        for vector in vectors {
            let result = CollaboratorColor.hashAndHue(for: vector.name)
            XCTAssertEqual(result.hash, vector.hash, vector.name)
            XCTAssertEqual(result.hue, vector.hue, vector.name)
            assertColor(for: vector.name, rgb: vector.rgb)
        }
    }

    func testNormalizationTrimsASCIIWhitespaceAndComposesAfterASCIILowercasing() {
        let result = CollaboratorColor.hashAndHue(for: " \tCAFE\u{0301}\r\n")
        XCTAssertEqual(result.hash, 0x48e8823acfa40d89)
        XCTAssertEqual(result.hue, 353)

        XCTAssertEqual(CollaboratorColor.hashAndHue(for: "CafÉ").hash, 0x48e8a23acfa443e9)
        XCTAssertEqual(CollaboratorColor.hashAndHue(for: "\u{00a0}Café\u{00a0}").hash, 0xc00b2016437e2f89)
    }

    func testEmptyAndWhitespaceOnlyNamesUseHueZero() {
        for name in ["", " \t\r\n"] {
            let result = CollaboratorColor.hashAndHue(for: name)
            XCTAssertEqual(result.hash, 0xcbf29ce484222325)
            XCTAssertEqual(result.hue, 0)
            assertColor(for: name, rgb: 0xbd2828)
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
