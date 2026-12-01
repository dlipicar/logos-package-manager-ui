import QtQuick
import QtTest

import Logos.Controls
import Logos.PackageManagerUi 1.0
import Panels

import "../../src/qml/Installer/Types.js" as T

// Why a package's version can't be planned, in its details (basecamp#595):
// first, above what they list. It was a line at the bottom, out of sight.
TestCase {
    id: testCase
    name: "DetailsPanel"
    width: 400
    height: 640
    visible: true
    when: windowShown

    Component { id: panelComp; DetailsPanel { width: 380; height: 600 } }

    // Chat UI 0.4.0 needs Delivery 0.4.0 or newer, and the newest is 0.3.0.
    readonly property var deliveryTooOld: [{
        name: "delivery_module", displayName: "Delivery", found: true, conflict: true,
        conflictCause: "missing", newestVersion: "0.3.0", newestIn: "Logos Modules",
        needs: [{ name: "chat_ui", displayName: "Chat UI", version: "0.4.0", range: ">=0.4.0",
                  anyRelease: false, chosen: false }]
    }]
    readonly property string why:
        "Chat UI 0.4.0 needs Delivery 0.4.0 or newer. The newest in Logos Modules is 0.3.0."

    function chatUi(extra) {
        const r = { name: "chat_ui", displayName: "Chat UI", description: "The chat app.",
                    version: "0.4.0", installedVersion: "0.3.1",
                    installStatus: PackageManagerUi.UpgradeAvailable, rowAction: PackageManagerUi.Upgrade,
                    installStage: T.InstallStage.None, installType: "user",
                    availableVersions: [{ version: "0.4.0" }, { version: "0.3.1" }],
                    selectedVersionIndex: 0, blockedBy: [] }
        for (const k in extra) r[k] = extra[k]
        return r
    }

    // As on a phone: the details end with the row's actions.
    function make(details, row) {
        const panel = createTemporaryObject(panelComp, testCase,
                                            { details: details, row: row, showActions: true })
        verify(panel)
        waitForRendering(panel)
        return panel
    }

    function find(panel, name) {
        const item = findChild(panel, name)
        verify(item, name)
        return item
    }

    function test_why_comes_first_and_once() {
        const r = chatUi({ blockedBy: deliveryTooOld })
        const panel = make(r, r)
        const notice = find(panel, "pmui.DetailsPanel.blocked")
        verify(notice.visible)
        compare(notice.message, why)
        compare(notice.severity, LogosNotice.Warning)
        compare(notice.messageItem.textFormat, TextEdit.PlainText)
        verify(notice.mapToItem(panel, 0, 0).y < find(panel, "pmui.DetailsPanel.text").mapToItem(panel, 0, 0).y)
        verify(!find(panel, "pmui.DetailsPanel.actionHelp").visible, "not said again under the action")
        compare(find(panel, "pmui.DetailsPanel.action").contentItem.text, "Can't upgrade")
    }

    // The live row comes first: once its version can be planned, the notice
    // goes, though the details were read before. With no row on the page,
    // what the details were read with.
    function test_the_live_row_says_whether_it_is_blocked() {
        const panel = make(chatUi({ blockedBy: deliveryTooOld }), chatUi())
        const notice = find(panel, "pmui.DetailsPanel.blocked")
        verify(!notice.visible)
        verify(find(panel, "pmui.DetailsPanel.actionHelp").visible)
        panel.row = null
        verify(notice.visible)
    }

    // What is under way, or a failure, says so instead, as its action does.
    function test_an_install_under_way_or_failed_comes_first() {
        const installing = chatUi({ blockedBy: deliveryTooOld, installStatus: PackageManagerUi.Installing })
        verify(!find(make(installing, installing), "pmui.DetailsPanel.blocked").visible)
        const failed = chatUi({ blockedBy: deliveryTooOld, installStatus: PackageManagerUi.Failed,
                                rowAction: PackageManagerUi.Retry })
        verify(!find(make(failed, failed), "pmui.DetailsPanel.blocked").visible)
    }
}
