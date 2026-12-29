import QtQuick
import QtTest

import "../../qml"
import "../../qml/Types.js" as Types
import "Rows.js" as Rows

// A row's action, in the words of what the backend says about it.
TestCase {
    id: testCase
    name: "ActionPill"
    width: 400
    height: 200
    visible: true
    when: windowShown

    Component { id: pillComp; ActionPill {} }
    Component { id: spyComp; SignalSpy { signalName: "actionRequested" } }

    function make(r) {
        const pill = createTemporaryObject(pillComp, testCase, { modelData: r })
        verify(pill)
        return pill
    }

    function test_what_it_says_and_whether_it_acts_data() {
        const needs = Types.RowAction
        return [
            { tag: "to install", row: Rows.pkg("chat", { version: "0.4.0" }), text: "Install", help: "Installs v0.4.0", runs: true },
            { tag: "installed", row: Rows.installed("chat", { version: "0.4.0" }), text: "Installed", help: "v0.4.0 installed" },
            { tag: "nothing for this system", text: "Not available", help: "Not available for this platform.",
              row: Rows.pkg("chat", { rowAction: needs.NotAvailable, notAvailableReason: Types.NotAvailableReason.PlatformMismatch }) },
            // [Owner 2026-12-10] Upgrades come in a later release.
            { tag: "to upgrade", text: "Upgrade", help: "Upgrades come in a later release.",
              row: Rows.installed("chat", { rowAction: needs.Upgrade, installStatus: Types.InstallStatus.UpgradeAvailable }) },
            // Before the person's yes and after it: the backend does not know which.
            { tag: "asked for", text: "Waiting for Basecamp", help: "Basecamp asks you first, then does it.",
              row: Rows.pkg("chat", { requestState: 1 }) },
            { tag: "asked to go", text: "Waiting for Basecamp", help: "Basecamp asks you first, then does it.",
              row: Rows.installed("chat", { requestState: 1 }) },
            { tag: "refused", row: Rows.pkg("chat", { requestState: 3 }), text: "Install", help: "Installs v1.0.0", runs: true },
            { tag: "failed", text: "Retry", help: "download failed", runs: true,
              row: Rows.pkg("chat", { rowAction: needs.Retry, installStatus: Types.InstallStatus.Failed, errorMessage: "download failed" }) }
        ]
    }

    function test_what_it_says_and_whether_it_acts(data) {
        const pill = make(data.row)
        compare(pill.contentItem.text, data.text)
        compare(pill.helpText, data.help)
        const spy = createTemporaryObject(spyComp, testCase, { target: pill })
        waitForRendering(pill)
        mouseClick(pill)
        compare(spy.count, data.runs ? 1 : 0)
    }

    // The stages of an install, which no backend sends yet. The bytes are texts, as a uint64 comes.
    function test_an_install_under_way_data() {
        const stage = Types.InstallStage
        return [
            { tag: "queued", fields: { installStage: stage.Queued }, text: "Queued" },
            { tag: "finding peers", fields: { installStage: stage.Downloading, downloadTransport: "logos" }, text: "Finding peers…" },
            { tag: "downloading", text: "1.0 / 4.0 MB",
              fields: { installStage: stage.Downloading, downloadTransport: "http", downloadReceived: "1048576", downloadTotal: "4194304" } },
            { tag: "installing", text: "Installing…",
              fields: { installStage: stage.Installing, downloadTransport: "http", downloadReceived: "4194304", downloadTotal: "4194304" } }
        ]
    }

    function test_an_install_under_way(data) {
        const pill = make(Rows.pkg("chat", Object.assign({ installStatus: Types.InstallStatus.Installing,
                                                           rowAction: Types.RowAction.NoOp }, data.fields)))
        compare(pill.contentItem.text, data.text)
        verify(!pill.runnable)
    }

    function test_an_uninstall_under_way() {
        const pill = make(Rows.installed("chat", { installStage: Types.InstallStage.UninstallQueued }))
        compare(pill.contentItem.text, "Uninstall queued")
        compare(pill.helpText, "")
        verify(!pill.runnable)
    }
}
