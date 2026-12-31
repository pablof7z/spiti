import Foundation
import SpitiCore

/// Registers app-owned commands when SpitiApp configures its window actions.
@MainActor
enum SpitiAppCommandRegistration {
    static func register(
        opener: AppWindowOpener,
        canOpenSettings: @escaping @MainActor () -> Bool,
        openSettings: @escaping @MainActor () -> Void
    ) {
        let router = WorkspaceCommandRouter.shared
        router.setWindowOpener(opener)
        router.registerAppCommand(AppCommandRegistration(
            id: CommandID.newWindow,
            executionMode: "ui",
            isAvailable: { true },
            unavailableReason: { nil },
            perform: { _, _, _ in
                let request = NewWindowOpenRequest()
                opener.openNewWindow(request)
                let newSceneID = await router.waitForNewWindowRequest(request.requestID, timeout: .seconds(5))
                return .executed(CommandOutputSchemas.windowValue(
                    window: ActiveSceneTracker.shared.windowHandle(for: newSceneID)
                ))
            }
        ))
        #if targetEnvironment(macCatalyst)
        router.registerAppCommand(AppCommandRegistration(
            id: CommandID.settings,
            executionMode: "ui",
            isAvailable: canOpenSettings,
            unavailableReason: { "Settings unavailable" },
            perform: { _, _, _ in
                openSettings()
                return .executed(nil)
            }
        ))
        router.registerAppCommand(AppCommandRegistration(
            id: CommandID.editorToggleToolbar,
            executionMode: "ui",
            isAvailable: { true },
            unavailableReason: { nil },
            perform: { _, _, _ in
                EditorPreferencesStore.shared.toggleToolbar()
                return .executed(nil)
            }
        ))
        #endif
    }
}
