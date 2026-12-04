import QtQuick

import Logos.PackageManagerUi 1.0

// Backend adapter for the Package Manager UI.
QtObject {
    id: store

    objectName: "pmui.BackendStore"

    // ─── Properties: inputs (overridable for tests) ───
    property string moduleName: "package_manager_ui"
    property var backend: logos.module(moduleName)
    // prefetch=true: the replica caches all roles for the page before it
    // reports populated, so rows never render empty
    property var packagesModel: logos.model(moduleName, "packages", true)
    readonly property var packageRoleIds: {
        var out = ({})
        var src = backend ? backend.packageRoleIds : null
        if (src) for (var k in src) out[k] = src[k]
        return out
    }

    // ─── Properties: reactive state (bind from views) ───
    readonly property bool isInstalling: backend ? backend.isInstalling : false
    readonly property bool isLoading: backend ? backend.isLoading : false
    // The catalog's first read failed: nothing is known, not "no
    // repositories". A reload that fails keeps the list and says so in
    // lastMessage.
    readonly property bool loadFailed: !!backend && backend.loaded !== true
                                       && !!backend.loadError && !isLoading
    readonly property string loadError: backend ? (backend.loadError || "") : ""
    readonly property bool online: backend ? backend.online !== false : true
    readonly property string downloadSource: backend ? (backend.downloadSource || "") : ""
    readonly property string storageState: backend ? (backend.storageState || "") : ""
    // Bulk "Run Actions" surface. Replaces the old has*Selection
    // booleans: the header reads the count for its label and the
    // confirm-summary popup reads the map for its per-action breakdown.
    readonly property int runnableActionCount: backend ? backend.runnableActionCount : 0
    readonly property var actionSummary: backend ? backend.actionSummary : ({})
    // Per-row breakdown matching actionSummary's category counts.
    // [{ name, displayName, action, repository, fromVersion, toVersion }, ...]
    // Consumed by the Run Actions confirm popup to render "name: vA → vB"
    // lines under each action header.
    readonly property var actionPlanItems: backend ? backend.actionPlanItems : []
    readonly property list<string> categories: backend ? backend.categories : []
    readonly property int selectedCategoryIndex: backend ? backend.selectedCategoryIndex : 0

    // Filter / sort / pagination state
    readonly property string searchText: backend ? backend.searchText : ""
    readonly property int installStateFilter: backend ? backend.installStateFilter : 0
    readonly property bool showUnavailable: backend ? backend.showUnavailable : false
    readonly property int pageSize: backend ? backend.pageSize : 20
    readonly property int currentPage: backend ? backend.currentPage : 1
    readonly property int totalCount: backend ? backend.totalCount : 0
    readonly property int availableHereCount: backend ? backend.availableHereCount : 0
    readonly property string hostVariant: backend ? backend.hostVariant : ""
    readonly property int repositoryCount: backend ? backend.repositoryCount : 0
    readonly property var repositoryLabels: backend ? backend.repositoryLabels : ({})
    readonly property var repositoryIndexSources: backend ? backend.repositoryIndexSources : ({})
    readonly property string sortRole: backend ? backend.sortRole : ""
    readonly property int sortOrder: backend ? backend.sortOrder : Qt.AscendingOrder

    readonly property list<string> availableTypes: backend ? backend.availableTypes : ["All"]
    readonly property int selectedTypeIndex: backend ? backend.selectedTypeIndex : 0

    readonly property alias selectedPackageDetails: d.selectedPackageDetails
    // The open package's row in the list as it is now (its action, progress
    // and picked version follow the model), or null while it isn't on this
    // page. runSelectedAction and the like act on it.
    readonly property var selectedRow: d.openRow ? d.openRow.model : null

    // Last user-facing failure, "" when there is nothing to show. Every backend
    // failure channel lands here — without this the confirm flow fails silently,
    // since a refused or unanswered intent has no other visible outcome.
    readonly property alias lastMessage: d.lastMessage
    function dismissMessage() { d.lastMessage = "" }

    property QtObject d: QtObject {
        id: d

        property var selectedPackageDetails: ({})
        // The watch on the open package's row (rowWatches).
        property QtObject openRow: null
        property string lastMessage: ""

        // Read the fields the confirm payloads need out of the paging proxy.
        // Returns null when the row is gone — a refresh can land between render
        // and click.
        function row(i) {
            if (!store.packagesModel || !store.packageRoleIds) return null
            var idx = store.packagesModel.index(i, 0)
            if (!idx.valid) return null
            var roles = store.packageRoleIds
            return {
                name:          store.packagesModel.data(idx, roles.name) || "",
                moduleName:    store.packagesModel.data(idx, roles.moduleName) || "",
                version:       store.packagesModel.data(idx, roles.version) || "",
                repositoryUrl: store.packagesModel.data(idx, roles.repositoryUrl) || ""
            }
        }

        // Row index for `name` on the current page, or -1. Private: a row
        // index is a paging-proxy detail, and views that traffic in them end
        // up reimplementing this scan against a model that moves under them.
        function rowIndexForName(name) {
            if (!store.packagesModel || !name) return -1
            var nameRole = store.packageRoleIds ? store.packageRoleIds.name : undefined
            if (nameRole === undefined) return -1

            for (var i = 0; i < store.packagesModel.rowCount(); ++i) {
                var idx = store.packagesModel.index(i, 0)
                if (store.packagesModel.data(idx, nameRole) === name) return i
            }
            return -1
        }

        function track(watch) {
            if (watch.open) d.openRow = watch
            else if (d.openRow === watch) d.openRow = null
        }

        // Reads the open details again once their row's install state or
        // picked version has moved. From change handlers, not a binding on the
        // details: a backend that answers at once would change them mid-binding.
        function refresh(watch) {
            var shown = d.selectedPackageDetails
            if (watch.open && (watch.installStatus !== (shown.installStatus | 0)
                               || watch.versionIndex !== (shown.selectedVersionIndex | 0)))
                store.requestDetails(watch.index)
        }

        // While a package's details are open, a watch per row on the page
        // looks for its row by name and repository, not by place: a refresh,
        // a sort or a filter moves rows under an index.
        property Instantiator rowWatches: Instantiator {
            model: d.selectedPackageDetails.name ? store.packagesModel : null
            delegate: QtObject {
                id: watch
                required property var model
                required property int index
                readonly property bool open: model.name === d.selectedPackageDetails.name
                    && (model.repositoryUrl || "") === (d.selectedPackageDetails.repositoryUrl || "")
                readonly property int installStatus: model.installStatus | 0
                readonly property int versionIndex: model.selectedVersionIndex | 0
                onOpenChanged: d.track(watch)
                onInstallStatusChanged: d.refresh(watch)
                onVersionIndexChanged: d.refresh(watch)
                Component.onCompleted: {
                    d.track(watch)
                    d.refresh(watch)
                }
                Component.onDestruction: if (d.openRow === watch) d.openRow = null
            }
        }

        // The backend asks the host, through intents_module, and runs what it
        // approves.
        function confirmInstall(r) {
            if (store.backend && r.name)
                store.backend.confirmInstall(r.name, r.version, r.repositoryUrl)
        }

        function confirmUpgrade(r, mode) {
            if (store.backend && r.moduleName)
                store.backend.confirmUpgrade(r.moduleName, r.version, mode, r.repositoryUrl)
        }

        function confirmUninstall(r) {
            if (store.backend && r.moduleName)
                store.backend.confirmUninstall(r.moduleName)
        }

        function errorText(code) {
            switch (code) {
            case PackageManagerUi.NoPackagesSelected:
                return qsTr("No packages selected.")
            case PackageManagerUi.PackageManagerNotConnected:
                return qsTr("The package manager is not connected.")
            case PackageManagerUi.UninstallFailed:
                return qsTr("Uninstall failed.")
            case PackageManagerUi.PackageNotUninstallable:
                return qsTr("That package cannot be uninstalled.")
            case PackageManagerUi.LocalPackageInvalid:
                return qsTr("That file is not a valid .lgx package.")
            default:
                return ""
            }
        }

        property Connections conn: Connections {
            target: store.backend
            ignoreUnknownSignals: true

            function onPackageDetailsLoaded(details) {
                d.selectedPackageDetails = details || ({})
            }

            function onInstallationProgressUpdated(progressType, packageName,
                                                   completed, total, success, error) {
                if (success || !error) return
                d.lastMessage = packageName.length > 0
                                ? qsTr("%1: %2").arg(packageName).arg(error)
                                : error
            }
            function onErrorOccurred(code) {
                var text = d.errorText(code)
                if (text.length > 0) d.lastMessage = text
            }
            // A first load's failure is the page's to say.
            function onLoadFailed(error) {
                if (store.backend.loaded === true)
                    d.lastMessage = qsTr("Couldn't reload the packages: couldn't read %1. The list is the one from before.").arg(error)
            }
        }
    }

    // ─── Methods: intents called by views ───
    function refreshCatalog() { if (backend) backend.refreshCatalog() }
    function installLocalPackage(url) { if (backend) backend.installLocalPackage(url) }
    // Unwired — the bulk surface is off, and the backend slot is a stub.
    function runSelectedActions() { if (backend) backend.runSelectedActions() }
    function selectCategory(i) { if (backend) backend.pushSelectedCategoryIndex(i) }
    function selectType(i) { if (backend) backend.pushSelectedTypeIndex(i) }
    function toggleSelection(i, checked) { if (backend) backend.togglePackage(i, checked) }
    // Asked for by name and repository, read from the row as the view has it
    // now: by the time the backend gets a row index, a search may have moved it.
    function requestDetails(i) {
        var r = d.row(i)
        if (backend && r && r.name) backend.requestPackageDetailsFor(r.name, r.repositoryUrl)
    }

    function clearFilters() {
        if (!backend) return
        if (selectedCategoryIndex !== 0) selectCategory(0)   // 0 = "All"
        if (selectedTypeIndex !== 0)     selectType(0)
        if (installStateFilter !== 0)    setInstallStateFilter(0)
        if (!showUnavailable)            setShowUnavailable(true)
    }


    function showDetailsForName(name) {
        var i = d.rowIndexForName(name)
        if (i < 0) return false
        requestDetails(i)
        return true
    }

    function clearSelectedDetails() { d.selectedPackageDetails = ({}) }

    function reloadPackage(i) { if (backend) backend.reloadPackage(i) }

    // ─── Per-row actions ───
    //
    // Each names the row's package to the backend, which asks Basecamp
    // (basecamp.packages.confirm_*) and does only what it approves. Basecamp
    // resolves the dependency changes itself rather than trusting ours.
    function installPackage(i)   { var r = d.row(i); if (r) d.confirmInstall(r) }
    function upgradePackage(i)   { var r = d.row(i); if (r) d.confirmUpgrade(r, 0) }
    function downgradePackage(i) { var r = d.row(i); if (r) d.confirmUpgrade(r, 1) }
    function reinstallPackage(i) { var r = d.row(i); if (r) d.confirmUpgrade(r, 2) }
    function uninstallPackage(i) { var r = d.row(i); if (r) d.confirmUninstall(r) }

    // Dispatch the per-row primary action emitted by ActionPill. Keeps
    // the QML side from having to switch on the enum: it just forwards
    // (index, action) here and we route to the matching backend slot.
    // Mirrors PackageActionPlan's projection on the bulk side.
    function runRowAction(i, action) {
        if (!backend) return
        switch (action) {
        case PackageManagerUi.Install:   installPackage(i);   break
        case PackageManagerUi.Retry:     installPackage(i);   break
        case PackageManagerUi.Upgrade:   upgradePackage(i);   break
        case PackageManagerUi.Downgrade: downgradePackage(i); break
        case PackageManagerUi.Reinstall: reinstallPackage(i); break
        // NoOp / NotAvailable — pill is non-clickable for these; this
        // is the safety net for stale events.
        default: break
        }
    }

    // The open package's actions, on its row wherever the list has it.
    function runSelectedAction(action) { if (d.openRow) runRowAction(d.openRow.index, action) }
    function setSelectedVersion(vi)    { if (d.openRow) setRowVersion(d.openRow.index, vi) }
    function uninstallSelected()       { if (d.openRow) uninstallPackage(d.openRow.index) }

    // Filter / sort / pagination intents — replica-side writers go
    // through QtRO's generated `push*` methods so the source-side
    // setter is invoked and the proxy resliсes the model.
    function setSearchText(text)         { if (backend) backend.pushSearchText(text) }
    function setInstallStateFilter(state){ if (backend) backend.pushInstallStateFilter(state) }
    function setShowUnavailable(show)    { if (backend) backend.pushShowUnavailable(show) }
    function setPageSize(n)              { if (backend) backend.pushPageSize(n) }
    function setCurrentPage(p)           { if (backend) backend.pushCurrentPage(p) }
    function setSortRole(role)           { if (backend) backend.pushSortRole(role) }
    function setSortOrder(order)         { if (backend) backend.pushSortOrder(order) }

    // Per-row version change. The open details follow their row's pick
    // (d.rowWatches).
    function setRowVersion(i, vi) { if (backend) backend.setRowVersion(i, vi) }

    // Ask the shell to show Settings → Repositories.
    function navigateToRepositories() { if (backend) backend.manageRepositories() }
}
