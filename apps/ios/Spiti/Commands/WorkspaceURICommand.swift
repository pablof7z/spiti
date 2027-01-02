import Foundation
import SpitiExtensionPoints
import SwiftUI
import SpitiCore

/// Validates the wire values for `workspace.open-uri` once at ingress.
struct OpenURIArguments {
    enum Parameter: String {
        case uri
    }

    static func placedPane(_ result: CommandDispatchResult) -> Bool {
        result.returnedValue?.field("pane")?.stringValue != nil
    }

    static func workspaceResult(uri: String, outcome: CommandDispatchResult) -> CommandDispatchResult {
        guard outcome.isExecuted else { return outcome }
        if case .object = outcome.returnedValue {
            return outcome
        }
        return .executed(CommandOutputSchemas.workspaceObjectValue(path: nil, uri: uri, pane: nil))
    }

    static func systemResult(_ outcome: WorkspaceNavigator.SystemURIOpenOutcome) -> CommandDispatchResult {
        switch outcome {
        case .opened(let url):
            return .executed(CommandOutputSchemas.workspaceObjectValue(path: nil, uri: url.absoluteString, pane: nil))
        case .unavailable(let reason): return .unavailable(reason: reason)
        case .failed(let reason): return .failed(reason: reason)
        }
    }

    let uri: String
    let explicitTarget: OpenURITarget?
    let resolvedTarget: OpenURITarget

    var explicitDisposition: Disposition? { explicitTarget?.disposition }
    var liveHandle: LiveTargetHandle? { explicitTarget?.liveHandle }
    var hasPaneOptions: Bool { liveHandle != nil || explicitDisposition?.splitSize != nil }

    static var supportedDispositionKinds: [DispositionKind] {
        #if targetEnvironment(macCatalyst)
        DispositionKind.wireKinds
        #else
        [.currentPane]
        #endif
    }

    struct InvalidValue: LocalizedError {
        let parameter: String
        let expected: String

        var errorDescription: String? { "Invalid \(parameter): expected \(expected)." }
    }

    init(_ arguments: [String: CommandValue]) throws {
        guard let rawURI = arguments[Parameter.uri.rawValue], rawURI != .null,
              let resolvedURI = rawURI.nonEmptyTrimmedString else {
            throw InvalidValue(parameter: Parameter.uri.rawValue, expected: "a path or URI")
        }
        uri = resolvedURI

        if let rawDisp = arguments[CommandParameterID.disposition], rawDisp != .null {
            guard let str = rawDisp.nonEmptyTrimmedString,
                  let parsed = OpenURITarget(str) else {
                throw InvalidValue(
                    parameter: CommandParameterID.disposition,
                    expected: "a canonical disposition or live pane/tab handle"
                )
            }
            explicitTarget = parsed
            resolvedTarget = parsed
        } else {
            explicitTarget = nil
            resolvedTarget = .disposition(.currentPane)
        }
    }
}
