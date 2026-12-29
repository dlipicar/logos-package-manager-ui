import QtQuick
import QtQuick.Controls

import Logos.Theme
import Logos.Controls
import Logos.Icons
import "Types.js" as PackageManagerUi


import "PackageRows.js" as PackageRows
import "Downloads.js" as Downloads
import "Stages.js" as Stages

// Package list rendered as a LogosTable.
LogosTable {
    id: root

    property var packagesModel
    property string hostVariant: ""

    // sourceKey → the name that its rows give it (`repositoryLabel`). Sections
    // group on the key, which is unique but unreadable; the header shows the
    // name.
    readonly property var sectionLabels: {
        const model = root.packagesModel
        const labels = {}
        if (!model) return labels
        d.changes   // the rows changed: read them again
        for (let i = 0; i < model.count; ++i) {
            const r = model.get(i)
            if (r && r.sourceKey) labels[r.sourceKey] = r.repositoryLabel
        }
        return labels
    }

    signal detailsRequested(int index)
    signal selectionToggled(int index, bool checked)
    // Per-row Uninstall — fired from the trash icon in the trailing
    // cell. View Details fires from a plain row click (above). Reload
    // is intentionally unsurfaced (the slot is a TODO stub); revive
    // this signal + a UI affordance for it once the backend implements
    // load/unload via logoscore.
    signal uninstallRequested(int index)
    // Per-row primary action click. `action` is a RowAction
    // value (Install / Upgrade / Downgrade / Reinstall / Retry). Parent
    // routes via `BackendStore.runRowAction(index, action)`.
    signal actionRequested(int index, int action)

    model: root.packagesModel
    // Per-row ActionPill is the single act path: LogosTable.None drops the
    // auto-prepended checkbox column entirely; emitDiff / rowSelectable /
    // selectionToggled below are kept compiled but never fire as long as
    // selectionMode stays None.
    selectionMode: LogosTable.None

    onRowClicked: function(idx, row) { root.detailsRequested(idx) }

    // Narrower, columns drop out before the table scrolls sideways,
    // Description first: Package, Available, Action and the trash stay, as
    // Alisher's ADR-064 has the medium table. Phone-wide, a card per package,
    // which opens its details.
    phoneCards: true
    rowsOpen: true
    cardDelegate: packageCardComponent

    Connections {
        target: root.packagesModel
        ignoreUnknownSignals: true
        function onRevisionChanged() { d.changes += 1 }
    }

    QtObject {
        id: d
        property int changes: 0
        property var previousSelection: []
        // Cached role int for "rowAction"; populated lazily on the
        // first query since the model isn't bound yet at component
        // construction time. -1 means "not resolved yet / no model".
        property int _rowActionRoleId: -1

        // Map the model's "rowAction" role name to its int id so the
        // emitDiff filter below can read the action without spinning
        // up a hidden delegate per row. roleNames() returns the
        // {intRoleId -> "name"} mapping the model declared.
        function _resolveRowActionRole() {
            if (d._rowActionRoleId >= 0) return d._rowActionRoleId
            if (!root.model || !root.model.roleNames) return -1
            const names = root.model.roleNames()
            for (const k in names) {
                // `names[k]` is a ByteArray in Qt; coercing to string
                // for comparison is safe on every Qt 6 we support.
                if (String(names[k]) === "rowAction") {
                    d._rowActionRoleId = parseInt(k)
                    return d._rowActionRoleId
                }
            }
            return -1
        }

        // True iff the row at proxy-index i is in a runnable RowAction
        // state (Install / Upgrade / Downgrade / Reinstall / Retry).
        // Non-runnable rows (NoOp = "Installed", NotAvailable) are
        // dropped from the selection so the bulk Run Actions plan
        // never includes a row that would no-op.
        function isRunnableIdx(i) {
            const r = d._resolveRowActionRole()
            if (r < 0 || !root.model) return true   // fail open if we can't tell
            const idx = root.model.index(i, 0)
            if (!idx || !idx.valid) return true
            const a = (Number(root.model.data(idx, r)) | 0)
            return a !== PackageManagerUi.NoOp
                && a !== PackageManagerUi.NotAvailable
        }

        function emitDiff() {
            const prev = d.previousSelection
            const raw = root.selectedIndices
            // NOTE: bulk selection is currently OFF (selectionMode:
            // LogosTable.None above), so the table renders no checkbox
            // column and this path is dormant — kept intact for when the
            // bulk "Run Actions" surface is re-enabled. When it is, also
            // re-add a LogosTable.rowSelectable binding so non-runnable
            // rows can't be ticked in the first place; this post-hoc
            // filter is then the belt-and-braces sweep for a row that was
            // ticked while runnable and later flipped to NoOp/NotAvailable
            // via a dropdown change.
            const cleaned = raw.filter(d.isRunnableIdx)
            if (cleaned.length !== raw.length) {
                root.selectedIndices = cleaned
                // Setting selectedIndices re-fires onSelectionChanged
                // → this function re-enters with raw === cleaned and
                // emits the real toggles. Bail out of THIS pass.
                return
            }

            const prevSet = new Set(prev)
            const nextSet = new Set(cleaned)
            for (const i of cleaned)
                if (!prevSet.has(i)) root.selectionToggled(i, true)
            for (const i of prev)
                if (!nextSet.has(i)) root.selectionToggled(i, false)
            d.previousSelection = cleaned.slice()
        }

        function formatSize(bytes) {
            const n = Number(bytes)
            return isFinite(n) && n > 0 ? Downloads.bytes(n) : "—"
        }

        function formatDate(value) {
            if (!value) return "—"
            const date = new Date(value)
            if (isNaN(date.getTime())) return "—"
            return date.toLocaleDateString(Qt.locale(), Locale.ShortFormat)
        }

        // A card's line: type, version, size and release date.
        function facts(r) {
            if (!r) return ""
            const out = []
            if (r.packageType) out.push(r.packageType)
            // What is installed, with nothing picked to change it to.
            if (r.installedVersion) out.push(Stages.transitionText(r.installedVersion, ""))
            else if (r.version) out.push("v" + r.version)
            const size = formatSize(r.sizeBytes)
            if (size !== "—") out.push(size)
            const date = formatDate(r.releaseDate)
            if (date !== "—") out.push(date)
            return out.join(" · ")
        }

    }

    onSelectionChanged: d.emitDiff()

    columns: [
        LogosTableColumn {
            title: qsTr("Package")
            role: "displayName"
            minWidth: 200
            preferredWidth: 220
            sortable: true
            cellDelegate: packageNameCellComponent
        },
        // Sortable is what the backend sorts by (BackendStore.sortRoles).
        // Source-by-row column intentionally absent — the row delegate
        // draws a section header for each source group (Logos Official
        // first, then user repos alphabetically) so we don't repeat
        // the source label on every row.
        LogosTableColumn {
            title: qsTr("Type")
            priority: 3
            role: "packageType"
            minWidth: 80
            preferredWidth: 90
        },
        LogosTableColumn {
            title: qsTr("Installed")
            priority: 2
            role: "installedVersion"
            minWidth: 80
            preferredWidth: 90
            cellDelegate: installedVersionCellComponent
        },
        LogosTableColumn {
            title: qsTr("Source")
            priority: 4
            role: "downloadSource"
            minWidth: 60
            preferredWidth: 70
            alignment: Qt.AlignHCenter | Qt.AlignVCenter
            cellDelegate: downloadSourceCellComponent
        },
        LogosTableColumn {
            // The version its row has selected: the newest, until another is
            // picked in the details, which have the others.
            title: qsTr("Available")
            role: "version"
            minWidth: 130
            preferredWidth: 130
            cellDelegate: versionCellComponent
        },
        // Size and Released describe the version in Available: both change
        // when another is picked. They sit to the right
        // of Available for that reason: to the left of Installed they read as
        // facts about what's on disk, which they are not.
        LogosTableColumn {
            title: qsTr("Size")
            priority: 5
            role: "sizeBytes"
            minWidth: 80
            preferredWidth: 90
            sortable: true
            cellDelegate: sizeCellComponent
        },
        LogosTableColumn {
            // "Released", not "Date Updated": it's the catalog release date
            // of the selected version, not when this install was last touched.
            title: qsTr("Released")
            priority: 6
            role: "releaseDate"
            minWidth: 100
            preferredWidth: 110
            cellDelegate: dateCellComponent
        },
        LogosTableColumn {
            // Per-row primary action — resolved against the version in
            // Available, not the catalog newest. The cell itself IS the
            // click target.
            title: qsTr("Action")
            role: "rowAction"
            minWidth: 130
            preferredWidth: 140
            cellDelegate: actionPillComponent
        },
        LogosTableColumn {
            title: qsTr("Description")
            priority: 7
            role: "description"
            minWidth: 220
            preferredWidth: 240
            fillWidth: true
        },
        LogosTableColumn {
            // Per-row Uninstall (trash icon). Renders only when the
            // row is user-installed; embedded modules and not-installed
            // rows leave the cell blank. Uninstall is intentionally
            // kept out of the bulk Run Actions plan (destructive), so
            // this icon is the only surface for the operation.
            title: ""
            minWidth: 44
            preferredWidth: 44
            alignment: Qt.AlignHCenter | Qt.AlignVCenter
            cellDelegate: uninstallButtonComponent
        }
    ]

    Component {
        id: actionPillComponent
        Item {
            ActionPill {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                modelData: rowItem
                hostVariant: root.hostVariant
                onActionRequested: function(action) {
                    root.actionRequested(rowIndex, action)
                }
            }
        }
    }

    Component {
        id: packageNameCellComponent
        Item {
            LogosText {
                anchors.fill: parent
                text: rowItem ? (rowItem.displayName || "") : ""
                color: Theme.palette.text
                font.pixelSize: Theme.typography.primaryText
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
            }
        }
    }

    Component {
        id: downloadSourceCellComponent
        Item {
            id: sourceCell
            objectName: "pmui.sourceCell." + (rowItem ? rowItem.name : "")
            // Where the bytes come from while they come; else where the installed
            // copy came from, or where the release is.
            readonly property bool downloading: !!rowItem && !!rowItem.downloadTransport
                                                && rowItem.installStatus === PackageManagerUi.Installing
            readonly property int source: !rowItem ? PackageManagerUi.NoSource
                                        : !downloading ? rowItem.downloadSource
                                        : rowItem.downloadTransport === "logos" ? PackageManagerUi.Storage
                                        : rowItem.downloadTransport === "http" ? PackageManagerUi.GitHub
                                        // One this column has no icon for: no guess either.
                                        : PackageManagerUi.NoSource
            readonly property string sourceName: {
                switch (source) {
                case PackageManagerUi.Storage:   return qsTr("Storage")
                case PackageManagerUi.GitHub:    return qsTr("GitHub")
                case PackageManagerUi.LocalFile: return qsTr("Local file")
                case PackageManagerUi.Builtin:   return qsTr("Built-in")
                }
                return ""
            }

            Item {
                objectName: "pmui.sourceIcon"
                anchors.centerIn: parent
                visible: sourceCell.source !== PackageManagerUi.NoSource
                // install.svg draws inside a 20px box with a margin.
                width: sourceCell.source === PackageManagerUi.LocalFile ? 20 : 16
                height: width
                opacity: sourceCell.downloading || (rowItem && rowItem.installed) ? 1 : 0.35

                // The Storage logo keeps its gradient: LogosIcon would flatten it.
                Image {
                    anchors.fill: parent
                    visible: sourceCell.source === PackageManagerUi.Storage
                    sourceSize: Qt.size(parent.width, parent.height)
                    source: visible ? LogosIcons.logosStorage : ""
                }
                LogosIcon {
                    anchors.fill: parent
                    visible: sourceCell.source !== PackageManagerUi.Storage
                    color: Theme.palette.textSecondary
                    source: sourceCell.source === PackageManagerUi.GitHub    ? LogosIcons.github
                          : sourceCell.source === PackageManagerUi.LocalFile ? LogosIcons.install
                          : Qt.resolvedUrl("builtin-cube.svg")
                }
                HoverHandler { id: sourceHover }
                LogosToolTip {
                    text: sourceCell.downloading ? qsTr("Downloading from %1").arg(sourceCell.sourceName)
                                                 : sourceCell.sourceName
                    placement: LogosToolTip.Top
                    visible: sourceHover.hovered
                }
            }
        }
    }

    Component {
        id: sizeCellComponent
        LogosText {
            anchors.fill: parent
            text: rowItem ? d.formatSize(rowItem.sizeBytes) : ""
            color: Theme.palette.text
            font.pixelSize: Theme.typography.primaryText
            horizontalAlignment: (columnDef.alignment & Qt.AlignHCenter) ? Text.AlignHCenter
                               : (columnDef.alignment & Qt.AlignRight)   ? Text.AlignRight
                               : Text.AlignLeft
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }
    }

    Component {
        id: installedVersionCellComponent
        LogosText {
            objectName: "pmui.installedVersionCell"
            anchors.fill: parent
            readonly property string installed: rowItem && rowItem.installedVersion
                                                ? String(rowItem.installedVersion) : ""
            text: installed.length > 0 ? installed : "—"
            color: installed.length > 0 ? Theme.palette.text : Theme.palette.textMuted
            font.pixelSize: Theme.typography.primaryText
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }
    }

    Component {
        id: dateCellComponent
        LogosText {
            anchors.fill: parent
            text: rowItem ? d.formatDate(rowItem.releaseDate) : ""
            color: Theme.palette.text
            font.pixelSize: Theme.typography.primaryText
            horizontalAlignment: (columnDef.alignment & Qt.AlignHCenter) ? Text.AlignHCenter
                               : (columnDef.alignment & Qt.AlignRight)   ? Text.AlignRight
                               : Text.AlignLeft
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }
    }

    // Group rows by source. The backend pre-sorts into contiguous source
    // runs, so ListView's section feature just needs the key. That key is
    // `sourceKey` (the repo URL) and NOT its display name — display names
    // come from the remote manifest, and two repos claiming the same one
    // would merge into a single section.
    Component.onCompleted: {
        for (const list of [view, cardsView]) {
            if (!list)
                continue
            list.section.property = "sourceKey"
            list.section.criteria = ViewSection.FullString
            list.section.delegate = sectionHeaderDelegate
        }
    }

    // A package on a phone: its name and action, the facts under them, ⋯ for
    // its menu, as Settings' cards have, and › to its details, which end with
    // its version and Uninstall.
    Component {
        id: packageCardComponent
        LogosListRow {
            id: card
            readonly property var capturedRowItem: rowItem
            readonly property int capturedRowIndex: rowIndex
            objectName: "pmui.card." + (capturedRowItem ? capturedRowItem.name : "")
            title: capturedRowItem ? (capturedRowItem.displayName || capturedRowItem.name || "") : ""
            subtitle: d.facts(capturedRowItem)
            showChevron: true
            accessory: cardAction
            menu: cardMenu
            onClicked: root.rowClicked(capturedRowIndex, capturedRowItem)

            property ActionPill cardAction: ActionPill {
                modelData: card.capturedRowItem
                hostVariant: root.hostVariant
                onActionRequested: function(action) {
                    root.actionRequested(card.capturedRowIndex, action)
                }
            }

            // Opened by ⋯, a long press or a right-click on the card.
            property LogosMenu cardMenu: LogosMenu {
                objectName: "pmui.cardMenu"
                popupType: Popup.Item

                LogosMenuItem {
                    objectName: "pmui.cardMenu.details"
                    text: qsTr("Open details")
                    onTriggered: root.rowClicked(card.capturedRowIndex, card.capturedRowItem)
                }

                LogosMenuItem {
                    objectName: "pmui.cardMenu.uninstall"
                    // A hidden item still takes its height in the menu's list.
                    visible: PackageRows.canUninstall(card.capturedRowItem)
                    height: visible ? implicitHeight : 0
                    text: qsTr("Uninstall")
                    onTriggered: root.uninstallRequested(card.capturedRowIndex)
                }
            }
        }
    }

    Component {
        id: sectionHeaderDelegate
        Rectangle {
            id: sectionHeader

            required property string section
            readonly property string label:
                root.sectionLabels[section] || section

            width: ListView.view ? ListView.view.width : 0
            height: 32
            color: Theme.palette.surface

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: Theme.size.borderWidth
                color: Theme.palette.border
            }

            LogosText {
                anchors.left: parent.left
                anchors.leftMargin: Theme.spacing.large
                anchors.right: parent.right
                anchors.rightMargin: Theme.spacing.large
                anchors.verticalCenter: parent.verticalCenter
                text: sectionHeader.label
                elide: Text.ElideRight
                color: Theme.palette.textSecondary
                font.pixelSize: Theme.typography.secondaryText
                font.weight: Theme.typography.weightBold
            }
        }
    }

    Component {
        id: versionCellComponent
        LogosText {
            objectName: "pmui.versionCell"
            anchors.fill: parent
            anchors.margins: Theme.spacing.small
            text: rowItem && rowItem.version ? rowItem.version : "—"
            color: Theme.palette.textMuted
            font.pixelSize: Theme.typography.secondaryText
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }
    }

    Component {
        // Per-row Uninstall trash icon. Only visible where the backend says
        // the package can go; for everything else the cell renders blank,
        // keeping the row visually unambiguous about whether the action is
        // reachable.
        id: uninstallButtonComponent
        Item {
            objectName: "pmui.rowUninstall"
            visible: PackageRows.canUninstall(rowItem)
            LogosIconButton {
                anchors.centerIn: parent
                size: Theme.size.controlSmall
                iconSize: 18
                iconSource: LogosIcons.trash
                background: Item {}
                onClicked: root.uninstallRequested(rowIndex)
                LogosToolTip {
                    text: qsTr("Uninstall")
                    placement: LogosToolTip.Top
                    visible: parent.hovered
                }
            }
        }
    }
}
