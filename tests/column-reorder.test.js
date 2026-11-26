"use strict";

const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

// ColumnReorder.js is ordinary JavaScript (no QML directives). Evaluate the
// production source unchanged and expose the planner under test.
function loadPlanner() {
    const filename = path.join(__dirname, "..", "ColumnReorder.js");
    const source = readFileSync(filename, "utf8");
    const context = vm.createContext({});
    vm.runInContext(`${source}\nthis.__planner = planColumnMove;\n`, context);
    return context.__planner;
}

const planColumnMove = loadPlanner();

// Independent implementation of Niri's move_column_to_index semantics, used to
// replay the production steps. Kept deliberately simple and separate from the
// module's internal simulation.
function applySteps(order, steps) {
    const current = order.slice();
    for (const step of steps) {
        const from = current.indexOf(step.column);
        assert.notEqual(from, -1, `step moves missing column ${step.column}`);
        const target = Math.min(Math.max(step.index - 1, 0), current.length - 1);
        const [column] = current.splice(from, 1);
        current.splice(target, 0, column);
    }
    return current;
}

function sourceWindows(columns) {
    return columns.map((column, index) => ({ id: 100 + index, column }));
}

function expectedOrder(order, sourceColumns, gap) {
    const reduced = order.filter(column => !sourceColumns.includes(column));
    return reduced.slice(0, gap).concat(sourceColumns).concat(reduced.slice(gap));
}

// The taskbar determines a gap by pointing at an entry and choosing a side:
//   gap < reduced.length -> before reduced[gap]
//   gap === reduced.length -> after the last reduced column
function targetForGap(reduced, gap) {
    if (gap < reduced.length) return { windows: [{ column: reduced[gap] }], side: "before" };
    return { windows: [{ column: reduced[reduced.length - 1] }], side: "after" };
}

test("moves a single window left and right", () => {
    const order = [1, 2, 3, 4];
    const right = planColumnMove(order, [{ id: 10, column: 1 }], [{ column: 3 }], "after");
    assert.equal(right.ok, true);
    assert.deepEqual(applySteps(order, right.steps), [2, 3, 1, 4]);

    const left = planColumnMove(order, [{ id: 10, column: 4 }], [{ column: 2 }], "before");
    assert.equal(left.ok, true);
    assert.deepEqual(applySteps(order, left.steps), [1, 4, 2, 3]);
});

test("before/after a single target column are distinct", () => {
    const order = [1, 2, 3, 4];
    const before = planColumnMove(order, [{ id: 10, column: 1 }], [{ column: 3 }], "before");
    const after = planColumnMove(order, [{ id: 10, column: 1 }], [{ column: 3 }], "after");
    assert.deepEqual(applySteps(order, before.steps), [2, 1, 3, 4]);
    assert.deepEqual(applySteps(order, after.steps), [2, 3, 1, 4]);
});

test("dropping where the window already is produces no steps", () => {
    const order = [1, 2, 3, 4];
    assert.equal(planColumnMove(order, [{ id: 10, column: 2 }], [{ column: 1 }], "after").steps.length, 0);
    assert.equal(planColumnMove(order, [{ id: 10, column: 2 }], [{ column: 3 }], "before").steps.length, 0);
    assert.equal(planColumnMove(order, [{ id: 10, column: 2 }], [{ column: 2 }], "after").steps.length, 0);
});

test("moves a grouped app as a contiguous block and preserves its order", () => {
    const order = [1, 2, 3, 4, 5, 6];
    // Group at columns 3 and 5 (non-contiguous), move it before column 1.
    const plan = planColumnMove(
        order,
        [{ id: 30, column: 3 }, { id: 50, column: 5 }],
        [{ column: 1 }],
        "before"
    );
    assert.equal(plan.ok, true);
    assert.deepEqual(applySteps(order, plan.steps), [3, 5, 1, 2, 4, 6]);
});

test("a group with several windows in one column moves that column once", () => {
    const order = [1, 2, 3, 4];
    const plan = planColumnMove(
        order,
        [
            { id: 30, column: 3 },
            { id: 31, column: 3 },
            { id: 32, column: 3 }
        ],
        [{ column: 1 }],
        "before"
    );
    assert.equal(plan.ok, true);
    assert.equal(plan.steps.length, 1);
    assert.equal(plan.steps[0].windowId, 30);
    assert.deepEqual(applySteps(order, plan.steps), [3, 1, 2, 4]);
});

