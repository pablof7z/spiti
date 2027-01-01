import Foundation
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SwiftUI
import UIKit
import XCTest
@testable import Spiti
@testable import SpitiCore

@MainActor
final class TypedPropertyRegistryTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-typed-props-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testCustomDatePropertyProjectsIntoCalendarAndStringDueDoesNot() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit(
            "house/inspection.md",
            text: """
            ---
            Inspection day: 2026-12-22
            due: "2026-12-25"
            ---
            # Roof Inspection
            """
        )

        // Before explicit registration, both infer as .date from ISO values.
        XCTAssertTrue(store.index.calendar.items.contains { $0.pagePath == "house/inspection.md" && PropertySchema.normalizeKey($0.propertyKey) == "inspection day" })
        XCTAssertTrue(store.index.calendar.items.contains { $0.pagePath == "house/inspection.md" && PropertySchema.normalizeKey($0.propertyKey) == "due" })

        // Register `due` explicitly as `.string`: live derived refresh removes `due` from Calendar
        // WITHOUT editing the note, while `Inspection day` remains projected as `.date`.
        let sidebarBefore = store.sidebarRevisionTick
        let linkMetaBefore = store.linkMetadataTick
        try store.setPropertyType(.string, forKey: "due")
        XCTAssertGreaterThan(store.sidebarRevisionTick, sidebarBefore)
        XCTAssertGreaterThan(store.linkMetadataTick, linkMetaBefore)
        XCTAssertEqual(store.propertyRegistry.registeredType(forKey: "due"), .string)

        // Single-quoted YAML values containing ` #` survive intact without truncation.
        let hashDoc = NoteDocument("---\ntitle: 'Fix #42'\n---\n# Body\n")
        XCTAssertEqual(hashDoc.propertyValue(forKey: "title"), "Fix #42")
        XCTAssertFalse(hashDoc.hasUnsupportedProperties)
        XCTAssertFalse(store.index.calendar.items.contains { $0.pagePath == "house/inspection.md" && PropertySchema.normalizeKey($0.propertyKey) == "due" })
        XCTAssertTrue(store.index.calendar.items.contains { $0.pagePath == "house/inspection.md" && PropertySchema.normalizeKey($0.propertyKey) == "inspection day" })

        // Persistence across reload via dedicated CRDT property_schema room.
        let reloaded = try WorkspaceStore(rootDirectory: dir)
        XCTAssertEqual(reloaded.propertyRegistry.registeredType(forKey: "due"), .string)
        XCTAssertFalse(reloaded.index.calendar.items.contains { $0.pagePath == "house/inspection.md" && PropertySchema.normalizeKey($0.propertyKey) == "due" })
    }

    func testCustomEntityMemberPropertyFiltersAndSortsWithoutHardcodingAssignedTo() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.createGroup(name: "Household", displayName: "Pablo", localFixture: true)
        try store.reload()
        try store.setProfile(displayName: "Pablo", avatarData: nil)
        let pabloID = try XCTUnwrap(store.roster?.currentMemberID)
        try store.setPropertyType(.entityMember, forKey: "Reviewer")

        store.edit(
            "docs/rfc-a.md",
            text: """
            ---
            Reviewer: "[@Pablo](household-member:\(pabloID.uuidString))"
            ---
            # RFC A
            """
        )
        store.edit(
            "docs/rfc-b.md",
            text: """
            ---
            Reviewer: Marina
            ---
            # RFC B
            """
        )

        let myReviews = WorkspaceView(
            id: "views/my-reviews.md",
            title: "My Reviews",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .property("Reviewer"), op: .inList, value: .stringList([ViewAssigneeToken.currentUser])))
            ]),
            viewAs: .notes
        )
        let result = store.evaluateView(myReviews)
        XCTAssertEqual(result.matchingNotePaths, Set(["docs/rfc-a.md"]))

        // Kanban assignee label resolves any entity:member property generically.
        let entryA = try XCTUnwrap(store.index.entry(forPath: "docs/rfc-a.md"))
        XCTAssertEqual(
            ViewResultsView<EmptyView>.kanbanAssigneeLabel(for: entryA, roster: store.roster, registry: store.propertyRegistry),
            "Pablo"
        )
    }

    func testIncompatibleRawValuePreservedWhenEditingOtherProperties() throws {
        let source = """
        ---
        Inspection day: TBD next spring
        priority: 2
        ---
        # Roof Check
        """
        let registry = PropertyRegistry(wireMap: ["inspection day": "date"])
        let doc = NoteDocument(source)
        let typed = doc.typedProperties(registry: registry)
        let inspection = try XCTUnwrap(typed.first { $0.property.id == "inspection day" })
        XCTAssertEqual(inspection.type, .date)
        if case .mismatch = inspection.parsed {
            // Expected mismatch preserved without corrupting raw YAML
        } else {
            XCTFail("Expected mismatch for incompatible date value")
        }

        let updated = try doc.settingProperty(key: "priority", value: "3", propertyType: .number, renaming: "priority")
        XCTAssertEqual(NoteDocument(updated).propertyValue(forKey: "Inspection day"), "TBD next spring")
        XCTAssertEqual(NoteDocument(updated).propertyValue(forKey: "priority"), "3")
    }

    func testAllEightPropertyTypesRoundTripThroughRustSchema() {
        for type in PropertyType.allCases {
            XCTAssertEqual(PropertyType(rawValue: type.rawValue), type)
            XCTAssertFalse(type.displayName.isEmpty)
            XCTAssertFalse(type.systemImage.isEmpty)
        }

        XCTAssertEqual(PropertySchema.inferType(fromRawValue: "true"), .boolean)
        XCTAssertEqual(PropertySchema.inferType(fromRawValue: "42.5"), .number)
        XCTAssertEqual(PropertySchema.inferType(fromRawValue: "2026-12-22"), .date)
        XCTAssertEqual(PropertySchema.inferType(fromRawValue: "2026-12-22T14:30"), .datetime)
        XCTAssertEqual(PropertySchema.inferType(fromRawValue: "2026-12-20 to 2026-12-24"), .dateRange)
        XCTAssertEqual(PropertySchema.inferType(fromRawValue: "[@Pablo](household-member:47a8121f-609a-4602-8cf0-5d92880ede85)"), .entityMember)
        XCTAssertEqual(PropertySchema.inferType(fromRawValue: "/projects/spiti"), .string)
        XCTAssertEqual(PropertySchema.parseValue("/projects/spiti", as: .path), .path("/projects/spiti"))
        XCTAssertEqual(PropertySchema.inferType(fromRawValue: "hello world"), .string)
    }

    func testEditablePropertyValueEncodedYAMLAllEightTypes() throws {
        let pabloID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let formerID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let unknownID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let roster = HouseholdRoster(
            currentMemberID: pabloID,
            members: [
                HouseholdMember(id: pabloID, name: "Pablo", detail: nil, active: true),
                HouseholdMember(id: formerID, name: "Alex", detail: nil, active: false),
            ]
        )

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let startDate = try XCTUnwrap(NoteDocument.parseISODate("2026-12-20", calendar: calendar))
        let endDate = try XCTUnwrap(NoteDocument.parseISODate("2026-12-24", calendar: calendar))
        let dateTime = try XCTUnwrap(calendar.date(bySettingHour: 14, minute: 30, second: 0, of: startDate))

        // 1. .date
        let dateVal = EditablePropertyValue.date(startDate)
        XCTAssertEqual(dateVal.propertyType, .date)
        XCTAssertEqual(dateVal.encodedYAML(roster: roster), NoteDocument.formatISODate(startDate))

        // 2. .datetime
        let dateTimeVal = EditablePropertyValue.datetime(dateTime)
        XCTAssertEqual(dateTimeVal.propertyType, .datetime)
        XCTAssertEqual(dateTimeVal.encodedYAML(roster: roster), NoteDocument.formatISODateTime(dateTime))

        // 3. .dateRange (including end < start clamping)
        let normalRange = EditablePropertyValue.dateRange(WorkspaceDateRange(start: startDate, end: endDate, hasTime: false))
        XCTAssertEqual(normalRange.propertyType, .dateRange)
        XCTAssertEqual(normalRange.encodedYAML(roster: roster), "2026-12-20 to 2026-12-24")
        let invertedRange = EditablePropertyValue.dateRange(WorkspaceDateRange(start: endDate, end: startDate, hasTime: false))
        XCTAssertEqual(invertedRange.encodedYAML(roster: roster), "2026-12-24 to 2026-12-24")

        // 4. .boolean
        XCTAssertEqual(EditablePropertyValue.boolean(true).propertyType, .boolean)
        XCTAssertEqual(EditablePropertyValue.boolean(true).encodedYAML(roster: roster), "true")
        XCTAssertEqual(EditablePropertyValue.boolean(false).encodedYAML(roster: roster), "false")

        // 5. .entityMember (in roster, fallback label, UUID-only, nil)
        let inRoster = EditablePropertyValue.entityMember(memberID: pabloID, fallbackLabel: nil)
        XCTAssertEqual(inRoster.propertyType, .entityMember)
        XCTAssertEqual(
            inRoster.encodedYAML(roster: roster),
            "[@Pablo](household-member:11111111-1111-1111-1111-111111111111)"
        )
        let withFallback = EditablePropertyValue.entityMember(memberID: unknownID, fallbackLabel: "Guest")
        XCTAssertEqual(
            withFallback.encodedYAML(roster: roster),
            "[@Guest](household-member:33333333-3333-3333-3333-333333333333)"
        )
        let uuidOnly = EditablePropertyValue.entityMember(memberID: unknownID, fallbackLabel: nil)
        XCTAssertEqual(uuidOnly.encodedYAML(roster: roster), unknownID.uuidString)
        let emptyMember = EditablePropertyValue.entityMember(memberID: nil, fallbackLabel: "  Marina  ")
        XCTAssertEqual(emptyMember.encodedYAML(roster: roster), "Marina")

        // 6. .path
        let pathVal = EditablePropertyValue.path("  /projects/spiti/spec  ")
        XCTAssertEqual(pathVal.propertyType, .path)
        XCTAssertEqual(pathVal.encodedYAML(roster: roster), "/projects/spiti/spec")

        // 7. .number
        let numVal = EditablePropertyValue.number(" 42.5 ")
        XCTAssertEqual(numVal.propertyType, .number)
        XCTAssertEqual(numVal.encodedYAML(roster: roster), "42.5")

        // 8. .text
        let textVal = EditablePropertyValue.text("  hello world  ")
        XCTAssertEqual(textVal.propertyType, .string)
        XCTAssertEqual(textVal.encodedYAML(roster: roster), "hello world")

        // ParsedPropertyValue -> EditablePropertyValue rejects .mismatch
        XCTAssertNil(EditablePropertyValue(parsed: .mismatch(raw: "TBD"), raw: "TBD"))
    }

    func testMemberDisplayLabelFormatting() {
        let activeID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let formerID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let missingID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let roster = HouseholdRoster(
            currentMemberID: activeID,
            members: [
                HouseholdMember(id: activeID, name: "Pablo", detail: nil, active: true),
                HouseholdMember(id: formerID, name: "Alex", detail: nil, active: false),
            ]
        )

        XCTAssertEqual(
            NotePropertiesView.memberDisplayLabel(memberID: activeID, fallback: "Ignored", roster: roster),
            "Pablo"
        )
        XCTAssertEqual(
            NotePropertiesView.memberDisplayLabel(memberID: formerID, fallback: "Ignored", roster: roster),
            "Alex (former member)"
        )
        XCTAssertEqual(
            NotePropertiesView.memberDisplayLabel(memberID: missingID, fallback: "Marina", roster: roster),
            "Marina"
        )
        XCTAssertEqual(
            NotePropertiesView.memberDisplayLabel(memberID: missingID, fallback: nil, roster: roster),
            missingID.uuidString
        )
        XCTAssertEqual(
            NotePropertiesView.formattedSummaryValue(.entityMember(memberID: formerID, fallbackLabel: nil), raw: "", roster: roster),
            "Alex (former member)"
        )
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    func testCaptureTypedPropertySimulatorScreenshots() throws {
        guard let outputDirPath = ProcessInfo.processInfo.environment["SPITI_TYPED_PROPS_SCREENSHOT_DIR"],
              !outputDirPath.isEmpty else {
            return
        }
        let outputDir = URL(fileURLWithPath: outputDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.createGroup(name: "Household", displayName: "Pablo", localFixture: true)
        try store.reload()
        try store.setProfile(displayName: "Pablo", avatarData: nil)
        let pabloID = try XCTUnwrap(store.roster?.currentMemberID)
        let marinaID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let roster = HouseholdRoster(
            currentMemberID: pabloID,
            members: [
                HouseholdMember(id: pabloID, name: "Pablo", detail: nil, active: true),
                HouseholdMember(id: marinaID, name: "Marina", detail: nil, active: true),
            ]
        )
        store.setReviewRoster(roster)

        try store.setPropertyType(.date, forKey: "Inspection day")
        try store.setPropertyType(.entityMember, forKey: "Reviewer")
        try store.setPropertyType(.boolean, forKey: "Approved")
        try store.setPropertyType(.number, forKey: "Estimate")
        try store.setPropertyType(.path, forKey: "Spec")
        try store.setPropertyType(.dateRange, forKey: "Window")
        try store.setPropertyType(.string, forKey: "due")
        try store.setPropertyType(.date, forKey: "Follow-up")

        let sampleNote = """
        ---
        Inspection day: 2026-12-22
        Reviewer: "[@Pablo](household-member:\(pabloID.uuidString))"
        Approved: true
        Estimate: 4.5
        Spec: /projects/spiti/roof-plan
        Window: 2026-12-20 to 2026-12-24
        due: End of Q4
        Follow-up: TBD next spring
        ---
        # Roof Inspection
        """
        store.edit("house/inspection.md", text: sampleNote)
        store.edit("projects/spiti/roof-plan.md", text: "# Roof Plan\n")

        func renderSnapshot<V: View>(_ view: V, size: CGSize, fileName: String) throws {
            let hosting = UIHostingController(rootView: view)
            let window: UIWindow
            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                window = UIWindow(windowScene: scene)
                window.frame = CGRect(origin: .zero, size: size)
            } else {
                window = UIWindow(frame: CGRect(origin: .zero, size: size))
            }
            window.overrideUserInterfaceStyle = .light
            window.backgroundColor = .systemBackground
            window.rootViewController = hosting
            window.makeKeyAndVisible()
            hosting.view.frame = window.bounds
            hosting.view.setNeedsLayout()
            hosting.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            let renderer = UIGraphicsImageRenderer(size: size)
            let image = renderer.image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let png = try XCTUnwrap(image.pngData())
            try png.write(to: outputDir.appendingPathComponent(fileName), options: .atomic)
            window.isHidden = true
            window.rootViewController = nil
        }

        let phoneSize = CGSize(width: 393, height: 852)

        // 1. Typed Properties Inspector showing all 8 types, overridden `due` as String, and mismatch preservation
        let inspector = NavigationStack {
            NotePropertiesInspectorView(
                source: sampleNote,
                roster: roster,
                isContact: false,
                allowsArchiving: true,
                pageIcon: "🏠",
                workspacePropertyKeys: ["Inspection day", "Reviewer", "Approved", "Estimate", "Spec", "Window", "due", "Follow-up"],
                propertyRegistry: store.propertyRegistry,
                workspacePaths: ["/house/inspection", "/projects/spiti/roof-plan"],
                isSheetPresentation: false,
                onChangePropertyType: { key, type in try? store.setPropertyType(type, forKey: key) },
                onSaveIcon: { _ in },
                onChange: { _ in .updated },
                onDismiss: {}
            )
            .navigationTitle("Properties")
            .navigationBarTitleDisplayMode(.inline)
        }
        try renderSnapshot(inspector, size: phoneSize, fileName: "01-typed-properties-inspector.png")

        // 2. Type-directed View Filter for custom `Reviewer` (entity:member)
        var memberFilter = FilterGroup()
        let memberFilterView = NavigationStack {
            FilterCriterionEditorView(
                store: store,
                filter: Binding(get: { memberFilter }, set: { memberFilter = $0 }),
                existingRuleID: nil,
                field: .property("Reviewer"),
                initialRule: FilterRule(field: .property("Reviewer"), op: .inList, value: .stringList([ViewAssigneeToken.currentUser])),
                isStandalone: true
            )
        }
        try renderSnapshot(memberFilterView, size: phoneSize, fileName: "02-typed-filter-entity-member.png")

        // 3. Type-directed View Filter for custom `Inspection day` (date)
        var dateFilter = FilterGroup()
        let dateFilterView = NavigationStack {
            FilterCriterionEditorView(
                store: store,
                filter: Binding(get: { dateFilter }, set: { dateFilter = $0 }),
                existingRuleID: nil,
                field: .property("Inspection day"),
                initialRule: FilterRule(field: .property("Inspection day"), op: .greaterThanOrEqual, value: .date(.relative(amount: 7, unit: .days, direction: .ago))),
                isStandalone: true
            )
        }
        try renderSnapshot(dateFilterView, size: phoneSize, fileName: "03-typed-filter-date.png")
    }
    #endif
}
