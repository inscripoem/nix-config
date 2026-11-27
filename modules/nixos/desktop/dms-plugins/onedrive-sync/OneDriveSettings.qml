import QtQuick
import qs.Common
import qs.Modules.Plugins
import qs.Widgets

PluginSettings {
    id: root

    pluginId: "onedriveSync"

    StyledText {
        width: parent.width
        text: "OneDrive Sync Settings"
        font.pixelSize: Theme.fontSizeLarge
        font.weight: Font.Bold
        color: Theme.surfaceText
    }

    StyledText {
        width: parent.width
        text: "Status comes from the client's monitor-status.json, updated event-driven the moment the monitor rewrites it; the service journal supplies transfer detail. Only the liveness cadence is tunable."
        font.pixelSize: Theme.fontSizeSmall
        color: Theme.surfaceVariantText
        wrapMode: Text.WordWrap
    }

    SliderSetting {
        settingKey: "pollInterval"
        label: "Service liveness poll interval"
        description: "How often to ask systemd whether the onedrive service is running. Doubles as the status-file re-read safety net."
        defaultValue: 15
        minimum: 5
        maximum: 120
        unit: "sec"
    }
}
