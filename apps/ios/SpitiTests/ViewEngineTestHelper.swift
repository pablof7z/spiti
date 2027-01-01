import Foundation
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import NotesPeer
@testable import Spiti
@testable import SpitiCore

enum ViewEngineTestHelper {
    /// Creates a temporary `LocalNotes` populated with `files` (and optional `propertyTypes`),
    /// runs `body`, and cleans up the temp directory.
    static func withNotes(
        files: [String: String],
        propertyTypes: [String: PropertyType] = [:],
        _ body: (LocalNotes) throws -> Void
    ) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ViewEngineTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let notes = try LocalNotes.open(path: dir.appendingPathComponent("notes.sqlite3").path)
        for (path, text) in files.sorted(by: { $0.key < $1.key }) {
            try notes.saveNote(path: path, markdown: text)
        }
        for (key, type) in propertyTypes {
            try notes.setPropertyType(key: key, valueType: type.rawValue)
        }
        try body(notes)
    }

    static func evaluate(
        files: [String: String],
        view: WorkspaceView,
        extraSearchText: String = "",
        options: ViewEngineBridge.EvalOptions = ViewEngineBridge.EvalOptions(),
        propertyTypes: [String: PropertyType] = [:]
    ) throws -> ViewEvaluationResult {
        var result = ViewEvaluationResult.empty
        try withNotes(files: files, propertyTypes: propertyTypes) { notes in
            var opts = options
            if !extraSearchText.isEmpty {
                opts.extraSearchText = extraSearchText
            }
            result = ViewEngineBridge.evaluateView(notes: notes, view: view, options: opts)
        }
        return result
    }
}
