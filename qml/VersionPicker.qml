import QtQuick

import Logos.Theme
import Logos.Controls

// A package's version dropdown, in its details: the versions its catalogue has,
// newest first, on the one its row has selected. Picking one emits
// versionPicked; the backend's setRowVersion then moves the row to it: its
// `version`, its `rowAction` (so its ActionPill flips between Upgrade /
// Downgrade / Reinstall / NoOp), its size and its release date.
LogosComboBox {
    id: root

    objectName: "pmui.VersionPicker"

    // `available_versions` of the details, and the row's `selected_version_index`.
    property var versions: []
    property int selectedIndex: 0

    signal versionPicked(int versionIndex)

    model: root.versions
    currentIndex: root.selectedIndex
    displayText: root.versions[root.selectedIndex] || ""
    hoverEnabled: true

    onActivated: function(index) {
        if (index !== root.selectedIndex)
            root.versionPicked(index)
    }

    LogosToolTip {
        text: root.displayText
        placement: LogosToolTip.Top
        visible: root.hovered && root.contentLabel.truncated
    }
}
