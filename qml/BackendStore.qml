import QtQuick

import Logos.View 1.0

import "Types.js" as PackageManagerUi

// Logos.View 1.0 adapter for `package_manager_ui_backend` (`qt-host.presentation.1`).
QtObject {
    id: store

    objectName: "pmui.BackendStore"

    // ─── Properties: inputs (overridable for tests) ───
    property var backend: Backend
    readonly property var packagesModel: backend ? backend.packages : null
    readonly property bool ready: backend ? backend.ready === true : false

    // ─── Properties: reactive view state (bound from get_view_state + view_state_changed_event) ───
    // Requests this backend raised whose outcome it does not know yet. Installing is the shell's:
    // the backend only asks (confirm_install / confirm_uninstall through intents_module).
    readonly property int waitingRequests: backend ? (backend.waitingRequests || 0) : 0
    // False with no intents_module route: nothing can be asked, so nothing is offered as done.
    readonly property bool requestsAvailable: backend ? backend.requestsAvailable === true : false
    // The UI catalog metadata at the configured locator: 0 not configured, 1 read, 2 not available
    // yet, 3 failed (catalogError as the provider gave it).
    readonly property int catalogState: backend ? (backend.catalogState || 0) : 0
    readonly property string catalogError: backend ? (backend.catalogError || "") : ""
    readonly property bool isLoading: backend ? !!backend.loading : false
    readonly property bool loaded: !!backend && backend.loaded === true
    readonly property bool loadFailed: !!backend && backend.loaded !== true
                                       && !!backend.loadError && !isLoading
    readonly property string loadError: backend ? (backend.loadError || "") : ""
    readonly property bool online: backend ? backend.online !== false : true
    readonly property string downloadSource: backend ? (backend.downloadSource || "") : ""
    readonly property string storageState: backend ? (backend.storageState || "") : ""
    readonly property var categories: backend && backend.categories ? backend.categories : ["All"]
    readonly property int selectedCategoryIndex: backend ? (backend.selectedCategoryIndex || 0) : 0

    // Filter / sort / pagination state
    readonly property string searchText: backend ? (backend.searchText || "") : ""
    readonly property int installStateFilter: backend ? (backend.installStateFilter || 0) : 0
    readonly property bool showUnavailable: backend ? !!backend.showUnavailable : false
    readonly property int pageSize: backend ? (backend.pageSize || 20) : 20
    readonly property int currentPage: backend ? (backend.currentPage || 1) : 1
    readonly property int totalCount: backend ? (backend.totalPackages || 0) : 0
    readonly property int availableHereCount: backend ? (backend.availableHere || 0) : 0
    readonly property string hostVariant: backend ? (backend.hostVariant || "") : ""
    readonly property int repositoryCount: backend ? (backend.repositoriesTotal || 0) : 0
    // The columns that the backend sorts by, and its names for them: by any other it sorts by name.
    readonly property var sortRoles: ({ displayName: "display_name", sizeBytes: "size" })
    readonly property string sortRole: Object.keys(sortRoles).find(c => backend && sortRoles[c] === backend.sortRole) || ""
    readonly property int sortOrder: backend ? (backend.sortOrder || Qt.AscendingOrder) : Qt.AscendingOrder

    readonly property var availableTypes: backend && backend.availableTypes ? backend.availableTypes : ["All"]
    readonly property int selectedTypeIndex: backend ? (backend.selectedTypeIndex || 0) : 0

    readonly property alias selectedPackageDetails: d.selectedPackageDetails
    readonly property var selectedRow: d.openRow ? d.openRow.model : null

    readonly property alias lastMessage: d.lastMessage
    function dismissMessage() { d.lastMessage = "" }

    property QtObject d: QtObject {
        id: d

        property var selectedPackageDetails: ({})
        // Which package's details are asked for: an answer about another, or after they were closed, is not shown.
        property string asked: ""
        property QtObject openRow: null
        property string lastMessage: ""

        function row(i) {
            if (!store.packagesModel || typeof store.packagesModel.get !== "function") return null
            var r = store.packagesModel.get(i)
            if (!r || !r.name) return null
            return {
                name:          r.name || "",
                moduleName:    r.moduleName || r.name || "",
                version:       r.version || "",
                repositoryUrl: r.repositoryUrl || ""
            }
        }

        function rowIndexForName(name) {
            if (!store.packagesModel || !name) return -1
            var count = store.packagesModel.count || 0
            for (var i = 0; i < count; ++i) {
                var r = store.packagesModel.get(i)
                if (r && r.name === name) return i
            }
            return -1
        }

        function track(watch) {
            if (watch.open) d.openRow = watch
            else if (d.openRow === watch) d.openRow = null
        }

        // What the details show, asked again whenever the list changes: installed or gone since, or at another version.
        property Connections modelChanges: Connections {
            target: store.packagesModel
            ignoreUnknownSignals: true
            function onRevisionChanged() {
                var shown = d.selectedPackageDetails
                if (shown.name) d.ask(shown.name, shown.repositoryUrl)
            }
        }

        function ask(name, repositoryUrl) {
            var about = name + " " + repositoryUrl
            d.asked = about
            d.watch(
                store.backend.getPackageDetails({ name: name, repositoryUrl: repositoryUrl }),
                function(res) {
                    if (d.asked !== about || !res || !res.row) return
                    d.selectedPackageDetails = Object.assign({}, res.row, {
                        dependencies: res.dependencies || [], availableVersions: res.availableVersions || []
                    })
                },
                function(err) {
                    if (d.asked !== about) return
                    // Uninstalled, and no catalogue has it: nothing is left to show.
                    if (d.selectedPackageDetails.name === name && err && err.code === "not-found") store.clearSelectedDetails()
                    else d.onCallError(name, err)
                }
            )
        }

        property Instantiator rowWatches: Instantiator {
            model: d.selectedPackageDetails.name ? store.packagesModel : null
            delegate: QtObject {
                id: watch
                required property var model
                required property int index
                readonly property bool open: model.name === d.selectedPackageDetails.name
                    && (model.repositoryUrl || "") === (d.selectedPackageDetails.repositoryUrl || "")
                onOpenChanged: d.track(watch)
                Component.onCompleted: d.track(watch)
                Component.onDestruction: if (d.openRow === watch) d.openRow = null
            }
        }

        function watch(call, onOk, onErr) {
            if (!call || typeof call.then !== "function") return
            call.then(
                function(res) { if (onOk) onOk(res) },
                function(err) { if (onErr) onErr(err) }
            )
        }

        function onCallError(pkgName, err) {
            if (!err) return
            var more = err.detail
            var moreText = more && typeof more === "object"
                ? (more.message || more.code || "")
                : (typeof more === "string" ? more : "")
            var msg = err.message || moreText || err.code || qsTr("Operation failed")
            d.lastMessage = pkgName && pkgName.length > 0
                ? qsTr("%1: %2").arg(pkgName).arg(msg)
                : msg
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

            function onReadyChanged() {
                if (store.backend && store.backend.ready === true
                        && store.backend.loaded !== true
                        && !store.backend.loading
                        && !store.backend.loadError) {
                    store.refreshCatalog()
                }
            }

            // A request settled: its outcome. The row's own state says "Waiting for Basecamp" until
            // then. An approval is carried out by the shell; the list follows what it installs.
            function onRequestSettled(ev) {
                if (!ev || ev.approved) return
                var pkg = ev.package || ""
                var what = ev.resolution === "denied" ? qsTr("not approved")
                         : ev.resolution === "cancelled" ? qsTr("cancelled")
                         : ev.resolution === "expired" ? qsTr("not answered in time")
                         : ev.resolution === "unknown" ? qsTr("outcome not known; the list shows what is installed")
                         : qsTr("failed")
                var text = ev.error ? qsTr("%1 (%2)").arg(what).arg(ev.error) : what
                d.lastMessage = pkg.length > 0 ? qsTr("%1: %2").arg(pkg).arg(text) : text
            }

            function onErrorOccurred(ev) {
                if (!ev) return
                var text = ev.message || d.errorText(ev.errorType | 0)
                if (text.length > 0) d.lastMessage = text
            }

            function onLoadFailed(ev) {
                if (store.backend && store.backend.loaded === true && ev && ev.error) {
                    d.lastMessage = qsTr("Couldn't reload the packages: couldn't read %1. The list is the one from before.").arg(ev.error)
                }
            }
        }
    }

    Component.onCompleted: {
        if (store.backend && store.backend.ready === true
                && store.backend.loaded !== true
                && !store.backend.loading
                && !store.backend.loadError) {
            store.refreshCatalog()
        }
    }

    // ─── Methods: RPC actions via `Logos.View 1.0` (`Backend.<method>(...).then(...)`) ───
    function refreshCatalog() {
        if (!backend) return
        d.watch(backend.refresh(), null, function(err) { d.onCallError("", err) })
    }

    // An install from an `lgx` address (never a file on this machine): asks the person, answers the
    // handle. No view offers it yet.
    function installFromAddress(name, storage, object, version) {
        if (!backend || !name || !storage || !object) return
        var req = { package: name, storage: storage, object: object }
        if (version) req.version = version
        d.watch(backend.requestInstallFromSource(req), null,
                function(err) { d.onCallError(name, err) })
    }

    function selectCategory(i) {
        if (!backend) return
        d.watch(backend.setCategory({ categoryIndex: i }))
    }

    function selectType(i) {
        if (!backend) return
        d.watch(backend.setFilter({ typeIndex: i }))
    }

    function toggleSelection(i, checked) {
        var r = d.row(i)
        if (!backend || !r) return
        d.watch(backend.togglePackage({ name: r.name, repositoryUrl: r.repositoryUrl, checked: !!checked }))
    }

    function requestDetails(i) {
        var r = d.row(i)
        if (!backend || !r || !r.name) return
        d.ask(r.name, r.repositoryUrl)
    }

    function clearFilters() {
        if (!backend) return
        d.watch(backend.setFilter({
            categoryIndex: 0,
            typeIndex: 0,
            installStateFilter: 0,
            showUnavailable: true
        }))
    }

    function showDetailsForName(name) {
        var i = d.rowIndexForName(name)
        if (i < 0) return false
        requestDetails(i)
        return true
    }

    function clearSelectedDetails() {
        d.asked = ""
        d.selectedPackageDetails = ({})
    }
    function reloadPackage(i) { refreshCatalog() }

    // ─── Per-row actions: requests to the person, answered with a handle ───
    function installPackage(i) {
        var r = d.row(i)
        if (!backend || !r) return
        d.watch(
            backend.requestInstall({ package: r.name, version: r.version, repositoryUrl: r.repositoryUrl }),
            null,
            function(err) { d.onCallError(r.name, err) }
        )
    }

    function uninstallPackage(i) {
        var r = d.row(i)
        if (!backend || !r) return
        d.watch(
            backend.requestUninstall({ package: r.name }),
            null,
            function(err) { d.onCallError(r.name, err) }
        )
    }

    function runRowAction(i, action) {
        if (!backend) return
        switch (action) {
        case PackageManagerUi.Install:
        case PackageManagerUi.Retry:
            installPackage(i); break
        case PackageManagerUi.Upgrade:
        case PackageManagerUi.Downgrade:
        case PackageManagerUi.Reinstall:
            // [Owner 2026-12-10] Not offered until the shell can carry one out.
            d.lastMessage = qsTr("Upgrades come in a later release.")
            break
        default: break
        }
    }

    function runSelectedAction(action) { if (d.openRow) runRowAction(d.openRow.index, action) }
    function setSelectedVersion(vi)    { if (d.openRow) setRowVersion(d.openRow.index, vi) }
    function uninstallSelected()       { if (d.openRow) uninstallPackage(d.openRow.index) }

    // Filter / sort / pagination intents via setFilter
    function setSearchText(text)          { if (backend) d.watch(backend.setFilter({ searchText: text })) }
    function setInstallStateFilter(state) { if (backend) d.watch(backend.setFilter({ installStateFilter: state })) }
    function setShowUnavailable(show)     { if (backend) d.watch(backend.setFilter({ showUnavailable: !!show })) }
    function setPageSize(n)               { if (backend) d.watch(backend.setFilter({ pageSize: n })) }
    function setCurrentPage(p)            { if (backend) d.watch(backend.setFilter({ currentPage: p })) }
    function setSortRole(role)            { if (backend) d.watch(backend.setFilter({ sortRole: sortRoles[role] || "" })) }
    function setSortOrder(order)          { if (backend) d.watch(backend.setFilter({ sortOrder: order })) }

    function setRowVersion(i, vi) {
        var r = d.row(i)
        if (!backend || !r) return
        d.watch(backend.setRowVersion({ name: r.name, repositoryUrl: r.repositoryUrl, versionIndex: vi }))
    }

    function answerReveal(dispatch, ok, error) {
        if (!backend || !dispatch) return
        var req = { dispatch: dispatch, ok: !!ok }
        if (error) req.error = error
        d.watch(backend.answerReveal(req))
    }

    function navigateToRepositories() {
        if (!backend) return
        d.watch(backend.manageRepositories(), null, function(err) { d.onCallError("", err) })
    }
}
