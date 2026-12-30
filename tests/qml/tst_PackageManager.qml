import QtQuick
import QtTest

import Logos.Theme
import Logos.View 1.0

import "../../qml"
import "../../qml/Types.js" as PackageManagerUi
import "FitChecks.js" as FitChecks
import "Rows.js" as Rows

// The Package Manager on the design system, from a phone to a desktop, as
// Alisher's ADR-064 has it: the categories and types in a sidebar while the
// list keeps its width, pickers in its toolbar otherwise; the toolbar's
// actions folding into ⋯; the table dropping columns, then cards; a
// package's details beside the list or, on a phone, the page. Nothing checks
// a width class to get there: the design system's layouts measure.
TestCase {
    id: testCase
    name: "PackageManager"
    width: 1280
    height: 800
    // Input can't reach anything in an invisible TestCase, the default.
    visible: true
    when: windowShown

    property var backend: null

    Component { id: fakeComp; FakeBackend {} }
    Component { id: viewComp; PackageManager {} }

    function init() {
        failOnWarning(/Binding loop/)
        // What the views read and the backend does not send.
        failOnWarning(/\/qml\/\w+\.(qml|js):\d+.*(TypeError|ReferenceError|Unable to assign)/)
        backend = fakeComp.createObject(testCase)
    }

    function cleanup() {
        // A test that hid the window and failed before showing it again.
        if (!testCase.Window.window.visible) testCase.Window.window.show()
        Host.active = true
        Theme.viewWidth = 0
        backend.destroy()
        backend = null
    }

    // Told its width as a host tells its view: a phone-wide view gets the
    // phone's type and touch sizes.
    function makeView(w) {
        Theme.viewWidth = w
        const view = createTemporaryObject(viewComp, testCase, { width: w, height: testCase.height, backend: testCase.backend })
        verify(view)
        waitForRendering(view)
        return view
    }

    function find(view, name) {
        const item = findChild(view, name)
        verify(item, name)
        return item
    }

    // Opens `name`'s details, from its row or, on a phone, its card. Found
    // through the list, not by objectName: after a filter, the old cards
    // linger until deleted.
    function openDetails(view, name) {
        const list = find(view, "pmui.packageList")
        const rows = list.showingCards ? list.cardsView : list.view
        const index = backend.shown.findIndex(r => r.name === name)
        verify(index >= 0, name + " is listed")
        rows.positionViewAtIndex(index, ListView.Contain)
        let row = null
        tryVerify(() => (row = rows.itemAtIndex(index)) !== null, 2000, "a row for " + name)
        waitForRendering(view)
        mouseClick(row, Theme.spacing.large * 2, row.height / 2)
        waitForRendering(view)
    }

    // The table's columns left at its width, as LogosTable's own tests read them.
    function shownTitles(list) {
        return list.d.shownColumns.map(column => column.title)
    }

    function openMore(view) {
        const actions = find(view, "pmui.toolbarActions")
        verify(actions.folded)
        mouseClick(actions.moreButtonItem)
        tryCompare(actions.menu, "opened", true)
        // Until laid out, the menu's items sit on top of each other.
        waitForRendering(testCase)
        return actions.menu
    }

    // ── Nothing past the sides ──

    function test_fits_data() {
        const out = []
        for (const w of [360, 390, 600, 700, 900, 1280])
            for (const details of [false, true])
                out.push({ tag: w + (details ? " with details" : ""), width: w, details: details })
        return out
    }

    function test_fits(data) {
        const view = makeView(data.width)
        if (data.details) {
            openDetails(view, "waku_module")
            verify(find(view, "pmui.detailsPanel").panelOpen)
        }
        const over = FitChecks.overflow(view)
        compare(over.map(item => FitChecks.describe(item, view)).join("; "), "", "past the sides")
    }

    // ── Desktop ──

    // The categories in the sidebar, the toolbar's actions as buttons, the
    // search a field beside the title; Description dropped rather than
    // scroll sideways.
    function test_desktop() {
        const view = makeView(1280)
        verify(find(view, "pmui.body").sideShown)
        verify(find(view, "pmui.CategorySidebar").visible)
        verify(!find(view, "pmui.categoryCombo").visible)
        verify(!find(view, "pmui.toolbarActions").folded)
        verify(find(view, "pmui.reloadButton").visible)
        verify(find(view, "pmui.filterButton").visible)
        verify(!find(view, "pmui.header").searchItem.folds)
        const list = find(view, "pmui.packageList")
        verify(!list.showingCards)
        const titles = shownTitles(list)
        verify(titles.indexOf("Description") < 0, "Description goes first: " + titles)
        verify(titles.indexOf("Released") >= 0, titles)
        verify(list.d.totalMinWidth <= list.width, "no sideways scroll")
    }

    // A tap on a row opens its details beside the list; their ✕ closes them.
    function test_desktop_details_beside_the_list() {
        const view = makeView(1280)
        openDetails(view, "waku_module")
        const panel = find(view, "pmui.detailsPanel")
        verify(panel.panelOpen)
        verify(panel.beside)
        verify(panel.contentPaneItem.visible, "the list stays")
        mouseClick(find(view, "pmui.DetailsPanel.close"))
        verify(!panel.panelOpen)
        verify(!view.detailOpen, "closing clears the pick")
    }

    // The details look as they did: a raised card headed "Details", a space
    // from the list and no hairline, where they had become a flat panel.
    function test_the_details_are_the_card_they_were() {
        const view = makeView(1280)
        openDetails(view, "waku_module")
        const panel = find(view, "pmui.detailsPanel")
        const card = find(view, "pmui.DetailsPanel")
        compare(String(card.color), String(Theme.palette.surfaceRaised))
        compare(card.radius, Theme.spacing.radiusXlarge)
        verify(!panel.dividerItem.visible)
        compare(panel.contentPaneItem.width, panel.width - panel.panelWidth - Theme.spacing.medium)
        verify(!panel.headerItem.visible, "no bar of the side panel's own")
    }

    // ── Narrower ──

    // No sidebar: Category and Type are pickers in the toolbar, and its
    // actions fold into ⋯ (ADR-064).
    function test_narrower_pickers_and_more() {
        const view = makeView(700)
        verify(!find(view, "pmui.body").sideShown)
        verify(!find(view, "pmui.CategorySidebar").visible)
        verify(find(view, "pmui.categoryCombo").visible)
        verify(find(view, "pmui.typeCombo").visible)
        verify(find(view, "pmui.toolbarActions").folded)
        verify(!find(view, "pmui.reloadButton").enabled, "the folded buttons are out of reach")
        const list = find(view, "pmui.packageList")
        verify(!list.showingCards)
        const titles = shownTitles(list)
        for (const kept of ["Package", "Available", "Action"])
            verify(titles.indexOf(kept) >= 0, kept + " stays: " + titles)
        verify(list.d.totalMinWidth <= list.width, "no sideways scroll")
    }

    function test_a_picker_filters_as_the_sidebar_did() {
        const view = makeView(700)
        const combo = find(view, "pmui.categoryCombo")
        compare(combo.displayText, "All categories")
        combo.activated(2)
        compare(backend.selectedCategoryIndex, 2)
        compare(combo.displayText, "Storage")
        verify(backend.shown.every(r => r.category === "Storage"))
        const types = find(view, "pmui.typeCombo")
        types.activated(1)
        compare(backend.selectedTypeIndex, 1)
    }

    function textsIn(item) {
        let out = []
        for (let i = 0; i < item.children.length; ++i) {
            const child = item.children[i]
            if (child.visible && typeof child.text === "string")
                out.push(child.text)
            out = out.concat(textsIn(child))
        }
        return out
    }

    // The list's header is its tabs, with no "Packages" heading before them:
    // the page's title already says what they list.
    function test_the_list_header_starts_with_its_tabs_data() {
        return [{ tag: "phone", width: 390 }, { tag: "desktop", width: 1280 }]
    }

    function test_the_list_header_starts_with_its_tabs(data) {
        const view = makeView(data.width)
        const header = find(view, "pmui.tableHeader")
        const tabs = header.stateTabs
        compare(tabs.mapToItem(header, 0, 0).x, 0)
        compare(tabs.width, tabs.implicitWidth, "the tabs at their own width")
        verify(!textsIn(header).includes("Packages"), "no heading")
    }

    // On a phone the page is "Packages", what its details go back to, with no
    // subtitle; wider, "Package Manager" and its subtitle.
    function test_a_phone_page_is_packages_data() {
        return [{ tag: "phone", width: 390, phone: true }, { tag: "desktop", width: 1280, phone: false }]
    }

    function test_a_phone_page_is_packages(data) {
        const view = makeView(data.width)
        const header = find(view, "pmui.header")
        compare(header.titleItem.text, data.phone ? "Packages" : "Package Manager")
        compare(header.subtitleItem.visible, !data.phone)
    }

    // On a phone the pickers keep their text whole: the ⋯ takes what is
    // left of their line, or a line of its own, never a share of theirs.
    function test_the_pickers_keep_their_text_data() {
        return [{ tag: "390", width: 390, oneLine: true }, { tag: "360", width: 360, oneLine: false }]
    }

    function test_the_pickers_keep_their_text(data) {
        const view = makeView(data.width)
        const categories = find(view, "pmui.categoryCombo")
        const types = find(view, "pmui.typeCombo")
        verify(categories.visible && types.visible)
        verify(categories.width >= categories.implicitWidth, "categories " + categories.width + " for " + categories.implicitWidth)
        verify(types.width >= types.implicitWidth, "types " + types.width + " for " + types.implicitWidth)
        const more = find(view, "pmui.toolbarActions")
        const header = find(view, "pmui.tableHeader")
        compare(more.mapToItem(header, more.width, 0).x, header.width, "the ⋯ at the line's end")
        if (data.oneLine)
            compare(more.mapToItem(header, 0, 0).y, categories.mapToItem(header, 0, 0).y, "on the pickers' line")
    }

    // ⋯ holds what the toolbar did: the filter, Reload, Manage Repositories.
    function test_more_does_what_the_toolbar_did() {
        const view = makeView(700)
        let menu = openMore(view)
        mouseClick(findChild(menu, "pmui.moreReloadItem"))
        compare(backend.called("refresh").length, 1)

        menu = openMore(view)
        mouseClick(findChild(menu, "pmui.moreShowUnavailableItem"))
        verify(backend.showUnavailable)

        menu = openMore(view)
        verify(findChild(menu, "pmui.moreShowUnavailableItem").checked)
        mouseClick(findChild(menu, "pmui.moreRepositoriesItem"))
        compare(backend.called("manageRepositories").length, 1)
    }

    // A list being read is not asked for again meanwhile.
    function test_reload_waits_for_the_list_being_read() {
        const view = makeView(1280)
        verify(find(view, "pmui.reloadButton").enabled)
        backend.loading = true
        verify(!find(view, "pmui.reloadButton").enabled)
        verify(find(view, "pmui.repositoriesButton").enabled)
    }

    // Nothing to show yet: a spinner over the page. It takes no click, as the page under it can be used.
    function test_the_first_read_shows_a_spinner() {
        backend.all = []
        backend.refilter()
        const view = makeView(1280)
        const overlay = find(view, "pmui.loadingOverlay")
        compare(overlay.visible, false)
        backend.loading = true
        compare(overlay.visible, true)
        mouseClick(find(view, "pmui.repositoriesButton"))
        compare(backend.called("manageRepositories").length, 1)
    }

    // The backend reads the list again by itself: once when an install is there, and once more when Basecamp's answer to the request
    // is. A click in that time was lost, without a word.
    function test_a_click_while_the_list_is_read_again() {
        const view = makeView(1280)
        const list = find(view, "pmui.packageList")
        const row = list.view.itemAtIndex(backend.shown.findIndex(r => r.name === "waku_module"))
        verify(row)
        backend.loading = true
        verify(!find(view, "pmui.loadingOverlay").visible)
        mouseClick(find(row, "pmui.rowUninstall"))
        compare(backend.called("uninstall"), ["uninstall waku_module"])
    }

    // The backend sends the rows again where they are, as after an install: a press that is under way becomes a click.
    function test_a_press_outlasts_a_new_list() {
        const view = makeView(1280)
        const list = find(view, "pmui.packageList")
        const row = list.view.itemAtIndex(backend.shown.findIndex(r => r.name === "waku_module"))
        const trash = find(row, "pmui.rowUninstall")
        const at = trash.mapToItem(view, trash.width / 2, trash.height / 2)
        mousePress(view, at.x, at.y)
        backend.shown.forEach((shown, i) => backend.packages.set(i, shown))
        backend.packages.revisionChanged()
        wait(0)
        mouseRelease(view, at.x, at.y)
        compare(backend.called("uninstall"), ["uninstall waku_module"])
    }

    // ── Phone ──

    // A card per package, grouped by repository; a tap opens its details as
    // the page, under "‹ Packages", which goes back to the list: a page you
    // go back from, as Settings' sections are, not a card you close. That row
    // heads the page, as Settings' does: no page title over it, and no
    // "Details" or ✕ under it.
    function test_phone_cards_open_details_as_the_page() {
        const view = makeView(390)
        const list = find(view, "pmui.packageList")
        verify(list.showingCards)
        const card = find(view, "pmui.card.chat_ui")
        compare(card.title, "Chat UI")
        verify(card.subtitle.indexOf("v0.3.1 installed") >= 0, card.subtitle)
        verify(card.showChevron)

        const pageHeader = find(view, "pmui.header")
        const titleX = pageHeader.titleItem.mapToItem(view, 0, 0).x
        const titleY = pageHeader.titleItem.mapToItem(view, 0, 0).y
        const headerHeight = pageHeader.height
        openDetails(view, "waku_module")
        const panel = find(view, "pmui.detailsPanel")
        verify(panel.showingPanel)
        verify(!panel.contentPaneItem.visible, "the details are the page")
        compare(find(view, "pmui.DetailsPanel").width, panel.width)
        // The page's own header: a ‹ before the title, which moves right for
        // it but never up or down; no bar of the side panel's, nor its
        // hairline, and the details where the list was.
        compare(panel.headerItem.visible, false, "no bar of the side panel's own")
        const header = find(view, "pmui.header")
        verify(header.visible, "the page's header stays")
        compare(header.titleItem.text, "Packages", "what back goes to")
        compare(header.titleItem.mapToItem(view, 0, 0).y, titleY, "not up or down")
        verify(header.titleItem.mapToItem(view, 0, 0).x > titleX, "after the ‹")
        compare(header.height, headerHeight)
        verify(!header.searchItem.visible)
        verify(header.backIconItem.visible, "‹")
        const back = header.backButtonItem
        fuzzyCompare(panel.panelPaneItem.mapToItem(view, 0, 0).y,
                     panel.contentPaneItem.mapToItem(view, 0, 0).y, 0.5, "where the list was")
        verify(!find(view, "pmui.DetailsPanel.title").visible, "no \"Details\" under it")
        verify(!find(view, "pmui.DetailsPanel.close").visible, "no ✕")
        mouseClick(back)
        verify(!panel.panelOpen)
        verify(panel.contentPaneItem.visible)
        verify(!view.detailOpen)
        verify(!header.backIconItem.visible, "no ‹ over the list")
        verify(header.searchItem.visible)
    }

    // Left for another section or app, it starts afresh: the details closed
    // and the search empty.
    function test_leaving_closes_the_details_and_clears_the_search() {
        const view = makeView(1280)
        openDetails(view, "waku_module")
        const panel = find(view, "pmui.detailsPanel")
        verify(panel.panelOpen)
        find(view, "pmui.header").openSearch("waku")
        compare(backend.searchText, "waku")
        Host.active = false
        compare(panel.panelOpen, false)
        verify(!view.detailOpen, "closing clears the pick")
        compare(backend.searchText, "")
        Host.active = true
        waitForRendering(view)
        compare(panel.panelOpen, false)
    }

    // On Linux the view has a process of its own, and there a window that is never shown. The host's word is what counts.
    function test_leaving_is_the_hosts_word_and_not_the_windows() {
        const view = makeView(1280)
        const win = view.Window.window
        win.hide()
        find(view, "pmui.header").openSearch("waku")
        compare(backend.searchText, "waku")
        Host.active = false
        compare(backend.searchText, "", "left")
        win.show()
    }

    // Beside cards (a tablet with details open) they are a card you close.
    function test_details_beside_cards_close_with_their_x() {
        const view = makeView(700)
        openDetails(view, "waku_module")
        const panel = find(view, "pmui.detailsPanel")
        verify(panel.beside)
        verify(!panel.headerItem.visible, "no bar")
        verify(find(view, "pmui.header").visible)
        verify(find(view, "pmui.DetailsPanel.title").visible, "the card's title")
        const close = find(view, "pmui.DetailsPanel.close")
        verify(close.visible)
        mouseClick(close)
        verify(!panel.panelOpen)
    }

    // `name`'s card, scrolled into view; found through the list, as the old
    // cards linger after a filter until deleted.
    function cardFor(view, name) {
        const cards = find(view, "pmui.packageList").cardsView
        const index = backend.shown.findIndex(r => r.name === name)
        verify(index >= 0, name + " is listed")
        cards.positionViewAtIndex(index, ListView.Contain)
        let card = null
        tryVerify(() => (card = cards.itemAtIndex(index)) !== null, 2000, "a card for " + name)
        waitForRendering(view)
        const row = findChild(card, "pmui.card." + name)
        verify(row, "the card's row")
        return row
    }

    // Every card ends alike, its action, ⋯ and ›: a trash on only the ones
    // that can be uninstalled left the rest ragged.
    function test_phone_cards_end_alike() {
        const view = makeView(390)
        const ends = []
        for (const name of ["waku_module", "chat_module", "accounts_module"]) {
            const card = cardFor(view, name)
            const action = findChild(card, "pmui.ActionPill")
            ends.push(Math.round(action.mapToItem(card, action.width, 0).x))
            verify(card.menuButtonItem.visible, name + " has ⋯")
        }
        compare(ends[1], ends[0], "uninstallable or not, the action ends where the others' do")
        compare(ends[2], ends[0], "built in or not")
        compare(findChild(view, "pmui.cardUninstall.waku_module"), null, "no trash")
    }

    // A card's ⋯, as Settings' cards have: its details, and Uninstall where it
    // can run, which asks Basecamp to uninstall that package.
    function test_a_cards_menu_uninstalls_where_it_can() {
        const view = makeView(390)
        let card = cardFor(view, "waku_module")
        mouseClick(card.menuButtonItem)
        tryCompare(card.menu, "opened", true)
        // Until laid out, the menu's items sit on top of each other.
        waitForRendering(testCase)
        const uninstall = findChild(card.menu, "pmui.cardMenu.uninstall")
        verify(uninstall.visible)
        mouseClick(uninstall)
        compare(backend.called("uninstall"), ["uninstall waku_module"])
        tryCompare(card.menu, "visible", false)
        verify(!findChild(cardFor(view, "chat_module").menu, "pmui.cardMenu.uninstall").visible,
               "not installed")
        verify(!findChild(cardFor(view, "accounts_module").menu, "pmui.cardMenu.uninstall").visible,
               "built in")
    }

    // A long press opens the menu rather than the details; from it, Open
    // details does.
    function test_a_cards_menu_opens_on_a_long_press_and_opens_the_details() {
        const view = makeView(390)
        const card = cardFor(view, "chat_ui")
        mousePress(card, card.width / 3, card.height / 2)
        tryCompare(card.menu, "opened", true, 3000)
        mouseRelease(card, card.width / 3, card.height / 2)
        waitForRendering(testCase)
        verify(!view.detailOpen, "a long press is not a tap")
        mouseClick(findChild(card.menu, "pmui.cardMenu.details"))
        tryVerify(() => view.detailOpen)
        compare(find(view, "pmui.DetailsPanel").details.name, "chat_ui")
    }

    // The search is a 🔍 at the end of the title's line, not a row of its
    // own; open, it filters the cards.
    function test_phone_search_is_on_the_title_line() {
        const view = makeView(390)
        const header = find(view, "pmui.header")
        const search = header.searchItem
        verify(search.folds && !search.expanded)
        mouseClick(search.openButtonItem)
        tryVerify(() => search.searchBarItem.textInput.activeFocus)
        for (const c of "wal")
            keyClick(c)
        compare(backend.searchText, "wal")
        compare(backend.shown.length, 2)
    }

    // A request to show a package fills the search with its name.
    function test_showing_a_package_searches_for_it() {
        const view = makeView(1280)
        backend.revealRequested({ dispatch: "d1", intent: "packages.show", name: "Wallet" })
        compare(find(view, "pmui.header").searchText, "Wallet")
        compare(backend.searchText, "Wallet")
    }

    // The details asked for are the named package's even when the backend's
    // list has moved under the view's (a search or a sort the view hasn't
    // caught up with). Asked for by row, they were whichever package had
    // taken that row.
    function test_details_open_for_the_package_named_not_its_row() {
        const view = makeView(1280)
        const store = find(view, "pmui.BackendStore")
        const target = backend.shown[0].name
        // The backend's list moves; the view's model stays as it was.
        backend.shown = backend.shown.slice().reverse()
        verify(backend.shown[0].name !== target)
        verify(store.showDetailsForName(target))
        tryCompare(store.selectedPackageDetails, "name", target)
    }

    // Shown through intents_module, by packages.show or packages.install, a
    // package's details open and the request is answered; nothing is asked of
    // Basecamp, as no click here was behind it.
    function test_showing_a_package_opens_it_and_asks_for_nothing_data() {
        return [{ tag: "packages.show", intent: "packages.show" },
                { tag: "packages.install", intent: "packages.install" }]
    }
    function test_showing_a_package_opens_it_and_asks_for_nothing(data) {
        const view = makeView(1280)
        const store = find(view, "pmui.BackendStore")
        const target = backend.shown[1].name
        backend.revealRequested({ dispatch: "d1", intent: data.intent, name: target })
        tryCompare(store.selectedPackageDetails, "name", target)
        compare(backend.called("reveal"), ["reveal d1 true"])
        compare(backend.called("install").concat(backend.called("uninstall")), [])
    }

    // ── A package's own actions, in its details ──

    // Where the list shows no table beside them, a package's details end
    // with what its row had: the version picker, the action and Uninstall,
    // and the action's tooltip as a line, as nothing hovers on a phone.
    function test_phone_details_end_with_the_rows_actions() {
        const view = makeView(390)
        openDetails(view, "waku_module")
        const card = find(view, "pmui.DetailsPanel")
        const actions = find(view, "pmui.DetailsPanel.actions")
        verify(actions.visible)
        compare(Math.round(actions.mapToItem(card, 0, actions.height).y), card.height - Theme.spacing.medium,
                "last in the card")
        compare(find(view, "pmui.DetailsPanel.version").displayText, "0.4.2")
        compare(find(view, "pmui.DetailsPanel.action").action, PackageManagerUi.NoOp)
        verify(find(view, "pmui.DetailsPanel.uninstall").visible)
        compare(find(view, "pmui.DetailsPanel.actionHelp").text, "v0.4.2 installed")
    }

    function test_details_beside_cards_carry_the_actions() {
        const view = makeView(700)
        openDetails(view, "waku_module")
        verify(find(view, "pmui.detailsPanel").beside)
        verify(find(view, "pmui.packageList").showingCards)
        verify(find(view, "pmui.DetailsPanel.actions").visible)
    }

    // Beside a table, its row has them: the card stays as it was.
    function test_desktop_details_leave_the_actions_to_the_row() {
        const view = makeView(1280)
        openDetails(view, "waku_module")
        verify(find(view, "pmui.detailsPanel").panelOpen)
        compare(findChild(view, "pmui.DetailsPanel.actions"), null)
    }

    // Uninstall only where the package can go: not one that isn't installed,
    // nor a built-in one.
    function test_details_offer_uninstall_only_where_it_can_be_done() {
        const view = makeView(390)
        openDetails(view, "chat_module")
        verify(!find(view, "pmui.DetailsPanel.uninstall").visible, "not installed")
        compare(find(view, "pmui.DetailsPanel.actionHelp").text, "Installs v0.4.2")
        mouseClick(find(view, "pmui.header").backButtonItem)
        find(view, "pmui.categoryCombo").activated(5)
        tryVerify(() => findChild(view, "pmui.card.accounts_module") !== null, 2000)
        openDetails(view, "accounts_module")
        verify(!find(view, "pmui.DetailsPanel.uninstall").visible, "built in")
    }

    // Uninstall asks Basecamp to uninstall the package the details show,
    // wherever the list has moved its row since they opened.
    function test_details_uninstall_the_package_they_show() {
        const view = makeView(390)
        openDetails(view, "waku_module")
        const opened = backend.shown.findIndex(r => r.name === "waku_module")
        backend.setFilter({ sortRole: "size" })
        verify(backend.shown[opened].name !== "waku_module", "the rows moved")
        mouseClick(find(view, "pmui.DetailsPanel.uninstall"))
        compare(backend.called("uninstall"), ["uninstall waku_module"])
    }

    function test_the_details_action_runs_on_their_package() {
        const view = makeView(390)
        openDetails(view, "chat_module")
        const pill = find(view, "pmui.DetailsPanel.action")
        compare(pill.action, PackageManagerUi.Install)
        mouseClick(pill)
        compare(backend.called("install"), ["install chat_module 0.4.2 " + Rows.repo])
    }

    // A version picked in the details moves the row, and the details, read
    // again, describe it.
    function test_a_version_picked_in_the_details_moves_the_row() {
        const view = makeView(390)
        openDetails(view, "chat_ui")
        const picker = find(view, "pmui.DetailsPanel.version")
        compare(picker.count, 2)
        picker.activated(1)
        compare(backend.called("version"), ["version chat_ui 1"])
        compare(picker.displayText, "0.3.1")
        compare(find(view, "pmui.DetailsPanel").details.version, "0.3.1")
    }

    // An install that runs while the details are open shows in them: the
    // action as it goes, then the details, read again, once it lands.
    function test_the_details_follow_their_package_as_it_installs() {
        const view = makeView(390)
        openDetails(view, "chat_module")
        const card = find(view, "pmui.DetailsPanel")
        const pill = find(view, "pmui.DetailsPanel.action")
        backend.setRow("chat_module", { installStatus: PackageManagerUi.Installing })
        verify(pill.installing)
        compare(card.details.installStatus, PackageManagerUi.Installing)
        backend.setRow("chat_module", { installStatus: PackageManagerUi.Installed,
                                        installed: true, canUninstall: true,
                                        installedVersion: "0.4.2", rowAction: PackageManagerUi.NoOp })
        compare(card.details.installStatus, PackageManagerUi.Installed)
        verify(find(view, "pmui.DetailsPanel.uninstall").visible, "the user's now: it can go again")
    }

    // The removal stages, with their words.
    readonly property var removalStages: [[PackageManagerUi.InstallStage.UninstallQueued, "Uninstall queued"],
                                          [PackageManagerUi.InstallStage.Uninstalling, "Uninstalling…"]]

    // An uninstall approved for its turn, then being removed (basecamp#593):
    // the action says so and can't run, its help names no version to move to,
    // and Uninstall isn't offered again. Upgrades come in a later release.
    function test_an_uninstall_says_queued_then_uninstalling() {
        const view = makeView(390)
        openDetails(view, "chat_ui")
        const pill = find(view, "pmui.DetailsPanel.action")
        const help = find(view, "pmui.DetailsPanel.actionHelp")
        compare(pill.action, PackageManagerUi.Upgrade)
        verify(!pill.runnable)
        compare(help.text, "Upgrades come in a later release.")
        for (const [stage, word] of removalStages) {
            backend.setRow("chat_ui", { installStage: stage })
            compare(pill.contentItem.text, word)
            verify(!pill.runnable, word)
            verify(!help.visible, word)
            verify(!find(view, "pmui.DetailsPanel.uninstall").visible, word)
            mouseClick(pill)
            compare(backend.called("install").concat(backend.called("uninstall")), [], word)
        }
    }

    // An approved uninstall called off, or one that fails, leaves the package
    // as it was, and its actions; one that's done leaves it to install.
    function test_the_details_after_an_uninstall() {
        const view = makeView(390)
        openDetails(view, "chat_ui")
        const pill = find(view, "pmui.DetailsPanel.action")
        backend.setRow("chat_ui", { installStage: PackageManagerUi.InstallStage.Uninstalling })
        verify(!pill.runnable)
        verify(!find(view, "pmui.DetailsPanel.uninstall").visible)
        backend.setRow("chat_ui", { installStage: PackageManagerUi.InstallStage.None })
        compare(pill.contentItem.text, "Upgrade")
        verify(find(view, "pmui.DetailsPanel.uninstall").visible, "still installed")
        backend.setRow("chat_ui", { installStage: PackageManagerUi.InstallStage.Uninstalling })
        backend.setRow("chat_ui", { installStage: PackageManagerUi.InstallStage.None, installedVersion: "",
                                    installed: false, canUninstall: false,
                                    installStatus: PackageManagerUi.NotInstalled,
                                    rowAction: PackageManagerUi.Install })
        compare(pill.contentItem.text, "Install")
        verify(pill.runnable)
        verify(!find(view, "pmui.DetailsPanel.uninstall").visible, "gone")
    }

    // `name`'s row in the table, scrolled into view, and in it `part`. Found
    // again for every look, as a row can be made anew.
    function rowPart(view, name, part) {
        const rows = find(view, "pmui.packageList").view
        const index = backend.shown.findIndex(r => r.name === name)
        verify(index >= 0, name + " is listed")
        rows.positionViewAtIndex(index, ListView.Contain)
        let row = null
        tryVerify(() => (row = rows.itemAtIndex(index)) !== null, 2000, "a row for " + name)
        const item = findChild(row, part)
        verify(item, part + " in " + name + "'s row")
        return item
    }

    // The table's trash, as the details' Uninstall: not while an approved
    // uninstall waits or runs, and back if it's called off or fails; gone
    // with the package. Another package's stays.
    function test_the_trash_waits_out_an_approved_uninstall() {
        const view = makeView(1280)
        verify(!find(view, "pmui.packageList").showingCards)
        verify(rowPart(view, "chat_ui", "pmui.rowUninstall").visible)
        for (const [stage, word] of removalStages) {
            backend.setRow("chat_ui", { installStage: stage })
            verify(!rowPart(view, "chat_ui", "pmui.rowUninstall").visible, word)
            const pill = rowPart(view, "chat_ui", "pmui.ActionPill")
            compare(pill.contentItem.text, word)
            verify(!pill.runnable, word)
            verify(rowPart(view, "waku_module", "pmui.rowUninstall").visible, word + ": another's stays")
        }
        backend.setRow("chat_ui", { installStage: PackageManagerUi.InstallStage.None })
        verify(rowPart(view, "chat_ui", "pmui.rowUninstall").visible, "still installed")
        backend.setRow("chat_ui", { installStage: PackageManagerUi.InstallStage.Uninstalling })
        backend.setRow("chat_ui", { installStage: PackageManagerUi.InstallStage.None, installedVersion: "",
                                    installed: false, canUninstall: false,
                                    installStatus: PackageManagerUi.NotInstalled,
                                    rowAction: PackageManagerUi.Install })
        verify(!rowPart(view, "chat_ui", "pmui.rowUninstall").visible, "gone")
        compare(rowPart(view, "chat_ui", "pmui.ActionPill").contentItem.text, "Install")
    }

    // A card's ⋯, open since before, offers no second uninstall once one is
    // approved; it does again if that's called off or fails.
    function test_a_cards_menu_offers_no_second_uninstall() {
        const view = makeView(390)
        const card = cardFor(view, "chat_ui")
        mouseClick(card.menuButtonItem)
        tryCompare(card.menu, "opened", true)
        // Until laid out, the menu's items sit on top of each other.
        waitForRendering(testCase)
        const uninstall = findChild(card.menu, "pmui.cardMenu.uninstall")
        verify(uninstall.visible)
        for (const [stage, word] of removalStages) {
            backend.setRow("chat_ui", { installStage: stage })
            verify(!uninstall.visible, word)
            compare(card.cardAction.contentItem.text, word)
            verify(!card.cardAction.runnable, word)
        }
        backend.setRow("chat_ui", { installStage: PackageManagerUi.InstallStage.None })
        verify(uninstall.visible, "still installed")
    }

    // ── What the backend says, on the page ──

    // Every section has its rows' name for it, and every cell what its row says.
    function test_the_table_says_what_the_rows_say() {
        backend.all = Rows.catalogue().concat([
            Rows.installed("notes_ui", Rows.offline({ displayName: "Notes", packageType: "app", version: "2.0.0", sizeBytes: "1024",
                                                      releaseDate: "2026-10-09T10:00:00Z" }))])
        backend.refilter()
        const view = makeView(1600)
        const list = find(view, "pmui.packageList")
        compare(list.sectionLabels[Rows.repo], "Logos Modules")
        compare(list.sectionLabels["local"], "Offline catalogue")
        const row = rowPart(view, "notes_ui", "pmui.versionCell").parent.parent
        const texts = textsIn(row.parent)
        for (const said of ["Notes", "app", "2.0.0", "1.0 KB", new Date("2026-10-09T10:00:00Z").toLocaleDateString(Qt.locale(), Locale.ShortFormat)])
            verify(texts.includes(said), said + " in " + texts)
        verify(textsIn(list).includes("Offline catalogue"), "the section's title")
        verify(rowPart(view, "notes_ui", "pmui.rowUninstall").visible)
    }

    // Where a package is from has an icon: the backend says one source, and none for what it does not know.
    function test_the_source_column() {
        const view = makeView(1600)
        verify(rowPart(view, "waku_module", "pmui.sourceIcon").visible)
        backend.setRow("waku_module", { downloadSource: PackageManagerUi.NoSource })
        verify(!rowPart(view, "waku_module", "pmui.sourceIcon").visible)
    }

    // A column is sortable where the backend sorts by it, under its own name for it.
    function test_sorting_by_what_the_backend_sorts_by() {
        const view = makeView(1600)
        const list = find(view, "pmui.packageList")
        compare(list.columns.filter(c => c.sortable).map(c => c.role), ["displayName", "sizeBytes"])
        list.sortRequested("sizeBytes", Qt.DescendingOrder)
        compare(backend.sortRole, "size")
        compare(backend.shown[0].name, "wallet_ui")
        compare(list.sortRole, "sizeBytes")
        compare(list.sortOrder, Qt.DescendingOrder)
        list.sortRequested("displayName", Qt.AscendingOrder)
        compare(backend.shown[0].name, "accounts_module")
        compare(list.sortRole, "displayName")
    }

    // The backend also says by an event that it answered, with less in it: that is not what the details show.
    function test_the_details_are_the_answer() {
        const view = makeView(1280)
        openDetails(view, "waku_module")
        const shown = find(view, "pmui.DetailsPanel").details
        backend.packageDetailsLoaded({ name: "waku_module", displayName: "Waku" })
        compare(find(view, "pmui.DetailsPanel").details, shown)
        compare(shown.repositoryLabel, "Logos Modules")
        compare(shown.dependencies, ["storage_module >=0.3.0"])
    }

    // Closed before the answer came, they stay closed.
    function test_an_answer_after_closing_opens_nothing() {
        const view = makeView(1280)
        const store = find(view, "pmui.BackendStore")
        backend.held = []
        verify(store.showDetailsForName("waku_module"))
        store.clearSelectedDetails()
        backend.held.forEach(now => now())
        verify(!view.detailOpen)
        verify(!find(view, "pmui.detailsPanel").panelOpen)
    }

    // Uninstalled, and in no catalogue: its details close with it.
    function test_the_details_of_a_package_that_is_gone_close() {
        const view = makeView(1280)
        openDetails(view, "waku_module")
        // A search that leaves it out does not take it away.
        backend.setFilter({ searchText: "wallet" })
        compare(find(view, "pmui.DetailsPanel").details.name, "waku_module")
        backend.all = backend.all.filter(r => r.name !== "waku_module")
        backend.setFilter({ searchText: "" })
        verify(!view.detailOpen)
        tryVerify(() => !find(view, "pmui.messageNotice").shown)
    }

    // A refusal is said, with what was refused.
    function test_a_refusal_is_said() {
        const view = makeView(1280)
        backend.refusal = { code: "not-connected", message: "no intents_module route" }
        mouseClick(rowPart(view, "chat_module", "pmui.ActionPill"))
        const notice = find(view, "pmui.messageNotice")
        verify(notice.shown)
        compare(notice.message, "chat_module: no intents_module route")
        store_dismiss(view)
        backend.requestSettled({ handle: "h", package: "chat_module", version: "0.4.2", kind: 0, resolution: "denied",
                                 approved: false, error: "" })
        compare(notice.message, "chat_module: not approved")
    }
    function store_dismiss(view) { find(view, "pmui.BackendStore").dismissMessage() }

    // While Basecamp has a request about it, a package's row offers nothing else.
    function test_a_row_with_a_request_waits_for_basecamp() {
        const view = makeView(1280)
        backend.setRow("waku_module", { requestState: 1 })
        const pill = rowPart(view, "waku_module", "pmui.ActionPill")
        compare(pill.contentItem.text, "Waiting for Basecamp")
        verify(!rowPart(view, "waku_module", "pmui.rowUninstall").visible)
        backend.setRow("waku_module", { requestState: 0 })
        verify(rowPart(view, "waku_module", "pmui.rowUninstall").visible)
    }

    // ── Loading ──

    // A first load that failed knows nothing: not "no repositories".
    function test_a_first_load_that_failed_says_so_and_retries() {
        const view = makeView(1280)
        backend.repositoriesTotal = 0
        backend.all = []
        backend.refilter()
        backend.loaded = false
        backend.loadError = "the catalog"
        const failed = find(view, "pmui.loadErrorView")
        verify(failed.visible)
        compare(failed.message, "Couldn't read the catalog.")
        compare(find(view, "pmui.noRepositoriesView").visible, false)
        mouseClick(find(view, "pmui.loadErrorView.retry"))
        compare(backend.called("refresh").length, 1)
        backend.loaded = true
        backend.loadError = ""
        compare(failed.visible, false)
        verify(find(view, "pmui.noRepositoriesView").visible)
    }

    // Nothing anywhere: said once the list is read, and not of a search that finds nothing.
    function test_no_packages_at_all() {
        backend.repositoriesTotal = 0
        const view = makeView(1280)
        const none = find(view, "pmui.noRepositoriesView")
        const list = find(view, "pmui.packageList")
        backend.setFilter({ searchText: "nothing has this name" })
        verify(!none.visible)
        verify(list.visible)
        backend.all = []
        backend.setFilter({ searchText: "" })
        verify(none.visible)
        verify(!list.visible)
        backend.loaded = false
        verify(!none.visible, "not read yet")
    }

    // A reload that failed keeps the list, and says so.
    function test_a_reload_that_failed_keeps_the_list_and_says_so() {
        const view = makeView(1280)
        const notice = find(view, "pmui.messageNotice")
        backend.loaded = false
        backend.loadFailed({ error: "the catalog" })
        compare(notice.shown, false, "a first load's failure is the page's to say")
        backend.loaded = true
        backend.loadFailed({ error: "the catalog" })
        tryVerify(() => notice.shown)
        compare(notice.message,
                "Couldn't reload the packages: couldn't read the catalog. The list is the one from before.")
        verify(find(view, "pmui.packageList").visible)
    }

    // ── A dev build ──

    // logos-basecamp#328: published packages are portable, so a dev build
    // lists them all as unavailable. It says it's the build, not the package.
    function makeDevBuild() {
        backend.hostVariant = "linux-aarch64-dev"
        backend.all = backend.all.map(r => Rows.pkg(r.name, {
            category: r.category, rowAction: PackageManagerUi.NotAvailable,
            notAvailableReason: PackageManagerUi.NotAvailableReason.BuildFlavorMismatch
        }))
        backend.refilter()
    }

    function test_a_dev_build_says_so_above_the_list() {
        makeDevBuild()
        const view = makeView(1280)
        const notice = find(view, "pmui.devBuildNotice")
        verify(notice.visible)
        verify(notice.message.indexOf("#portable-builds") >= 0, notice.message)
        mouseClick(notice.closeButtonItem)
        verify(!notice.visible, "dismissed")
    }

    function test_a_dev_build_fits_data() {
        return [360, 390, 700, 1280].map(w => ({ tag: String(w), width: w }))
    }
    function test_a_dev_build_fits(data) {
        makeDevBuild()
        backend.setFilter({ showUnavailable: true })
        const view = makeView(data.width)
        const notice = find(view, "pmui.devBuildNotice")
        verify(notice.visible)
        verify(notice.messageItem.contentWidth <= notice.messageItem.width + 0.5,
               "the link wraps: " + notice.messageItem.contentWidth + " > " + notice.messageItem.width)
        const over = FitChecks.overflow(view)
        compare(over.map(item => FitChecks.describe(item, view)).join("; "), "", "past the sides")
    }

    function test_a_portable_build_has_no_dev_build_notice() {
        const view = makeView(1280)
        verify(!find(view, "pmui.devBuildNotice").visible)
    }

    function test_a_dev_build_with_nothing_shown_names_the_build() {
        makeDevBuild()
        const view = makeView(1280)
        const empty = find(view, "pmui.nothingForThisHostView")
        verify(empty.visible)
        compare(empty.words.title, "Nothing installable on a dev build")
    }

    function test_a_dev_builds_packages_need_a_portable_build_data() {
        return [{ tag: "table", width: 1280 }, { tag: "phone", width: 390 }]
    }
    function test_a_dev_builds_packages_need_a_portable_build(data) {
        makeDevBuild()
        backend.setFilter({ showUnavailable: true })
        const view = makeView(data.width)
        const pill = find(view, "pmui.ActionPill")
        compare(pill.helpText, "Needs a portable build of Basecamp.")
        openDetails(view, "waku_module")
        if (data.tag === "phone")
            compare(find(view, "pmui.DetailsPanel.action").helpText, "Needs a portable build of Basecamp.")
    }
}