test("target group anchors before its first column or after its last", () => {
    const order = [1, 2, 3, 4, 5, 6, 7];
    const target = [{ column: 5 }, { column: 7 }];

    const before = planColumnMove(order, [{ id: 10, column: 1 }], target, "before");
    assert.deepEqual(applySteps(order, before.steps), [2, 3, 4, 1, 5, 6, 7]);

    const after = planColumnMove(order, [{ id: 10, column: 1 }], target, "after");
    assert.deepEqual(applySteps(order, after.steps), [2, 3, 4, 5, 6, 7, 1]);
});

test("columns hidden from the taskbar still count for the resulting order", () => {
    // Column 2 belongs to an app hidden with hiddenAppIds (e.g. quake).
    const order = [1, 2, 3, 4, 5];
    const plan = planColumnMove(order, [{ id: 10, column: 4 }], [{ column: 2 }], "before");
    assert.equal(plan.ok, true);
    assert.deepEqual(applySteps(order, plan.steps), [1, 4, 2, 3, 5]);
});

test("a floating window without a column cannot be dragged", () => {
    const plan = planColumnMove([1, 2, 3], [], [{ column: 2 }], "after");
    assert.equal(plan.ok, false);
    assert.equal(plan.reason, "source-not-tiled");
});

test("a target that only shares the source columns is a no-op", () => {
    // Different app stacked in the same column as the dragged group.
    const plan = planColumnMove([1, 2, 3], [{ id: 20, column: 2 }], [{ column: 2 }], "after");
    assert.equal(plan.ok, false);
    assert.equal(plan.reason, "target-not-tiled");
});

test("stale source windows outside the workspace are ignored", () => {
    const plan = planColumnMove([1, 2, 3], [{ id: 20, column: 9 }], [{ column: 2 }], "after");
    assert.equal(plan.ok, false);
    assert.equal(plan.reason, "source-not-tiled");
});

test("an unknown side is rejected", () => {
    const plan = planColumnMove([1, 2, 3], [{ id: 20, column: 1 }], [{ column: 2 }], "left");
    assert.equal(plan.ok, false);
    assert.equal(plan.reason, "bad-side");
});

test("the whole workspace being dragged is a no-op", () => {
    const plan = planColumnMove(
        [1, 2, 3],
        [{ id: 10, column: 1 }, { id: 20, column: 2 }, { id: 30, column: 3 }],
        [{ column: 2 }],
        "after"
    );
    assert.equal(plan.ok, true);
    assert.equal(plan.steps.length, 0);
});

test("a large group still ends in the requested order", () => {
    const order = Array.from({ length: 18 }, (_, index) => index + 1);
    const source = [2, 5, 8, 11, 14, 17];
    const reduced = order.filter(column => !source.includes(column));
    const gap = reduced.indexOf(9);
    const plan = planColumnMove(order, sourceWindows(source), [{ column: 9 }], "before");
    assert.equal(plan.ok, true);
    assert.deepEqual(applySteps(order, plan.steps), expectedOrder(order, source, gap));
});

test("exhaustive: every source subset, gap and side lands exactly on the target order", () => {
    for (let size = 2; size <= 7; size++) {
        const order = Array.from({ length: size }, (_, index) => index + 1);
        for (let count = 1; count < size; count++) {
            // All source subsets of the requested size.
            const combinations = [];
            const choose = (start, picked) => {
                if (picked.length === count) {
                    combinations.push(picked.slice());
                    return;
                }
                for (let value = start; value <= size; value++) choose(value + 1, picked.concat(value));
            };
            choose(1, []);

            for (const source of combinations) {
                const reduced = order.filter(column => !source.includes(column));
                for (let gap = 0; gap <= reduced.length; gap++) {
                    const target = targetForGap(reduced, gap);
                    const plan = planColumnMove(order, sourceWindows(source), target.windows, target.side);
                    assert.equal(
                        plan.ok,
                        true,
                        `size=${size} source=${source} gap=${gap} reason=${plan.reason}`
                    );
                    assert.deepEqual(
                        applySteps(order, plan.steps),
                        expectedOrder(order, source, gap),
                        `size=${size} source=${source} gap=${gap} side=${target.side}`
                    );
                }
            }
        }
    }
});
