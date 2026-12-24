import Foundation

enum PropertyFilterMode: String, CaseIterable, Identifiable, Hashable {
    case values
    case date

    var id: String { rawValue }

    var label: String {
        switch self {
        case .values: return "Values"
        case .date: return "Date"
        }
    }
}

enum DateTargetKind: String, CaseIterable, Identifiable, Hashable {
    case relative
    case specificDate

    var id: String { rawValue }

    var label: String {
        switch self {
        case .relative: return "Relative"
        case .specificDate: return "Specific date"
        }
    }
}

/// Pure form state for `FilterCriterionEditorView`, extracted so date/presence round-tripping
/// can be verified directly in unit tests.
struct FilterCriterionEditorState: Equatable {
    let ruleID: String
    let field: FilterField
    var propertyMode: PropertyFilterMode
    var isNegated: Bool
    var selectedValues: Set<String>
    var maxPathDepth: Int32?
    var singleText: String
    var isDateExpressionActive: Bool
    var dateTargetKind: DateTargetKind
    var relativeAmountText: String
    var relativeUnit: RelativeDateUnit
    var relativeDirection: RelativeDateDirection
    var absoluteDate: Date
    var dateComparisonOp: FilterOperator
    var presenceOp: FilterOperator?

    init(
        existingRuleID: String?,
        field: FilterField,
        initialRule: FilterRule?,
        defaultPropertyMode: PropertyFilterMode = .values
    ) {
        self.field = field
        let resolvedRule = initialRule ?? Self.defaultRule(for: field)
        self.ruleID = existingRuleID ?? resolvedRule.id
        self.isNegated = resolvedRule.op.isNegated
        self.selectedValues = Set(resolvedRule.value.listValue)
        self.maxPathDepth = resolvedRule.value.maxPathDepth
        self.singleText = resolvedRule.value.stringValue
        self.presenceOp = (resolvedRule.op == .exists || resolvedRule.op == .isEmpty) ? resolvedRule.op : nil

        let inferredMode: PropertyFilterMode
        if case .property = field {
            if let initialRule {
                if case .date = initialRule.value {
                    inferredMode = .date
                } else if initialRule.op == .lessThan || initialRule.op == .lessThanOrEqual
                    || initialRule.op == .greaterThan || initialRule.op == .greaterThanOrEqual {
                    inferredMode = .date
                } else if !initialRule.value.listValue.isEmpty {
                    inferredMode = .values
                } else {
                    inferredMode = defaultPropertyMode
                }
            } else {
                inferredMode = defaultPropertyMode
            }
        } else {
            inferredMode = .values
        }
        self.propertyMode = inferredMode

        // Smart per-field defaults for new date expressions from FilterFieldDescriptor.
        let dateDefaults = field.dateDefaults ?? FilterFieldDateDefaults(
            op: .greaterThanOrEqual,
            amount: 7,
            unit: .days,
            direction: .ago
        )
        self.dateComparisonOp = dateDefaults.op
        self.relativeAmountText = dateDefaults.amount.formatted(.number.grouping(.never))
        self.relativeUnit = dateDefaults.unit
        self.relativeDirection = dateDefaults.direction
        self.dateTargetKind = .relative
        self.absoluteDate = Date()
        self.isDateExpressionActive = false

        if case .date(let d) = resolvedRule.value {
            self.isDateExpressionActive = true
            switch d {
            case .preset(let preset):
                self.apply(preset: preset, negated: resolvedRule.op == .notEquals)
            case .window(let window):
                self.apply(window: window)
            case .relativeDays(let days):
                self.dateTargetKind = .relative
                self.relativeAmountText = abs(days).formatted(.number.grouping(.never))
                self.relativeUnit = .days
                self.relativeDirection = days < 0 ? .ago : .fromNow
                self.dateComparisonOp = resolvedRule.op.requiresValue ? resolvedRule.op : .lessThanOrEqual
            case .relative(let amount, let unit, let direction):
                self.dateTargetKind = .relative
                self.relativeAmountText = max(amount, 0).formatted(.number.grouping(.never))
                self.relativeUnit = unit
                self.relativeDirection = direction
                self.dateComparisonOp = resolvedRule.op.requiresValue ? resolvedRule.op : .greaterThan
            case .absolute(let iso):
                self.dateTargetKind = .specificDate
                self.absoluteDate = NoteDocument.parseFlexibleDate(iso) ?? Date()
                self.dateComparisonOp = resolvedRule.op.requiresValue ? resolvedRule.op : .equals
            }
        }
    }

    private mutating func apply(preset: DateFilterPreset, negated: Bool) {
        switch preset.canonicalSpec(negated: negated) {
        case .presence(let presenceOp):
            self.presenceOp = presenceOp
        case .relativeDayComparison(let compOp, let offsetDays, _):
            self.dateComparisonOp = compOp == .notEquals ? .equals : compOp
            self.dateTargetKind = .relative
            self.relativeAmountText = abs(offsetDays).formatted(.number.grouping(.never))
            self.relativeUnit = .days
            self.relativeDirection = (preset == .today || offsetDays < 0) ? .ago : .fromNow
        case .window(let window, _):
            self.apply(window: window)
        }
    }

    private mutating func apply(window: RelativeDateWindow) {
        self.dateTargetKind = .relative
        self.relativeAmountText = max(window.days, 0).formatted(.number.grouping(.never))
        self.relativeUnit = .days
        if window.direction == .past {
            self.dateComparisonOp = .greaterThanOrEqual
            self.relativeDirection = .ago
        } else {
            self.dateComparisonOp = .lessThanOrEqual
            self.relativeDirection = .fromNow
        }
    }

