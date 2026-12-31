import Combine
import Foundation
import SwiftUI
import XCTest
@testable import SpitiExtensionPoints

private struct DemoPanePayload: PanePayload {
    static let paneKind = "demo.pane"
    let zKey: String
    let aKey: Int
}

@MainActor
final class SpitiExtensionPointsTests: XCTestCase {
    func testPaneCodecDeterministicSortedKeysAndDescriptorIdentity() throws {
        let p1 = DemoPanePayload(zKey: "zeta", aKey: 42)
        let encoded = try PaneCodec.encode(p1)
        XCTAssertEqual(encoded, #"{"aKey":42,"zKey":"zeta"}"#)

        let decoded = try PaneCodec.decode(DemoPanePayload.self, from: encoded)
        XCTAssertEqual(decoded, p1)

        let desc = try PaneDescriptor(payload: p1, title: "Initial", systemImage: "doc")
        XCTAssertEqual(desc.kind, "demo.pane")
        let renamed = desc.updatingTitle("Updated Title")
        XCTAssertEqual(renamed.title, "Updated Title")
        XCTAssertTrue(desc.matchesTarget(of: renamed), "matchesTarget must ignore mutable title")

        let changedPayload = try desc.withUpdatedPayload(DemoPanePayload(zKey: "beta", aKey: 42))
        XCTAssertFalse(desc.matchesTarget(of: changedPayload))
    }

    func testPaneRegistryTypedContextAndLifecycle() throws {
        let registry = PaneRegistry()
        var closedIDs: [UUID] = []
        var capturedUpdatedJSON: String?

        registry.register(
            DemoPanePayload.self,
            presentation: { _, payload, _ in
                PanePresentation(subtitle: "a=\(payload.aKey)", icon: .systemSymbol("star"))
            },
            duplicateForSplit: { _, payload, _ in
                DemoPanePayload(zKey: payload.zKey, aKey: payload.aKey + 1)
            },
            onClose: { ids in closedIDs.append(contentsOf: ids) },
            makeView: { payload, ctx in
                ctx.updatePayload(DemoPanePayload(zKey: payload.zKey, aKey: 99))
                return AnyView(Text(payload.zKey))
            }
        )

        let paneID = UUID()
        let desc = try PaneDescriptor(payload: DemoPanePayload(zKey: "hello", aKey: 7), title: "Demo", systemImage: "doc")

        XCTAssertTrue(registry.canHandle(kind: "demo.pane"))
        XCTAssertEqual(registry.presentation(paneID: paneID, descriptor: desc), PanePresentation(subtitle: "a=7", icon: .systemSymbol("star")))

        let view = registry.makeView(
            descriptor: desc,
            rawContext: RawPaneContext(
                paneID: paneID,
                isActive: true,
                updatePayloadJSON: { capturedUpdatedJSON = $0 }
            )
        )
        XCTAssertNotNil(view)
        XCTAssertEqual(capturedUpdatedJSON, #"{"aKey":99,"zKey":"hello"}"#)

        let duplicated = try XCTUnwrap(registry.duplicateForSplit(sourcePaneID: paneID, descriptor: desc))
        XCTAssertEqual(try duplicated.decodePayload(DemoPanePayload.self).aKey, 8)

        registry.notifyClosed([paneID])
        XCTAssertEqual(closedIDs, [paneID])
    }

    func testURLRouteRegistryAndLinkInvalidator() throws {
        let registry = URLRouteRegistry()
        let desc = try PaneDescriptor(payload: DemoPanePayload(zKey: "item-1", aKey: 1), title: "Item", systemImage: "waveform")

        registry.register(
            schemes: ["DemoScheme"],
            resolve: { url in
                if url.host == "open" {
                    return .pane(descriptor: desc, actionTitle: "Open Demo", capabilities: .allPaneTargets(default: .newTab))
                }
                return .invalid
            },
            linkPresentation: { url in
                LinkPresentation(title: url.host, icon: .systemSymbol("link"))
            }
        )

        let validURL = try XCTUnwrap(URL(string: "demoscheme://open"))
        let otherURL = try XCTUnwrap(URL(string: "https://example.com"))

        XCTAssertEqual(
            registry.resolve(validURL),
            .pane(descriptor: desc, actionTitle: "Open Demo", capabilities: .allPaneTargets(default: .newTab))
        )
        XCTAssertEqual(registry.resolve(otherURL), .unhandled)
        XCTAssertEqual(registry.linkPresentation(for: validURL)?.title, "open")
        XCTAssertNil(registry.linkPresentation(for: otherURL))

        var invalidations = 0
        registry.linkInvalidator.onInvalidate = { invalidations += 1 }
        XCTAssertEqual(registry.linkInvalidator.revision, 0)
        registry.linkInvalidator.invalidate()
        XCTAssertEqual(registry.linkInvalidator.revision, 1)
        XCTAssertEqual(invalidations, 1)
    }

    func testCommandRegistryValidationPrefixingAndDynamicParameters() async throws {
        let registry = CommandRegistry()
        let headless = HeadlessCommandDescriptor(moduleID: "mod", actionID: "sync")
        registry.registerHeadlessAction(headless)

        registry.register(.init(
            moduleID: "mod",
            displayName: "Module",
            commands: {
                [
                    LauncherCommand(id: "open", title: "Open Thing", systemImage: "star", perform: { _ in nil }),
                    LauncherCommand(id: "sync", title: "Module: Sync Now", systemImage: "arrow.clockwise", headlessAction: headless, perform: { _ in nil }),
                ]
            },
            completeArgument: { commandID, paramID, query, _ in
                [CommandCompletion(id: "\(commandID):\(paramID):\(query)", title: query)]
            },
            dynamicParameters: { commandID, selectorID, value in
                DynamicParameterGroup(
                    parentParameterID: selectorID,
                    parameters: [CommandParameter(id: "\(commandID).\(value.displayText)", placeholder: "Arg", kind: .text)]
                )
            },
            displayTitle: { _, _, value in "Label(\(value.displayText))" }
        ))

        let validated = try registry.validatedCommands()
        XCTAssertEqual(validated.map(\.canonicalCommandID), ["mod.open", "mod.sync"])
        XCTAssertEqual(validated.map(\.displayTitle), ["Module: Open Thing", "Module: Sync Now"])
        XCTAssertEqual(registry.compiledHeadlessAction(moduleID: "mod", actionID: "sync"), headless)

        let completions = await registry.completeArgument(canonicalCommandID: "mod.open", parameterID: "target", query: "abc")
        XCTAssertEqual(completions.map(\.id), ["open:target:abc"])

        let dyn = await registry.dynamicParameters(for: "mod.open", selectorParameterID: "kind", selectorValue: .string("fast"))
        XCTAssertEqual(dyn.parameters.map(\.id), ["open.fast"])

        XCTAssertEqual(registry.displayTitle(for: "mod.open", parameterID: "kind", value: .string("x")), "Label(x)")

        // Duplicate canonical ID must be rejected by validatedCommands().
        registry.register(.init(
            moduleID: "mod",
            displayName: "Module",
            commands: { [LauncherCommand(id: "open", title: "Dup", systemImage: "star", perform: { _ in nil })] }
        ))
        XCTAssertThrowsError(try registry.validatedCommands()) { error in
            XCTAssertEqual(error as? CommandValidationError, .duplicateCanonicalID("mod.open"))
        }
    }

    func testChromeRegistrySidebarAccessoryLifecycleAndSettings() {
        let chrome = ChromeRegistry()
        var lifecycleEvents: [Bool] = []

        chrome.registerAppSettings {
            AppSettingsEntry(id: "demo", title: "Demo", systemImage: "gear", content: AnyView(EmptyView()))
        }
        XCTAssertEqual(chrome.appSettingsEntries().map(\.id), ["demo"])

        chrome.registerSidebarAccessory(moduleID: "demo") { active, sink in
            lifecycleEvents.append(active)
            if active {
                sink.replaceAccessories([
                    SidebarAccessory(id: "mini", title: "Playing", icon: .systemSymbol("waveform")),
                ])
            } else {
                sink.replaceAccessories([])
            }
        }

        XCTAssertEqual(lifecycleEvents, [])
        XCTAssertTrue(chrome.sidebarAccessoriesSubject.value.isEmpty)

        chrome.acquireSidebarAccessoryObserver()
        chrome.acquireSidebarAccessoryObserver()
        XCTAssertEqual(lifecycleEvents, [true])
        XCTAssertEqual(chrome.sidebarAccessoriesSubject.value.map(\.id), [ScopedID(moduleID: "demo", id: "mini")])

        chrome.releaseSidebarAccessoryObserver()
        XCTAssertEqual(lifecycleEvents, [true], "Second observer still mounted")

        chrome.releaseSidebarAccessoryObserver()
        XCTAssertEqual(lifecycleEvents, [true, false])
        XCTAssertTrue(chrome.sidebarAccessoriesSubject.value.isEmpty)
    }

    func testModuleProcessResourcesReusesInstanceAndTearsDown() {
        final class FakePool {
            var tornDown = false
        }

        let resources = ModuleProcessResources()
        let first = resources.resource(FakePool.self, make: { FakePool() }, onTeardown: { $0.tornDown = true })
        let second = resources.resource(FakePool.self, make: { FakePool() }, onTeardown: { $0.tornDown = true })
        XCTAssertTrue(first === second)
        XCTAssertFalse(first.tornDown)

        resources.teardownAll()
        XCTAssertTrue(first.tornDown)
        XCTAssertNil(resources.existingResource(FakePool.self))
    }

    func testSceneRouterUUIDTokenUnregisterSafetyAndCommandSceneRouting() async {
        let host = ExtensionHost()
        var openedBySceneA: [String] = []
        var openedBySceneB: [String] = []

        let tokenA1 = host.registerScene(id: "scene-a", router: SceneRouter(openPath: { path, _ in
            openedBySceneA.append("old:\(path)")
        }))
        // Replacement mount with same scene ID before stale onDisappear fires.
        let tokenA2 = host.registerScene(id: "scene-a", router: SceneRouter(openPath: { path, _ in
            openedBySceneA.append("new:\(path)")
        }))
        let tokenB = host.registerScene(id: "scene-b", router: SceneRouter(openPath: { path, _ in
            openedBySceneB.append(path)
        }))

        // Stale unregister must NOT remove replacement scene-a.
        host.unregisterScene(id: "scene-a", token: tokenA1)
        await host.withCommandScene("scene-a") {
            host.navigation.openPath("/notes/from-a", disposition: nil)
        }
        await host.withCommandScene("scene-b") {
            host.navigation.openPath("/notes/from-b", disposition: nil)
        }

        XCTAssertEqual(openedBySceneA, ["new:/notes/from-a"])
        XCTAssertEqual(openedBySceneB, ["/notes/from-b"])

        // Matching token unregisters cleanly.
        host.unregisterScene(id: "scene-a", token: tokenA2)
        host.unregisterScene(id: "scene-b", token: tokenB)
        XCTAssertNil(host.sceneRouter())
    }

    func testClosedOrReplacedCommandSceneReturnsNilInsteadOfFallingThrough() async {
        let host = ExtensionHost()
        var openedByB: [String] = []
        var openedByAReplacement: [String] = []

        let tokenA = host.registerScene(id: "scene-a", router: SceneRouter(openPath: { _, _ in }))
        _ = host.registerScene(id: "scene-b", router: SceneRouter(openPath: { path, _ in
            openedByB.append(path)
        }))

        // 1. Explicit unknown scene ID must return nil instead of falling through to scene-b.
        XCTAssertNil(host.sceneRouter(for: "nonexistent-scene"))

        // 2. Closing a bound command scene mid-command must return nil, never fall through to scene-b.
        await host.withCommandScene("scene-a") {
            host.unregisterScene(id: "scene-a", token: tokenA)
            XCTAssertNil(host.sceneRouter())
            host.navigation.openPath("/notes/should-not-hit-b", disposition: nil)
        }
        XCTAssertTrue(openedByB.isEmpty)

        // 3. Replacing a bound command scene with a new token mid-command must return nil for the old binding.
        _ = host.registerScene(id: "scene-a", router: SceneRouter(openPath: { _, _ in }))
        await host.withCommandScene("scene-a") {
            _ = host.registerScene(id: "scene-a", router: SceneRouter(openPath: { path, _ in
                openedByAReplacement.append(path)
            }))
            XCTAssertNil(host.sceneRouter())
            host.navigation.openPath("/notes/should-not-hit-replacement", disposition: nil)
        }
        XCTAssertTrue(openedByAReplacement.isEmpty)
        XCTAssertTrue(openedByB.isEmpty)
    }

    func testPresentSheetInCommandSceneDismissesSameSceneAfterCommandReturns() {
        let host = ExtensionHost()
        var presentedInA = 0
        var dismissedInA = 0
        var dismissedInB = 0
        var onDismissCalls = 0
        var capturedDismissA: (@MainActor () -> Void)?

        _ = host.registerScene(
            id: "scene-a",
            router: SceneRouter(
                presentSheet: { _, onDismiss in
                    presentedInA += 1
                    capturedDismissA = onDismiss
                },
                dismissSheet: {
                    dismissedInA += 1
                    let cb = capturedDismissA
                    capturedDismissA = nil
                    cb?()
                }
            )
        )
        // Register scene-b second so scene-b is the most-recently-active scene.
        _ = host.registerScene(
            id: "scene-b",
            router: SceneRouter(
                dismissSheet: {
                    dismissedInB += 1
                }
            )
        )

        host.withCommandScene("scene-a") {
            host.navigation.presentSheet(AnyView(EmptyView())) {
                onDismissCalls += 1
            }
        }
        XCTAssertEqual(presentedInA, 1)

        // After withCommandScene returns, scene-b is most-recent, but dismissSheet() must dismiss scene-a.
        host.navigation.dismissSheet()
        XCTAssertEqual(dismissedInA, 1)
        XCTAssertEqual(dismissedInB, 0)
        XCTAssertEqual(onDismissCalls, 1)
    }
}
