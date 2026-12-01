import QtQuick
import QtTest

import Logos.PackageManagerUi 1.0
import Controls

import "../../src/qml/Installer/Types.js" as T

// A row's action when its selected version can't be planned (basecamp#595):
// it offered the action, and Basecamp's dialog then refused it unexplained.
TestCase {
    id: testCase
    name: "ActionPill"
    width: 400
    height: 200
    visible: true
    when: windowShown

    Component { id: pillComp; ActionPill {} }

    // Chat UI 0.4.0 needs Delivery 0.4.0 or newer, and the newest is 0.3.0.
    readonly property var deliveryTooOld: [{
        name: "delivery_module", displayName: "Delivery", found: true, conflict: true,
        conflictCause: "missing", newestVersion: "0.3.0", newestIn: "Logos Modules",
        needs: [{ name: "chat_ui", displayName: "Chat UI", version: "0.4.0", range: ">=0.4.0",
                  anyRelease: false, chosen: false }]
    }]
    readonly property string why:
        "Chat UI 0.4.0 needs Delivery 0.4.0 or newer. The newest in Logos Modules is 0.3.0."

    function row(extra) {
        const r = { name: "chat_ui", version: "0.4.0", installedVersion: "0.3.1",
                    installStatus: PackageManagerUi.UpgradeAvailable, rowAction: PackageManagerUi.Upgrade,
                    installStage: T.InstallStage.None, blockedBy: [] }
        for (const k in extra) r[k] = extra[k]
        return r
    }

    function make(r) {
        const pill = createTemporaryObject(pillComp, testCase, { modelData: r })
        verify(pill)
        return pill
    }

    // It names what it can't do and does nothing; hovering says why.
    function test_it_says_what_it_cannot_do_and_why() {
        const upgrade = make(row({ blockedBy: deliveryTooOld }))
        compare(upgrade.contentItem.text, "Can't upgrade")
        verify(!upgrade.runnable)
        compare(upgrade.helpText, why)
        compare(make(row({ blockedBy: deliveryTooOld, rowAction: PackageManagerUi.Downgrade }))
                    .contentItem.text, "Can't downgrade")
        const install = make(row({ blockedBy: deliveryTooOld, installedVersion: "",
                                   installStatus: PackageManagerUi.NotInstalled,
                                   rowAction: PackageManagerUi.Install }))
        compare(install.contentItem.text, "Not available")
        verify(!install.runnable)
    }

    function test_one_that_can_be_planned_acts() {
        const pill = make(row())
        compare(pill.contentItem.text, "Upgrade")
        verify(pill.runnable)
        compare(pill.helpText, "v0.3.1 → v0.4.0")
    }

    // What is under way comes first, then a failure, as App Manager shows
    // them; with nothing to do, or nothing for this platform, there is
    // nothing to say of what blocks the version.
    function test_what_is_under_way_or_failed_comes_first() {
        const removing = make(row({ blockedBy: deliveryTooOld, installStage: T.InstallStage.UninstallQueued }))
        compare(removing.contentItem.text, "Uninstall queued")
        compare(removing.helpText, "")
        const installing = make(row({ blockedBy: deliveryTooOld, installStatus: PackageManagerUi.Installing,
                                      queued: true }))
        compare(installing.contentItem.text, "Queued")
        verify(!installing.runnable)
        const failed = make(row({ blockedBy: deliveryTooOld, installStatus: PackageManagerUi.Failed,
                                  rowAction: PackageManagerUi.Retry, errorMessage: "download failed" }))
        compare(failed.contentItem.text, "Retry")
        compare(failed.helpText, "download failed")
        const current = make(row({ blockedBy: deliveryTooOld, installStatus: PackageManagerUi.Installed,
                                   rowAction: PackageManagerUi.NoOp, installedVersion: "0.4.0" }))
        compare(current.contentItem.text, "Installed")
        compare(current.helpText, "v0.4.0 installed")
        const elsewhere = make(row({ blockedBy: deliveryTooOld, installedVersion: "",
                                     installStatus: PackageManagerUi.NotInstalled,
                                     rowAction: PackageManagerUi.NotAvailable,
                                     notAvailableReason: PackageManagerUi.PlatformMismatch }))
        compare(elsewhere.contentItem.text, "Not available")
        compare(elsewhere.helpText, "Not available for this platform.")
    }
}
