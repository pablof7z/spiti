import Foundation
import NotesPeer
import SpitiPluginKit

struct WorkspaceCommandRevision: Equatable, Sendable {
    let path: String
    let revision: String
    var resolvedDocument: String? = nil

    func matches(_ notes: LocalNotes) -> Bool {
        if let resolvedDocument {
            guard let file = try? notes.readResolvedCommandFile(path: path) else { return false }
            return file.revision == revision && file.document == resolvedDocument
        }
        return (try? notes.readCommandFile(path: path))?.revision == revision
    }
}

enum WorkspaceCommandFileBridge {
    private struct Document: Decodable {
        let version: Int
        let body: Body
    }

    private struct Body: Decodable {
        let title: String
        let icon: String?
        let steps: [Step]
    }

    private struct Step: Decodable {
        let number: Int
        let command: String
        let bindings: [String: Binding]
    }

    private struct Binding: Decodable {
        let kind: String
        let value: CommandValue?
        let step: Int?
        let field: String?
    }

    struct SavedCommand {
        let revision: WorkspaceCommandRevision
        let title: String
        let icon: String?
        let steps: [CommandPipelineStep]

        var id: String { revision.path }
    }

    private enum FileError: LocalizedError {
        case needsRepair
        case changed
        case dynamicSchemaUnavailable(String)

        var errorDescription: String? {
            switch self {
            case .changed:
                return "The saved command changed. Reopen it before editing."
            case .needsRepair:
                return "This saved command has a binding that needs repair."
            case .dynamicSchemaUnavailable(let id):
                return "Saved command schema verification is unavailable for \(id)."
            }
        }
    }

    static func contains(_ id: String) -> Bool {
        id.hasPrefix("/.commands/")
    }

    static func create(
        _ pipeline: CommandPipeline,
        descriptor: (String) -> ExecutableCommandDescriptor?,
        in notes: LocalNotes
    ) throws -> String {
        if let dynamicStep = pipeline.steps.first(where: { step in
            descriptor(step.commandID)?.parameters.contains { $0.definesDynamicParameters == true } == true
        }) {
            throw FileError.dynamicSchemaUnavailable(dynamicStep.commandID)
        }
        let prepared = pipeline.preparedForSaving(previous: nil)
        let steps = prepared.steps
        let numbers = steps.indices.map { index in
            steps[index].inputNumber ?? index
        }
        let encodedSteps = try steps.enumerated().map { index, step -> CommandValue in
            let parameters = descriptor(step.commandID)?.parameters ?? []
            var bindings: [String: CommandValue] = [:]
            for (key, argument) in step.arguments {
                switch argument {
                case .literal(let value):
                    bindings[key] = try encodedLiteral(value, parameter: parameters.first { $0.id == key }, in: notes)
                case .output(let source, let field):
                    guard source >= 0, source < index else { throw FileError.needsRepair }
                    bindings[key] = .object([
                        "kind": .string("output"), "step": .int(Int64(numbers[source])), "field": .string(field),
                    ])
                }
            }
            return .object([
                "number": .int(Int64(numbers[index])), "command": .string(step.commandID),
                "bindings": .object(bindings),
            ])
        }
        var body: [String: CommandValue] = [
            "title": .string(prepared.title), "steps": .array(encodedSteps),
            "next_input_number": .int(Int64((numbers.max() ?? -1) + 1)),
        ]
        if let icon = prepared.icon { body["icon"] = .string(icon) }
        let data = try JSONEncoder().encode(CommandValue.object(body))
        return try notes.createCommandFile(
            operation: UUID().uuidString, body: String(decoding: data, as: UTF8.self)
        ).path
    }

    private static func encodedLiteral(
        _ value: CommandValue, parameter: CommandParameter?, in notes: LocalNotes
    ) throws -> CommandValue {
        let literal = CommandValue.object(["kind": .string("literal"), "value": value])
        guard let raw = value.nonEmptyTrimmedString else { return literal }
        switch parameter?.semanticType {
        case .path where raw.hasPrefix("/"):
            guard let anchor = try notes.commandNoteAnchor(path: raw) else { return literal }
            return .object(["kind": .string("note_path"), "note": .string(anchor)])
        case .uri:
            let path: String
            let fragment: String?
            switch WorkspaceURIAddress(raw).destination {
            case .logicalPath where raw.hasPrefix("/"):
                let parts = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
                path = String(parts[0])
                fragment = parts.count == 2 ? String(parts[1]) : nil
            case .workspace(.note(let link)) where link.workspaceAddress == .defaultLocal && link.disposition == nil:
                path = link.path
                fragment = link.itemID
            default:
                return literal
            }
            guard let anchor = try notes.commandNoteAnchor(path: path) else { return literal }
            return .object([
                "kind": .string("workspace_uri"), "note": .string(anchor),
                "fragment": fragment.flatMap { $0.isEmpty ? nil : .string($0) } ?? .null,
            ])
        default:
            return literal
        }
    }

    static func rename(_ command: SavedCommand, to title: String, in notes: LocalNotes) throws {
        try updateMetadata(command, title: title, icon: nil, replaceIcon: false, in: notes)
    }

    static func updateMetadata(
        _ command: SavedCommand, title: String?, icon: String?, replaceIcon: Bool, in notes: LocalNotes
    ) throws {
        let file = try notes.readCommandFile(path: command.id)
        guard file.revision == command.revision.revision else { throw FileError.changed }
        let value = try JSONDecoder().decode(CommandValue.self, from: Data(file.document.utf8))
        guard case .object(var document) = value, case .object(var body) = document["body"] else {
            throw FileError.needsRepair
        }
        if let title { body["title"] = .string(title) }
        if replaceIcon { body["icon"] = CommandPipeline.normalizedIcon(icon).map(CommandValue.string) }
        document["body"] = .object(body)
        let data = try JSONEncoder().encode(CommandValue.object(document))
        _ = try notes.replaceCommandFile(
            path: command.id, revision: command.revision.revision, document: String(decoding: data, as: UTF8.self)
        )
    }

    static func read(_ path: String, from notes: LocalNotes, resolveBindings: Bool = false) throws -> SavedCommand {
        let file = try resolveBindings ? notes.readResolvedCommandFile(path: path) : notes.readCommandFile(path: path)
        let document = try JSONDecoder().decode(Document.self, from: Data(file.document.utf8))
        guard document.version == 1 else { throw FileError.needsRepair }
        var indices: [Int: Int] = [:]
        let steps = try document.body.steps.enumerated().map { index, step in
            var arguments: [String: CommandStepArgument] = [:]
            for (key, binding) in step.bindings {
                switch binding.kind {
                case "literal":
                    arguments[key] = .literal(binding.value ?? .null)
                case "output":
                    guard let number = binding.step, let source = indices[number],
                          let field = binding.field else { throw FileError.needsRepair }
                    arguments[key] = .output(stepIndex: source, field: field)
                case "note_path" where !resolveBindings, "workspace_uri" where !resolveBindings:
                    continue
                default:
                    throw FileError.needsRepair
                }
            }
            indices[step.number] = index
            return CommandPipelineStep(commandID: step.command, arguments: arguments, inputNumber: step.number)
        }
        return SavedCommand(
            revision: WorkspaceCommandRevision(
                path: file.path, revision: file.revision, resolvedDocument: resolveBindings ? file.document : nil
            ),
            title: document.body.title, icon: document.body.icon, steps: steps
        )
    }
}
