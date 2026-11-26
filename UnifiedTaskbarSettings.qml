import QtQuick
import qs.Common
import qs.Modules.Plugins

PluginSettings {
    id: root
    pluginId: "unifiedTaskbar"

    ToggleSetting {
        settingKey: "compactMode"
        label: "Compact Mode"
        description: "Show only app icons without window titles"
        defaultValue: false
    }

    ToggleSetting {
        settingKey: "groupByApp"
        label: "Group by App"
        description: "Collapse multiple windows of the same app into one entry with a count badge"
        defaultValue: false
    }

    ToggleSetting {
        settingKey: "dragReorder"
        label: "Drag to Reorder (Niri)"
        description: "Drag a pill onto another entry to move its window or app group to that column (Niri only)"
        defaultValue: true
    }

    StringSetting {
        settingKey: "ungroupAppIds"
        label: "Ungroup Apps"
        description: "App IDs that are never grouped (one entry per window), comma-separated"
        placeholder: "e.g. app_id, other_app"
        defaultValue: ""
    }

    ToggleSetting {
        settingKey: "allMonitors"
        label: "Show All Monitors"
        description: "Show workspaces from all monitors instead of only the current one"
        defaultValue: false
    }

    ToggleSetting {
        settingKey: "currentWorkspaceOnly"
        label: "Current Workspace Only"
        description: "Show only the active workspace pill instead of every workspace with windows"
        defaultValue: false
    }

    StringSetting {
        settingKey: "hiddenAppIds"
        label: "Hidden Apps"
        description: "App IDs to hide from the taskbar, comma-separated (e.g. quake)"
        placeholder: "quake"
        defaultValue: ""
    }

    ToggleSetting {
        settingKey: "reverseMonitorOrder"
        label: "Reverse Monitor Order"
        description: "Reverse the order in which monitors are displayed when showing all monitors"
        defaultValue: false
    }

    ToggleSetting {
        settingKey: "filledPills"
        label: "Filled Pills (Vertical)"
        description: "Use solid filled workspace pills instead of outlined borders"
        defaultValue: false
    }

    ToggleSetting {
        settingKey: "unreadBadge"
        label: "Unread Badge"
        description: "Show the count some apps put at the start of the window title, such as \"(3) WhatsApp\", as a notification badge"
        defaultValue: true
    }

    SliderSetting {
        settingKey: "iconPadding"
        label: "Icon Padding"
        minimum: 0
        maximum: 10
        defaultValue: 4
    }

    SliderSetting {
        settingKey: "itemSpacing"
        label: "Item Spacing"
        minimum: 0
        maximum: 10
        defaultValue: 2
    }

    SliderSetting {
        settingKey: "workspaceSpacing"
        label: "Workspace Spacing"
        description: "Space between workspace pills"
        minimum: 0
        maximum: 20
        defaultValue: 4
    }

    SliderSetting {
        settingKey: "menuWidth"
        label: "Menu Width"
        description: "Maximum width (px) of the grouped-window context menu, so more of each title is visible"
        minimum: 180
        maximum: 900
        defaultValue: 360
    }

    SelectionSetting {
        settingKey: "menuAlignment"
        label: "Menu Alignment"
        description: "Where the context menu is anchored horizontally relative to the entry"
        options: [
            { value: "center", label: "Centered on the entry" },
            { value: "left", label: "Aligned to the entry's left" }
        ]
        defaultValue: "center"
    }

    StringSetting {
        settingKey: "screenOverrides"
        label: "Per-Screen Overrides (JSON)"
        description: "Override any setting for a specific monitor, keyed by output name — e.g. {\"HDMI-A-2\": {\"ungroupAppIds\": \"firefox_firefox\"}}"
        placeholder: "{\"HDMI-A-2\": {\"compactMode\": true}}"
        defaultValue: ""
    }
}
