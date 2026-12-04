import QtQuick

import Logos.Theme
import Logos.Controls
import Logos.Icons
import Logos.PackageManagerUi 1.0

import Controls

// Package list rendered as a LogosTable.
LogosTable {
    id: root

    property var packagesModel

    // sourceKey → display label, from the backend PROP of the same name.
    // Sections group on the repo URL, which is unique but unreadable;
    // this maps it back to something human for the header.
    property var repositoryLabels: ({})
    // sourceKey → { source, fallbackError }: the source of the repository's
    // index, "logos" or "http". The section header shows it as an icon.
    property var repositoryIndexSources: ({})

    signal detailsRequested(int index)
    signal selectionToggled(int index, bool checked)
    // Per-row Uninstall — fired from the trash icon in the trailing
    // cell. View Details fires from a plain row click (above). Reload
    // is intentionally unsurfaced (the slot is a TODO stub); revive
    // this signal + a UI affordance for it once the backend implements
    // load/unload via logoscore.
    signal uninstallRequested(int index)
    // Per-row primary action click. `action` is a PackageTypes::RowAction
    // value (Install / Upgrade / Downgrade / Reinstall / Retry). Parent
    // routes via `BackendStore.runRowAction(index, action)`.
    signal actionRequested(int index, int action)
    // Per-row Version dropdown — emitted when the user picks a different
    // version from the cell ComboBox. Parent wires this to
    // backend.setRowVersion.
    signal versionChanged(int index, int versionIndex)

    model: root.packagesModel
    // Bulk-action surface (checkbox column + Run Actions button) is
    // intentionally off — per-row ActionPill is the single act path.
    // LogosTable.None drops the auto-prepended checkbox column
    // entirely; emitDiff / rowSelectable / selectionToggled below are
    // kept compiled but never fire as long as selectionMode stays None.
    selectionMode: LogosTable.None

    onRowClicked: function(idx, row) { root.detailsRequested(idx) }

    function clearSelections() {
        root.selectedIndices = []
        d.previousSelection = []
    }

    QtObject {
        id: d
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
            if (!isFinite(n) || n <= 0) return "—"
            if (n < 1024) return n + " B"
            if (n < 1024 * 1024) return (n / 1024).toFixed(1) + " KB"
            if (n < 1024 * 1024 * 1024) return (n / (1024 * 1024)).toFixed(1) + " MB"
            return (n / (1024 * 1024 * 1024)).toFixed(1) + " GB"
        }

        function formatDate(value) {
            if (!value) return "—"
            const date = new Date(value)
            if (isNaN(date.getTime())) return "—"
            return date.toLocaleDateString(Qt.locale(), Locale.ShortFormat)
        }

        // Gate the kebab's Uninstall item. Mirrors PackageListModel's
        // isUninstallableRow predicate: must be user-installed AND in a
        // state where uninstall is meaningful.
        function canUninstall(r) {
            if (!r) return false
            if (r.installType !== "user") return false
            const s = r.installStatus | 0
            return s === PackageManagerUi.Installed
                || s === PackageManagerUi.UpgradeAvailable
                || s === PackageManagerUi.DowngradeAvailable
                || s === PackageManagerUi.DifferentHash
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
        // Source-by-row column intentionally absent — the row delegate
        // draws a section header for each source group (Logos Official
        // first, then user repos alphabetically) so we don't repeat
        // the source label on every row.
        LogosTableColumn {
            title: qsTr("Type")
            role: "type"
            minWidth: 80
            preferredWidth: 90
            sortable: true
        },
        LogosTableColumn {
            title: qsTr("Installed")
            role: "installedVersion"
            minWidth: 80
            preferredWidth: 90
            sortable: true
            cellDelegate: installedVersionCellComponent
        },
        LogosTableColumn {
            title: qsTr("Source")
            role: "downloadSource"
            minWidth: 60
            preferredWidth: 70
            alignment: Qt.AlignHCenter | Qt.AlignVCenter
            cellDelegate: downloadSourceCellComponent
        },
        LogosTableColumn {
            // Per-row Version dropdown. Populated from
            // rowItem.availableVersions (date-sorted, newest first); the
            // currently selected entry mirrors into VersionRole on
            // PackageListModel so status/details bindings reflect the pick.
            title: qsTr("Available")
            role: "version"
            // Holds a combo wide enough for "1.0.10" plus the chevron; a
            // longer version reads in the dropdown, which sizes to its entries.
            minWidth: 120
            preferredWidth: 130
            cellDelegate: versionCellComponent
        },
        // Size and Released describe the version SELECTED in Available —
        // setRowVersion mirrors the pick's `size` and `releasedAt` onto the
        // row, so both change when the dropdown moves. They sit to the right
        // of Available for that reason: to the left of Installed they read as
        // facts about what's on disk, which they are not.
        LogosTableColumn {
            title: qsTr("Size")
            role: "size"
            minWidth: 80
            preferredWidth: 90
            sortable: true
            cellDelegate: sizeCellComponent
        },
        LogosTableColumn {
            // "Released", not "Date Updated": it's the catalog release date
            // of the selected version, not when this install was last touched.
            title: qsTr("Released")
            role: "dateUpdated"
            minWidth: 100
            preferredWidth: 110
            sortable: true
            cellDelegate: dateCellComponent
        },
        LogosTableColumn {
            // Per-row primary action — resolved against the user's
            // SELECTED dropdown version, not the catalog newest. Drops
            // the static Status badge that used to lie when the user
            // moved the dropdown. The cell itself IS the click target.
            title: qsTr("Action")
            role: "rowAction"
            minWidth: 130
            preferredWidth: 140
            cellDelegate: actionPillComponent
        },
        LogosTableColumn {
            title: qsTr("Description")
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
            readonly property int downloaded: rowItem ? rowItem.downloadSource
                                                      : PackageManagerUi.NoSource

            // While installing: the source the bytes come from now. Before
            // the first sample, the one the downloader tries first: Logos
            // Storage when the release is there and allowed, else GitHub.
            // -1 when not installing.
            function liveSource() {
                if (!rowItem || rowItem.installStatus !== PackageManagerUi.Installing) {
                    return -1
                }

                switch (rowItem.downloadTransport) {
                case "logos": return PackageManagerUi.Storage
                case "http":  return PackageManagerUi.GitHub
                case "":
                case undefined:
                    break
                default:
                    // A source this column has no icon for: no guess either.
                    return -1
                }

                const picked = rowItem.availableVersions
                    ? rowItem.availableVersions[rowItem.selectedVersionIndex] : null
                const sources = picked && picked.sources ? picked.sources : []
                if (sources.indexOf(PackageManagerUi.Storage) >= 0) return PackageManagerUi.Storage
                if (sources.indexOf(PackageManagerUi.GitHub) >= 0)  return PackageManagerUi.GitHub
                return -1
            }

            // liveSource() is the one it will try, not one it is using yet.
            function liveSourceIsPredicted() {
                return liveSource() >= 0 && !rowItem.downloadTransport
            }

            // The dropdown shows the copy on disk: only its source is shown.
            function showsInstalledCopy() {
                if (downloaded === PackageManagerUi.Builtin) {
                    return true
                }

                if (downloaded === PackageManagerUi.NoSource) {
                    return false
                }

                return rowItem.version === rowItem.installedVersion
                    && rowItem.hash === rowItem.installedHash
            }

            function shownSources() {
                if (!rowItem) {
                    return []
                }

                if (liveSource() >= 0) {
                    return [liveSource()]
                }

                // Downloading from a source with no icon here: show nothing
                // rather than sources it is not using.
                if (rowItem.installStatus === PackageManagerUi.Installing
                        && rowItem.downloadTransport) {
                    return []
                }

                if (showsInstalledCopy()) {
                    return [downloaded]
                }

                const picked = rowItem.availableVersions[rowItem.selectedVersionIndex]

                if (picked) {
                    return picked.sources
                }

                return []
            }

            function sourceName(source) {
                switch (source) {
                case PackageManagerUi.Storage:   return qsTr("Storage")
                case PackageManagerUi.GitHub:    return qsTr("GitHub")
                case PackageManagerUi.LocalFile: return qsTr("Local file")
                default:                         return qsTr("Built-in")
                }
            }

            function sourceNames() {
                const names = shownSources().map(source => sourceName(source))

                if (names.length < 2) {
                    return names.join("")
                }

                return qsTr("%1 and %2").arg(names.slice(0, -1).join(", ")).arg(names[names.length - 1])
            }

            Row {
                anchors.centerIn: parent
                spacing: 8
                Repeater {
                    objectName: "pmui.sourceIcons." + (rowItem ? rowItem.name : "")
                    model: sourceCell.shownSources()
                    Item {
                        id: sourceMark
                        readonly property int origin: modelData
                        // install.svg draws inside a 20px box with a margin.
                        readonly property int size: origin === PackageManagerUi.LocalFile ? 20 : 16
                        anchors.verticalCenter: parent.verticalCenter
                        width: size
                        height: size
                        readonly property bool predicted: sourceCell.liveSourceIsPredicted()
                        property real pulse: 1
                        opacity: (sourceCell.liveSource() >= 0 || sourceCell.showsInstalledCopy() ? 1 : 0.35)
                                 * pulse
                        SequentialAnimation {
                            running: sourceMark.predicted
                            loops: Animation.Infinite
                            NumberAnimation {
                                target: sourceMark; property: "pulse"
                                to: 0.3; duration: 600; easing.type: Easing.InOutQuad
                            }
                            NumberAnimation {
                                target: sourceMark; property: "pulse"
                                to: 1; duration: 600; easing.type: Easing.InOutQuad
                            }
                            onRunningChanged: if (!running) sourceMark.pulse = 1
                        }
                        // The Storage logo keeps its gradient: LogosIcon would flatten it.
                        Image {
                            anchors.fill: parent
                            visible: parent.origin === PackageManagerUi.Storage
                            sourceSize: Qt.size(parent.size, parent.size)
                            source: visible ? LogosIcons.logosStorage : ""
                        }
                        LogosIcon {
                            anchors.fill: parent
                            visible: parent.origin !== PackageManagerUi.Storage
                            color: Theme.palette.textSecondary
                            source: parent.origin === PackageManagerUi.GitHub  ? LogosIcons.github
                                  : parent.origin === PackageManagerUi.LocalFile ? LogosIcons.install
                                  : Qt.resolvedUrl("../images/builtin-cube.svg")
                        }
                        HoverHandler { id: sourceHover }
                        LogosToolTip {
                            text: sourceCell.liveSourceIsPredicted()
                                  ? qsTr("Will try %1 first").arg(sourceCell.sourceName(sourceMark.origin))
                                  : sourceCell.liveSource() >= 0
                                  ? qsTr("Downloading from %1").arg(sourceCell.sourceName(sourceMark.origin))
                                  : sourceCell.showsInstalledCopy()
                                  ? sourceCell.sourceName(sourceMark.origin)
                                  : qsTr("Download possible over %1").arg(sourceCell.sourceNames())
                            placement: LogosToolTip.Top
                            visible: sourceHover.hovered
                        }
                    }
                }
            }
        }
    }

    Component {
        id: sizeCellComponent
        LogosText {
            anchors.fill: parent
            text: rowItem ? d.formatSize(rowItem.size) : ""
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
            text: rowItem ? d.formatDate(rowItem.dateUpdated) : ""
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
        if (view) {
            view.section.property = "sourceKey"
            view.section.criteria = ViewSection.FullString
            view.section.delegate = sectionHeaderDelegate
        }
    }

    Component {
        id: sectionHeaderDelegate
        Rectangle {
            id: sectionHeader

            required property string section
            readonly property string label:
                root.repositoryLabels[section] || qsTr("(unresolved repository)")
            readonly property var indexSource: root.repositoryIndexSources[section] || ({})
            readonly property string fallbackError: indexSource.fallbackError || ""

            width: ListView.view ? ListView.view.width : 0
            height: 32
            color: Theme.palette.surface

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 1
                color: Theme.palette.border
            }

            LogosText {
                id: sectionLabel
                anchors.left: parent.left
                anchors.leftMargin: 16
                anchors.verticalCenter: parent.verticalCenter
                // The icon comes right after the name. A long name is cut so the icon stays visible.
                width: Math.min(implicitWidth,
                                parent.width - 32
                                - (indexMark.visible ? indexMark.width + Theme.spacing.small : 0))
                text: sectionHeader.label
                elide: Text.ElideRight
                color: Theme.palette.textSecondary
                font.pixelSize: Theme.typography.secondaryText
                font.weight: Theme.typography.weightBold
            }

            // The same icons as the Source column of the packages.
            Item {
                id: indexMark
                readonly property string source: sectionHeader.indexSource.source || ""
                anchors.left: sectionLabel.right
                anchors.leftMargin: Theme.spacing.small
                anchors.verticalCenter: parent.verticalCenter
                width: 16
                height: 16
                visible: source !== ""

                Image {
                    anchors.fill: parent
                    visible: indexMark.source === "logos"
                    sourceSize: Qt.size(16, 16)
                    source: visible ? LogosIcons.logosStorage : ""
                }
                LogosIcon {
                    anchors.fill: parent
                    visible: indexMark.source === "http"
                    color: Theme.palette.textSecondary
                    source: LogosIcons.github
                }
                HoverHandler { id: indexMarkHover }
                LogosToolTip {
                    text: indexMark.source === "logos" ? qsTr("Index from Storage")
                        : sectionHeader.fallbackError !== ""
                        ? qsTr("Index from GitHub. Storage failed: %1").arg(sectionHeader.fallbackError)
                        : qsTr("Index from GitHub")
                    placement: LogosToolTip.Top
                    visible: indexMarkHover.hovered
                }
            }
        }
    }

    Component {
        // Per-row Version dropdown. Drives the row's
        // `selectedVersionIndex`, which PackageListModel::setRowVersion
        // uses to recompute `rowAction` — so the ActionPill two cells over
        // flips between Upgrade / Downgrade / Reinstall / NoOp as the user
        // moves it, and Size / Released follow the pick too.
        id: versionCellComponent
        Item {
            id: versionCell

            // Filter availableVersions to entries that actually carry a
            // version string. An empty version is useless to surface as
            // a dropdown choice (and shows up as a blank "..." entry
            // when the catalog row predates the new schema), so we
            // treat the cell as "no usable versions" and fall back to
            // the legacy plain-text VersionRole instead.
            property var usableVersions: {
                const raw = rowItem ? (rowItem.availableVersions || []) : []
                const out = []
                for (let i = 0; i < raw.length; ++i) {
                    const v = raw[i]
                    if (v && v.version && String(v.version).length > 0) out.push(v)
                }
                return out
            }
            property int selectedIdx: rowItem && rowItem.selectedVersionIndex !== undefined
                                      ? rowItem.selectedVersionIndex : 0
            property bool hasDuplicateVersions: {
                if (!usableVersions || usableVersions.length < 2) return false
                var seen = {}
                for (var i = 0; i < usableVersions.length; ++i) {
                    var v = usableVersions[i].version
                    if (seen[v]) return true
                    seen[v] = true
                }
                return false
            }
            LogosComboBox {
                id: versionCombo
                // Spans the cell. It used to be pinned to 92px to leave a
                // fixed slot for the update marker on its right, so the
                // combo wouldn't reflow as the marker came and went; with
                // the marker gone there is nothing to reserve room for.
                // Long prerelease strings elide, which the displayText
                // override below already collapses to the bare version.
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: 6
                anchors.rightMargin: 6
                height: Math.min(parent.height - 8, 32)
                visible: versionCell.usableVersions.length > 0
                model: versionCell.usableVersions.map(function(v) {
                    if (!versionCell.hasDuplicateVersions) return v.version || ""
                    // Disambiguate same-version re-releases by date +
                    // short hash so the user can pick the right one.
                    var date = (v.releasedAt || "").substring(0, 10)
                    var sh = (v.rootHash || "").length > 12
                             ? (v.rootHash.substring(0, 6) + "…")
                             : (v.rootHash || "")
                    return (v.version || "") + " · " + date + " · " + sh
                })
                currentIndex: versionCell.selectedIdx
                // Override the closed-state label so it shows just the
                // version string even when the dropdown items carry the
                // verbose "version · date · hash" disambiguator. Without
                // this the long disambiguator gets elided in the narrow
                // cell down to a bare "…", which is what makes every
                // version dropdown look identical at a glance.
                displayText: {
                    const v = versionCell.usableVersions[currentIndex]
                    return v && v.version ? String(v.version) : ""
                }
                onActivated: function(idx) {
                    if (idx !== versionCell.selectedIdx)
                        root.versionChanged(rowIndex, idx)
                }

                hoverEnabled: true

                LogosToolTip {
                    text: versionCombo.displayText
                    placement: LogosToolTip.Top
                    visible: versionCombo.hovered && versionCombo.contentLabel.truncated
                }
            }

            // Fallback plain text when no usable versions[] (legacy
            // rows, pre-fetch state, or index entries without manifest
            // contents). Shows the row's VersionRole — set to the
            // current selection's version by setRowVersion, or to the
            // catalog row's `version` field otherwise — so the column
            // is never an empty "..." dropdown.
            LogosText {
                anchors.fill: parent
                anchors.margins: 8
                visible: versionCell.usableVersions.length === 0
                text: {
                    if (!rowItem) return ""
                    const v = rowItem.version
                    return (v && String(v).length > 0) ? String(v) : "—"
                }
                color: Theme.palette.textMuted
                font.pixelSize: Theme.typography.secondaryText
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
            }
        }
    }

    Component {
        // Per-row Uninstall trash icon. Only visible when canUninstall
        // (user-installed, not embedded, in an Installed/Upgrade/
        // Downgrade/DifferentHash state) — for everything else the
        // cell renders blank, keeping the row visually unambiguous
        // about whether the action is reachable.
        id: uninstallButtonComponent
        Item {
            visible: d.canUninstall(rowItem)
            LogosIconButton {
                anchors.centerIn: parent
                size: 32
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
