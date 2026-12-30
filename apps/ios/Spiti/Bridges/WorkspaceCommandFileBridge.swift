import Foundation
import NotesPeer
import SpitiPluginKit

struct WorkspaceCommandRevision: Equatable, Sendable {
    let path: String
    let revision: String

    func matches(_ notes: LocalNotes) -> Bool {
        (try? notes.readCommandFile(path: path))?.revision == revision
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
            let bindings = try step.arguments.mapValues { argument -> CommandValue in
                switch argument {
                case .literal(let value):
                    return .object(["kind": .string("literal"), "value": value])
                case .output(let source, let field):
                    guard source >= 0, source < index else { throw FileError.needsRepair }
                    return .object(["kind": .string("output"), "step": .int(Int64(numbers[source])), "field": .string(field)])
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

    static func read(_ path: String, from notes: LocalNotes) throws -> SavedCommand {
        let file = try notes.readCommandFile(path: path)
        let document = try JSONDecoder().decode(Document.self, from: Data(file.document.utf8))
        guard document.version == 1 else { throw FileError.needsRepair }
        var indices: [Int: Int] = [:]
        let steps = try document.body.steps.enumerated().map { index, step in
            let arguments = try step.bindings.mapValues { binding -> CommandStepArgument in
                switch binding.kind {
                case "literal":
                    return .literal(binding.value ?? .null)
                case "output":
                    guard let number = binding.step, let source = indices[number],
                          let field = binding.field else { throw FileError.needsRepair }
                    return .output(stepIndex: source, field: field)
                default:
                    throw FileError.needsRepair
                }
            }
            indices[step.number] = index
            return CommandPipelineStep(commandID: step.command, arguments: arguments, inputNumber: step.number)
        }
        return SavedCommand(
            revision: WorkspaceCommandRevision(path: file.path, revision: file.revision),
            title: document.body.title, icon: document.body.icon, steps: steps
        )
    }
}
