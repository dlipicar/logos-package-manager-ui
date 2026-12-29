import QtQuick
import QtTest

import "../../qml"
import "../../qml/Types.js" as Types
import "Rows.js" as Rows

// What a package's details say, from what the backend answers about it.
TestCase {
    id: testCase
    name: "DetailsPanel"
    width: 400
    height: 640
    visible: true
    when: windowShown

    Component { id: panelComp; DetailsPanel { width: 380; height: 600 } }

    // `beside` a table, whose row has its action and Uninstall; else, as on a phone, the details end with them.
    function make(row, extra, beside) {
        const panel = createTemporaryObject(panelComp, testCase,
                                            { details: Rows.details(row, extra || {}), row: row, showActions: !beside })
        verify(panel)
        waitForRendering(panel)
        return panel
    }

    function find(panel, name) {
        const item = findChild(panel, name)
        verify(item, name)
        return item
    }

    function lines(panel) { return find(panel, "pmui.DetailsPanel.text").text.split("\n").filter(l => l.length > 0) }

    function test_what_it_says_of_a_package() {
        compare(lines(make(Rows.pkg("chat_module", {
            displayName: "Chat", description: "Private group chat.", category: "Chat", version: "0.4.2"
        }), { dependencies: ["waku_module >=0.4.0"] })), [
            "Chat", "Package: chat_module", "Description: Private group chat.", "Type: module", "Category: Chat",
            "Repository: Logos Modules", "Status: Not Installed", "Release version: 0.4.2", "Manifest digest: ab12cd34ef56",
            "Dependencies:", "  • waku_module >=0.4.0"
        ])
    }

    function test_what_it_says_of_one_with_an_upgrade() {
        const said = lines(make(Rows.installed("chat_ui", {
            packageType: "app", version: "0.4.0", installedVersion: "0.3.1", installStatus: Types.InstallStatus.UpgradeAvailable
        })))
        compare(said.slice(2), ["Type: app", "Category: General", "Repository: Logos Modules", "Status: Upgrade Available",
                                "Installed version: 0.3.1", "Release version: 0.4.0", "Manifest digest: ab12cd34ef56",
                                "Dependencies: None"])
    }

    // Without a repository's address, where it is from stands by itself.
    function test_the_offline_catalogue_is_no_repository() {
        const said = lines(make(Rows.pkg("chat_ui", Rows.offline())))
        verify(said.includes("Offline catalogue"), said)
        verify(!said.some(l => l.indexOf("Repository") === 0), said)
    }

    // The backend has no keyring: "untrusted" is its word for every key.
    function test_it_gives_no_verdict_on_the_key() {
        const said = find(make(Rows.pkg("chat_ui", { signerFingerprint: "0a1b", trustStatus: "untrusted" })),
                          "pmui.DetailsPanel.text").text
        verify(said.toLowerCase().indexOf("trust") < 0, said)
    }

    // The versions come with the details, not with the row: one is no choice beside a table, which shows it.
    function test_a_version_is_picked_here() {
        const two = { availableVersions: ["0.4.0", "0.3.1"] }
        const row = Rows.pkg("chat_ui", { version: "0.4.0", versionTotal: 2 })
        for (const beside of [true, false]) {
            const panel = make(row, two, beside)
            const picker = find(panel, "pmui.DetailsPanel.version")
            verify(picker.visible)
            compare(picker.model, two.availableVersions)
            compare(picker.displayText, "0.4.0")
            compare(find(panel, "pmui.DetailsPanel.action").visible, !beside)
            compare(find(panel, "pmui.DetailsPanel.actionHelp").visible, !beside)
        }
        compare(findChild(make(row, { availableVersions: ["0.4.0"] }, true), "pmui.DetailsPanel.actions"), null)
    }

    function test_uninstall_where_the_backend_says_so() {
        const offers = row => find(make(row), "pmui.DetailsPanel.uninstall").visible
        verify(offers(Rows.installed("chat_ui")))
        verify(!offers(Rows.pkg("chat_ui")), "not installed")
        verify(!offers(Rows.installed("chat_ui", { canUninstall: false })), "comes with Basecamp")
        verify(!offers(Rows.installed("chat_ui", { requestState: 1 })), "asked for already")
    }
}
