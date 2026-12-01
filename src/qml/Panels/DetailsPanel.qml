import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls
import Logos.Icons
import Logos.PackageManagerUi 1.0

import Controls

import "../Installer/Availability.js" as Availability
import "../Installer/Stages.js" as Stages
import "PackageRows.js" as PackageRows

// Right-side details panel
Rectangle {
    id: root
    objectName: "pmui.DetailsPanel"

    property var details: ({})
    // The package's row in the list, live, and whether the card ends with its
    // version, action and Uninstall: for when the list beside doesn't show
    // them, or isn't beside.
    property var row: null
    property string hostVariant: ""
    property bool showActions: false
    property bool showHeader: true

    signal closeRequested()
    signal actionRequested(int action)
    signal versionPicked(int versionIndex)
    signal uninstallRequested()

    color: Theme.palette.surfaceRaised
    radius: Theme.spacing.radiusXlarge
    clip: true

    QtObject {
        id: d
        // Named so the integration suite can call formatDetails directly. Its
        // "drawn from" branch only fires for a package one catalog draws from
        // another, which no live fixture catalog produces — clicking a row can
        // never reach it.
        objectName: "pmui.DetailsPanel.formatter"

        // The live row's, else what the details were read with.
        readonly property var shown: root.row || root.details || ({})
        readonly property var blockedBy: Array.from(shown.blockedBy || [])
        // As its pill: what is under way says so instead.
        readonly property bool blocked: blockedBy.length > 0
            && (shown.installStatus | 0) !== PackageManagerUi.Installing
            && !Stages.removing(shown.installStage | 0)
            && (shown.rowAction | 0) !== PackageManagerUi.NoOp
            && (shown.rowAction | 0) !== PackageManagerUi.NotAvailable
            && (shown.rowAction | 0) !== PackageManagerUi.Retry


        function formatDetails(detail) {
            if (!detail || !detail.name) return ""
            var header = (detail.displayName && detail.displayName.length > 0)
                         ? detail.displayName : detail.name
            var out = header + "\n\n"

            if (detail.name && detail.name !== header) {
                out += qsTr("Package: %1").arg(detail.name) + "\n"
            }
            if (detail.moduleName && detail.moduleName !== detail.name) {
                out += qsTr("Module Name: %1").arg(detail.moduleName) + "\n"
            }
            out += qsTr("Description: %1")
                .arg(detail.description || qsTr("No description available")) + "\n\n"
            if (detail.type)     out += qsTr("Type: %1").arg(detail.type) + "\n"
            if (detail.category) out += qsTr("Category: %1").arg(detail.category) + "\n"

            // Which catalog this came from, and — when they differ — which
            // catalog actually publishes it. A catalog can draw packages from
            // other catalogs, and such a row is listed under the repository
            // the user added, so the list alone cannot say whose bytes these
            // are. This is the only place that answers it.
            var repoLabel   = detail.repositoryDisplayName || detail.repositoryName || ""
            var originLabel = detail.originRepositoryDisplayName
                              || detail.originRepositoryName || ""
            if (repoLabel) {
                out += (originLabel && originLabel !== repoLabel)
                       ? qsTr("Repository: %1 (drawn from %2)").arg(repoLabel).arg(originLabel) + "\n"
                       : qsTr("Repository: %1").arg(repoLabel) + "\n"
            }

            var status           = detail.installStatus | 0
            var releaseVersion   = detail.version          || ""
            var releaseHash      = detail.hash             || ""
            var installedVersion = detail.installedVersion || ""
            var installedHash    = detail.installedHash    || ""

            if (status === PackageManagerUi.Installed) {
                out += qsTr("Status: Installed") + "\n"
                if (installedVersion) out += qsTr("Installed version: %1").arg(installedVersion) + "\n"
                if (installedHash)    out += qsTr("Installed hash: %1").arg(installedHash) + "\n"
            } else if (status === PackageManagerUi.Installing) {
                out += qsTr("Status: Installing…") + "\n"
            } else if (status === PackageManagerUi.Failed) {
                out += qsTr("Status: Failed") + "\n"
                if (detail.errorMessage) out += qsTr("Error: %1").arg(detail.errorMessage) + "\n"
            } else if (status === PackageManagerUi.UpgradeAvailable
                       || status === PackageManagerUi.DowngradeAvailable
                       || status === PackageManagerUi.DifferentHash) {
                if (status === PackageManagerUi.UpgradeAvailable)
                    out += qsTr("Status: Upgrade Available") + "\n"
                else if (status === PackageManagerUi.DowngradeAvailable)
                    out += qsTr("Status: Downgrade Available") + "\n"
                else
                    out += qsTr("Status: Different Hash") + "\n"
                out += qsTr("Installed: %1 (%2)")
                    .arg(installedVersion).arg(installedHash) + "\n"
                out += qsTr("Release:   %1 (%2)")
                    .arg(releaseVersion).arg(releaseHash) + "\n"
            } else {
                out += qsTr("Status: Not Installed") + "\n"
                if (releaseVersion) out += qsTr("Release version: %1").arg(releaseVersion) + "\n"
                if (releaseHash)    out += qsTr("Release hash: %1").arg(releaseHash) + "\n"
            }

            var deps = detail.dependencies
            if (deps && deps.length > 0) {
                out += "\n" + qsTr("Dependencies:") + "\n"
                for (var i = 0; i < deps.length; i++) out += "  • " + deps[i] + "\n"
            } else {
                out += "\n" + qsTr("Dependencies: None") + "\n"
            }
            return out
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Theme.spacing.medium
        spacing: Theme.spacing.small

        // ─── Header: title + close button ───
        RowLayout {
            visible: root.showHeader
            Layout.fillWidth: true
            spacing: Theme.spacing.small

            LogosText {
                objectName: "pmui.DetailsPanel.title"
                Layout.fillWidth: true
                text: qsTr("Details")
                font.pixelSize: Theme.typography.panelTitleText
                font.weight: Theme.typography.weightMedium
                color: Theme.palette.text
            }

            LogosIconButton {
                objectName: "pmui.DetailsPanel.close"
                iconSource: LogosIcons.close
                size: 28
                iconSize: 14
                iconColor: Theme.palette.textTertiary
                onClicked: root.closeRequested()
            }
        }

        // ─── Why it can't be installed: first, not under its facts ───
        LogosNotice {
            objectName: "pmui.DetailsPanel.blocked"
            Layout.fillWidth: true
            shown: d.blocked
            severity: LogosNotice.Warning
            message: Availability.blockedText(d.blockedBy)
            // A long range has no spaces to break at.
            messageItem.wrapMode: TextEdit.Wrap
        }

        // ─── Body: scrollable formatted text ───
        ScrollView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            contentWidth: availableWidth
            clip: true

            LogosSelectableText {
                objectName: "pmui.DetailsPanel.text"
                width: parent.width
                text: d.formatDetails(root.details)
                font.pixelSize: Theme.typography.primaryText
                color: Theme.palette.textSecondary
                // Wrap (not WordWrap) so a long unbroken hash still wraps.
                wrapMode: TextEdit.Wrap
            }
        }

        // ─── Last, the package's version, action and Uninstall ───
        Loader {
            Layout.fillWidth: true
            active: root.showActions && !!root.row
            visible: active
            sourceComponent: ColumnLayout {
                objectName: "pmui.DetailsPanel.actions"
                spacing: Theme.spacing.tiny

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacing.small

                    VersionPicker {
                        objectName: "pmui.DetailsPanel.version"
                        visible: versions.length > 0
                        row: root.row
                        Accessible.name: qsTr("Version")
                        onVersionPicked: function(versionIndex) { root.versionPicked(versionIndex) }
                    }

                    ActionPill {
                        id: pill
                        objectName: "pmui.DetailsPanel.action"
                        Layout.alignment: Qt.AlignVCenter
                        modelData: root.row
                        hostVariant: root.hostVariant
                        onActionRequested: function(action) { root.actionRequested(action) }
                    }

                    Item { Layout.fillWidth: true }

                    LogosButton {
                        objectName: "pmui.DetailsPanel.uninstall"
                        visible: PackageRows.canUninstall(root.row)
                        compact: true
                        text: qsTr("Uninstall")
                        onClicked: root.uninstallRequested()
                    }
                }

                // The action's tooltip, where nothing hovers: what it changes,
                // or why it can't run.
                LogosText {
                    objectName: "pmui.DetailsPanel.actionHelp"
                    Layout.fillWidth: true
                    // Why it can't run is said above.
                    visible: text.length > 0 && !d.blocked
                    text: pill.helpText
                    color: Theme.palette.textTertiary
                    font.pixelSize: Theme.typography.secondaryText
                    wrapMode: Text.Wrap
                }
            }
        }
    }
}
