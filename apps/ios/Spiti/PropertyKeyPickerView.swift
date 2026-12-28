import SpitiPluginKit
import SwiftUI

/// Step 1 of the Properties filter flow: lets the user search existing frontmatter property keys
/// used in this group or enter any new key, then drills into `FilterCriterionEditorView` for that key.
struct PropertyKeyPickerView: View {
    @ObservedObject var store: WorkspaceStore
    var onSubmitKey: ((String) -> Void)? = nil

    @State private var searchText = ""
    @State private var liveMetadataRevision: UInt64 = 0

    struct PropertyKeyOption: Identifiable, Equatable {
        let key: String
        let label: String?
        let count: Int
        let isPluginComputed: Bool

        var id: String { key }
    }

    static func filterPropertyKeys(
        _ keys: [WorkspacePropertyKeySummary],
        matching rawQuery: String
    ) -> [WorkspacePropertyKeySummary] {
        let options = keys.map { PropertyKeyOption(key: $0.key, label: nil, count: $0.count, isPluginComputed: false) }
        return filterPropertyKeyOptions(options, matching: rawQuery).map {
            WorkspacePropertyKeySummary(key: $0.key, count: $0.count)
        }
    }

    static func filterPropertyKeyOptions(
        _ options: [PropertyKeyOption],
        matching rawQuery: String
    ) -> [PropertyKeyOption] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return options }
        let foldedQuery = trimmed.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let typoQuery = TypoQuery(trimmed)
        return options
            .compactMap { option -> (option: PropertyKeyOption, score: Int)? in
                let foldedKey = option.key.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                var bestScore: Int?
                if let match = QuickOpenFuzzyMatcher.match(query: foldedQuery, candidate: foldedKey) {
                    bestScore = match.score
                }
                if let label = option.label {
                    let foldedLabel = label.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                    if let labelMatch = QuickOpenFuzzyMatcher.match(query: foldedQuery, candidate: foldedLabel) {
                        bestScore = max(bestScore ?? Int.min, labelMatch.score)
                    }
                }
                if let score = bestScore {
                    return (option, score)
                }
                if typoQuery?.matches(option.key) == true || (option.label.map { typoQuery?.matches($0) == true } ?? false) {
                    return (option, Int.min / 2)
                }
                return nil
            }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.option.count != rhs.option.count { return lhs.option.count > rhs.option.count }
                return lhs.option.key.localizedCaseInsensitiveCompare(rhs.option.key) == .orderedAscending
            }
            .map(\.option)
    }

    private var allKeyOptions: [PropertyKeyOption] {
        var optionsByCanonical: [String: PropertyKeyOption] = [:]
        var orderedCanonicals: [String] = []
        for summary in store.index.propertyKeySummaries() {
            let canonical = WorkspaceSearchIndex.canonicalPropertyKey(summary.key)
            if optionsByCanonical[canonical] == nil {
                orderedCanonicals.append(canonical)
            }
            let persistedLabel = store.pluginHost.persistedPluginPropertyDescriptor(forKey: summary.key)?.label
            optionsByCanonical[canonical] = PropertyKeyOption(
                key: summary.key,
                label: (persistedLabel?.isEmpty == false) ? persistedLabel : nil,
                count: summary.count,
                isPluginComputed: false
            )
        }
        let liveProperties = store.liveQueryPropertiesByPath
        for descriptor in store.pluginHost.computedPropertyDescriptors {
            let canonical = WorkspaceSearchIndex.canonicalPropertyKey(descriptor.key)
            let count = liveProperties.values.reduce(into: 0) { acc, fields in
                if fields[canonical] != nil { acc += 1 }
            }
            if optionsByCanonical[canonical] == nil {
                orderedCanonicals.append(canonical)
            }
            optionsByCanonical[canonical] = PropertyKeyOption(
                key: descriptor.key,
                label: descriptor.label,
                count: count,
                isPluginComputed: true
            )
        }
        return orderedCanonicals.compactMap { optionsByCanonical[$0] }
    }

    private var filteredKeys: [PropertyKeyOption] {
        Self.filterPropertyKeyOptions(allKeyOptions, matching: searchText)
    }

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var exactExistingKey: String? {
        guard !trimmedQuery.isEmpty else { return nil }
        return allKeyOptions.first { $0.key.caseInsensitiveCompare(trimmedQuery) == .orderedSame }?.key
    }

    var body: some View {
        let _ = liveMetadataRevision
        List {
            Section {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Search or enter property", text: $searchText)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.next)
                        .onSubmit {
                            guard !trimmedQuery.isEmpty else { return }
                            onSubmitKey?(exactExistingKey ?? trimmedQuery)
                        }
                        .accessibilityIdentifier("property-key-search-field")
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                .listRowBackground(Color.clear)
            }

            if !trimmedQuery.isEmpty && exactExistingKey == nil {
                Section {
                    NavigationLink(value: FilterBuilderCriterion.new(.property(trimmedQuery))) {
                        Label("Use \"\(trimmedQuery)\"", systemImage: "plus.circle")
                            .foregroundStyle(.primary)
                    }
                    .accessibilityIdentifier("property-key-custom-option")
                }
            }

            Section {
                if filteredKeys.isEmpty {
                    if trimmedQuery.isEmpty {
                        Text("No properties yet — type a key above")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(filteredKeys) { option in
                        NavigationLink(value: FilterBuilderCriterion.new(.property(option.key))) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.label ?? option.key)
                                    .foregroundStyle(.primary)
                                if option.isPluginComputed {
                                    Text(option.count > 0 ? "\(option.key) · ^[\(option.count) item](inflect: true)" : option.key)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("^[\(option.count) item](inflect: true)")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("property-key-\(option.key)")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("property-key-picker-list")
        .navigationTitle("Properties")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(store.livePropertySignalBus.publisherForAnyChange()) {
            liveMetadataRevision &+= 1
        }
    }
}
