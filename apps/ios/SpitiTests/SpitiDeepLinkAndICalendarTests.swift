import Foundation
import SpitiExtensionPoints
import XCTest
@testable import Spiti

final class SpitiDeepLinkAndICalendarTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-deeplink-ical-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeItem(
        id: String,
        path: String,
        title: String,
        propertyKey: String = "date",
        propertyType: PropertyType = .date,
        start: Date,
        end: Date? = nil,
        isAllDay: Bool = true
    ) -> WorkspaceCalendarItem {
        WorkspaceCalendarItem(
            id: id,
            pagePath: path,
            title: title,
            icon: nil,
            documentKind: .note,
            directoryLabel: nil,
            topLevelFolder: nil,
            updatedAt: start,
            propertyKey: propertyKey,
            propertyType: propertyType,
            startDate: start,
            endDate: end ?? start,
            isAllDay: isAllDay,
            effectiveTags: [],
            memberEntityIDs: [],
            mentionedMemberIDs: [],
            mentionedFallbackNames: [],
            frontmatterProperties: [:]
        )
    }

    // MARK: - SpitiNoteDeepLink

    func testNoteDeepLinkRoundTripWithGroupAndItem() {
        let link = SpitiNoteDeepLink(workspaceName: "Personal", path: "trips/crete summer.md", itemID: "due:trips/crete summer.md")
        XCTAssertNotNil(link)

        let url = link!.url
        XCTAssertEqual(url.scheme, "spiti")
        XCTAssertEqual(url.host, "personal")
        XCTAssertTrue(SpitiNoteDeepLink.isSpitiNoteURL(url))

        let parsed = SpitiNoteDeepLink(url: url)
        XCTAssertEqual(parsed, link)
    }

    func testNoteDeepLinkLocalGroupAndInvalidURLRejection() {
        let link = SpitiNoteDeepLink(workspaceName: nil, path: "home.md")
        XCTAssertNotNil(link)
        let parsed = SpitiNoteDeepLink(url: link!.url)
        XCTAssertEqual(parsed?.workspaceAddress, .defaultLocal)
        XCTAssertEqual(parsed?.path, "/home.md")

        XCTAssertNil(SpitiNoteDeepLink(url: URL(string: "spiti://pair#abc")!))
        XCTAssertNil(SpitiNoteDeepLink(url: URL(string: "https://example.com/note?path=home.md")!))
        XCTAssertNil(SpitiNoteDeepLink(url: URL(string: "spiti://note?group=local&path=home.md")!))
        XCTAssertNil(SpitiNoteDeepLink(url: URL(string: "spiti://g-11111111222233334444555555555555/home.md")!))
        XCTAssertNil(SpitiNoteDeepLink(url: URL(string: "spiti://11111111-2222-3333-4444-555555555555/home.md")!))
        XCTAssertNil(SpitiNoteDeepLink(url: URL(string: "spiti://local/../secret.md")!))
        XCTAssertNil(SpitiNoteDeepLink(url: URL(string: "spiti://local/a?disposition=bogus")!))
    }

    func testNoteDeepLinkSupportsSlugLogicalPathsAndDispositions() throws {
        let rootURL = try XCTUnwrap(URL(string: "spiti://personal/?disposition=new-window"))
        let rootLink = try XCTUnwrap(SpitiNoteDeepLink(url: rootURL))
        XCTAssertTrue(rootLink.matches(workspaceName: "Personal"))
        XCTAssertEqual(rootLink.path, "/")
        XCTAssertEqual(rootLink.disposition, .newWindow)
        XCTAssertEqual(SpitiNoteDeepLink(url: rootLink.url), rootLink)

        let viewURL = try XCTUnwrap(URL(string: "spiti://personal/views/todos?disposition=split-right%3A33%25"))
        let viewLink = try XCTUnwrap(SpitiNoteDeepLink(url: viewURL))
        XCTAssertEqual(viewLink.path, "/views/todos")
        XCTAssertEqual(viewLink.disposition, .splitRight(.fraction(0.33)))
        XCTAssertEqual(viewLink.disposition?.splitSize, .fraction(0.33))
        XCTAssertEqual(SpitiNoteDeepLink(url: viewLink.url), viewLink)

        let draftURL = try XCTUnwrap(URL(string: "spiti://personal/path1/non-existent?disposition=background-tab"))
        let draftLink = try XCTUnwrap(SpitiNoteDeepLink(url: draftURL))
        XCTAssertEqual(draftLink.path, "/path1/non-existent")
        XCTAssertEqual(draftLink.disposition, .backgroundTab)
    }

    func testWorkspaceSlugURIRoundTripAndRegistryResolution() throws {
        let personalID = UUID()
        let familyID = UUID()
        let personalLink = try XCTUnwrap(SpitiNoteDeepLink(workspaceName: "Personal", path: "/projects/spiti/work/uri"))
        XCTAssertEqual(personalLink.uri.absoluteString, "spiti://personal/projects/spiti/work/uri")
        XCTAssertTrue(SpitiNoteDeepLink.isSpitiNoteURL(personalLink.uri))
        XCTAssertFalse(SpitiNoteDeepLink.isSpitiNoteURL(URL(string: "spiti://invite#peer.abc")))
        XCTAssertFalse(SpitiNoteDeepLink.isSpitiNoteURL(URL(string: "spiti://pair#pair.abc")))
        XCTAssertFalse(SpitiNoteDeepLink.isSpitiNoteURL(URL(string: "spiti://folder?path=/tmp")))

        let parsed = try XCTUnwrap(SpitiNoteDeepLink(url: personalLink.uri))
        XCTAssertEqual(parsed, personalLink)
        XCTAssertEqual(parsed.path, "/projects/spiti/work/uri")

        let spacedURL = try XCTUnwrap(URL(string: "spiti://family-notes/trips/crete%20summer?disposition=split-right"))
        let spacedLink = try XCTUnwrap(SpitiNoteDeepLink(url: spacedURL))
        XCTAssertEqual(spacedLink.path, "/trips/crete summer")
        XCTAssertEqual(spacedLink.disposition, .splitRight)

        let registry = GroupRegistry(groups: [
            JoinedGroupEntry(location: .workspace(personalID), groupID: personalID, name: "Personal"),
            JoinedGroupEntry(location: .workspace(familyID), groupID: familyID, name: "Family Notes"),
        ])
        XCTAssertEqual(registry.entry(matching: parsed)?.groupID, personalID)
        XCTAssertEqual(registry.entry(matching: spacedLink)?.groupID, familyID)
    }

    @MainActor
    func testLayoutControllerRevealSelectionIfOpenFocusesExistingTabAndPane() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "home.md"))
        let secondTabID = controller.createTab(opening: .note(path: "views/todos.md"))
        _ = controller.splitActivePane(axis: .vertical, opening: .note(path: "projects/spiti.md"))
        let targetPaneID = controller.activePaneID
        _ = controller.createTab(opening: .note(path: "inbox/other.md"))

        XCTAssertNotEqual(controller.activeTabID, secondTabID)
        XCTAssertTrue(controller.revealSelectionIfOpen(.note(path: "PROJECTS/SPITI.MD")))
        XCTAssertEqual(controller.activeTabID, secondTabID)
        XCTAssertEqual(controller.activePaneID, targetPaneID)
        XCTAssertFalse(controller.revealSelectionIfOpen(.note(path: "does/not/exist.md")))
    }

    @MainActor
    func testResolveSelectionForDeepLinkResolvesLogicalAndCreatesEmptyLazyDraft() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("views/todos.md", text: "---\ntitle: Todos\n---\n")
        store.edit("projects/spiti.md", text: "# Spiti\n")

        XCTAssertEqual(store.resolveSelection(forDeepLinkPath: "/"), store.startPageSelection())
        XCTAssertEqual(
            store.resolveSelection(forDeepLinkPath: "/views/todos"),
            WorkspaceSidebarSelection.note(path: "views/todos.md")
        )
        XCTAssertEqual(
            store.resolveSelection(forDeepLinkPath: "/projects/spiti"),
            WorkspaceSidebarSelection.note(path: "projects/spiti.md")
        )

        // Non-existent path opens an empty unpersisted draft buffer without creating a file.
        let countBefore = store.paths.count
        let selection = store.resolveSelection(forDeepLinkPath: "/path1/non-existent")
        XCTAssertEqual(store.paths.count, countBefore)
        guard case .newDraft(let draft) = selection else {
            return XCTFail("expected .newDraft for non-existent path, got \(String(describing: selection))")
        }
        XCTAssertEqual(draft.explicitPath, "path1/non-existent.md")
        XCTAssertEqual(draft.initialMarkdown, "")
        XCTAssertFalse(NewNoteDraft.shouldCommit(initialMarkdown: draft.initialMarkdown, currentMarkdown: ""))
        XCTAssertTrue(NewNoteDraft.shouldCommit(initialMarkdown: draft.initialMarkdown, currentMarkdown: "Hello"))

        // Unprefixed storage path resolves to exact file even when literal .md sibling exists.
        store.edit("projects/workout.md", text: "# Workout\n")
        store.edit("projects/workout.md.md", text: "# Literal\n")
        XCTAssertEqual(
            store.resolveSelection(forDeepLinkPath: "projects/workout.md"),
            WorkspaceSidebarSelection.note(path: "projects/workout.md")
        )
        XCTAssertEqual(
            store.resolveSelection(forDeepLinkPath: "/projects/workout.md"),
            WorkspaceSidebarSelection.note(path: "projects/workout.md.md")
        )
    }

    @MainActor
    func testRevealSelectionIfOpenClearsDetailNavPath() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "projects/spiti.md"))
        let paneID = controller.activePaneID
        controller.updatePane(id: paneID) { pane in
            pane.detailNavPath = [.file(path: "projects/spiti/sub.md", autoFocus: false)]
        }
        XCTAssertEqual(controller.activePane.detailNavPath.count, 1)
        XCTAssertTrue(controller.revealSelectionIfOpen(.note(path: "projects/spiti.md")))
        XCTAssertTrue(controller.activePane.detailNavPath.isEmpty)
    }

    #if targetEnvironment(macCatalyst)
    @MainActor
    func testWorkspacePoolCommandRoutingRejectsMistypedParamsAndNeverRoutesToDetached() async throws {
        let dir = try makeTempDir()
        let pool = WorkspacePool(storageDirectory: dir, sharingEnabled: false)
        pool.registerPoolAppCommands()
        let primaryID = UUID()
        let detachedID = UUID()
        let testLocation = WorkspaceLocation.workspace(UUID())
        pool.registerWindow(primaryID, location: testLocation, isActive: false, isDetached: false)
        pool.registerWindow(detachedID, location: testLocation, isActive: true, isDetached: true)

        XCTAssertThrowsError(try JSONDecoder().decode(
            MacAppCommand.self,
            from: Data(#"{"command":"run","params":{"id":"workspace.open-uri","activate":"false"}}"#.utf8)
        ))

        let nav = await pool.handleCommand(.run(MacAppRunCommand(
            id: CommandID.openURI,
            activate: false,
            arguments: ["uri": .string("spiti://local/views/todos")]
        )))
        XCTAssertTrue(nav.ok)
        XCTAssertEqual(pool.pendingDeepLinkDelivery?.windowID, primaryID)
    }

    func testMacAppCommandServerRoundTripOverUnixSocket() async throws {
        let sockPath = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("tmp/spiti-cmd-test-\(UUID().uuidString.prefix(8)).sock")
            .path
        let commandServer = MacAppCommandServer()
        let hostBridge = MacControlHostBridge()
        defer {
            hostBridge.stop()
            commandServer.stop()
        }

        commandServer.register { command in
            if case .run(let run) = command,
               run.id == CommandID.openURI,
               run.arguments["uri"] == .string("/views/todos"),
               run.arguments[CommandParameterID.disposition] == .string("new-tab"),
               run.activate == false {
                return .success
            }
            return .failure("unexpected command: \(command)")
        }
        hostBridge.attachCommandServer(commandServer)
        let started = hostBridge.start(socketPath: sockPath, configPath: nil)
        XCTAssertTrue(started)

        let response: MacAppCommandResponse = try await Task.detached {
            let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            defer { Darwin.close(fd) }

            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                raw.initializeMemory(as: UInt8.self, repeating: 0)
                for (idx, byte) in sockPath.utf8.enumerated() {
                    raw[idx] = byte
                }
            }
            let connected = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard connected == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }

            let payload = "{\"op\":\"ui_command\",\"command\":\"run\",\"params\":{\"id\":\"workspace.open-uri\",\"arguments\":{\"uri\":\"/views/todos\",\"disposition\":\"new-tab\"},\"activate\":false}}\n"
            _ = payload.withCString { cstr in
                Darwin.write(fd, cstr, strlen(cstr))
            }

            var buf = [UInt8](repeating: 0, count: 1024)
            let n = Darwin.read(fd, &buf, buf.count)
            guard n > 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            return try JSONDecoder().decode(MacAppCommandResponse.self, from: Data(buf[0..<n]))
        }.value

        XCTAssertEqual(response, .success)
    }

    func testMacDiscoveryAndWorkspaceAddressDecoding() throws {
        let discovery = try JSONDecoder().decode(
            MacAppCommand.self, from: Data(#"{"command":"list-commands"}"#.utf8)
        )
        XCTAssertEqual(discovery, .listCommands)

        let group = UUID()
        let request = """
        {"command":"run","params":{"id":"layout.switch","allow_prompt":true,"workspace_address":"\(group.uuidString)"}}
        """
        let run = try JSONDecoder().decode(MacAppCommand.self, from: Data(request.utf8))
        XCTAssertEqual(run, .run(MacAppRunCommand(id: "layout.switch", allowPrompt: true, workspaceGroupID: group)))
    }

    func testMacAppRunCommandDecodingAndRegistry() throws {
        let decoded = try JSONDecoder().decode(
            MacAppCommand.self,
            from: Data(#"{"command":"run","params":{"id":"  App.Add-Device ","activate":false}}"#.utf8)
        )
        XCTAssertEqual(decoded, .run(MacAppRunCommand(id: CommandID.addDevice, activate: false)))

        XCTAssertThrowsError(try JSONDecoder().decode(
            MacAppCommand.self,
            from: Data(#"{"command":"run","params":{"id":"   "}}"#.utf8)
        ))

        let encoded = try JSONEncoder().encode(MacAppCommandResponse.success(result: "spiti://pair/abc"))
        let roundTripped = try JSONDecoder().decode(MacAppCommandResponse.self, from: encoded)
        XCTAssertEqual(roundTripped, .success(result: "spiti://pair/abc"))

        XCTAssertTrue(Spiti.CommandRegistry.builtIns.contains(where: { $0.id == CommandID.addDevice }))
    }
    #endif

    // MARK: - RFC 5545 .ics Export

    func testICalendarExporterProducesValidAllDayAndTimedEvents() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = utc.date(from: DateComponents(year: 2026, month: 7, day: 10, hour: 14, minute: 30))!
        let end = utc.date(from: DateComponents(year: 2026, month: 7, day: 10, hour: 16, minute: 0))!

        let allDay = makeItem(id: "date:trips/crete.md", path: "trips/crete.md", title: "Arrival, Crete; Day 1\rBonus", propertyKey: "date", propertyType: .date, start: start, end: start, isAllDay: true)
        let timed = makeItem(id: "range:trips/dinner.md", path: "trips/dinner.md", title: "Dinner", propertyKey: "date-range", propertyType: .dateRange, start: start, end: end, isAllDay: false)

        let data = try XCTUnwrap(ICalendarExporter.export(
            items: [allDay, timed],
            viewTitle: "Summer\rTrip",
            workspaceName: nil,
            now: start,
            calendar: utc
        ))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))

        XCTAssertTrue(text.contains("BEGIN:VCALENDAR\r\n"))
        XCTAssertTrue(text.contains("END:VCALENDAR\r\n"))
        XCTAssertTrue(text.contains("DTSTART;VALUE=DATE:20260710\r\n"))
        XCTAssertTrue(text.contains("DTEND;VALUE=DATE:20260711\r\n"))
        XCTAssertTrue(text.contains("SUMMARY:Arrival\\, Crete\\; Day 1\\nBonus\r\n"))
        XCTAssertTrue(text.contains("X-WR-CALNAME:Summer\\nTrip\r\n"))
        XCTAssertFalse(text.replacingOccurrences(of: "\r\n", with: "").contains("\r"))
        XCTAssertTrue(text.contains("DTSTART:20260710T143000Z\r\n"))
        XCTAssertTrue(text.contains("DTEND:20260710T160000Z\r\n"))
        XCTAssertTrue(text.contains("URL:spiti://local/"))
        XCTAssertEqual(ICalendarExporter.suggestedFilename(for: "Summer Trip"), "summer-trip.ics")
    }

    func testICalendarExporterUsesGregorianDatesEvenUnderNonGregorianCalendarAndReturnsNilWhenEmpty() throws {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = TimeZone(secondsFromGMT: 0)!
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = gregorian.date(from: DateComponents(year: 2026, month: 7, day: 10))!
        let item = makeItem(id: "date:a.md", path: "a.md", title: "Trip", start: start, end: start, isAllDay: true)

        let data = try XCTUnwrap(ICalendarExporter.export(
            items: [item],
            viewTitle: "Calendar",
            workspaceName: nil,
            now: start,
            calendar: buddhist
        ))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("DTSTART;VALUE=DATE:20260710\r\n"))
        XCTAssertTrue(text.contains("DTEND;VALUE=DATE:20260711\r\n"))

        XCTAssertNil(ICalendarExporter.export(items: [], viewTitle: "Empty", workspaceName: nil, now: start))
    }

    func testTimedSegmentUsesWallClockMinutesAcrossSpringForwardDST() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let start = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 9, minute: 0)))
        let end = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 10, minute: 30)))
        let item = makeItem(id: "range:dst.md", path: "dst.md", title: "Breakfast", start: start, end: end, isAllDay: false)

        let segment = try XCTUnwrap(item.timedSegment(on: start, calendar: cal))
        XCTAssertEqual(segment.startMinute, 9 * 60)
        XCTAssertEqual(segment.endMinute, 10 * 60 + 30)
    }

    func testICalendarExporterFoldsLongLinesAndSanitizesUID() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 7, day: 10)))
        let longPath = "projects/summer-vacation-2026/crete-itinerary/very-long-note-filename-exceeding-seventy-five-octets.md"
        let item = makeItem(id: "date:\(longPath)", path: longPath, title: "Trip", start: start, end: start, isAllDay: true)
        let data = try XCTUnwrap(ICalendarExporter.export(
            items: [item],
            viewTitle: "Calendar",
            workspaceName: "Personal",
            now: start,
            calendar: cal
        ))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        for rawLine in text.components(separatedBy: "\r\n") where !rawLine.isEmpty {
            XCTAssertLessThanOrEqual(rawLine.utf8.count, 75, "Line exceeded 75 octets: \(rawLine)")
        }
        let unfolded = text.replacingOccurrences(of: "\r\n ", with: "")
        XCTAssertTrue(unfolded.contains("URL:spiti://personal/"))
        let uidLine = try XCTUnwrap(unfolded.components(separatedBy: "\r\n").first { $0.hasPrefix("UID:") })
        XCTAssertFalse(uidLine.contains("/"))
        XCTAssertFalse(uidLine.contains(" "))
    }
}
