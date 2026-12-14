import XCTest
import UIKit
@testable import Spiti

final class CodeSyntaxHighlighterTests: XCTestCase {
    func testJSONKeysStringsNumbersConstantsAndPunctuation() {
        let json = """
        {
          "here": {
            "count": 42,
            "ratio": -3.14,
            "enabled": true,
            "empty": null,
            "label": "hello \\"world\\""
          }
        }
        """
        let tokens = CodeSyntaxHighlighter.tokens(in: json, language: "json")
        let ns = json as NSString

        func kinds(for substring: String) -> [CodeTokenKind] {
            let range = ns.range(of: substring)
            return tokens.filter { $0.range == range }.map(\.kind)
        }

        XCTAssertEqual(kinds(for: "\"here\""), [.propertyKey])
        XCTAssertEqual(kinds(for: "\"count\""), [.propertyKey])
        XCTAssertEqual(kinds(for: "42"), [.number])
        XCTAssertEqual(kinds(for: "-3.14"), [.number])
        XCTAssertEqual(kinds(for: "true"), [.constant])
        XCTAssertEqual(kinds(for: "null"), [.constant])
        XCTAssertEqual(kinds(for: "\"hello \\\"world\\\"\""), [.string])
    }

    func testKeywordsInsideStringsAndCommentsAreNeverHighlightedAsKeywords() {
        let swift = """
        // func if return let
        let msg = "func struct class"
        func greet() -> String { return msg }
        """
        let tokens = CodeSyntaxHighlighter.tokens(in: swift, language: "swift")
        let ns = swift as NSString
        let commentRange = ns.range(of: "// func if return let")
        let stringRange = ns.range(of: "\"func struct class\"")

        // No token inside comment or string should have kind .keyword
        XCTAssertTrue(tokens.contains { $0.range == commentRange && $0.kind == .comment })
        XCTAssertTrue(tokens.contains { $0.range == stringRange && $0.kind == .string })
        XCTAssertFalse(tokens.contains { $0.kind == .keyword && NSIntersectionRange($0.range, commentRange).length > 0 })
        XCTAssertFalse(tokens.contains { $0.kind == .keyword && NSIntersectionRange($0.range, stringRange).length > 0 })
        XCTAssertTrue(tokens.contains { ns.substring(with: $0.range) == "func" && $0.kind == .keyword })
        XCTAssertTrue(tokens.contains { ns.substring(with: $0.range) == "String" && $0.kind == .type })
    }

    func testYAMLAndBashAndSQLAndDiff() {
        let yaml = "name: \"Spiti\"\nport: 8080\nenabled: true # comment"
        let yamlTokens = CodeSyntaxHighlighter.tokens(in: yaml, language: "yml")
        XCTAssertTrue(yamlTokens.contains { $0.kind == .propertyKey })
        XCTAssertTrue(yamlTokens.contains { $0.kind == .string })
        XCTAssertTrue(yamlTokens.contains { $0.kind == .number })
        XCTAssertTrue(yamlTokens.contains { $0.kind == .constant })
        XCTAssertTrue(yamlTokens.contains { $0.kind == .comment })

        let bash = "#!/bin/bash\nif true; then echo 'hi'; fi"
        let bashTokens = CodeSyntaxHighlighter.tokens(in: bash, language: "sh")
        XCTAssertTrue(bashTokens.contains { $0.kind == .comment })
        XCTAssertTrue(bashTokens.contains { $0.kind == .keyword })
        XCTAssertTrue(bashTokens.contains { $0.kind == .string })

        let sql = "SELECT id FROM notes WHERE active = true -- ok"
        let sqlTokens = CodeSyntaxHighlighter.tokens(in: sql, language: "SQL")
        XCTAssertTrue(sqlTokens.contains { $0.kind == .keyword })
        XCTAssertTrue(sqlTokens.contains { $0.kind == .comment })

        let diff = "@@ -1,2 +1,2 @@\n-old line\n+new line"
        let diffTokens = CodeSyntaxHighlighter.tokens(in: diff, language: "diff")
        XCTAssertTrue(diffTokens.contains { $0.kind == .tag })
        XCTAssertTrue(diffTokens.contains { $0.kind == .diffRemoved })
        XCTAssertTrue(diffTokens.contains { $0.kind == .diffAdded })
    }

    func testEmojiAndCJKUTF16RangeSafety() {
        let json = "{\"emoji\": \"🚀🏠 日本語\", \"ok\": true}"
        let ns = json as NSString
        let tokens = CodeSyntaxHighlighter.tokens(in: json, language: "json")
        XCTAssertFalse(tokens.isEmpty)
        for token in tokens {
            XCTAssertGreaterThanOrEqual(token.range.location, 0)
            XCTAssertLessThanOrEqual(NSMaxRange(token.range), ns.length)
        }
        let okRange = ns.range(of: "true")
        XCTAssertTrue(tokens.contains { $0.range == okRange && $0.kind == .constant })
    }

    func testLanguageNormalizationAndUnknownFallback() {
        XCTAssertEqual(CodeSyntaxHighlighter.normalizedLanguage("  Swift title=\"Demo\" "), "swift")
        XCTAssertNil(CodeSyntaxHighlighter.normalizedLanguage("   "))
        XCTAssertNil(CodeSyntaxHighlighter.normalizedLanguage(nil))
        XCTAssertTrue(CodeSyntaxHighlighter.tokens(in: "plain text", language: "unknownlang").isEmpty)
        XCTAssertTrue(CodeSyntaxHighlighter.tokens(in: "plain text", language: nil).isEmpty)
    }

    func testCRLFYAMLAndRustCharLiteralRegressions() {
        let crlfYaml = "key:\r\nport: 8080\r\nenabled: true\r\n"
        let yamlTokens = CodeSyntaxHighlighter.tokens(in: crlfYaml, language: "yaml")
        let nsYaml = crlfYaml as NSString
        XCTAssertTrue(yamlTokens.contains { nsYaml.substring(with: $0.range) == "key" && $0.kind == .propertyKey })
        XCTAssertTrue(yamlTokens.contains { nsYaml.substring(with: $0.range) == "8080" && $0.kind == .number })

        let rust = "let q = '\"'; let x = 42;"
        let rustTokens = CodeSyntaxHighlighter.tokens(in: rust, language: "rust")
        let nsRust = rust as NSString
        XCTAssertTrue(rustTokens.contains { nsRust.substring(with: $0.range) == "42" && $0.kind == .number })
    }
}
