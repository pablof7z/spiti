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
            producesOutput: false,
            isAvailable: { true },
            unavailableReason: { nil },
            perform: { _, _ in
                opener.openNewWindow()
                return .executed(nil)
            }
        ))
        #if targetEnvironment(macCatalyst)
        router.registerAppCommand(AppCommandRegistration(
            id: CommandID.settings,
            executionMode: "ui",
            producesOutput: false,
            isAvailable: canOpenSettings,
            unavailableReason: { "Settings unavailable" },
            perform: { _, _ in
                openSettings()
                return .executed(nil)
            }
        ))
        router.registerAppCommand(AppCommandRegistration(
            id: CommandID.editorToggleToolbar,
            executionMode: "ui",
            producesOutput: false,
            isAvailable: { true },
            unavailableReason: { nil },
            perform: { _, _ in
                EditorPreferencesStore.shared.toggleToolbar()
                return .executed(nil)
            }
        ))
        if let openFolder = opener.openFolderPicker {
            router.registerAppCommand(AppCommandRegistration(
                id: CommandID.openFolder,
                executionMode: "ui",
                producesOutput: false,
                supportsPipelineExecution: false,
                isAvailable: { true },
                unavailableReason: { nil },
                perform: { _, _ in
                    openFolder()
                    return .executed(nil)
                }
            ))
        }
        #endif
    }
}