    static func defaultRule(for field: FilterField) -> FilterRule {
        switch field {
        case .tags:
            return FilterRule(field: .tags, op: .inList, value: .stringList([]))
        case .mentions:
            return FilterRule(field: .mentions, op: .inList, value: .stringList([]))
        case .type:
            return FilterRule(field: .type, op: .inList, value: .stringList([]))
        case .status:
            return FilterRule(field: .status, op: .inList, value: .stringList([]))
        case .path:
            return FilterRule(field: .path, op: .inList, value: .stringList([]))
        case .text:
            return FilterRule(field: .text, op: .contains, value: .string(""))
        case .createdAt:
            return FilterRule(field: .createdAt, op: .equals, value: .none)
        case .updatedAt:
            return FilterRule(field: .updatedAt, op: .equals, value: .none)
        case .presence:
            return FilterRule(field: .presence, op: .exists, value: .none)
        case .lastPresence:
            return FilterRule(
                field: .lastPresence,
                op: .greaterThanOrEqual,
                value: .date(.relative(amount: 5, unit: .minutes, direction: .ago))
            )
        case .property(let key):
            return FilterRule(field: .property(key), op: .inList, value: .stringList([]))
        }
    }

    var isPropertyField: Bool {
        field.isPropertyField
    }

    var usesDateEditor: Bool {
        field.isDateField || (isPropertyField && propertyMode == .date)
    }

    var useAbsoluteDate: Bool {
        usesDateEditor && isDateExpressionActive && presenceOp == nil && dateTargetKind == .specificDate
    }

    var enteredRelativeAmount: Int? {
        let text = relativeAmountText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              text.allSatisfy(\.isWholeNumber),
              let value = try? Int(text, format: .number.grouping(.never)),
              value >= 0 else { return nil }
        return value
    }

    var isWaitingForRelativeAmount: Bool {
        usesDateEditor && isDateExpressionActive && presenceOp == nil && dateTargetKind == .relative && enteredRelativeAmount == nil
    }

    var showsExcludeSwitch: Bool {
        if presenceOp != nil {
            return false
        }
        if usesDateEditor {
            return false
        }
        return true
    }

    func containsSelectedValueCaseInsensitive(_ value: String) -> Bool {
        selectedValues.contains { $0.caseInsensitiveCompare(value) == .orderedSame }
    }

    mutating func setSelectedValueCaseInsensitive(_ value: String, isSelected: Bool) {
        presenceOp = nil
        if isSelected {
            if !containsSelectedValueCaseInsensitive(value) {
                selectedValues.insert(value)
            }
        } else {
            selectedValues = selectedValues.filter {
                $0.caseInsensitiveCompare(value) != .orderedSame
            }
        }
    }

    /// Preview of the current date expression even before it is applied.
    var candidateDateRule: FilterRule? {
        guard usesDateEditor else { return nil }
        if let presenceOp {
            return FilterRule(id: ruleID, field: field, op: presenceOp, value: .none)
        }
        switch dateTargetKind {
        case .specificDate:
            return FilterRule(
                id: ruleID,
                field: field,
                op: dateComparisonOp,
                value: .date(.absolute(NoteDocument.formatISODate(absoluteDate)))
            )
        case .relative:
            guard let amount = enteredRelativeAmount else { return nil }
            let dateValue: FilterDateValue
            if relativeUnit == .days {
                dateValue = .relativeDays(relativeDirection == .ago ? -amount : amount)
            } else {
                dateValue = .relative(amount: amount, unit: relativeUnit, direction: relativeDirection)
            }
            return FilterRule(
                id: ruleID,
                field: field,
                op: dateComparisonOp,
                value: .date(dateValue)
            )
        }
    }

    var builtRule: FilterRule? {
        if let presenceOp {
            return FilterRule(id: ruleID, field: field, op: presenceOp, value: .none)
        }
        if usesDateEditor {
            guard isDateExpressionActive else { return nil }
            return candidateDateRule
        }
        switch field {
        case .tags, .mentions, .path:
            guard !selectedValues.isEmpty else { return nil }
            let pathsOrValues = selectedValues.sorted()
            let value: FilterValue
            if field == .path, let maxPathDepth {
                value = .boundedPaths(BoundedPathFilter(paths: pathsOrValues, maxDepth: maxPathDepth))
            } else {
                value = .stringList(pathsOrValues)
            }
            return FilterRule(
                id: ruleID,
                field: field,
                op: isNegated ? .notInList : .inList,
                value: value
            )
        case .type, .status:
            let values = selectedValues.sorted()
            guard !values.isEmpty else { return nil }
            if values.count == 1, let only = values.first {
                return FilterRule(
                    id: ruleID,
                    field: field,
                    op: isNegated ? .notEquals : .equals,
                    value: .string(only)
                )
            }
            return FilterRule(
                id: ruleID,
                field: field,
                op: isNegated ? .notInList : .inList,
                value: .stringList(values)
            )
        case .text:
            let trimmed = singleText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return FilterRule(
                id: ruleID,
                field: .text,
                op: isNegated ? .notEquals : .contains,
                value: .string(trimmed)
            )
        case .presence:
            return FilterRule(
                id: ruleID,
                field: .presence,
                op: isNegated ? .isEmpty : .exists,
                value: .none
            )
        case .createdAt, .updatedAt, .lastPresence:
            return nil
        case .property:
            let trimmedValues = selectedValues
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .sorted()
            guard !trimmedValues.isEmpty else { return nil }
            if trimmedValues.count == 1, let only = trimmedValues.first {
                return FilterRule(
                    id: ruleID,
                    field: field,
                    op: isNegated ? .notEquals : .equals,
                    value: .string(only)
                )
            }
            return FilterRule(
                id: ruleID,
                field: field,
                op: isNegated ? .notInList : .inList,
                value: .stringList(trimmedValues)
            )
        }
    }
}
