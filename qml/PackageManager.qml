import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls
import Logos.Layouts
import Logos.View 1.0


import "Availability.js" as Availability
import "Downloads.js" as Downloads

Rectangle {

    id: root


    BackendStore {
        id: store
    }

    color: Theme.palette.background

    // A package's details are open, beside the list or, on a phone, the page.
    readonly property bool detailOpen: !!store.selectedPackageDetails
                                       && !!store.selectedPackageDetails.name

    // Shown, or hidden behind another section or app. Left, it starts afresh
    // next time: the details closed and the search empty.
    readonly property bool shown: Host.active && Window.visibility !== Window.Hidden
    onShownChanged: {
        if (shown) return
        detailsPanel.panelOpen = false
        header.searchItem.text = ""
        header.closeSearch()
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Theme.pageMargin(root.width)
        spacing: Theme.spacing.xlarge

        // ─── Page header: title, subtitle and the search, a 🔍 on a phone ───
        LogosPageHeader {
            id: header
            objectName: "pmui.header"
            // On a phone the details are the page, under this header: a ‹
            // before the title closes them.
            canGoBack: detailsPanel.showingPanel
            onBackRequested: detailsPanel.panelOpen = false
            Layout.fillWidth: true
            title: qsTr("Package Manager")
            subtitle: qsTr("Manage your plugins and packages.")
            // On a phone, as Alisher's design has it: what the page lists,
            // and what its details go back to.
            shortTitle: qsTr("Packages")
            subtitleOnPhone: false
            // Nothing to search over the details on a phone.
            searchEnabled: !detailsPanel.showingPanel
            searchPlaceholder: qsTr("Search packages…")
            searchShortcutHint: searchShortcut.nativeText
            searchWidth: 605
            onSearchTextChanged: {
                if (searchText !== store.searchText)
                    store.setSearchText(searchText)
            }
        }

        Shortcut {
            id: searchShortcut
            sequence: "Ctrl+K"
            context: Qt.WindowShortcut
            onActivated: header.openSearch()
        }

        // ─── Download notice ── why downloads may not work right now. Logos
        // Storage being down while GitHub covers for it is said here: this is
        // where each download's source is shown.
        LogosNotice {
            id: downloadNotice
            objectName: "pmui.downloadNotice"
            readonly property var notice: Downloads.downloadNotice(
                store.online, store.downloadSource, store.storageState, true)
            Layout.fillWidth: true
            shown: notice !== null
            severity: !notice ? LogosNotice.Info
                    : notice.severity === "error" ? LogosNotice.Error
                    : notice.severity === "warning" ? LogosNotice.Warning
                    : LogosNotice.Info
            title: notice ? notice.title : ""
            message: notice ? notice.message : ""
        }

        // ─── Catalog notice ── the catalog's names and icons come from the locator this backend's
        // configuration gives, read once per reload. Not ready yet, or refused (an unlisted host,
        // say), is said as the provider said it.
        LogosNotice {
            objectName: "pmui.catalogNotice"
            Layout.fillWidth: true
            shown: store.catalogState === 2 || store.catalogState === 3
            severity: store.catalogState === 3 ? LogosNotice.Warning : LogosNotice.Info
            title: store.catalogState === 2 ? qsTr("Catalog not available yet")
                                             : qsTr("Couldn't read the catalog")
            message: store.catalogState === 3 ? store.catalogError : ""
        }

        // ─── Requests notice ── installing asks you in Basecamp first; with no way to ask, nothing
        // is installed or removed from here.
        LogosNotice {
            objectName: "pmui.requestsNotice"
            Layout.fillWidth: true
            shown: !!store.backend && store.backend.loaded === true && !store.requestsAvailable
            severity: LogosNotice.Info
            title: qsTr("Installing is not available")
            message: qsTr("Basecamp's approvals are not connected to this view.")
        }

        // ─── Dev-build notice ── published packages are portable, so a dev
        // build lists them all as unavailable; this says why, once.
        LogosNotice {
            id: devBuildNotice
            objectName: "pmui.devBuildNotice"
            readonly property var notice: Availability.devBuildNotice(store.hostVariant)
            Layout.fillWidth: true
            closable: true
            shown: notice !== null
            severity: LogosNotice.Info
            title: notice ? notice.title : ""
            message: notice ? notice.message : ""
        }

        // ─── Failure notice ── the only place a refused or unanswered
        // confirmation becomes visible; without it those outcomes look exactly
        // like nothing having happened.
        LogosNotice {
            id: messageNotice
            objectName: "pmui.messageNotice"
            Layout.fillWidth: true
            severity: LogosNotice.Error
            message: store.lastMessage
            closable: true
            shown: false
            onDismissed: store.dismissMessage()
        }

        Connections {
            target: store
            function onLastMessageChanged() {
                messageNotice.shown = store.lastMessage.length > 0
            }
        }

        // ─── Body: the categories and types beside the packages while the
        // list keeps its width; otherwise pickers in its toolbar — filters
        // are not navigation, as Alisher's RESPONSIVE.md §3.6 has it ───
        LogosSidebarLayout {
            id: body
            objectName: "pmui.body"
            Layout.fillWidth: true
            Layout.fillHeight: true

            side: CategorySidebar {
                categories: store.categories
                currentIndex: store.selectedCategoryIndex
                types: store.availableTypes
                currentTypeIndex: store.selectedTypeIndex
                onCategorySelected: function(i) { store.selectCategory(i) }
                onTypeSelected: function(i) { store.selectType(i) }
            }

            // A package's details, a card as before: beside the list, which
            // drops the columns they show, closed by the card's ✕; or on a
            // phone the page, under the side panel's "‹ Packages", the one way
            // back, as in Settings.
            LogosSidePanel {
                id: detailsPanel
                objectName: "pmui.detailsPanel"
                anchors.fill: parent
                spacing: Theme.spacing.medium
                divider: false
                // The way back is the page header's: no bar of its own.
                backInHost: true
                onPanelOpenChanged: if (!panelOpen) store.clearSelectedDetails()

                panel: DetailsPanel {
                    showHeader: !detailsPanel.showingPanel
                    details: store.selectedPackageDetails
                    row: store.selectedRow
                    hostVariant: store.hostVariant
                    // A table row carries its version, action and Uninstall;
                    // a card, or no list beside, leaves them to the details.
                    showActions: !detailsPanel.beside || packageList.showingCards
                    onCloseRequested: detailsPanel.panelOpen = false
                    onActionRequested: function(action) { store.runSelectedAction(action) }
                    onVersionPicked: function(versionIndex) { store.setSelectedVersion(versionIndex) }
                    onUninstallRequested: store.uninstallSelected()
                }

                // Right container — wraps the package table's own header (bulk
                // actions + release picker), the install-state tabs, the table
                // itself, and the paginator.
                content: Rectangle {
                    color: Theme.palette.surfaceRaised
                    radius: Theme.spacing.radiusXlarge
                    clip: true

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.topMargin: Theme.spacing.medium
                        anchors.bottomMargin: Theme.spacing.medium
                        spacing: Theme.spacing.medium

                        TableHeader {
                            id: tableHeader
                            Layout.fillWidth: true
                            Layout.leftMargin: Theme.spacing.medium
                            Layout.rightMargin: Theme.spacing.medium
                            Layout.minimumWidth: 0

                            isLoading: store.isLoading
                            // Bulk action surface (Run Actions button + the
                            // post-confirm popup) is intentionally hidden —
                            // per-row ActionPill is the single way to act.
                            // Backend still publishes runnableActionCount /
                            // actionSummary / actionPlanItems for any
                            // future re-introduction, but no QML reads them
                            // today. See the RunActionsConfirm comment block
                            // at the bottom for the rest of the rationale.
                            runnableActionCount: 0
                            actionSummary: ({})
                            stateIndex: store.installStateFilter
                            showUnavailable: store.showUnavailable
                            onShowUnavailableRequested: function(show) { store.setShowUnavailable(show) }
                            showFilterPickers: !body.sideShown
                            categories: store.categories
                            categoryIndex: store.selectedCategoryIndex
                            types: store.availableTypes
                            typeIndex: store.selectedTypeIndex
                            onCategorySelected: function(i) { store.selectCategory(i) }
                            onTypeSelected: function(i) { store.selectType(i) }
                            onReloadClicked: store.refreshCatalog()
                            onStateRequested: function(state) { store.setInstallStateFilter(state) }
                            onRepositoriesClicked: store.navigateToRepositories()
                        }

                        // The first read failed: nothing is known, not "none".
                        LogosStateView {
                            objectName: "pmui.loadErrorView"
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            visible: store.loadFailed
                            title: qsTr("Couldn't load the packages")
                            message: store.loadFailed ? qsTr("Couldn't read %1.").arg(store.loadError) : ""
                            rightActions: [
                                LogosButton {
                                    objectName: "pmui.loadErrorView.retry"
                                    text: qsTr("Try again")
                                    onClicked: store.refreshCatalog()
                                }
                            ]
                        }

                        // Empty state — only when no repositories are configured
                        // AND there are no local-only installed packages to fall
                        // back on. Any local rows keep the list rendered.
                        Item {
                            objectName: "pmui.noRepositoriesView"
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            visible: store.repositoryCount === 0
                                     && store.totalCount === 0
                                     && !store.isLoading
                                     && !store.loadFailed

                            ColumnLayout {
                                anchors.centerIn: parent
                                spacing: Theme.spacing.medium
                                width: Math.min(parent.width * 0.6, 420)

                                LogosText {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: qsTr("No repositories configured")
                                    font.pixelSize: Theme.typography.subtitleText
                                    font.weight: Theme.typography.weightMedium
                                    color: Theme.palette.text
                                    horizontalAlignment: Text.AlignHCenter
                                }

                                LogosText {
                                    Layout.alignment: Qt.AlignHCenter
                                    Layout.fillWidth: true
                                    text: qsTr("Add a package repository to browse and install plugins and modules.")
                                    font.pixelSize: Theme.typography.primaryText
                                    color: Theme.palette.textSecondary
                                    horizontalAlignment: Text.AlignHCenter
                                    wrapMode: Text.WordWrap
                                }

                                LogosButton {
                                    Layout.alignment: Qt.AlignHCenter
                                    Layout.topMargin: Theme.spacing.small
                                    text: qsTr("Manage Repositories")
                                    onClicked: store.navigateToRepositories()
                                }
                            }
                        }

                        Item {
                            id: nothingForThisHost
                            objectName: "pmui.nothingForThisHostView"
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            visible: store.repositoryCount > 0
                                     && store.availableHereCount === 0
                                     && !store.showUnavailable
                                     && !store.isLoading
                            readonly property var words: Availability.nothingForThisPlatform(
                                store.hostVariant.startsWith("unknown") ? "" : store.hostVariant)

                            ColumnLayout {
                                anchors.centerIn: parent
                                spacing: Theme.spacing.medium
                                width: Math.min(parent.width * 0.6, 460)

                                LogosText {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: nothingForThisHost.words.title
                                    font.pixelSize: Theme.typography.subtitleText
                                    font.weight: Theme.typography.weightMedium
                                    color: Theme.palette.text
                                    horizontalAlignment: Text.AlignHCenter
                                }

                                LogosText {
                                    Layout.alignment: Qt.AlignHCenter
                                    Layout.fillWidth: true
                                    text: nothingForThisHost.words.subtitle
                                    font.pixelSize: Theme.typography.primaryText
                                    color: Theme.palette.textSecondary
                                    horizontalAlignment: Text.AlignHCenter
                                    wrapMode: Text.WordWrap
                                }

                                // No call to action: the toolbar filter is the one
                                // way to ask for the hidden rows, and it stays on
                                // screen here — TableHeader is outside this view.
                            }
                        }

                        PackageList {
                            id: packageList
                            objectName: "pmui.packageList"
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            visible: !nothingForThisHost.visible
                                     && (store.repositoryCount > 0
                                         || store.totalCount > 0
                                         || store.isLoading)

                            packagesModel: store.packagesModel
                            repositoryLabels: store.repositoryLabels
                            hostVariant: store.hostVariant
                            sortRole: store.sortRole
                            sortOrder: store.sortOrder
                            onDetailsRequested: function(i) { store.requestDetails(i) }
                            onSelectionToggled: function(i, checked) { store.toggleSelection(i, checked) }
                            // Per-row Uninstall (trash icon in the trailing cell).
                            // Reload is unsurfaced for now — the backend slot is a
                            // TODO stub; wire a UI affordance back in when the
                            // logoscore load/unload path lands.
                            onUninstallRequested: function(i) { store.uninstallPackage(i) }
                            // Per-row primary action (ActionPill click).
                            // Single (index, action) call instead of one
                            // signal per action type — store.runRowAction
                            // switches to the matching backend slot.
                            onActionRequested: function(i, action) { store.runRowAction(i, action) }
                            onVersionChanged: function(i, vi) { store.setRowVersion(i, vi) }
                            onSortRequested: function(role, order) {
                                store.setSortRole(role)
                                store.setSortOrder(order)
                            }
                        }

                        LogosPaginator {
                            id: paginator
                            Layout.fillWidth: true
                            Layout.leftMargin: Theme.spacing.medium
                            Layout.rightMargin: Theme.spacing.medium
                            visible: store.totalCount > 0
                            pageInfoText: qsTr("Select a package to view details.")
                            totalCount: store.totalCount
                            pageSize: store.pageSize
                            currentPage: store.currentPage
                            pageSizeOptions: [10, 20, 50, 100]

                            onPageRequested:     function(page) { store.setCurrentPage(page) }
                            onPageSizeRequested: function(size) { store.setPageSize(size) }
                        }
                    }
                }
            }
        }
    }

    // A package picked in the list opens its details; closing them, by ✕, ‹,
    // Esc or Back, clears the pick.
    Connections {
        target: store
        function onSelectedPackageDetailsChanged() {
            if (root.detailOpen)
                detailsPanel.panelOpen = true
        }
    }

    Rectangle {
        anchors.fill: parent
        color: Theme.colors.getColor(Theme.palette.background, 0.65)
        visible: store.isLoading
        z: 1

        MouseArea { anchors.fill: parent }

        LogosSpinner {
            anchors.centerIn: parent
            implicitWidth: 36
            implicitHeight: 36
            running: parent.visible
        }
    }

    // ── Run Actions confirm popup ────────────── (currently unwired)
    //
    // The bulk-action surface (checkbox column + "Run Actions (N)"
    // header button + this confirm popup) is disabled. Per-row
    // ActionPill is the single way to act on a package right now.
    // The plan's summary (actionSummary, actionPlanItems) is still
    // published, but runSelectedActions is a stub: bulk needs one host
    // confirmation for the whole batch before it can come back.
    //
    // RunActionsConfirm {
    //     id: runActionsConfirm
    //     onConfirmed: store.runSelectedActions()
    // }

    // Provider side of `packages.show` / `packages.install`, which intents_module
    // delivers to the backend. The waiter lives in Panels — this is just the
    // doorway.
    PackageRevealRequest {
        id: revealRequest
        store: store
        header: header
    }

    Connections {
        target: store.backend
        ignoreUnknownSignals: true
        function onRevealRequested(ev) {
            if (ev) revealRequest.begin(ev.dispatch || "", ev.name || "")
        }
    }
}
