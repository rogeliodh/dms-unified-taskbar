import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Wayland
import Quickshell.Widgets
import Quickshell.Hyprland
import Quickshell.I3
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.Plugins
import qs.Services
import qs.Widgets
import "TaskbarModel.js" as TaskbarLogic
import "ColumnReorder.js" as ColumnReorder

PluginComponent {
    id: root

    layerNamespacePlugin: "unified-taskbar"

    readonly property string screenName: parentScreen?.name ?? ""

    readonly property string effectiveScreenName: {
        if (!SettingsData.workspaceFollowFocus)
            return root.screenName;

        switch (CompositorService.compositor) {
        case "niri":
            return NiriService.currentOutput || root.screenName;
        case "hyprland":
            return Hyprland.focusedWorkspace?.monitor?.name || root.screenName;
        case "dwl":
            return typeof DwlService !== "undefined" ? (DwlService.activeOutput || root.screenName) : root.screenName;
        case "sway":
        case "scroll":
        case "miracle":
            const focusedWs = I3.workspaces?.values?.find(ws => ws.focused === true);
            return focusedWs?.monitor?.name || root.screenName;
        default:
            return root.screenName;
        }
    }

    // Per-screen settings: pluginData.screenOverrides is a JSON object keyed by
    // screen (output) name whose keys override the global plugin settings for
    // that monitor only, e.g.
    //   {"HDMI-A-2": {"ungroupAppIds": "firefox_firefox", "compactMode": true}}
    readonly property var screenOverrides: {
        try {
            const parsed = JSON.parse(String(pluginData.screenOverrides ?? ""));
            return parsed && typeof parsed === "object" ? parsed : {};
        } catch (e) {
            return {};
        }
    }

    function setting(key, fallback) {
        const override = root.screenOverrides[root.screenName];
        if (override && override[key] !== undefined)
            return override[key];
        return pluginData[key] !== undefined ? pluginData[key] : fallback;
    }

    function appIdList(value) {
        return String(value ?? "").split(",").map(s => s.trim()).filter(s => s !== "");
    }

    // How many entries each app has across the workspace pills currently on
    // screen. The context menu only offers "Group" when there is something to
    // merge (two or more entries of the same app).
    readonly property var entryCountByApp: {
        const counts = {};
        const workspaces = root.groupedWorkspaces || [];
        for (let i = 0; i < workspaces.length; i++) {
            const entries = workspaces[i] && workspaces[i].entries ? workspaces[i].entries : [];
            for (let j = 0; j < entries.length; j++) {
                const appId = entries[j].appId;
                if (appId)
                    counts[appId] = (counts[appId] || 0) + 1;
            }
        }
        return counts;
    }

    function appGroupingState(record, overflowVisible) {
        if (overflowVisible || !record || !record.appId)
            return "single";
        if (record.isGrouped)
            return (record.windows || []).length > 1 ? "grouped" : "single";
        // "Group" only means something while app grouping is enabled globally.
        if (!root.groupByApp)
            return "single";
        return (root.entryCountByApp[record.appId] || 0) > 1 ? "ungrouped" : "single";
    }

    // Toggle grouping for one app on this monitor only. The decision lives in
    // the per-screen `ungroupAppIds` override (the list the settings UI also
    // edits), so grouping Firefox on the KTC leaves the Samsung untouched.
    function setAppGrouping(record, grouped) {
        if (!record || !record.appId || !root.screenName)
            return;
        const overrides = JSON.parse(JSON.stringify(root.screenOverrides || {}));
        const screenOverride = overrides[root.screenName] && typeof overrides[root.screenName] === "object"
            ? overrides[root.screenName] : {};
        const current = screenOverride.ungroupAppIds !== undefined
            ? screenOverride.ungroupAppIds : pluginData.ungroupAppIds;
        const next = TaskbarLogic.nextUngroupList(root.appIdList(current), record.appId, grouped);
        if (next.length > 0)
            screenOverride.ungroupAppIds = next.join(",");
        else
            delete screenOverride.ungroupAppIds;
        if (Object.keys(screenOverride).length > 0)
            overrides[root.screenName] = screenOverride;
        else
            delete overrides[root.screenName];
        SettingsData.setPluginSetting(root.pluginId, "screenOverrides", JSON.stringify(overrides));
        PluginService.pluginDataChanged(root.pluginId);
    }

    // The badge already carries the count, so the pill label drops the "(N)"
    // prefix. With the badge disabled the label keeps the raw title, otherwise
    // the unread count would disappear entirely.
    function entryLabel(title) {
        if (!root.unreadBadge) return title;
        return TaskbarLogic.splitTitleCount(title).title;
    }

    function coreAppFor(appId, title) {
        if (appId !== "org.quickshell" || !title)
            return null;
        const coreApps = AppSearchService.coreApps || [];
        for (let i = 0; i < coreApps.length; i++) {
            if (coreApps[i].name === title)
                return coreApps[i];
        }
        return null;
    }

    function entryIconSource(appId, title) {
        const coreApp = root.coreAppFor(appId, title);
        if (coreApp && coreApp.icon)
            return Quickshell.iconPath(coreApp.icon, true) || "";
        if (!appId)
            return "";
        return Paths.getAppIcon(appId, DesktopEntries.heuristicLookup(appId));
    }

    // ---- Drag to reorder (Niri) -------------------------------------------
    // The bar is a view of Niri's column order, so dragging an entry moves the
    // column(s) behind it. Niri's MoveColumnToIndex works on the focused column
    // and uses 1-based indices in the list that still contains it: focus a
    // window of the column, then send the action. See ColumnReorder.js.

    function niriWindowById(id) {
        if (id === undefined || id === null)
            return null;
        const windows = NiriService.windows || [];
        for (let i = 0; i < windows.length; i++) {
            if (windows[i] && windows[i].id === id)
                return windows[i];
        }
        return null;
    }

    function niriWindowColumn(window) {
        const position = window && window.layout ? window.layout.pos_in_scrolling_layout : null;
        return position && position.length >= 2 && position[0] > 0 ? position[0] : 0;
    }

    // Every tiled column of the workspace, including windows hidden from the
    // bar (hiddenAppIds) and entries behind the +N pill. Indices must account
    // for them or Niri would insert into the wrong slot.
    function workspaceColumns(workspaceId) {
        const columns = [];
        const windows = NiriService.windows || [];
        for (let i = 0; i < windows.length; i++) {
            const window = windows[i];
            if (!window || window.workspace_id !== workspaceId)
                continue;
            const column = root.niriWindowColumn(window);
            if (column > 0 && columns.indexOf(column) === -1)
                columns.push(column);
        }
        columns.sort((a, b) => a - b);
        return columns;
    }

    // One entry per tiled window of the entry, with the column it lives in.
    // A grouped entry therefore returns several windows (and possibly several
    // columns); floating windows have no column and are ignored.
    function entryWindows(entry, workspaceId) {
        const result = [];
        const windows = entry && entry.windows ? entry.windows : [];
        for (let i = 0; i < windows.length; i++) {
            const id = windows[i] ? windows[i].niriWindowId : undefined;
            if (id === undefined || id === null)
                continue;
            const window = root.niriWindowById(id);
            if (!window || window.workspace_id !== workspaceId)
                continue;
            const column = root.niriWindowColumn(window);
            if (column > 0)
                result.push({id: window.id, column: column});
        }
        return result;
    }

    function canDragEntry(entry, workspaceId) {
        if (!root.dragReorder || !CompositorService.isNiri)
            return false;
        return root.entryWindows(entry, workspaceId).length > 0;
    }

    function beginEntryDrag(entry, workspaceId) {
        root._entryDragSource = entry;
        root._entryDragSourceKey = entry && entry.entryKey ? entry.entryKey : "";
        root._entryDragWorkspaceId = workspaceId;
        root._entryDragTarget = null;
        root._entryDragTargetKey = "";
        root._entryDragSide = "";
        root._entryDragActive = true;
        root._entryDragSuppressClick = true;
    }

    function setEntryDragTarget(entry, side) {
        if (!entry || entry === root._entryDragSource) {
            root._entryDragTarget = null;
            root._entryDragTargetKey = "";
            root._entryDragSide = "";
            return;
        }
        root._entryDragTarget = entry;
        root._entryDragTargetKey = entry.entryKey || "";
        root._entryDragSide = side;
    }

    // Pointer position -> insertion gap. The gap belongs to the first entry
    // whose centre is to the right of the pointer; past the last centre the
    // drop is "after" the last entry. Dropping on the source itself clears the
    // target; the adjacent gaps resolve to a no-op in ColumnReorder.js.
    function updateEntryDrag(delegate, mouseArea, mouseX, mouseY) {
        const row = delegate.parent;
        if (!row)
            return;
        const point = mouseArea.mapToItem(row, mouseX, mouseY);
        const coordinate = root.isVertical ? point.y : point.x;
        const children = row.children || [];
        let target = null;
        let side = "after";
        for (let i = 0; i < children.length; i++) {
            const child = children[i];
            if (!child || child.entryData === undefined)
                continue;
            const centre = root.isVertical
                ? child.y + child.height / 2
                : child.x + child.width / 2;
            if (coordinate < centre) {
                target = child.entryData;
                side = "before";
                break;
            }
        }
        if (!target) {
            for (let i = children.length - 1; i >= 0; i--) {
                const child = children[i];
                if (child && child.entryData !== undefined) {
                    target = child.entryData;
                    break;
                }
            }
        }
        root.setEntryDragTarget(target, side);
    }

    function clearEntryDrag() {
        root._entryDragActive = false;
        root._entryDragSource = null;
        root._entryDragTarget = null;
        root._entryDragSourceKey = "";
        root._entryDragTargetKey = "";
        root._entryDragSide = "";
        root._entryDragWorkspaceId = null;
    }

    function finishEntryDrag() {
        const source = root._entryDragSource;
        const target = root._entryDragTarget;
        const side = root._entryDragSide;
        const workspaceId = root._entryDragWorkspaceId;
        root.clearEntryDrag();

        if (!source || !target || !side || !CompositorService.isNiri)
            return;

        const columns = root.workspaceColumns(workspaceId);
        const sourceWindows = root.entryWindows(source, workspaceId);
        const targetWindows = root.entryWindows(target, workspaceId);
        const plan = ColumnReorder.planColumnMove(columns, sourceWindows, targetWindows, side);
        if (!plan.ok) {
            if (plan.reason === "planner-mismatch")
                console.warn("unifiedTaskbar: column reorder plan rejected:", plan.reason);
            return;
        }
        if (plan.steps.length === 0)
            return;

        // Do not start moving columns if any target window disappeared while
        // the drop was being resolved.
        for (let i = 0; i < plan.steps.length; i++) {
            if (!root.niriWindowById(plan.steps[i].windowId))
                return;
        }

        for (let i = 0; i < plan.steps.length; i++) {
            const step = plan.steps[i];
            if (!NiriService.focusWindow(step.windowId)
                    || !NiriService.send({"Action": {"MoveColumnToIndex": {"index": step.index}}})) {
                console.warn("unifiedTaskbar: column reorder stopped at step", i);
                return;
            }
        }
    }

    readonly property bool groupByApp: setting("groupByApp", false)
    readonly property bool compactMode: setting("compactMode", false)
    readonly property bool allMonitors: setting("allMonitors", false)
    readonly property bool currentWorkspaceOnly: setting("currentWorkspaceOnly", false)
    readonly property var hiddenAppIds: appIdList(setting("hiddenAppIds", ""))
    readonly property var ungroupAppIds: appIdList(setting("ungroupAppIds", ""))
    readonly property bool reverseMonitorOrder: setting("reverseMonitorOrder", false)
    readonly property bool filledPills: setting("filledPills", false)
    readonly property bool unreadBadge: setting("unreadBadge", true)
    readonly property bool dragReorder: setting("dragReorder", true)

    readonly property real iconPadding: setting("iconPadding", Theme.spacingS)
    readonly property real itemSpacing: setting("itemSpacing", Theme.spacingXS)
    readonly property real workspaceSpacing: setting("workspaceSpacing", Theme.spacingXS)

    // Maximum width of the context menu (grouped-window list), bounded by the
    // screen so the popup can never exceed the monitor.
    readonly property real menuWidth: {
        const configured = Number(setting("menuWidth", 360));
        const limit = root.parentScreen ? root.parentScreen.width - 24 : 360;
        return Math.max(180, Math.min(isFinite(configured) ? configured : 360, limit));
    }
    readonly property string menuAlignment: setting("menuAlignment", "center")

    // DMS gives every widget the width available to its section. The taskbar is
    // in the left section and must not grow underneath the center/right widgets,
    // so it uses this budget to shrink its labels. Declaring the property is
    // enough for WidgetHost to bind it.
    property real sectionAvailablePrimarySize: 0

    // DMS 2.1 asks flexible widgets for the width they would like
    // (naturalPrimarySize) and the width they can live with
    // (minimumPrimarySize), allots something in between and hands the result
    // back as allottedPrimarySize. A widget that only reports its current width
    // is treated as rigid, so the bar moves it into the section overflow as soon
    // as its width collides with the next section: that is why after the 2.1
    // upgrade the taskbar collapsed into the expander next to the workspaces.
    property real allottedPrimarySize: 0

    readonly property real entryIconSize: Theme.barIconSize(root.barThickness, undefined, root.barConfig?.maximizeWidgetIcons, root.barConfig?.iconScale)
    readonly property real pillInset: Math.max(root.iconPadding, Theme.spacingXS)
    readonly property real overflowPillReserve: Math.ceil(overflowTextMetrics.implicitWidth + root.pillInset * 2)

    // DMS only hands widgets the center-section boundary (or a third of the bar
    // when there is no center widget). Resolve the real center/right section
    // edges so a bar without center widgets does not shrink labels into
    // uselessness. If a future shell version renames the sections, the DMS
    // sectionAvailablePrimarySize value is still used as the fallback.
    property var _barCenterSection: null
    property var _barRightSection: null

    function barRootItem() {
        let item = root;
        while (item.parent) item = item.parent;
        return item;
    }

    function isEffectivelyVisible(item) {
        for (let node = item; node; node = node.parent) {
            if (!node.visible)
                return false;
        }
        return true;
    }

    function findBarSection(name) {
        const search = function (node) {
            if (!node) return null;
            if (node.objectName === name && root.isEffectivelyVisible(node))
                return node;
            const children = node.children || [];
            for (let i = 0; i < children.length; i++) {
                const found = search(children[i]);
                if (found) return found;
            }
            return null;
        };
        return search(root.barRootItem());
    }

    Component.onCompleted: {
        root._barCenterSection = root.findBarSection("centerSection");
        root._barRightSection = root.findBarSection("rightSection");
    }

    readonly property real taskbarBudget: {
        if (root.isVertical || root.section !== "left")
            return Infinity;
        // DMS 2.1 measures the widget and allots it a width (see the
        // naturalPrimarySize/minimumPrimarySize properties below); that value is
        // the authoritative budget, and the greedy section-edge calculation is
        // only a fallback for shells that do not provide it.
        if (root.allottedPrimarySize > 0)
            return root.allottedPrimarySize;
        const fallback = root.parentScreen ? root.parentScreen.width / 3 : 640;
        const section = Number(root.sectionAvailablePrimarySize) || 0;
        // The widget's offset inside the section is what the budget still has
        // to cover. Reading parent.parent (WidgetHost -> wrapper Item) mirrors
        // how DMS sizes its built-in focused-window widget.
        const container = root.parent?.parent;
        const barRoot = root.barRootItem();
        const offset = container && barRoot ? container.mapToItem(barRoot, 0, 0).x : 0;
        let boundary = 0;
        if (root._barRightSection && barRoot)
            boundary = root._barRightSection.mapToItem(barRoot, 0, 0).x;
        if (root._barCenterSection && barRoot && Number(root._barCenterSection.contentSize) > 0) {
            // CenterSection spans the whole bar; contentStart is the left edge of
            // its actual widget row, not the section item itself.
            const centerStart = Number(root._barCenterSection.contentStart) || 0;
            const centerLeft = root._barCenterSection.mapToItem(barRoot, 0, 0).x + centerStart;
            boundary = boundary > 0 ? Math.min(boundary, centerLeft) : centerLeft;
        }
        if (!(boundary > 0))
            boundary = section > 1 ? section : fallback;
        return Math.max(0, boundary - offset - Theme.spacingS);
    }

    readonly property real iconCellSize: widgetThickness - ((barConfig?.removeWidgetPadding ?? false) ? 0 : Theme.snap((barConfig?.widgetPadding ?? 12) * (widgetThickness / 30), 1)) * 2

    property int _desktopEntriesUpdateTrigger: 0
    property int _appIdSubstitutionsTrigger: 0

    function getWorkspaceList() {
        let list = getWorkspaceListUnfiltered();
        if (root.currentWorkspaceOnly)
            list = list.filter(ws => root.isWorkspaceActive(ws));
        return list;
    }

    function getWorkspaceListUnfiltered() {
        if (CompositorService.isNiri) {
            let workspaces;
            if (root.allMonitors) {
                workspaces = NiriService.allWorkspaces;
            } else if (!root.screenName || SettingsData.workspaceFollowFocus) {
                workspaces = NiriService.getCurrentOutputWorkspaces();
            } else {
                workspaces = NiriService.allWorkspaces.filter(ws => ws.output === root.effectiveScreenName);
            }
            if (root.allMonitors && root.reverseMonitorOrder) {
                // Group by output, reverse the groups, flatten back
                const groups = [];
                let currentOutput = null;
                let currentGroup = [];
                for (const ws of workspaces) {
                    if (ws.output !== currentOutput) {
                        if (currentGroup.length > 0) groups.push(currentGroup);
                        currentGroup = [];
                        currentOutput = ws.output;
                    }
                    currentGroup.push(ws);
                }
                if (currentGroup.length > 0) groups.push(currentGroup);
                groups.reverse();
                workspaces = [].concat.apply([], groups);
            }
            return workspaces.length > 0 ? workspaces : [];
        } else if (CompositorService.isHyprland) {
            const filtered = Array.from(Hyprland.workspaces?.values || []).filter(ws => {
                if (ws.id < 0) return false;
                if (!root.allMonitors && root.screenName && ws.monitor?.name !== root.effectiveScreenName) return false;
                return true;
            });
            if (root.allMonitors && root.reverseMonitorOrder) {
                filtered.sort((a, b) => {
                    const monCmp = (b.monitor?.name ?? "").localeCompare(a.monitor?.name ?? "");
                    return monCmp !== 0 ? monCmp : a.id - b.id;
                });
            } else {
                filtered.sort((a, b) => {
                    if (root.allMonitors) {
                        const monCmp = (a.monitor?.name ?? "").localeCompare(b.monitor?.name ?? "");
                        if (monCmp !== 0) return monCmp;
                    }
                    return a.id - b.id;
                });
            }
            return filtered;
        } else if (CompositorService.isDwl) {
            if (typeof DwlService === "undefined" || !DwlService.dwlAvailable) return [];
            const output = DwlService.getOutputState(root.effectiveScreenName);
            if (!output || !output.tags || output.tags.length === 0) return [];
            if (SettingsData.dwlShowAllTags) {
                return output.tags.map(tag => ({
                    "tag": tag.tag, "state": tag.state,
                    "clients": tag.clients, "focused": tag.focused
                }));
            }
            const visibleTagIndices = DwlService.getVisibleTags(root.effectiveScreenName);
            return visibleTagIndices.map(tagIndex => {
                const tagData = output.tags.find(t => t.tag === tagIndex);
                return {
                    "tag": tagIndex, "state": tagData?.state ?? 0,
                    "clients": tagData?.clients ?? 0, "focused": tagData?.focused ?? false
                };
            });
        } else if (CompositorService.isSway || CompositorService.isScroll || CompositorService.isMiracle) {
            const workspaces = I3.workspaces?.values || [];
            const filtered = Array.from(workspaces).filter(ws => {
                if (!root.allMonitors && root.screenName && ws.output !== root.effectiveScreenName) return false;
                return true;
            });
            if (root.allMonitors && root.reverseMonitorOrder) {
                filtered.sort((a, b) => {
                    const monCmp = (b.output ?? "").localeCompare(a.output ?? "");
                    return monCmp !== 0 ? monCmp : (a.num ?? 0) - (b.num ?? 0);
                });
            } else {
                filtered.sort((a, b) => {
                    if (root.allMonitors) {
                        const monCmp = (a.output ?? "").localeCompare(b.output ?? "");
                        if (monCmp !== 0) return monCmp;
                    }
                    return (a.num ?? 0) - (b.num ?? 0);
                });
            }
            return filtered;
        }
        return [];
    }

    function getWorkspaceId(ws) {
        if (CompositorService.isNiri) {
            return ws.id;
        } else if (CompositorService.isHyprland) {
            return ws.id;
        } else if (CompositorService.isDwl) {
            return ws.tag;
        } else if (CompositorService.isSway || CompositorService.isScroll || CompositorService.isMiracle) {
            return ws.num;
        }
        return undefined;
    }

    function isWorkspaceActive(ws) {
        if (CompositorService.isNiri) {
            return ws.is_active === true;
        } else if (CompositorService.isSway || CompositorService.isScroll || CompositorService.isMiracle) {
            return ws.focused === true;
        } else if (CompositorService.isDwl) {
            return ws.state === 1;
        } else if (CompositorService.isHyprland) {
            const focusedWs = Hyprland.focusedWorkspace;
            return focusedWs ? (focusedWs.id === ws.id) : false;
        }
        return false;
    }

    // Service reads stay here; the model adapter is usable without a DMS session.
    // Snapshots may run on focus changes, but unchanged structural arrays survive.
    property int _dwlStateRevision: 0
    property int _toplevelRevision: 0
    Connections {
        target: CompositorService
        function onToplevelsChanged() { root._toplevelRevision++; }
    }
    Connections {
        // Newer DMS versions renamed this backend; do not resolve an absent
        // legacy service while running another compositor (notably Niri).
        target: CompositorService.isDwl && typeof DwlService !== "undefined" ? DwlService : null
        function onStateChanged() { root._dwlStateRevision++; }
    }

    readonly property var taskbarSnapshot: {
        const compositor = CompositorService.compositor;
        root._toplevelRevision;
        if (CompositorService.isDwl) root._dwlStateRevision;
        root._appIdSubstitutionsTrigger;
        const workspaces = getWorkspaceList().map(ws => ({
            workspaceId: getWorkspaceId(ws), workspace: ws,
            active: isWorkspaceActive(ws), hasClients: ws.clients > 0
        }));
        // One Hyprland lookup table per snapshot, never a search per window.
        const membership = CompositorService.isHyprland
            ? TaskbarLogic.buildHyprlandLookup(Array.from(Hyprland.toplevels?.values || []))
            : null;
        const windows = [];
        // Identity allocation uses ALL windows, before workspace/output filtering.
        for (const w of CompositorService.sortedToplevels || []) {
            if (!w) continue;
            let workspaceId;
            if (CompositorService.isNiri) workspaceId = w.niriWorkspaceId ?? w.workspace_id;
            else if (CompositorService.isHyprland) workspaceId = membership.get(w);
            else if (CompositorService.isSway || CompositorService.isScroll || CompositorService.isMiracle)
                workspaceId = w.workspace?.num;
            const appId = Paths.moddedAppId(w.appId || "unknown");
            if (root.hiddenAppIds.indexOf(appId) !== -1)
                continue;
            windows.push({
                toplevel: w, niriWindowId: CompositorService.isNiri ? w.niriWindowId : undefined,
                workspaceId: workspaceId, appId: appId,
                title: w.title || "(Unnamed)", focused: !!(w.activated || w.is_focused),
                activated: !!w.activated
            });
        }
        return { compositor: compositor, workspaces: workspaces, windows: windows, groupByApp: root.groupByApp,
            ungroupAppIds: root.ungroupAppIds };
    }

    TaskbarModel {
        id: taskbarModel
        snapshot: root.taskbarSnapshot
    }

    function switchToWorkspace(ws) {
        if (!ws) return;
        if (CompositorService.isNiri) {
            NiriService.switchToWorkspace(ws.id);
        } else if (CompositorService.isHyprland) {
            Hyprland.dispatch(`workspace ${ws.id}`);
        } else if (CompositorService.isDwl) {
            if (typeof DwlService !== "undefined")
                DwlService.setTags(root.effectiveScreenName, 1 << ws.tag, 0);
        } else if (CompositorService.isSway || CompositorService.isScroll || CompositorService.isMiracle) {
            I3.dispatch(`workspace number ${ws.num}`);
        }
    }

    readonly property var groupedWorkspaces: taskbarModel.visibleWorkspaces

    readonly property var layoutMetrics: ({
        "compact": root.compactMode,
        "iconSize": root.entryIconSize,
        "iconPadding": root.iconPadding,
        "itemSpacing": root.itemSpacing,
        "workspaceSpacing": root.workspaceSpacing,
        "pillInset": root.pillInset,
        "minLabelWidth": 32,
        "maxLabelWidth": 120,
        "overflowWidth": root.overflowPillReserve
    })

    function planForBudget(budget) {
        return TaskbarLogic.planTaskbarLayout(root.groupedWorkspaces, Object.assign({}, root.layoutMetrics, {
            "budget": budget
        }));
    }

    readonly property var layoutPlan: root.planForBudget(root.taskbarBudget)

    // Flexible-widget contract for DMS 2.1: the widest useful layout (every
    // label at maxLabelWidth) and the narrowest one the planner can render
    // (labels at their minimum and the trailing entries behind the +N pill).
    // The bar shrinks the widget between both before it hides it in the section
    // overflow, and then renders it at the size it allots.
    readonly property real naturalPrimarySize: root.isVertical ? Math.max(root.widgetThickness, root.height) : root.planForBudget(Infinity).width
    readonly property real minimumPrimarySize: root.isVertical ? Math.max(root.widgetThickness, root.height) : root.planForBudget(0).width

    property var _pendingContextMenu: null
    property var _pendingOverflowMenu: null

    // Drag-to-reorder state. Only one entry can be dragged at a time; the
    // target is kept by key so a model refresh cannot leave a dangling item.
    property bool _entryDragActive: false
    property bool _entryDragSuppressClick: false
    property var _entryDragSource: null
    property var _entryDragTarget: null
    property string _entryDragSourceKey: ""
    property string _entryDragTargetKey: ""
    property string _entryDragSide: ""
    property var _entryDragWorkspaceId: null

    function openOverflowMenu(item) {
        if (!item || root.layoutPlan.overflowCount <= 0)
            return;
        const globalPos = item.mapToGlobal(0, 0);
        const screenX = root.parentScreen ? root.parentScreen.x : 0;
        const screenHeight = root.parentScreen ? root.parentScreen.height : 1080;
        const relativeX = globalPos.x - screenX;
        const isBottom = (root.axis?.edge ?? "bottom") === "bottom";
        const menuY = isBottom
            ? (screenHeight - root.barThickness - root.barSpacing - Theme.spacingXS)
            : (root.barThickness + root.barSpacing + Theme.spacingXS);
        const pending = {
            "x": relativeX,
            "y": menuY,
            "width": item.width,
            "entries": root.layoutPlan.hiddenEntries
        };
        if (windowContextMenuLoader.item)
            windowContextMenuLoader.item.showOverflowAt(pending.x, pending.y, pending.width, pending.entries);
        else {
            root._pendingOverflowMenu = pending;
            windowContextMenuLoader.active = true;
        }
    }

    Loader {
        id: windowContextMenuLoader
        active: false
        onLoaded: {
            if (root._pendingOverflowMenu && item) {
                const pending = root._pendingOverflowMenu;
                item.showOverflowAt(pending.x, pending.y, pending.width, pending.entries);
                root._pendingOverflowMenu = null;
            } else if (root._pendingContextMenu && item) {
                const pending = root._pendingContextMenu;
                item.showAt(pending.x, pending.y, root.isVertical, root.axis?.edge,
                    pending.entryRecord, pending.entryKey, pending.anchorWidth);
                root._pendingContextMenu = null;
            }
        }
        sourceComponent: PanelWindow {
            id: contextMenuWindow

            property var currentEntryRecord: null
            property string currentEntryKey: ""
            property var overflowEntries: []
            readonly property bool overflowVisible: overflowEntries.length > 0
            property var desktopEntry: currentEntryRecord && currentEntryRecord.appId
                ? DesktopEntries.heuristicLookup(currentEntryRecord.appId) : null
            property bool isVisible: false
            property point anchorPos: Qt.point(0, 0)
            property real anchorWidth: 0
            property bool isVertical: false
            property string edge: "bottom"
            readonly property bool windowSelectionVisible: root.groupByApp && currentEntryRecord
                && !overflowVisible && currentEntryRecord.isGrouped && (currentEntryRecord.payloads || []).length > 1
            readonly property bool hasDesktopActions: !overflowVisible && desktopEntry && desktopEntry.actions
                && desktopEntry.actions.length > 0
            readonly property bool hasWindows: !overflowVisible && currentEntryRecord && (currentEntryRecord.windows || []).length > 0
            readonly property bool closeAllVisible: root.groupByApp && currentEntryRecord
                && !overflowVisible && currentEntryRecord.isGrouped && (currentEntryRecord.windows || []).length > 1
            readonly property string groupingState: root.appGroupingState(currentEntryRecord, overflowVisible)
            readonly property bool groupingVisible: groupingState !== "single"
            readonly property bool groupingUngroup: groupingState === "grouped"
            readonly property real menuMaxHeight: Math.max(1, contextMenuWindow.height - 20)

            // Labels the menu must fit. A Column's implicitWidth follows the
            // widest child *width*, and the real rows fill the menu (width bound
            // to the container), so they cannot size it — measure the labels in
            // a hidden column of NoWrap text instead.
            readonly property var menuSamples: {
                const samples = [];
                if (overflowVisible) {
                    for (let i = 0; i < overflowEntries.length; i++)
                        samples.push(root.entryLabel(overflowEntries[i].entry ? overflowEntries[i].entry.title : ""));
                    return samples;
                }
                // Only measure rows that are actually rendered: a single-window
                // entry has no window list (just "Close"), so measuring its title
                // would size the menu for text it never shows.
                if (windowSelectionVisible) {
                    const payloads = currentEntryRecord && currentEntryRecord.payloads ? currentEntryRecord.payloads : [];
                    for (let i = 0; i < payloads.length; i++)
                        samples.push(payloads[i] && payloads[i].title ? payloads[i].title : I18n.tr("(Unnamed)"));
                }
                if (hasDesktopActions) {
                    const actions = desktopEntry && desktopEntry.actions ? desktopEntry.actions : [];
                    for (let j = 0; j < actions.length; j++)
                        samples.push(actions[j] && actions[j].name ? actions[j].name : "");
                }
                if (hasWindows) samples.push(I18n.tr("Close"));
                if (closeAllVisible) samples.push(I18n.tr("Close All"));
                if (groupingVisible) samples.push(groupingUngroup ? I18n.tr("Ungroup") : I18n.tr("Group"));
                return samples;
            }

            // Extra room for the per-window close button, only when the window
            // list (the rows that have one) is shown. Overflow rows reserve the
            // app icon, the count badge and their margins on both sides.
            readonly property real menuRowChrome: overflowVisible
                ? (18 + Theme.spacingS + Theme.spacingS + 18 + Theme.spacingXS)
                : (windowSelectionVisible ? (Theme.spacingXS * 2 + 20) : 0)

            Column {
                id: menuMeasureColumn
                visible: false
                Repeater {
                    model: contextMenuWindow.menuSamples
                    StyledText {
                        text: modelData
                        font.pixelSize: Theme.fontSizeSmall
                        wrapMode: Text.NoWrap
                    }
                }
            }

            function showAt(x, y, vertical, barEdge, entryRecord, entryKey, entryWidth) {
                screen = root.parentScreen;
                anchorPos = Qt.point(x, y);
                anchorWidth = entryWidth || 0;
                isVertical = vertical ?? false;
                edge = barEdge ?? "bottom";
                currentEntryRecord = entryRecord || null;
                currentEntryKey = entryKey || (entryRecord ? entryRecord.entryKey : "");
                overflowEntries = [];
                isVisible = true;
                visible = true;
                if (screen) {
                    TrayMenuManager.registerMenu(screen.name, contextMenuWindow);
                }
            }

            function showOverflowAt(x, y, entryWidth, entries) {
                screen = root.parentScreen;
                anchorPos = Qt.point(x, y);
                anchorWidth = entryWidth || 0;
                isVertical = root.isVertical;
                edge = root.axis?.edge ?? "bottom";
                currentEntryRecord = null;
                currentEntryKey = "";
                overflowEntries = entries || [];
                isVisible = true;
                visible = true;
                if (screen) {
                    TrayMenuManager.registerMenu(screen.name, contextMenuWindow);
                }
            }

            function launchDesktopAction(action) {
                // SessionService also validates command, but keep this guard at
                // the menu boundary so malformed desktop actions never execute.
                if (desktopEntry && action && action.command)
                    SessionService.launchDesktopAction(desktopEntry, action);
            }

            function close() {
                isVisible = false;
                visible = false;
                currentEntryRecord = null;
                currentEntryKey = "";
                overflowEntries = [];
                windowContextMenuLoader.active = false;
                if (screen) {
                    TrayMenuManager.unregisterMenu(screen.name);
                }
            }

            visible: false
            color: "transparent"

            WlrLayershell.layer: WlrLayershell.Overlay
            WlrLayershell.exclusiveZone: -1
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

            anchors {
                top: true
                left: true
                right: true
                bottom: true
            }

            Component.onDestruction: {
                if (screen) {
                    TrayMenuManager.unregisterMenu(screen.name);
                }
            }

            Connections {
                target: PopoutManager
                function onPopoutOpening() {
                    contextMenuWindow.close();
                }
            }

            MouseArea {
                anchors.fill: parent
                onClicked: contextMenuWindow.close()
            }

            Rectangle {
                id: contextMenuContainer
                z: 1
                x: {
                    if (contextMenuWindow.isVertical) {
                        if (contextMenuWindow.edge === "left")
                            return Math.max(10, Math.min(contextMenuWindow.width - width - 10, contextMenuWindow.anchorPos.x));
                        return Math.max(10, Math.min(contextMenuWindow.width - width - 10,
                            contextMenuWindow.anchorPos.x - width));
                    }
                    const anchorLeft = contextMenuWindow.anchorPos.x;
                    const want = root.menuAlignment === "left"
                        ? anchorLeft
                        : anchorLeft + contextMenuWindow.anchorWidth / 2 - width / 2;
                    return Math.max(10, Math.min(contextMenuWindow.width - width - 10, want));
                }
                y: {
                    if (contextMenuWindow.isVertical) {
                        const want = contextMenuWindow.anchorPos.y - height / 2;
                        return Math.max(10, Math.min(contextMenuWindow.height - height - 10, want));
                    }
                    if (contextMenuWindow.edge === "top")
                        return Math.min(contextMenuWindow.height - height - 10, contextMenuWindow.anchorPos.y);
                    return Math.max(10, contextMenuWindow.anchorPos.y - height);
                }
                width: Math.min(root.menuWidth, Math.max(180, menuMeasureColumn.implicitWidth + Theme.spacingS * 2 + contextMenuWindow.menuRowChrome))
                height: Math.min(
                    Math.max(60, menuFlickable.contentHeight + Theme.spacingS * 2),
                    contextMenuWindow.menuMaxHeight)
                // Menus must remain readable even with a transparent bar theme.
                color: Qt.rgba(Theme.surfaceContainer.r, Theme.surfaceContainer.g, Theme.surfaceContainer.b, 1)
                radius: Theme.cornerRadius
                border.width: 1
                border.color: Qt.rgba(Theme.outline.r, Theme.outline.g, Theme.outline.b, 0.12)

                Flickable {
                    id: menuFlickable
                    anchors.fill: parent
                    anchors.margins: Theme.spacingS
                    clip: true
                    contentWidth: width
                    contentHeight: menuColumn.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds
                    flickableDirection: Flickable.VerticalFlick
                    interactive: contentHeight > height

                    Column {
                        id: menuColumn
                        width: menuFlickable.width
                        spacing: 1

                    Repeater {
                        model: contextMenuWindow.overflowVisible ? contextMenuWindow.overflowEntries : []

                        Rectangle {
                            width: parent.width
                            height: 30
                            radius: Theme.cornerRadius
                            color: overflowArea.containsMouse
                                ? Theme.widgetBaseHoverColor : "transparent"

                            Item {
                                id: overflowIconBox
                                anchors.left: parent.left
                                anchors.leftMargin: Theme.spacingS
                                anchors.verticalCenter: parent.verticalCenter
                                width: 18
                                height: 18

                                IconImage {
                                    id: overflowIcon
                                    anchors.fill: parent
                                    source: {
                                        root._desktopEntriesUpdateTrigger;
                                        root._appIdSubstitutionsTrigger;
                                        return modelData.entry
                                            ? root.entryIconSource(modelData.entry.appId, modelData.entry.title) : "";
                                    }
                                    smooth: true
                                    mipmap: true
                                    asynchronous: true
                                    visible: status === Image.Ready
                                }

                                DIcon {
                                    anchors.centerIn: parent
                                    name: "apps"
                                    size: 16
                                    color: Theme.widgetTextColor
                                    visible: !overflowIcon.visible
                                }
                            }

                            StyledText {
                                anchors.left: overflowIconBox.right
                                anchors.leftMargin: Theme.spacingS
                                anchors.right: overflowCountBadge.left
                                anchors.rightMargin: Theme.spacingXS
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.entry ? root.entryLabel(modelData.entry.title) : ""
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.widgetTextColor
                                wrapMode: Text.NoWrap
                                elide: Text.ElideRight
                                maximumLineCount: 1
                            }

                            Rectangle {
                                id: overflowCountBadge
                                anchors.right: parent.right
                                anchors.rightMargin: Theme.spacingS
                                anchors.verticalCenter: parent.verticalCenter
                                width: 18
                                height: 18
                                radius: 9
                                color: Theme.primary
                                visible: modelData.entry && modelData.entry.isGrouped
                                    && (modelData.entry.windows || []).length > 1

                                StyledText {
                                    anchors.centerIn: parent
                                    text: modelData.entry && (modelData.entry.windows || []).length > 9
                                        ? "9+" : String(modelData.entry ? (modelData.entry.windows || []).length : 0)
                                    font.pixelSize: 9
                                    color: Theme.surface
                                }
                            }

                            MouseArea {
                                id: overflowArea
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (modelData.entry)
                                        modelData.entry.activateNext();
                                    contextMenuWindow.close();
                                }
                            }
                        }
                    }

                    Repeater {
                        model: contextMenuWindow.windowSelectionVisible
                            ? contextMenuWindow.currentEntryRecord.payloads : []

                        Rectangle {
                            width: parent.width
                            height: 28
                            radius: Theme.cornerRadius
                            color: windowArea.containsMouse
                                ? Theme.widgetBaseHoverColor : "transparent"

                            StyledText {
                                anchors.left: parent.left
                                anchors.leftMargin: Theme.spacingS
                                anchors.right: windowCloseButton.left
                                anchors.rightMargin: Theme.spacingXS
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData && modelData.title
                                    ? modelData.title : I18n.tr("(Unnamed)")
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.widgetTextColor
                                wrapMode: Text.NoWrap
                                elide: Text.ElideRight
                                maximumLineCount: 1
                            }

                            Rectangle {
                                id: windowCloseButton
                                anchors.right: parent.right
                                anchors.rightMargin: Theme.spacingXS
                                anchors.verticalCenter: parent.verticalCenter
                                width: 20
                                height: 20
                                radius: 10
                                color: windowCloseArea.containsMouse
                                    ? Theme.errorPressed : "transparent"

                                DIcon {
                                    anchors.centerIn: parent
                                    name: "close"
                                    size: 12
                                    color: windowCloseArea.containsMouse
                                        ? Theme.error : Theme.widgetTextColor
                                }

                                MouseArea {
                                    id: windowCloseArea
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        if (contextMenuWindow.currentEntryRecord && modelData)
                                            contextMenuWindow.currentEntryRecord.closeWindow(modelData.key);
                                        contextMenuWindow.close();
                                    }
                                }
                            }

                            MouseArea {
                                id: windowArea
                                anchors.fill: parent
                                anchors.rightMargin: 24
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (contextMenuWindow.currentEntryRecord && modelData)
                                        contextMenuWindow.currentEntryRecord.activateWindow(modelData.key);
                                    contextMenuWindow.close();
                                }
                            }
                        }
                    }

                    Rectangle {
                        visible: contextMenuWindow.windowSelectionVisible
                        width: parent.width
                        height: 1
                        color: Theme.outline
                    }

                    Repeater {
                        model: contextMenuWindow.hasDesktopActions
                            ? contextMenuWindow.desktopEntry.actions : []

                        Rectangle {
                            width: parent.width
                            height: 28
                            radius: Theme.cornerRadius
                            color: actionArea.containsMouse
                                ? Theme.widgetBaseHoverColor : "transparent"

                            StyledText {
                                anchors.left: parent.left
                                anchors.leftMargin: Theme.spacingS
                                anchors.right: parent.right
                                anchors.rightMargin: Theme.spacingS
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData && modelData.name ? modelData.name : ""
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.widgetTextColor
                                wrapMode: Text.NoWrap
                                elide: Text.ElideRight
                                maximumLineCount: 1
                            }

                            MouseArea {
                                id: actionArea
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    contextMenuWindow.launchDesktopAction(modelData);
                                    contextMenuWindow.close();
                                }
                            }
                        }
                    }

                    Rectangle {
                        visible: contextMenuWindow.hasDesktopActions
                        width: parent.width
                        height: 1
                        color: Theme.outline
                    }

                    Rectangle {
                        visible: contextMenuWindow.groupingVisible
                        width: parent.width
                        height: 1
                        color: Theme.outline
                    }

                    Rectangle {
                        visible: contextMenuWindow.groupingVisible
                        width: parent.width
                        height: 28
                        radius: Theme.cornerRadius
                        color: groupingArea.containsMouse
                            ? Theme.widgetBaseHoverColor : "transparent"

                        StyledText {
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.spacingS
                            anchors.right: parent.right
                            anchors.rightMargin: Theme.spacingS
                            anchors.verticalCenter: parent.verticalCenter
                            text: contextMenuWindow.groupingUngroup ? I18n.tr("Ungroup") : I18n.tr("Group")
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.widgetTextColor
                            wrapMode: Text.NoWrap
                            elide: Text.ElideRight
                            maximumLineCount: 1
                        }

                        MouseArea {
                            id: groupingArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (contextMenuWindow.currentEntryRecord)
                                    root.setAppGrouping(contextMenuWindow.currentEntryRecord,
                                        !contextMenuWindow.groupingUngroup);
                                contextMenuWindow.close();
                            }
                        }
                    }

                    Rectangle {
                        visible: contextMenuWindow.hasWindows
                        width: parent.width
                        height: 28
                        radius: Theme.cornerRadius
                        color: closeArea.containsMouse
                            ? Theme.widgetBaseHoverColor : "transparent"

                        StyledText {
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.spacingS
                            anchors.right: parent.right
                            anchors.rightMargin: Theme.spacingS
                            anchors.verticalCenter: parent.verticalCenter
                            text: I18n.tr("Close")
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.widgetTextColor
                            wrapMode: Text.NoWrap
                            elide: Text.ElideRight
                            maximumLineCount: 1
                        }

                        MouseArea {
                            id: closeArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (contextMenuWindow.currentEntryRecord)
                                    contextMenuWindow.currentEntryRecord.closeRepresentative();
                                contextMenuWindow.close();
                            }
                        }
                    }

                    Rectangle {
                        visible: contextMenuWindow.closeAllVisible
                        width: parent.width
                        height: 28
                        radius: Theme.cornerRadius
                        color: closeAllArea.containsMouse
                            ? Theme.errorHover : "transparent"

                        StyledText {
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.spacingS
                            anchors.right: parent.right
                            anchors.rightMargin: Theme.spacingS
                            anchors.verticalCenter: parent.verticalCenter
                            text: I18n.tr("Close All")
                            font.pixelSize: Theme.fontSizeSmall
                            color: closeAllArea.containsMouse
                                ? Theme.error : Theme.widgetTextColor
                            wrapMode: Text.NoWrap
                            elide: Text.ElideRight
                            maximumLineCount: 1
                        }

                        MouseArea {
                            id: closeAllArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (contextMenuWindow.currentEntryRecord)
                                    contextMenuWindow.currentEntryRecord.closeAllWindows();
                                contextMenuWindow.close();
                            }
                        }
                    }
                }
            }
        }
    }

    }

    // Compute the BasePill padding so we can compensate with negative margins
    readonly property real _pillPadding: (barConfig?.removeWidgetPadding ?? false) ? 0 : Theme.snap((barConfig?.widgetPadding ?? 12) * (widgetThickness / 30), 1)

    horizontalBarPill: Component {
        Item {
            // Report narrower implicit width so BasePill's padding fills to edge
            implicitWidth: Math.max(0, hLayout.implicitWidth - root._pillPadding * 2)
            implicitHeight: root.widgetThickness

            Row {
                id: hLayout
                spacing: root.workspaceSpacing
                anchors.centerIn: parent

                Repeater {
                    model: ScriptModel {
                        values: root.layoutPlan.visibleWorkspaces
                        objectProp: "workspaceId"
                    }

                    delegate: Rectangle {
                        id: wsPill

                        property var wsData: modelData
                        property bool isActive: wsData ? wsData.active : false

                        readonly property real pillInset: Math.max(root.iconPadding, Theme.spacingXS)
                        width: innerLayout.implicitWidth + pillInset * 2
                        height: Math.max(root.widgetThickness, innerLayout.implicitHeight + pillInset * 2)
                        radius: root.filledPills ? Theme.cornerRadius : Theme.cornerRadius * 1.5
                        color: root.filledPills ? (isActive ? Theme.primary : Theme.surfaceTextAlpha) : "transparent"
                        border.width: root.filledPills ? 0 : (isActive ? 2 : 1)
                        border.color: root.filledPills ? "transparent" : (isActive ? Theme.primary : Theme.withAlpha(Theme.outline, 0.4))

                        Behavior on color {
                            enabled: root.filledPills
                            ColorAnimation {
                                duration: Theme.mediumDuration
                                easing.type: Theme.emphasizedEasing
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            z: -1
                            acceptedButtons: Qt.LeftButton
                            onClicked: root.switchToWorkspace(wsPill.wsData ? wsPill.wsData.workspace : null)
                        }

                        Row {
                            id: innerLayout
                            anchors.centerIn: parent
                            spacing: root.itemSpacing

                            Repeater {
                                model: ScriptModel {
                                    values: wsPill.wsData ? wsPill.wsData.entries : []
                                    objectProp: "entryKey"
                                }

                                delegate: appEntryDelegate
                            }
                        }
                    }
                }

                Rectangle {
                    id: overflowPill
                    visible: root.layoutPlan.overflowCount > 0
                    readonly property real pillInset: Math.max(root.iconPadding, Theme.spacingXS)
                    width: overflowLabel.implicitWidth + pillInset * 2
                    height: Math.max(root.widgetThickness, overflowLabel.implicitHeight + pillInset * 2)
                    radius: root.filledPills ? Theme.cornerRadius : Theme.cornerRadius * 1.5
                    color: root.filledPills
                        ? (overflowMouse.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.15) : Theme.surfaceTextAlpha)
                        : (overflowMouse.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.15) : "transparent")
                    border.width: root.filledPills ? 0 : 1
                    border.color: root.filledPills ? "transparent" : Theme.withAlpha(Theme.outline, 0.4)

                    StyledText {
                        id: overflowLabel
                        anchors.centerIn: parent
                        text: "+" + (root.layoutPlan.overflowCount > 999 ? "999" : root.layoutPlan.overflowCount)
                        font.pixelSize: Theme.barTextSize(root.barThickness, root.barConfig?.fontScale, root.barConfig?.maximizeWidgetText)
                        color: Theme.widgetTextColor
                    }

                    MouseArea {
                        id: overflowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        onClicked: root.openOverflowMenu(overflowPill)
                    }
                }
            }
        }
    }

    verticalBarPill: Component {
        Item {
            implicitWidth: root.widgetThickness
            implicitHeight: vLayout.implicitHeight

            Column {
                id: vLayout
                spacing: root.workspaceSpacing
                width: parent.width
                anchors.verticalCenter: parent.verticalCenter

                Repeater {
                    model: ScriptModel {
                        values: root.groupedWorkspaces
                        objectProp: "workspaceId"
                    }

                    delegate: Rectangle {
                        id: wsPillV

                        property var wsData: modelData
                        property bool isActive: wsData ? wsData.active : false

                        anchors.horizontalCenter: parent.horizontalCenter
                        width: root.filledPills ? (root.widgetThickness - Theme.spacingS * 0.9) : root.iconCellSize
                        readonly property real pillInset: Math.max(root.iconPadding, Theme.spacingXS)
                        height: root.filledPills ? Math.max(Math.round((root.iconCellSize + root.widgetThickness) / 2) + pillInset * 2, innerLayoutV.implicitHeight + pillInset * 2) : (innerLayoutV.implicitHeight + pillInset * 2)
                        radius: root.filledPills ? Theme.cornerRadius : Theme.cornerRadius * 1.5
                        color: root.filledPills ? (isActive ? Theme.primary : Theme.surfaceTextAlpha) : "transparent"
                        border.width: root.filledPills ? 0 : (isActive ? 2 : 1)
                        border.color: root.filledPills ? "transparent" : (isActive ? Theme.primary : Theme.withAlpha(Theme.outline, 0.4))

                        Behavior on color {
                            enabled: root.filledPills
                            ColorAnimation {
                                duration: Theme.mediumDuration
                                easing.type: Theme.emphasizedEasing
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            z: -1
                            acceptedButtons: Qt.LeftButton
                            onClicked: root.switchToWorkspace(wsPillV.wsData ? wsPillV.wsData.workspace : null)
                        }

                        Column {
                            id: innerLayoutV
                            objectName: "verticalEntries"
                            anchors.centerIn: parent
                            spacing: root.itemSpacing

                            Repeater {
                                model: ScriptModel {
                                    values: wsPillV.wsData ? wsPillV.wsData.entries : []
                                    objectProp: "entryKey"
                                }

                                delegate: appEntryDelegate
                            }
                        }
                    }
                }
            }
        }
    }

    Component {
        id: appEntryDelegate

        Item {
            id: appEntry

            property var entryData: modelData
            property var toplevelData: entryData ? entryData.toplevel : null
            property bool isGrouped: entryData ? (entryData.isGrouped && entryData.windows.length > 1) : false
            property int windowCount: entryData ? entryData.windows.length : 0
            property string appId: entryData ? entryData.appId : ""
            readonly property string effectiveAppId: appId
            property string windowTitle: entryData ? entryData.title : "(Unnamed)"
            readonly property var coreAppData: root.coreAppFor(appEntry.appId, appEntry.windowTitle)
            readonly property bool isCoreApp: coreAppData !== null
            readonly property bool isVerticalEntry: parent && parent.objectName === "verticalEntries"
            property bool isFocused: entryData ? entryData.focused : false
            property int unreadCount: entryData && root.unreadBadge ? (entryData.unreadCount || 0) : 0
            readonly property real entryIconSize: root.entryIconSize
            readonly property real labelWidth: root.layoutPlan.labelWidth
            readonly property bool showLabel: !root.compactMode && labelWidth > 0
            readonly property string entryKeyValue: entryData && entryData.entryKey ? entryData.entryKey : ""
            readonly property int workspaceId: {
                const windows = entryData && entryData.windows ? entryData.windows : [];
                for (let i = 0; i < windows.length; i++) {
                    const window = windows[i];
                    if (!window) continue;
                    // TaskbarModel publishes the enriched Niri toplevel, which
                    // carries niriWorkspaceId/niriWindowId (not the internal
                    // wrapper's workspaceId).
                    const workspace = window.niriWorkspaceId !== undefined && window.niriWorkspaceId !== null
                        ? window.niriWorkspaceId : window.workspaceId;
                    if (workspace !== undefined && workspace !== null)
                        return workspace;
                    const raw = root.niriWindowById(window.niriWindowId);
                    if (raw)
                        return raw.workspace_id;
                }
                return -1;
            }
            readonly property bool isDragSource: root._entryDragActive
                && root._entryDragWorkspaceId === workspaceId
                && root._entryDragSourceKey === entryKeyValue
            readonly property bool isDropTarget: root._entryDragActive
                && root._entryDragWorkspaceId === workspaceId
                && root._entryDragTargetKey === entryKeyValue

            width: root.compactMode ? entryIconSize + root.iconPadding * 2 : entryIconSize + root.iconPadding * 3 + labelWidth
            height: root.compactMode && isVerticalEntry ? entryIconSize + root.iconPadding * 2 : Math.round((root.iconCellSize + root.widgetThickness) / 2)
            opacity: isDragSource ? 0.55 : 1

            Behavior on opacity {
                NumberAnimation {
                    duration: Theme.shortDuration
                    easing.type: Theme.emphasizedEasing
                }
            }

            Rectangle {
                id: entryBackground
                anchors.fill: parent
                radius: Theme.cornerRadius * 1.5
                color: {
                    if (root.filledPills)
                        return entryMouseArea.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.15) : "transparent";
                    if (appEntry.isFocused)
                        return entryMouseArea.containsMouse ? Theme.primarySelected : Theme.withAlpha(Theme.primary, 0.5);
                    return entryMouseArea.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.15) : Theme.withAlpha(Theme.surfaceText, 0.07);
                }

                IconImage {
                    id: appIcon
                    anchors.left: parent.left
                    anchors.leftMargin: root.compactMode ? Math.round((parent.width - appEntry.entryIconSize) / 2) : root.iconPadding
                    anchors.verticalCenter: parent.verticalCenter
                    width: appEntry.entryIconSize
                    height: appEntry.entryIconSize
                    source: {
                        root._desktopEntriesUpdateTrigger;
                        root._appIdSubstitutionsTrigger;
                        return root.entryIconSource(appEntry.effectiveAppId, appEntry.windowTitle);
                    }
                    smooth: true
                    mipmap: true
                    asynchronous: true
                    visible: status === Image.Ready
                }

                DIcon {
                    anchors.left: parent.left
                    anchors.leftMargin: root.compactMode ? Math.round((parent.width - appEntry.entryIconSize) / 2) : root.iconPadding
                    anchors.verticalCenter: parent.verticalCenter
                    size: appEntry.entryIconSize
                    name: "sports_esports"
                    color: Theme.widgetTextColor
                    visible: !appIcon.visible && Paths.isSteamApp(appEntry.effectiveAppId)
                }

                StyledText {
                    anchors.centerIn: parent
                    visible: !appIcon.visible && !Paths.isSteamApp(appEntry.effectiveAppId)
                    text: {
                        root._desktopEntriesUpdateTrigger;
                        if (!appEntry.effectiveAppId)
                            return "?";
                        const desktopEntry = DesktopEntries.heuristicLookup(appEntry.effectiveAppId);
                        const appName = Paths.getAppName(appEntry.effectiveAppId, desktopEntry);
                        return appName.charAt(0).toUpperCase();
                    }
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.widgetTextColor
                }

                StyledText {
                    anchors.left: appIcon.right
                    anchors.leftMargin: root.iconPadding
                    anchors.right: parent.right
                    anchors.rightMargin: root.iconPadding
                    anchors.verticalCenter: parent.verticalCenter
                    visible: appEntry.showLabel
                    text: root.entryLabel(appEntry.windowTitle)
                    font.pixelSize: Theme.barTextSize(root.barThickness, root.barConfig?.fontScale, root.barConfig?.maximizeWidgetText)
                    color: Theme.widgetTextColor
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }

                Rectangle {
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.rightMargin: root.compactMode ? -2 : 2
                    anchors.bottomMargin: -2
                    width: Math.max(14, countBadgeLabel.implicitWidth + 4)
                    height: Math.max(14, countBadgeLabel.implicitHeight + 4)
                    radius: height / 2
                    color: Theme.primary
                    visible: appEntry.isGrouped && appEntry.windowCount > 1
                    z: 10

                    StyledText {
                        id: countBadgeLabel
                        anchors.centerIn: parent
                        text: appEntry.windowCount > 9 ? "9+" : appEntry.windowCount
                        font.pixelSize: Theme.fontSizeSmall * 0.8
                        color: Theme.surface
                    }
                }

                Rectangle {
                    id: unreadBadge

                    anchors.right: appIcon.right
                    anchors.top: appIcon.top
                    anchors.rightMargin: -3
                    anchors.topMargin: -3
                    width: Math.max(14, unreadBadgeText.implicitWidth + 8)
                    height: 14
                    radius: 7
                    color: Theme.error
                    visible: appEntry.unreadCount > 0
                    z: 11

                    StyledText {
                        id: unreadBadgeText
                        anchors.centerIn: parent
                        text: appEntry.unreadCount > 99 ? "99+" : String(appEntry.unreadCount)
                        font.pixelSize: 9
                        color: Theme.onError
                    }
                }

                DRipple {
                    id: entryRipple
                    cornerRadius: Theme.cornerRadius * 1.5
                }
            }

            MouseArea {
                id: entryMouseArea
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: _dragging ? Qt.ClosedHandCursor : Qt.PointingHandCursor
                acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton

                property bool _dragPressed: false
                property bool _dragging: false
                property real _pressX: 0
                property real _pressY: 0

                onPressed: mouse => {
                    const pos = mapToItem(entryBackground, mouse.x, mouse.y);
                    entryRipple.trigger(pos.x, pos.y);
                    // A previous gesture may have ended outside this item, so
                    // the click it left behind is only cleared on a new press.
                    root._entryDragSuppressClick = false;
                    _dragPressed = mouse.button === Qt.LeftButton;
                    _dragging = false;
                    _pressX = mouse.x;
                    _pressY = mouse.y;
                }
                onPositionChanged: mouse => {
                    if (!_dragPressed)
                        return;
                    if (!_dragging) {
                        const delta = root.isVertical ? (mouse.y - _pressY) : (mouse.x - _pressX);
                        if (Math.abs(delta) < 6)
                            return;
                        if (!root.canDragEntry(appEntry.entryData, appEntry.workspaceId))
                            return;
                        _dragging = true;
                        root.beginEntryDrag(appEntry.entryData, appEntry.workspaceId);
                    }
                    root.updateEntryDrag(appEntry, entryMouseArea, mouse.x, mouse.y);
                }
                onReleased: {
                    if (_dragging) {
                        root.finishEntryDrag();
                        _dragging = false;
                    }
                    _dragPressed = false;
                }
                onCanceled: {
                    if (_dragging)
                        root.clearEntryDrag();
                    _dragging = false;
                    _dragPressed = false;
                }
                Component.onDestruction: {
                    // A model refresh can rebuild the delegate mid-drag; do not
                    // leave the bar stuck with a dimmed entry and a marker.
                    if (_dragging)
                        root.clearEntryDrag();
                }
                onClicked: mouse => {
                    if (root._entryDragSuppressClick) {
                        root._entryDragSuppressClick = false;
                        return;
                    }
                    if (mouse.button === Qt.LeftButton) {
                        if (appEntry.entryData) appEntry.entryData.activateNext();
                    } else if (mouse.button === Qt.MiddleButton) {
                        if (appEntry.entryData) appEntry.entryData.closeRepresentative();
                    } else if (mouse.button === Qt.RightButton) {
                        const globalPos = appEntry.mapToGlobal(0, 0);
                        const screenX = root.parentScreen ? root.parentScreen.x : 0;
                        const screenY = root.parentScreen ? root.parentScreen.y : 0;
                        let menuX, menuY;
                        if (root.isVertical) {
                            const relativeY = globalPos.y - screenY;
                            menuX = root.axis?.edge === "left"
                                ? (root.barThickness + root.barSpacing + Theme.spacingXS)
                                : (root.parentScreen.width - root.barThickness - root.barSpacing - Theme.spacingXS);
                            menuY = relativeY;
                        } else {
                            const relativeX = globalPos.x - screenX;
                            const screenHeight = root.parentScreen ? root.parentScreen.height : 1080;
                            const isBottom = (root.axis?.edge ?? "bottom") === "bottom";
                            menuX = relativeX;
                            // The menu now subtracts its measured height for a
                            // bottom bar; do not retain the old fixed 32px row.
                            menuY = isBottom
                                ? (screenHeight - root.barThickness - root.barSpacing - Theme.spacingXS)
                                : (root.barThickness + root.barSpacing + Theme.spacingXS);
                        }
                        root._pendingContextMenu = {
                            "entryRecord": appEntry.entryData,
                            "entryKey": appEntry.entryData ? appEntry.entryData.entryKey : "",
                            "x": menuX,
                            "y": menuY,
                            "anchorWidth": appEntry.width
                        };
                        windowContextMenuLoader.active = true;
                    }
                }
            }

            // Insertion marker: a vertical line between entries on a
            // horizontal bar, horizontal on a vertical one. The line overhangs
            // by half its thickness so it sits in the gap, not inside a pill.
            Rectangle {
                readonly property bool isBefore: appEntry.isDropTarget && root._entryDragSide === "before"
                readonly property bool isAfter: appEntry.isDropTarget && root._entryDragSide === "after"

                visible: isBefore || isAfter
                z: 20
                width: root.isVertical ? parent.width : 2
                height: root.isVertical ? 2 : parent.height
                radius: Math.min(width, height) / 2
                color: Theme.primary
                x: root.isVertical ? 0 : (isBefore ? -width / 2 : parent.width - width / 2)
                y: root.isVertical ? (isBefore ? -height / 2 : parent.height - height / 2) : 0
            }
        }
    }

    // Reserved width for the +N pill, measured with the widest label it can
    // render. An invisible item still reports its implicit size, so the planner
    // can reserve the space before choosing how many entries stay in the bar.
    StyledText {
        id: overflowTextMetrics
        visible: false
        text: "+999"
        font.pixelSize: Theme.barTextSize(root.barThickness, root.barConfig?.fontScale, root.barConfig?.maximizeWidgetText)
    }
}
