/*
 * Column reordering for the Unified Taskbar on Niri.
 *
 * Niri lays tiled windows out in scrolling columns. The taskbar shows one entry
 * per window (or per app group) in layout order, so reordering entries means
 * moving the columns that hold them. Niri's `MoveColumnToIndex` action works on
 * the focused column and takes a 1-based destination index in the list that
 * still contains the focused column:
 *
 *   index <=> order[i] where order is the current column list
 *
 * The planner below turns "move these windows before/after that entry" into a
 * sequence of `{ windowId, index }` steps. It only ever moves columns that
 * belong to the dragged entry, so other apps keep their relative order. A
 * grouped entry is inserted as one contiguous block (non-contiguous groups are
 * compacted), preserving the source order of the group.
 *
 * Everything here is pure so it can be tested without DMS or Niri.
 */

function _toColumn(value) {
    var number = Number(value);
    return isFinite(number) && Math.floor(number) === number ? number : null;
}

function normalizeColumns(columns) {
    var seen = {};
    var result = [];
    columns = Array.isArray(columns) ? columns : [];
    for (var i = 0; i < columns.length; i++) {
        var column = _toColumn(columns[i]);
        if (column === null || column < 1 || seen[column]) continue;
        seen[column] = true;
        result.push(column);
    }
    result.sort(function (a, b) { return a - b; });
    return result;
}

function _sourceColumns(sourceWindows, allowed) {
    var byColumn = {};
    var columns = [];
    sourceWindows = Array.isArray(sourceWindows) ? sourceWindows : [];
    for (var i = 0; i < sourceWindows.length; i++) {
        var source = sourceWindows[i] || {};
        var column = _toColumn(source.column);
        if (column === null || column < 1 || byColumn[column] !== undefined) continue;
        if (allowed && !allowed[column]) continue;
        if (source.id === undefined || source.id === null) continue;
        byColumn[column] = source.id;
        columns.push(column);
    }
    columns.sort(function (a, b) { return a - b; });
    return { columns: columns, byColumn: byColumn };
}

function _targetColumns(targetWindows, excluded) {
    var seen = {};
    var columns = [];
    targetWindows = Array.isArray(targetWindows) ? targetWindows : [];
    for (var i = 0; i < targetWindows.length; i++) {
        var target = targetWindows[i] || {};
        var column = _toColumn(target.column);
        if (column === null || column < 1 || excluded[column] || seen[column]) continue;
        seen[column] = true;
        columns.push(column);
    }
    columns.sort(function (a, b) { return a - b; });
    return columns;
}

function _without(columns, removed) {
    var result = [];
    for (var i = 0; i < columns.length; i++) {
        if (!removed[columns[i]]) result.push(columns[i]);
    }
    return result;
}

function _indexOf(list, value) {
    for (var i = 0; i < list.length; i++) {
        if (list[i] === value) return i;
    }
    return -1;
}

// Mirrors Niri's ScrollingSpace::move_column_to_index: the destination is
// clamped against the list length *before* the column is removed.
function _moveColumn(order, column, index) {
    var from = _indexOf(order, column);
    if (from === -1) return order;
    var target = Math.min(Math.max(index - 1, 0), order.length - 1);
    var next = order.slice();
    next.splice(from, 1);
    next.splice(target, 0, column);
    return next;
}

function _sameOrder(a, b) {
    if (a.length !== b.length) return false;
    for (var i = 0; i < a.length; i++) {
        if (a[i] !== b[i]) return false;
    }
    return true;
}

/* Plan a column move.
 *
 * `columns`       every tiled column of the workspace, 1-based (unsorted/dupes OK)
 * `sourceWindows` [{ id, column }] tiled windows of the dragged entry
 * `targetWindows` [{ column }]     tiled windows of the entry it was dropped on
 * `side`          "before" | "after"
 *
 * Returns { ok, steps: [{ windowId, column, index }], reason? }. An empty steps
 * array with ok === true means the drop does not change the order.
 */
function planColumnMove(columns, sourceWindows, targetWindows, side) {
    var order = normalizeColumns(columns);
    if (side !== "before" && side !== "after") {
        return { ok: false, reason: "bad-side", steps: [] };
    }

    var orderSet = {};
    for (var orderIndex = 0; orderIndex < order.length; orderIndex++) orderSet[order[orderIndex]] = true;

    var source = _sourceColumns(sourceWindows, orderSet);
    if (source.columns.length === 0) {
        return { ok: false, reason: "source-not-tiled", steps: [] };
    }

    var sourceSet = {};
    for (var i = 0; i < source.columns.length; i++) sourceSet[source.columns[i]] = true;

    var reduced = _without(order, sourceSet);
    if (reduced.length === 0) {
        // The group is the whole workspace; its order cannot change.
        return { ok: true, steps: [] };
    }

    var targets = _targetColumns(targetWindows, sourceSet);
    if (targets.length === 0) {
        // Every target column belongs to the source group (stacked apps in the
        // same column) or the target is stale: there is nowhere to insert.
        return { ok: false, reason: "target-not-tiled", steps: [] };
    }

    var anchorColumn = side === "before" ? targets[0] : targets[targets.length - 1];
    var anchorIndex = _indexOf(reduced, anchorColumn);
    if (anchorIndex === -1) {
        return { ok: false, reason: "target-not-in-layout", steps: [] };
    }
    var gap = side === "before" ? anchorIndex : anchorIndex + 1;

    var finalOrder = reduced.slice(0, gap).concat(source.columns).concat(reduced.slice(gap));
    if (_sameOrder(order, finalOrder)) {
        return { ok: true, steps: [] };
    }

    var current = order.slice();
    var steps = [];

    if (gap < reduced.length) {
        // Build the block immediately before the first non-source column at or
        // after the gap. Inserting the source columns right-to-left means each
        // one is placed before the block already built.
        var beforeAnchor = reduced[gap];
        for (var beforeIndex = source.columns.length - 1; beforeIndex >= 0; beforeIndex--) {
            var beforeColumn = source.columns[beforeIndex];
            var beforeFrom = _indexOf(current, beforeColumn) + 1;
            var beforeTo = _indexOf(current, beforeAnchor) + 1;
            var beforeTarget = beforeFrom < beforeTo ? beforeTo - 1 : beforeTo;
            if (beforeTarget !== beforeFrom) {
                steps.push({
                    windowId: source.byColumn[beforeColumn],
                    column: beforeColumn,
                    index: beforeTarget
                });
                current = _moveColumn(current, beforeColumn, beforeTarget);
            }
            beforeAnchor = beforeColumn;
        }
    } else {
        // The block goes after the last non-source column. Insert left-to-right
        // so each source lands after the block already built.
        var afterAnchor = reduced[reduced.length - 1];
        for (var afterIndex = 0; afterIndex < source.columns.length; afterIndex++) {
            var afterColumn = source.columns[afterIndex];
            var afterFrom = _indexOf(current, afterColumn) + 1;
            var afterTo = _indexOf(current, afterAnchor) + 1;
            var afterTarget = afterFrom < afterTo ? afterTo : afterTo + 1;
            if (afterTarget !== afterFrom) {
                steps.push({
                    windowId: source.byColumn[afterColumn],
                    column: afterColumn,
                    index: afterTarget
                });
                current = _moveColumn(current, afterColumn, afterTarget);
            }
            afterAnchor = afterColumn;
        }
    }

    if (!_sameOrder(current, finalOrder)) {
        // A bug here would move windows to the wrong place; refuse instead.
        return { ok: false, reason: "planner-mismatch", steps: [] };
    }

    return { ok: true, steps: steps, gap: gap, finalOrder: finalOrder };
}
