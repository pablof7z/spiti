import XCTest
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
@testable import Spiti
@testable import SpitiCore

final class WorkspaceMentionsTests: XCTestCase {
    private let pabloID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let eleniID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    private let hiddenID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
    private let inactiveID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!

    private func makeRoster() -> HouseholdRoster {
        HouseholdRoster(
            currentMemberID: pabloID,
            members: [
                HouseholdMember(id: pabloID, name: "Pablo", detail: nil, active: true, hidden: false),
                HouseholdMember(id: eleniID, name: "Eleni Papadopoulou", detail: nil, active: true, hidden: false),
                HouseholdMember(id: hiddenID, name: "HiddenPerson", detail: nil, active: true, hidden: true),
                HouseholdMember(id: inactiveID, name: "InactivePerson", detail: nil, active: false, hidden: false),
            ]
        )
    }

    func testExtractsPlainAndStructuredMemberMentions() {
        let roster = makeRoster()
        let text = "hello, @Pablo and [@Eleni](household-member:\(eleniID.uuidString.lowercased()))!"
        let spans = WorkspaceMentions.spans(in: text, roster: roster)

        XCTAssertEqual(spans.count, 2)
        XCTAssertEqual(spans[0].memberID, pabloID)
        XCTAssertFalse(spans[0].isStructured)
        XCTAssertEqual((text as NSString).substring(with: spans[0].range), "@Pablo")

        XCTAssertEqual(spans[1].memberID, eleniID)
        XCTAssertTrue(spans[1].isStructured)
    }

    func testCaseInsensitiveAndPunctuationAdjacentPlainMentions() {
        let roster = makeRoster()
        let text = "(@pablo), @PABLO: check with @eleni. Also @eleni-papadopoulou?"
        let spans = WorkspaceMentions.spans(in: text, roster: roster)

        XCTAssertEqual(spans.map(\.memberID), [pabloID, pabloID, eleniID, eleniID])
        let ns = text as NSString
        XCTAssertEqual(ns.substring(with: spans[0].range), "@pablo")
        XCTAssertEqual(ns.substring(with: spans[1].range), "@PABLO")
        XCTAssertEqual(ns.substring(with: spans[2].range), "@eleni")
        XCTAssertEqual(ns.substring(with: spans[3].range), "@eleni-papadopoulou")
    }

    func testExcludesEmailsURLsCodeAndNonMembers() {
        let roster = makeRoster()
        let text = """
        Email pablo@example.com or `hello @Pablo` or https://example.com/@Pablo
        Link [label](https://example.com/@Pablo) or @stranger or @HiddenPerson or @InactivePerson
        """
        let spans = WorkspaceMentions.spans(in: text, roster: roster)
        XCTAssertTrue(spans.isEmpty, "Expected zero mentions, got: \(spans)")
    }

    func testAmbiguousFirstNameDoesNotFalseMatch() {
        let alex1 = UUID()
        let alex2 = UUID()
        let roster = HouseholdRoster(
            currentMemberID: alex1,
            members: [
                HouseholdMember(id: alex1, name: "Alex Smith", detail: nil, active: true),
                HouseholdMember(id: alex2, name: "Alex Jones", detail: nil, active: true),
            ]
        )

        XCTAssertTrue(WorkspaceMentions.spans(in: "hello @Alex", roster: roster).isEmpty)
        let disambiguated = WorkspaceMentions.spans(in: "hello @alex-jones", roster: roster)
        XCTAssertEqual(disambiguated.map(\.memberID), [alex2])
    }

    func testPageCacheInvalidatesWhenRosterChanges() {
        let now = Date()
        let notes = ["hello.md": "hello, @Pablo"]
        var cache = WorkspaceIndex.PageCache()

        let emptyIndex = cache.build(
            paths: ["hello.md"],
            textForPath: { notes[$0] ?? "" },
            modifiedAtForPath: { _ in now },
            roster: nil
        )
        XCTAssertEqual(emptyIndex.entry(forPath: "hello.md")?.mentionedMemberIDs, [])

        let roster = makeRoster()
        let populatedIndex = cache.build(
            paths: ["hello.md"],
            textForPath: { notes[$0] ?? "" },
            modifiedAtForPath: { _ in now },
            roster: roster
        )
        XCTAssertEqual(populatedIndex.entry(forPath: "hello.md")?.mentionedMemberIDs, Set([pabloID]))
    }

    func testAdversarialMarkdownLinksWikilinksMultiBackticksEmphasisAndDoubleHyphen() {
        let roster = makeRoster()

        // 1. Markdown link labels and wikilinks must not be indexed as plain-text member mentions.
        XCTAssertTrue(WorkspaceMentions.spans(in: "Check [@Pablo](https://example.com) for details", roster: roster).isEmpty)
        XCTAssertTrue(WorkspaceMentions.spans(in: "See [[@Pablo]] and [[People|@Pablo]]", roster: roster).isEmpty)

        // 2. Multi-backtick CommonMark inline code spans must exclude both plain and structured mentions.
        XCTAssertTrue(WorkspaceMentions.spans(in: "Use ``foo ` @Pablo `` here", roster: roster).isEmpty)
        XCTAssertTrue(WorkspaceMentions.spans(in: "Use ``foo ` [@Pablo](household-member:\(pabloID.uuidString.lowercased())) `` here", roster: roster).isEmpty)

        // 3. Emphasis and quote wrappers around plain-text @handle must match cleanly.
        for sample in [
            "Please ask **@Pablo**",
            "Please ask *@Pablo*",
            "Please ask _@Pablo_",
            "Please ask ~~@Pablo~~",
            "He said \"@Pablo\" will handle it",
            "He said '@Pablo' will handle it",
            "He said “@Pablo” will handle it",
            "Ask @Pablo--he knows",
            "Ask @Pablo- today",
        ] {
            let spans = WorkspaceMentions.spans(in: sample, roster: roster)
            XCTAssertEqual(spans.map(\.memberID), [pabloID], "Failed for: \(sample)")
            XCTAssertEqual((sample as NSString).substring(with: spans[0].range), "@Pablo", "Range mismatch for: \(sample)")
        }
    }
}
