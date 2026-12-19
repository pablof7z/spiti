package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.PropertySchema
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspacePath
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.Locale

internal object PostingList {
    val EMPTY = IntArray(0)

    fun intersect(lhs: IntArray, rhs: IntArray): IntArray {
        if (lhs.isEmpty() || rhs.isEmpty()) return EMPTY
        val small: IntArray
        val large: IntArray
        if (lhs.size <= rhs.size) {
            small = lhs
            large = rhs
        } else {
            small = rhs
            large = lhs
        }
        if (small.size * 8 < large.size) {
            return gallopIntersect(small, large)
        }
        val out = IntArray(small.size)
        var outSize = 0
        var i = 0
        var j = 0
        while (i < small.size && j < large.size) {
            val a = small[i]
            val b = large[j]
            when {
                a == b -> {
                    out[outSize++] = a
                    i++
                    j++
                }
                a < b -> i++
                else -> j++
            }
        }
        return if (outSize == out.size) out else out.copyOf(outSize)
    }

    private fun gallopIntersect(small: IntArray, large: IntArray): IntArray {
        val out = IntArray(small.size)
        var outSize = 0
        var low = 0
        val count = large.size
        for (target in small) {
            if (low >= count) break
            if (large[low] >= target) {
                if (large[low] == target) {
                    out[outSize++] = target
                    low++
                }
                continue
            }
            var step = 1
            var high = low + step
            while (high < count && large[high] < target) {
                low = high
                step = step shl 1
                high = low + step
            }
            var lo = low + 1
            var hi = minOf(high, count - 1)
            while (lo <= hi) {
                val mid = lo + ((hi - lo) ushr 1)
                if (large[mid] < target) lo = mid + 1 else hi = mid - 1
            }
            low = lo
            if (low < count && large[low] == target) {
                out[outSize++] = target
                low++
            }
        }
        return if (outSize == out.size) out else out.copyOf(outSize)
    }

    fun intersectAll(lists: List<IntArray>): IntArray {
        if (lists.isEmpty()) return EMPTY
        if (lists.size == 1) return lists[0]
        val ordered = lists.sortedBy { it.size }
        if (ordered[0].isEmpty()) return EMPTY
        var current = ordered[0]
        for (i in 1 until ordered.size) {
            current = intersect(current, ordered[i])
            if (current.isEmpty()) return EMPTY
        }
        return current
    }

    fun union(lhs: IntArray, rhs: IntArray): IntArray {
        if (lhs.isEmpty()) return rhs
        if (rhs.isEmpty()) return lhs
        val out = IntArray(lhs.size + rhs.size)
        var outSize = 0
        var i = 0
        var j = 0
        while (i < lhs.size && j < rhs.size) {
            val a = lhs[i]
            val b = rhs[j]
            when {
                a == b -> {
                    out[outSize++] = a
                    i++
                    j++
                }
                a < b -> {
                    out[outSize++] = a
                    i++
                }
                else -> {
                    out[outSize++] = b
                    j++
                }
            }
        }
        while (i < lhs.size) out[outSize++] = lhs[i++]
        while (j < rhs.size) out[outSize++] = rhs[j++]
        return if (outSize == out.size) out else out.copyOf(outSize)
    }

    fun unionAll(lists: List<IntArray>): IntArray {
        val nonEmpty = lists.filter { it.isNotEmpty() }
        if (nonEmpty.isEmpty()) return EMPTY
        if (nonEmpty.size == 1) return nonEmpty[0]
        var current = nonEmpty[0]
        for (i in 1 until nonEmpty.size) {
            current = union(current, nonEmpty[i])
        }
        return current
    }

    fun subtract(base: IntArray, excluded: IntArray): IntArray {
        if (base.isEmpty() || excluded.isEmpty()) return base
        val out = IntArray(base.size)
        var outSize = 0
        var i = 0
        var j = 0
        while (i < base.size && j < excluded.size) {
            val a = base[i]
            val b = excluded[j]
            when {
                a == b -> {
                    i++
                    j++
                }
                a < b -> {
                    out[outSize++] = a
                    i++
                }
                else -> j++
            }
        }
        while (i < base.size) out[outSize++] = base[i++]
        return if (outSize == out.size) out else out.copyOf(outSize)
    }
}

private class IntBuf(initialCapacity: Int = 4) {
    private var data = IntArray(initialCapacity)
    private var size = 0

    fun add(value: Int) {
        if (size == data.size) {
            data = data.copyOf(maxOf(4, data.size * 2))
        }
        data[size++] = value
    }

    fun toIntArray(): IntArray = if (size == data.size) data else data.copyOf(size)
}

internal data class PropertyKeyValue(val key: String, val value: String)

internal class DayBucketIndex(
    private val dayKeys: LongArray,
    private val buckets: Array<IntArray>,
    val presentDocIds: IntArray,
) {
    fun docIds(minDay: Long?, maxDay: Long?): IntArray {
        if (dayKeys.isEmpty()) return PostingList.EMPTY
        val start = if (minDay != null) lowerBound(minDay) else 0
        val end = if (maxDay != null) upperBound(maxDay) else dayKeys.size
        if (start >= end) return PostingList.EMPTY
        if (end - start == 1) return buckets[start]
        var total = 0
        for (i in start until end) total += buckets[i].size
        val out = IntArray(total)
        var pos = 0
        for (i in start until end) {
            val b = buckets[i]
            System.arraycopy(b, 0, out, pos, b.size)
            pos += b.size
        }
        out.sort()
        return out
    }

    private fun lowerBound(target: Long): Int {
        var lo = 0
        var hi = dayKeys.size
        while (lo < hi) {
            val mid = lo + ((hi - lo) ushr 1)
            if (dayKeys[mid] < target) lo = mid + 1 else hi = mid
        }
        return lo
    }

    private fun upperBound(target: Long): Int {
        var lo = 0
        var hi = dayKeys.size
        while (lo < hi) {
            val mid = lo + ((hi - lo) ushr 1)
            if (dayKeys[mid] <= target) lo = mid + 1 else hi = mid
        }
        return lo
    }

    companion object {
        val EMPTY = DayBucketIndex(LongArray(0), emptyArray(), PostingList.EMPTY)

        fun utcDayFromEpochMs(epochMs: Long): Long = Math.floorDiv(epochMs, 86_400_000L)

        fun build(pairs: List<Pair<Long, Int>>): DayBucketIndex {
            if (pairs.isEmpty()) return EMPTY
            val grouped = HashMap<Long, IntBuf>()
            val present = IntArray(pairs.size)
            for (idx in pairs.indices) {
                val (day, docId) = pairs[idx]
                grouped.getOrPut(day) { IntBuf() }.add(docId)
                present[idx] = docId
            }
            val sortedDays = grouped.keys.sorted()
            val keys = LongArray(sortedDays.size)
            val arrays = Array(sortedDays.size) { i ->
                val day = sortedDays[i]
                keys[i] = day
                grouped[day]!!.toIntArray()
            }
            return DayBucketIndex(keys, arrays, present)
        }
    }
}

class WorkspaceSearchIndex internal constructor(
    internal val entryIdByLowerPath: Map<String, Int>,
    internal val todoGroupByLowerPath: Map<String, WorkspaceTodoPageGroup>,
    internal val calendarLowerPaths: Set<String>,
    private val allEntryIds: IntArray,
    private val activeEntryIds: IntArray,
    private val archivedEntryIds: IntArray,
    private val contactEntryIds: IntArray,
    private val viewEntryIds: IntArray,
    private val nonContactNonViewEntryIds: IntArray,
    private val todoEntryIds: IntArray,
    private val calendarEntryIds: IntArray,
    private val byTag: Map<String, IntArray>,
    private val byPropertyKey: Map<String, IntArray>,
    private val byPropertyKeyValue: Map<PropertyKeyValue, IntArray>,
    private val byEntryStatus: Map<String, IntArray>,
    private val byFrontmatterStatus: Map<String, IntArray>,
    private val byAssignedMember: Map<String, IntArray>,
    private val unassignedEntryIds: IntArray,
    private val byMentionedMember: Map<String, IntArray>,
    private val byPathPrefix: Map<String, IntArray>,
    private val dueDateIndex: DayBucketIndex,
    private val effectiveDateIndex: DayBucketIndex,
    private val dateRangeIndex: DayBucketIndex,
    private val createdAtIndex: DayBucketIndex,
    private val updatedAtIndex: DayBucketIndex,
    private val allTodoGroupIds: IntArray,
    private val todoGroupsActive: IntArray,
    private val todoGroupsArchived: IntArray,
    private val todoGroupsContact: IntArray,
    private val todoGroupsCalendar: IntArray,
    private val todoGroupsByStatus: Map<String, IntArray>,
    private val todoGroupsByTag: Map<String, IntArray>,
    private val todoGroupsByPropertyKey: Map<String, IntArray>,
    private val todoGroupsByPropertyKeyValue: Map<PropertyKeyValue, IntArray>,
    private val todoGroupsByAssignedMember: Map<String, IntArray>,
    private val todoGroupsByMentionedMember: Map<String, IntArray>,
    private val todoGroupsByPathPrefix: Map<String, IntArray>,
    private val todoGroupsDueDate: DayBucketIndex,
    private val todoGroupsEffectiveDate: DayBucketIndex,
    private val todoGroupsDateRange: DayBucketIndex,
    private val todoGroupsCreatedAt: DayBucketIndex,
    private val todoGroupsUpdatedAt: DayBucketIndex,
    private val allCalendarItemIds: IntArray,
    private val calItemsActive: IntArray,
    private val calItemsArchived: IntArray,
    private val calItemsContact: IntArray,
    private val calItemsByTag: Map<String, IntArray>,
    private val calItemsByPropertyKey: Map<String, IntArray>,
    private val calItemsByPropertyKeyValue: Map<PropertyKeyValue, IntArray>,
    private val calItemsByFrontmatterStatus: Map<String, IntArray>,
    private val calItemsByAssignedMember: Map<String, IntArray>,
    private val calItemsByMentionedMember: Map<String, IntArray>,
    private val calItemsByPathPrefix: Map<String, IntArray>,
    private val calItemsDueDate: DayBucketIndex,
    private val calItemsEffectiveDate: DayBucketIndex,
    private val calItemsDateRange: DayBucketIndex,
    private val calItemsCreatedAt: DayBucketIndex,
    private val calItemsUpdatedAt: DayBucketIndex,
) {
    private sealed class CandidatePlan {
        class Bounded(val ids: IntArray) : CandidatePlan()
        class Exclude(val ids: IntArray) : CandidatePlan()
        data object Unindexed : CandidatePlan()
    }

    private class PlannerTables(
        val universe: IntArray,
        val allowItemNegation: Boolean,
        val itemKind: String?,
        val isContactIds: IntArray,
        val isViewIds: IntArray,
        val isTodoIds: IntArray,
        val isCalendarIds: IntArray,
        val isNoteIds: IntArray,
        val byTag: Map<String, IntArray>,
        val byPropertyKey: Map<String, IntArray>,
        val byPropertyKeyValue: Map<PropertyKeyValue, IntArray>,
        val byStatus: Map<String, IntArray>,
        val byAssignedMember: Map<String, IntArray>,
        val unassignedIds: IntArray?,
        val byMentionedMember: Map<String, IntArray>,
        val byPathPrefix: Map<String, IntArray>,
        val dueDate: DayBucketIndex,
        val effectiveDate: DayBucketIndex,
        val dateRange: DayBucketIndex,
        val createdAt: DayBucketIndex,
        val updatedAt: DayBucketIndex,
    )

    internal fun planEntryCandidates(
        group: FilterGroup,
        archived: ArchiveFilterMode,
        contactsOnlyDefault: Boolean,
        includeViewNotes: Boolean,
        context: ViewEvaluator.Context,
    ): IntArray {
        var universe = when (archived) {
            ArchiveFilterMode.EXCLUDE -> activeEntryIds
            ArchiveFilterMode.INCLUDE -> allEntryIds
            ArchiveFilterMode.ONLY -> archivedEntryIds
        }
        if (contactsOnlyDefault) {
            universe = PostingList.intersect(universe, contactEntryIds)
        }
        if (!includeViewNotes && viewEntryIds.isNotEmpty()) {
            universe = PostingList.subtract(universe, viewEntryIds)
        }
        if (universe.isEmpty()) return PostingList.EMPTY
        val tables = PlannerTables(
            universe = universe,
            allowItemNegation = true,
            itemKind = null,
            isContactIds = contactEntryIds,
            isViewIds = viewEntryIds,
            isTodoIds = todoEntryIds,
            isCalendarIds = calendarEntryIds,
            isNoteIds = nonContactNonViewEntryIds,
            byTag = byTag,
            byPropertyKey = byPropertyKey,
            byPropertyKeyValue = byPropertyKeyValue,
            byStatus = byEntryStatus,
            byAssignedMember = byAssignedMember,
            unassignedIds = unassignedEntryIds,
            byMentionedMember = byMentionedMember,
            byPathPrefix = byPathPrefix,
            dueDate = dueDateIndex,
            effectiveDate = effectiveDateIndex,
            dateRange = dateRangeIndex,
            createdAt = createdAtIndex,
            updatedAt = updatedAtIndex,
        )
        return resolvePlan(planGroup(group, tables, context), universe)
    }

    internal fun planTodoGroupCandidates(
        group: FilterGroup,
        archived: ArchiveFilterMode,
        context: ViewEvaluator.Context,
    ): IntArray {
        val universe = when (archived) {
            ArchiveFilterMode.EXCLUDE -> todoGroupsActive
            ArchiveFilterMode.INCLUDE -> allTodoGroupIds
            ArchiveFilterMode.ONLY -> todoGroupsArchived
        }
        if (universe.isEmpty()) return PostingList.EMPTY
        val tables = PlannerTables(
            universe = universe,
            allowItemNegation = false,
            itemKind = "todo",
            isContactIds = todoGroupsContact,
            isViewIds = PostingList.EMPTY,
            isTodoIds = allTodoGroupIds,
            isCalendarIds = todoGroupsCalendar,
            isNoteIds = PostingList.subtract(allTodoGroupIds, todoGroupsContact),
            byTag = todoGroupsByTag,
            byPropertyKey = todoGroupsByPropertyKey,
            byPropertyKeyValue = todoGroupsByPropertyKeyValue,
            byStatus = todoGroupsByStatus,
            byAssignedMember = todoGroupsByAssignedMember,
            unassignedIds = null,
            byMentionedMember = todoGroupsByMentionedMember,
            byPathPrefix = todoGroupsByPathPrefix,
            dueDate = todoGroupsDueDate,
            effectiveDate = todoGroupsEffectiveDate,
            dateRange = todoGroupsDateRange,
            createdAt = todoGroupsCreatedAt,
            updatedAt = todoGroupsUpdatedAt,
        )
        return resolvePlan(planGroup(group, tables, context), universe)
    }

    internal fun planCalendarItemCandidates(
        group: FilterGroup,
        archived: ArchiveFilterMode,
        context: ViewEvaluator.Context,
    ): IntArray {
        val universe = when (archived) {
            ArchiveFilterMode.EXCLUDE -> calItemsActive
            ArchiveFilterMode.INCLUDE -> allCalendarItemIds
            ArchiveFilterMode.ONLY -> calItemsArchived
        }
        if (universe.isEmpty()) return PostingList.EMPTY
        val tables = PlannerTables(
            universe = universe,
            allowItemNegation = true,
            itemKind = "calendar",
            isContactIds = calItemsContact,
            isViewIds = PostingList.EMPTY,
            isTodoIds = PostingList.EMPTY,
            isCalendarIds = allCalendarItemIds,
            isNoteIds = PostingList.subtract(allCalendarItemIds, calItemsContact),
            byTag = calItemsByTag,
            byPropertyKey = calItemsByPropertyKey,
            byPropertyKeyValue = calItemsByPropertyKeyValue,
            byStatus = calItemsByFrontmatterStatus,
            byAssignedMember = calItemsByAssignedMember,
            unassignedIds = null,
            byMentionedMember = calItemsByMentionedMember,
            byPathPrefix = calItemsByPathPrefix,
            dueDate = calItemsDueDate,
            effectiveDate = calItemsEffectiveDate,
            dateRange = calItemsDateRange,
            createdAt = calItemsCreatedAt,
            updatedAt = calItemsUpdatedAt,
        )
        return resolvePlan(planGroup(group, tables, context), universe)
    }

    private fun resolvePlan(plan: CandidatePlan, universe: IntArray): IntArray = when (plan) {
        is CandidatePlan.Bounded -> PostingList.intersect(universe, plan.ids)
        is CandidatePlan.Exclude -> PostingList.subtract(universe, plan.ids)
        CandidatePlan.Unindexed -> universe
    }

    private fun planGroup(
        group: FilterGroup,
        tables: PlannerTables,
        context: ViewEvaluator.Context,
    ): CandidatePlan {
        val nonEmpty = group.children.filter { node ->
            node !is FilterNode.Group || node.group.children.isNotEmpty()
        }
        if (nonEmpty.isEmpty()) return CandidatePlan.Unindexed

        return when (group.match) {
            FilterMatchMode.ALL -> {
                val positives = mutableListOf<IntArray>()
                val excludes = mutableListOf<IntArray>()
                for (child in nonEmpty) {
                    val p = when (child) {
                        is FilterNode.Group -> planGroup(child.group, tables, context)
                        is FilterNode.Rule -> planRule(child.rule, tables, context)
                    }
                    when (p) {
                        is CandidatePlan.Bounded -> {
                            if (p.ids.isEmpty()) return CandidatePlan.Bounded(PostingList.EMPTY)
                            positives.add(p.ids)
                        }
                        is CandidatePlan.Exclude -> {
                            if (p.ids.isNotEmpty()) excludes.add(p.ids)
                        }
                        CandidatePlan.Unindexed -> Unit
                    }
                }
                if (positives.isNotEmpty()) {
                    var current = PostingList.intersectAll(positives)
                    if (current.isEmpty()) return CandidatePlan.Bounded(PostingList.EMPTY)
                    for (ex in excludes) {
                        current = PostingList.subtract(current, ex)
                        if (current.isEmpty()) return CandidatePlan.Bounded(PostingList.EMPTY)
                    }
                    CandidatePlan.Bounded(current)
                } else if (excludes.isNotEmpty()) {
                    CandidatePlan.Exclude(PostingList.unionAll(excludes))
                } else {
                    CandidatePlan.Unindexed
                }
            }
            FilterMatchMode.ANY -> {
                val parts = mutableListOf<IntArray>()
                for (child in nonEmpty) {
                    val p = when (child) {
                        is FilterNode.Group -> planGroup(child.group, tables, context)
                        is FilterNode.Rule -> planRule(child.rule, tables, context)
                    }
                    when (p) {
                        is CandidatePlan.Bounded -> parts.add(p.ids)
                        is CandidatePlan.Exclude -> parts.add(PostingList.subtract(tables.universe, p.ids))
                        CandidatePlan.Unindexed -> return CandidatePlan.Unindexed
                    }
                }
                CandidatePlan.Bounded(PostingList.unionAll(parts))
            }
        }
    }

    private fun planRule(
        rule: FilterRule,
        tables: PlannerTables,
        context: ViewEvaluator.Context,
    ): CandidatePlan = when (val field = rule.field) {
        FilterField.Tags -> planTags(rule.op, rule.value, tables)
        FilterField.Path -> planPath(rule.op, rule.value, tables)
        is FilterField.Property -> planProperty(field.key, rule.op, rule.value, tables)
        FilterField.Status -> planStatus(rule.op, rule.value, tables)
        FilterField.Type -> planType(rule.op, rule.value, tables)
        FilterField.Assigned -> planAssigned(rule.op, rule.value, tables, context.currentMemberId)
        FilterField.Mentions -> planMentions(rule.op, rule.value, tables, context.currentMemberId)
        FilterField.Due -> planDate(rule.op, rule.value, tables.dueDate, context)
        FilterField.Date -> planDate(rule.op, rule.value, tables.effectiveDate, context)
        FilterField.DateRange -> planDate(rule.op, rule.value, tables.dateRange, context)
        FilterField.CreatedAt -> planDate(rule.op, rule.value, tables.createdAt, context)
        FilterField.UpdatedAt -> planDate(rule.op, rule.value, tables.updatedAt, context)
        FilterField.Presence, FilterField.LastPresence -> CandidatePlan.Unindexed
        FilterField.Text -> planText(rule.op, rule.value, tables)
    }

    private fun planTags(op: FilterOperator, value: FilterValue, tables: PlannerTables): CandidatePlan {
        if (op == FilterOperator.EXISTS || op == FilterOperator.IS_EMPTY) return CandidatePlan.Unindexed
        val wanted = value.listValue.map { it.trim('#', ' ').lowercase(Locale.ROOT) }.filter { it.isNotEmpty() }
        if (wanted.isEmpty()) return CandidatePlan.Unindexed
        val matched = PostingList.unionAll(wanted.mapNotNull { tables.byTag[it] })
        return when (op) {
            FilterOperator.NOT_EQUALS, FilterOperator.NOT_IN_LIST ->
                if (tables.allowItemNegation) CandidatePlan.Exclude(matched) else CandidatePlan.Unindexed
            else -> CandidatePlan.Bounded(matched)
        }
    }

    private fun planPath(op: FilterOperator, value: FilterValue, tables: PlannerTables): CandidatePlan {
        val isNegated = op == FilterOperator.NOT_EQUALS || op == FilterOperator.NOT_IN_LIST
        // Prefix postings also contain descendants beyond the limit.
        if (isNegated && value.maxPathDepth != null) return CandidatePlan.Unindexed
        val prefixes = value.listValue.map { it.trim() }.filter { it.isNotEmpty() }
        if (prefixes.isEmpty()) return CandidatePlan.Unindexed
        val lists = mutableListOf<IntArray>()
        for (raw in prefixes) {
            val normalized = normalizedPathPrefixQuery(raw)
            if (normalized.isEmpty()) {
                return if (isNegated) {
                    CandidatePlan.Bounded(PostingList.EMPTY)
                } else {
                    CandidatePlan.Unindexed
                }
            }
            tables.byPathPrefix[normalized]?.let { lists.add(it) }
        }
        val matched = PostingList.unionAll(lists)
        return when (op) {
            FilterOperator.NOT_EQUALS, FilterOperator.NOT_IN_LIST -> CandidatePlan.Exclude(matched)
            else -> CandidatePlan.Bounded(matched)
        }
    }

    private fun planProperty(key: String, op: FilterOperator, value: FilterValue, tables: PlannerTables): CandidatePlan {
        val canonical = canonicalPropertyKey(key)
        if (canonical.isEmpty() || isComputedPropertyKey(key)) return CandidatePlan.Unindexed
        return when (op) {
            FilterOperator.EXISTS -> CandidatePlan.Bounded(tables.byPropertyKey[canonical] ?: PostingList.EMPTY)
            FilterOperator.IS_EMPTY -> CandidatePlan.Exclude(tables.byPropertyKey[canonical] ?: PostingList.EMPTY)
            FilterOperator.EQUALS, FilterOperator.IN_LIST -> {
                val wanted = value.listValue.map { it.trim().lowercase(Locale.ROOT) }.filter { it.isNotEmpty() }
                if (wanted.isEmpty()) return CandidatePlan.Unindexed
                CandidatePlan.Bounded(PostingList.unionAll(wanted.mapNotNull {
                    tables.byPropertyKeyValue[PropertyKeyValue(canonical, it)]
                }))
            }
            FilterOperator.NOT_EQUALS, FilterOperator.NOT_IN_LIST -> {
                val wanted = value.listValue.map { it.trim().lowercase(Locale.ROOT) }.filter { it.isNotEmpty() }
                if (wanted.isEmpty()) return CandidatePlan.Unindexed
                CandidatePlan.Exclude(PostingList.unionAll(wanted.mapNotNull {
                    tables.byPropertyKeyValue[PropertyKeyValue(canonical, it)]
                }))
            }
            FilterOperator.CONTAINS, FilterOperator.STARTS_WITH -> {
                val wanted = value.listValue.map { it.trim() }.filter { it.isNotEmpty() }
                if (wanted.isEmpty()) return CandidatePlan.Unindexed
                CandidatePlan.Bounded(tables.byPropertyKey[canonical] ?: PostingList.EMPTY)
            }
            FilterOperator.LESS_THAN, FilterOperator.LESS_THAN_OR_EQUAL,
            FilterOperator.GREATER_THAN, FilterOperator.GREATER_THAN_OR_EQUAL -> {
                CandidatePlan.Bounded(tables.byPropertyKey[canonical] ?: PostingList.EMPTY)
            }
            else -> CandidatePlan.Unindexed
        }
    }

    private fun planStatus(op: FilterOperator, value: FilterValue, tables: PlannerTables): CandidatePlan {
        if (op == FilterOperator.EXISTS || op == FilterOperator.IS_EMPTY) return CandidatePlan.Unindexed
        val wanted = value.listValue.map { it.trim().lowercase(Locale.ROOT) }.filter { it.isNotEmpty() }
        if (wanted.isEmpty()) {
            return if (op == FilterOperator.EQUALS || op == FilterOperator.IN_LIST) {
                CandidatePlan.Bounded(PostingList.EMPTY)
            } else {
                CandidatePlan.Unindexed
            }
        }
        val matched = PostingList.unionAll(wanted.mapNotNull { tables.byStatus[it] })
        return when (op) {
            FilterOperator.EQUALS, FilterOperator.IN_LIST -> CandidatePlan.Bounded(matched)
            FilterOperator.NOT_EQUALS, FilterOperator.NOT_IN_LIST ->
                if (tables.allowItemNegation) CandidatePlan.Exclude(matched) else CandidatePlan.Unindexed
            else -> CandidatePlan.Unindexed
        }
    }

    private fun planType(op: FilterOperator, value: FilterValue, tables: PlannerTables): CandidatePlan {
        val wanted = value.listValue.map { it.trim().lowercase(Locale.ROOT) }.filter { it.isNotEmpty() }
        if (wanted.isEmpty()) return CandidatePlan.Unindexed
        val lists = mutableListOf<IntArray>()
        for (raw in wanted) {
            when (raw) {
                "todo", "todos" -> lists.add(tables.isTodoIds)
                "contact", "contacts" -> lists.add(tables.isContactIds)
                "calendar", "event", "events" -> lists.add(tables.isCalendarIds)
                "view", "views" -> lists.add(tables.isViewIds)
                "note", "notes" -> lists.add(tables.isNoteIds)
                else -> {
                    tables.byPropertyKeyValue[PropertyKeyValue("type", raw)]?.let { lists.add(it) }
                    if (tables.itemKind == raw) lists.add(tables.universe)
                }
            }
        }
        val matched = PostingList.unionAll(lists)
        return when (op) {
            FilterOperator.NOT_EQUALS, FilterOperator.NOT_IN_LIST -> CandidatePlan.Exclude(matched)
            else -> CandidatePlan.Bounded(matched)
        }
    }

    private fun planAssigned(
        op: FilterOperator,
        value: FilterValue,
        tables: PlannerTables,
        currentMemberId: String?,
    ): CandidatePlan {
        when (op) {
            FilterOperator.IS_EMPTY -> {
                val u = tables.unassignedIds
                return if (u != null && tables.allowItemNegation) CandidatePlan.Bounded(u) else CandidatePlan.Unindexed
            }
            FilterOperator.EXISTS -> {
                val u = tables.unassignedIds
                return if (u != null && tables.allowItemNegation) CandidatePlan.Exclude(u) else CandidatePlan.Unindexed
            }
            else -> Unit
        }
        val tokens = value.listValue.map { it.trim() }.filter { it.isNotEmpty() }
        if (tokens.isEmpty()) return CandidatePlan.Unindexed
        val lists = mutableListOf<IntArray>()
        for (token in tokens) {
            val lower = token.lowercase(Locale.ROOT)
            when {
                lower == ViewAssigneeToken.UNASSIGNED -> {
                    val u = tables.unassignedIds ?: return CandidatePlan.Unindexed
                    lists.add(u)
                }
                lower == ViewAssigneeToken.CURRENT_USER || lower == "me" -> {
                    currentMemberId?.lowercase(Locale.ROOT)?.let { tables.byAssignedMember[it] }?.let { lists.add(it) }
                }
                else -> tables.byAssignedMember[lower]?.let { lists.add(it) }
            }
        }
        val matched = PostingList.unionAll(lists)
        return when (op) {
            FilterOperator.NOT_EQUALS, FilterOperator.NOT_IN_LIST ->
                if (tables.allowItemNegation) CandidatePlan.Exclude(matched) else CandidatePlan.Unindexed
            else -> CandidatePlan.Bounded(matched)
        }
    }

    private fun planMentions(
        op: FilterOperator,
        value: FilterValue,
        tables: PlannerTables,
        currentMemberId: String?,
    ): CandidatePlan {
        if (op == FilterOperator.IS_EMPTY || op == FilterOperator.EXISTS) return CandidatePlan.Unindexed
        val tokens = value.listValue.map { it.trim() }.filter { it.isNotEmpty() }
        if (tokens.isEmpty()) return CandidatePlan.Unindexed
        val lists = mutableListOf<IntArray>()
        for (token in tokens) {
            val lower = token.lowercase(Locale.ROOT)
            when {
                lower == ViewAssigneeToken.CURRENT_USER || lower == "me" -> {
                    currentMemberId?.lowercase(Locale.ROOT)?.let { tables.byMentionedMember[it] }?.let { lists.add(it) }
                }
                else -> tables.byMentionedMember[lower]?.let { lists.add(it) }
            }
        }
        val matched = PostingList.unionAll(lists)
        return when (op) {
            FilterOperator.NOT_EQUALS, FilterOperator.NOT_IN_LIST ->
                if (tables.allowItemNegation) CandidatePlan.Exclude(matched) else CandidatePlan.Unindexed
            else -> CandidatePlan.Bounded(matched)
        }
    }

    private fun planDate(
        op: FilterOperator,
        value: FilterValue,
        index: DayBucketIndex,
        context: ViewEvaluator.Context,
    ): CandidatePlan {
        when (op) {
            FilterOperator.EXISTS -> return CandidatePlan.Bounded(index.presentDocIds)
            FilterOperator.IS_EMPTY -> return CandidatePlan.Exclude(index.presentDocIds)
            FilterOperator.NOT_EQUALS -> return CandidatePlan.Unindexed
            else -> Unit
        }
        val dateValue: FilterDateValue = when (value) {
            is FilterValue.DateVal -> value.value
            is FilterValue.Str -> {
                val preset = DateFilterPreset.fromRaw(value.value)
                if (preset != null) FilterDateValue.Preset(preset) else FilterDateValue.Absolute(value.value)
            }
            else -> return CandidatePlan.Unindexed
        }
        val today = context.today.toEpochDay()
        return when (dateValue) {
            is FilterDateValue.Window -> {
                val bounds = dateValue.bounds
                CandidatePlan.Bounded(index.docIds(today + bounds.first - 1, today + bounds.last + 1))
            }
            is FilterDateValue.Preset -> when (dateValue.preset) {
                DateFilterPreset.HAS_DATE -> CandidatePlan.Bounded(index.presentDocIds)
                DateFilterPreset.OVERDUE -> CandidatePlan.Bounded(index.docIds(null, today + 1))
                DateFilterPreset.TODAY -> CandidatePlan.Bounded(index.docIds(today - 1, today + 1))
                DateFilterPreset.NEXT_7_DAYS -> CandidatePlan.Bounded(index.docIds(today - 1, today + 8))
                DateFilterPreset.PAST_7_DAYS -> CandidatePlan.Bounded(index.docIds(today - 8, today + 1))
            }
            is FilterDateValue.RelativeDays -> planDateComparison(op, today + dateValue.days, index)
            is FilterDateValue.Relative -> {
                val clamped = dateValue.amount.coerceAtLeast(0).toLong()
                val signed = if (dateValue.direction == RelativeDateDirection.AGO) -clamped else clamped
                val targetDay = when (dateValue.unit) {
                    RelativeDateUnit.MINUTES -> context.now.plusSeconds(signed * 60).atZone(context.zoneId).toLocalDate().toEpochDay()
                    RelativeDateUnit.HOURS -> context.now.plusSeconds(signed * 3600).atZone(context.zoneId).toLocalDate().toEpochDay()
                    RelativeDateUnit.DAYS -> today + signed
                    RelativeDateUnit.WEEKS -> context.today.plusWeeks(signed).toEpochDay()
                    RelativeDateUnit.MONTHS -> context.today.plusMonths(signed).toEpochDay()
                }
                planDateComparison(op, targetDay, index)
            }
            is FilterDateValue.Absolute -> {
                val parsed = NoteDocument.parseCreatedAt(dateValue.iso, context.zoneId)
                    ?.atZone(context.zoneId)?.toLocalDate()?.toEpochDay()
                    ?: return CandidatePlan.Bounded(PostingList.EMPTY)
                planDateComparison(op, parsed, index)
            }
        }
    }

    private fun planDateComparison(op: FilterOperator, thresholdDay: Long, index: DayBucketIndex): CandidatePlan = when (op) {
        FilterOperator.EQUALS -> CandidatePlan.Bounded(index.docIds(thresholdDay - 1, thresholdDay + 1))
        FilterOperator.LESS_THAN, FilterOperator.LESS_THAN_OR_EQUAL -> CandidatePlan.Bounded(index.docIds(null, thresholdDay + 1))
        FilterOperator.GREATER_THAN, FilterOperator.GREATER_THAN_OR_EQUAL -> CandidatePlan.Bounded(index.docIds(thresholdDay - 1, null))
        else -> CandidatePlan.Bounded(index.docIds(thresholdDay - 1, thresholdDay + 1))
    }

    private fun planText(op: FilterOperator, value: FilterValue, tables: PlannerTables): CandidatePlan {
        if (op == FilterOperator.NOT_EQUALS) return CandidatePlan.Unindexed
        val query = value.stringValue.trim()
        if (!query.startsWith("#")) return CandidatePlan.Unindexed
        val tagQuery = query.drop(1).lowercase(Locale.ROOT)
        if (tagQuery.isEmpty()) return CandidatePlan.Unindexed
        val lists = mutableListOf<IntArray>()
        for ((tag, ids) in tables.byTag) {
            if (tag.contains(tagQuery)) lists.add(ids)
        }
        return CandidatePlan.Bounded(PostingList.unionAll(lists))
    }

    companion object {
        fun isComputedPropertyKey(key: String): Boolean = PropertySchema.isPluginComputedKey(key)

        fun propertyValue(
            key: String,
            frontmatter: Map<String, String>,
            computed: () -> Map<String, String>,
        ): String? {
            val values = if (isComputedPropertyKey(key)) computed() else frontmatter
            return values[canonicalPropertyKey(key)] ?: values[key.trim().lowercase(Locale.ROOT)]
                ?: values.entries.firstOrNull { PropertySchema.normalizeKey(it.key) == PropertySchema.normalizeKey(key) }?.value
        }

        fun canonicalPropertyKey(rawKey: String): String = when (val t = rawKey.trim().lowercase(Locale.ROOT)) {
            "assigned_to", "assigned-to", "assigned to" -> "assigned to"
            "created_by", "created-by", "created by" -> "created by"
            "created_at", "created-at", "created at" -> "created_at"
            "date_range", "date range", "date-range" -> "date-range"
            else -> t
        }

        private fun pathPrefixKeys(logicalPath: String): List<String> {
            val stem = normalizedPathPrefixQuery(logicalPath)
            if (stem.isEmpty()) return emptyList()
            val keys = LinkedHashSet<String>(6)
            keys.add(stem)
            val parts = stem.split('/')
            if (parts.size > 1) {
                var running = ""
                for (i in 0 until parts.size - 1) {
                    running = if (running.isEmpty()) parts[i] else "$running/${parts[i]}"
                    keys.add(running)
                }
            }
            return keys.toList()
        }

        private fun normalizedPathPrefixQuery(rawPrefix: String): String =
            rawPrefix.trim().trim('/').lowercase(Locale.ROOT)

        fun build(
            entries: List<WorkspaceEntrySummary>,
            entriesByLowerPath: Map<String, WorkspaceEntrySummary>,
            todos: WorkspaceTodoSnapshot,
            calendar: WorkspaceCalendarSnapshot,
            notePaths: WorkspacePath.Catalog,
        ): WorkspaceSearchIndex {
            val entryIdByLowerPath = HashMap<String, Int>(entries.size * 2)
            for (i in entries.indices) {
                entryIdByLowerPath.putIfAbsent(entries[i].path.lowercase(Locale.ROOT), i)
            }
            val todoGroupByLowerPath = HashMap<String, WorkspaceTodoPageGroup>(todos.sourceGroups.size * 2)
            for (g in todos.sourceGroups) {
                todoGroupByLowerPath[g.pagePath.lowercase(Locale.ROOT)] = g
            }
            val calendarLowerPaths = HashSet<String>(calendar.items.size * 2)
            for (c in calendar.items) {
                calendarLowerPaths.add(c.pagePath.lowercase(Locale.ROOT))
            }

            val allEntryIds = IntArray(entries.size) { it }
            val activeEntries = IntBuf()
            val archivedEntries = IntBuf()
            val contactEntries = IntBuf()
            val viewEntries = IntBuf()
            val nonContactNonViewEntries = IntBuf()
            val todoEntries = IntBuf()
            val calendarEntries = IntBuf()

            val byTag = HashMap<String, IntBuf>()
            val byPropertyKey = HashMap<String, IntBuf>()
            val byPropertyKeyValue = HashMap<PropertyKeyValue, IntBuf>()
            val byEntryStatus = HashMap<String, IntBuf>()
            val byFrontmatterStatus = HashMap<String, IntBuf>()
            val byAssignedMember = HashMap<String, IntBuf>()
            val unassignedEntries = IntBuf()
            val byMentionedMember = HashMap<String, IntBuf>()
            val byPathPrefix = HashMap<String, IntBuf>()

            val duePairs = ArrayList<Pair<Long, Int>>()
            val effDatePairs = ArrayList<Pair<Long, Int>>()
            val dateRangePairs = ArrayList<Pair<Long, Int>>()
            val createdPairs = ArrayList<Pair<Long, Int>>()
            val updatedPairs = ArrayList<Pair<Long, Int>>(entries.size)

            for (i in entries.indices) {
                val entry = entries[i]
                if (entry.isArchived) archivedEntries.add(i) else activeEntries.add(i)
                if (entry.isContact) contactEntries.add(i)
                if (entry.isView) viewEntries.add(i)
                if (!entry.isContact && !entry.isView) nonContactNonViewEntries.add(i)

                val lowerPath = entry.path.lowercase(Locale.ROOT)
                val todoGroup = todoGroupByLowerPath[lowerPath]
                if (todoGroup != null) todoEntries.add(i)
                if (lowerPath in calendarLowerPaths) calendarEntries.add(i)

                val fmStatus = entry.frontmatterProperties["status"]?.lowercase(Locale.ROOT).orEmpty()
                if (fmStatus.isNotEmpty()) byFrontmatterStatus.getOrPut(fmStatus) { IntBuf() }.add(i)
                val derivedStatus = if (todoGroup != null) {
                    if (todoGroup.allItems.any { !it.isChecked }) "open" else "done"
                } else null
                val effStatus = (derivedStatus ?: fmStatus).lowercase(Locale.ROOT)
                if (effStatus.isNotEmpty()) byEntryStatus.getOrPut(effStatus) { IntBuf() }.add(i)

                val seenTags = HashSet<String>()
                for (rawTag in entry.tags) {
                    val t = rawTag.lowercase(Locale.ROOT)
                    if (seenTags.add(t)) byTag.getOrPut(t) { IntBuf() }.add(i)
                }
                for ((rawKey, rawVal) in entry.frontmatterProperties) {
                    val v = rawVal.trim()
                    if (v.isEmpty()) continue
                    val k = canonicalPropertyKey(rawKey)
                    if (k.isEmpty()) continue
                    byPropertyKey.getOrPut(k) { IntBuf() }.add(i)
                    byPropertyKeyValue.getOrPut(PropertyKeyValue(k, v.lowercase(Locale.ROOT))) { IntBuf() }.add(i)
                }
                if (entry.assignedMemberIds.isEmpty()) {
                    unassignedEntries.add(i)
                } else {
                    for (id in entry.assignedMemberIds) {
                        byAssignedMember.getOrPut(id.lowercase(Locale.ROOT)) { IntBuf() }.add(i)
                    }
                }
                for (id in entry.mentionedMemberIds) {
                    byMentionedMember.getOrPut(id.lowercase(Locale.ROOT)) { IntBuf() }.add(i)
                }
                for (prefix in pathPrefixKeys(notePaths.logicalPath(entry.path))) {
                    byPathPrefix.getOrPut(prefix) { IntBuf() }.add(i)
                }

                entry.dueDate?.let { duePairs.add(it.toEpochDay() to i) }
                val effDay = entry.calendarDate?.toEpochDay()
                    ?: entry.dateRangeStartMs?.let { DayBucketIndex.utcDayFromEpochMs(it) }
                if (effDay != null) effDatePairs.add(effDay to i)
                entry.dateRangeStartMs?.let { dateRangePairs.add(DayBucketIndex.utcDayFromEpochMs(it) to i) }
                entry.createdAt?.let { createdPairs.add(DayBucketIndex.utcDayFromEpochMs(it.toEpochMilli()) to i) }
                updatedPairs.add(DayBucketIndex.utcDayFromEpochMs(entry.updatedAtMs) to i)
            }

            // Todo groups
            val allTodoGroupIds = IntArray(todos.sourceGroups.size) { it }
            val todoGroupsActive = IntBuf()
            val todoGroupsArchived = IntBuf()
            val todoGroupsContact = IntBuf()
            val todoGroupsCalendar = IntBuf()
            val todoGroupsByStatus = HashMap<String, IntBuf>()
            val todoGroupsByTag = HashMap<String, IntBuf>()
            val todoGroupsByPropertyKey = HashMap<String, IntBuf>()
            val todoGroupsByPropertyKeyValue = HashMap<PropertyKeyValue, IntBuf>()
            val todoGroupsByAssignedMember = HashMap<String, IntBuf>()
            val todoGroupsByMentionedMember = HashMap<String, IntBuf>()
            val todoGroupsByPathPrefix = HashMap<String, IntBuf>()
            val todoDuePairs = ArrayList<Pair<Long, Int>>()
            val todoEffDatePairs = ArrayList<Pair<Long, Int>>()
            val todoDateRangePairs = ArrayList<Pair<Long, Int>>()
            val todoCreatedPairs = ArrayList<Pair<Long, Int>>()
            val todoUpdatedPairs = ArrayList<Pair<Long, Int>>(todos.sourceGroups.size)

            for (i in todos.sourceGroups.indices) {
                val g = todos.sourceGroups[i]
                val entry = entriesByLowerPath[g.pagePath.lowercase(Locale.ROOT)]
                if (entry?.isArchived == true) todoGroupsArchived.add(i) else todoGroupsActive.add(i)
                if (g.isContact) todoGroupsContact.add(i)
                if (g.dueDate != null || entry?.calendarDate != null || entry?.dateRangeStartMs != null) {
                    todoGroupsCalendar.add(i)
                }
                var hasOpen = false
                var hasDone = false
                val pageTags = HashSet<String>()
                val pageAssigned = HashSet<String>()
                val pageMentioned = HashSet<String>()
                g.assignedToMemberId?.let { pageAssigned.add(it.lowercase(Locale.ROOT)) }
                for (item in g.allItems) {
                    if (item.isChecked) hasDone = true else hasOpen = true
                    pageTags.addAll(item.effectiveTags)
                    for (m in item.effectiveMentionedMemberIds) pageMentioned.add(m.lowercase(Locale.ROOT))
                    val child = item.linkTarget?.let { WorkspacePath.resolveLink(it, g.pagePath) }
                        ?.let { entriesByLowerPath[it.lowercase(Locale.ROOT)] }
                    if (child != null) {
                        for (a in child.assignedMemberIds) pageAssigned.add(a.lowercase(Locale.ROOT))
                        for (m in child.mentionedMemberIds) pageMentioned.add(m.lowercase(Locale.ROOT))
                    }
                }
                if (hasOpen) todoGroupsByStatus.getOrPut("open") { IntBuf() }.add(i)
                if (hasDone) todoGroupsByStatus.getOrPut("done") { IntBuf() }.add(i)
                for (t in pageTags) todoGroupsByTag.getOrPut(t) { IntBuf() }.add(i)
                for (a in pageAssigned) todoGroupsByAssignedMember.getOrPut(a) { IntBuf() }.add(i)
                for (m in pageMentioned) todoGroupsByMentionedMember.getOrPut(m) { IntBuf() }.add(i)
                for ((rawKey, rawVal) in g.frontmatterProperties) {
                    val v = rawVal.trim()
                    if (v.isEmpty()) continue
                    val k = canonicalPropertyKey(rawKey)
                    if (k.isEmpty()) continue
                    todoGroupsByPropertyKey.getOrPut(k) { IntBuf() }.add(i)
                    todoGroupsByPropertyKeyValue.getOrPut(PropertyKeyValue(k, v.lowercase(Locale.ROOT))) { IntBuf() }.add(i)
                }
                for (prefix in pathPrefixKeys(notePaths.logicalPath(g.pagePath))) {
                    todoGroupsByPathPrefix.getOrPut(prefix) { IntBuf() }.add(i)
                }
                g.dueDate?.let { todoDuePairs.add(it.toEpochDay() to i) }
                val effDay = entry?.calendarDate?.toEpochDay()
                    ?: entry?.dateRangeStartMs?.let { DayBucketIndex.utcDayFromEpochMs(it) }
                if (effDay != null) todoEffDatePairs.add(effDay to i)
                entry?.dateRangeStartMs?.let { todoDateRangePairs.add(DayBucketIndex.utcDayFromEpochMs(it) to i) }
                entry?.createdAt?.let { todoCreatedPairs.add(DayBucketIndex.utcDayFromEpochMs(it.toEpochMilli()) to i) }
                todoUpdatedPairs.add(DayBucketIndex.utcDayFromEpochMs(g.updatedAtMs) to i)
            }

            // Calendar items
            val allCalendarItemIds = IntArray(calendar.items.size) { it }
            val calItemsActive = IntBuf()
            val calItemsArchived = IntBuf()
            val calItemsContact = IntBuf()
            val calItemsByTag = HashMap<String, IntBuf>()
            val calItemsByPropertyKey = HashMap<String, IntBuf>()
            val calItemsByPropertyKeyValue = HashMap<PropertyKeyValue, IntBuf>()
            val calItemsByFrontmatterStatus = HashMap<String, IntBuf>()
            val calItemsByAssignedMember = HashMap<String, IntBuf>()
            val calItemsByMentionedMember = HashMap<String, IntBuf>()
            val calItemsByPathPrefix = HashMap<String, IntBuf>()
            val calDuePairs = ArrayList<Pair<Long, Int>>()
            val calEffDatePairs = ArrayList<Pair<Long, Int>>()
            val calDateRangePairs = ArrayList<Pair<Long, Int>>()
            val calCreatedPairs = ArrayList<Pair<Long, Int>>()
            val calUpdatedPairs = ArrayList<Pair<Long, Int>>(calendar.items.size)

            for (i in calendar.items.indices) {
                val item = calendar.items[i]
                val entry = entriesByLowerPath[item.pagePath.lowercase(Locale.ROOT)]
                if (entry?.isArchived == true) calItemsArchived.add(i) else calItemsActive.add(i)
                if (item.isContact) calItemsContact.add(i)
                for (t in item.effectiveTags) calItemsByTag.getOrPut(t) { IntBuf() }.add(i)
                val fmStatus = item.frontmatterProperties["status"]?.lowercase(Locale.ROOT).orEmpty()
                if (fmStatus.isNotEmpty()) calItemsByFrontmatterStatus.getOrPut(fmStatus) { IntBuf() }.add(i)
                for ((rawKey, rawVal) in item.frontmatterProperties) {
                    val v = rawVal.trim()
                    if (v.isEmpty()) continue
                    val k = canonicalPropertyKey(rawKey)
                    if (k.isEmpty()) continue
                    calItemsByPropertyKey.getOrPut(k) { IntBuf() }.add(i)
                    calItemsByPropertyKeyValue.getOrPut(PropertyKeyValue(k, v.lowercase(Locale.ROOT))) { IntBuf() }.add(i)
                }
                for (a in entry?.assignedMemberIds.orEmpty()) {
                    calItemsByAssignedMember.getOrPut(a.lowercase(Locale.ROOT)) { IntBuf() }.add(i)
                }
                for (m in entry?.mentionedMemberIds.orEmpty()) {
                    calItemsByMentionedMember.getOrPut(m.lowercase(Locale.ROOT)) { IntBuf() }.add(i)
                }
                for (prefix in pathPrefixKeys(notePaths.logicalPath(item.pagePath))) {
                    calItemsByPathPrefix.getOrPut(prefix) { IntBuf() }.add(i)
                }
                item.dueDate?.let { calDuePairs.add(it.toEpochDay() to i) }
                val itemDay = DayBucketIndex.utcDayFromEpochMs(item.startEpochMs)
                val calDay = if (item.kind == WorkspaceCalendarItemKind.DATE) itemDay else entry?.calendarDate?.toEpochDay()
                val drDay = if (item.kind == WorkspaceCalendarItemKind.DATE_RANGE) itemDay else entry?.dateRangeStartMs?.let { DayBucketIndex.utcDayFromEpochMs(it) }
                val effDay = calDay ?: drDay
                if (effDay != null) calEffDatePairs.add(effDay to i)
                if (drDay != null) calDateRangePairs.add(drDay to i)
                entry?.createdAt?.let { calCreatedPairs.add(DayBucketIndex.utcDayFromEpochMs(it.toEpochMilli()) to i) }
                calUpdatedPairs.add(DayBucketIndex.utcDayFromEpochMs(item.updatedAtMs) to i)
            }

            fun <K> Map<K, IntBuf>.freeze(): Map<K, IntArray> = mapValues { it.value.toIntArray() }

            return WorkspaceSearchIndex(
                entryIdByLowerPath = entryIdByLowerPath,
                todoGroupByLowerPath = todoGroupByLowerPath,
                calendarLowerPaths = calendarLowerPaths,
                allEntryIds = allEntryIds,
                activeEntryIds = activeEntries.toIntArray(),
                archivedEntryIds = archivedEntries.toIntArray(),
                contactEntryIds = contactEntries.toIntArray(),
                viewEntryIds = viewEntries.toIntArray(),
                nonContactNonViewEntryIds = nonContactNonViewEntries.toIntArray(),
                todoEntryIds = todoEntries.toIntArray(),
                calendarEntryIds = calendarEntries.toIntArray(),
                byTag = byTag.freeze(),
                byPropertyKey = byPropertyKey.freeze(),
                byPropertyKeyValue = byPropertyKeyValue.freeze(),
                byEntryStatus = byEntryStatus.freeze(),
                byFrontmatterStatus = byFrontmatterStatus.freeze(),
                byAssignedMember = byAssignedMember.freeze(),
                unassignedEntryIds = unassignedEntries.toIntArray(),
                byMentionedMember = byMentionedMember.freeze(),
                byPathPrefix = byPathPrefix.freeze(),
                dueDateIndex = DayBucketIndex.build(duePairs),
                effectiveDateIndex = DayBucketIndex.build(effDatePairs),
                dateRangeIndex = DayBucketIndex.build(dateRangePairs),
                createdAtIndex = DayBucketIndex.build(createdPairs),
                updatedAtIndex = DayBucketIndex.build(updatedPairs),
                allTodoGroupIds = allTodoGroupIds,
                todoGroupsActive = todoGroupsActive.toIntArray(),
                todoGroupsArchived = todoGroupsArchived.toIntArray(),
                todoGroupsContact = todoGroupsContact.toIntArray(),
                todoGroupsCalendar = todoGroupsCalendar.toIntArray(),
                todoGroupsByStatus = todoGroupsByStatus.freeze(),
                todoGroupsByTag = todoGroupsByTag.freeze(),
                todoGroupsByPropertyKey = todoGroupsByPropertyKey.freeze(),
                todoGroupsByPropertyKeyValue = todoGroupsByPropertyKeyValue.freeze(),
                todoGroupsByAssignedMember = todoGroupsByAssignedMember.freeze(),
                todoGroupsByMentionedMember = todoGroupsByMentionedMember.freeze(),
                todoGroupsByPathPrefix = todoGroupsByPathPrefix.freeze(),
                todoGroupsDueDate = DayBucketIndex.build(todoDuePairs),
                todoGroupsEffectiveDate = DayBucketIndex.build(todoEffDatePairs),
                todoGroupsDateRange = DayBucketIndex.build(todoDateRangePairs),
                todoGroupsCreatedAt = DayBucketIndex.build(todoCreatedPairs),
                todoGroupsUpdatedAt = DayBucketIndex.build(todoUpdatedPairs),
                allCalendarItemIds = allCalendarItemIds,
                calItemsActive = calItemsActive.toIntArray(),
                calItemsArchived = calItemsArchived.toIntArray(),
                calItemsContact = calItemsContact.toIntArray(),
                calItemsByTag = calItemsByTag.freeze(),
                calItemsByPropertyKey = calItemsByPropertyKey.freeze(),
                calItemsByPropertyKeyValue = calItemsByPropertyKeyValue.freeze(),
                calItemsByFrontmatterStatus = calItemsByFrontmatterStatus.freeze(),
                calItemsByAssignedMember = calItemsByAssignedMember.freeze(),
                calItemsByMentionedMember = calItemsByMentionedMember.freeze(),
                calItemsByPathPrefix = calItemsByPathPrefix.freeze(),
                calItemsDueDate = DayBucketIndex.build(calDuePairs),
                calItemsEffectiveDate = DayBucketIndex.build(calEffDatePairs),
                calItemsDateRange = DayBucketIndex.build(calDateRangePairs),
                calItemsCreatedAt = DayBucketIndex.build(calCreatedPairs),
                calItemsUpdatedAt = DayBucketIndex.build(calUpdatedPairs),
            )
        }
    }
}
