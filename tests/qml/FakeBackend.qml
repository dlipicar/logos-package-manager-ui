import QtQuick

import "Contract.js" as Contract
import "Rows.js" as Rows
import "../../qml/Types.js" as Types

// Stands in for package_manager_ui's backend in the view tests: the state of the contract's `get_view_state`, the packages of Rows.js
// that its filters and its order narrow, the details that a row has, and the calls the views make, recorded. A request with a field
// that the contract does not have throws. setRow changes a package as an install would.
QtObject {
    id: fake

    // As `Logos.View` hands them on: each event is one map.
    signal packageDetailsLoaded(var ev)
    signal requestSettled(var ev)
    signal revealRequested(var ev)
    signal errorOccurred(var ev)
    signal loadFailed(var ev)

    property bool ready: true
    property bool loading: false
    property bool loaded: true
    property string loadError: ""
    property int waitingRequests: 0
    property bool requestsAvailable: true
    property int catalogState: 1
    property string catalogError: ""
    property bool online: true
    property string downloadSource: "any"
    property string storageState: ""
    property string hostVariant: "linux-aarch64"
    property var categories: ["All", "Networking", "Storage", "Wallets", "Chat", "Developer tools"]
    property int selectedCategoryIndex: 0
    property var availableTypes: ["All", "app", "module"]
    property int selectedTypeIndex: 0
    property string searchText: ""
    property int installStateFilter: 0
    property bool showUnavailable: false
    property int pageSize: 20
    property int currentPage: 1
    property int totalPackages: 0
    property int availableHere: 0
    property int repositoriesTotal: 1
    property string sortRole: ""
    property int sortOrder: 0
    property int runnableActions: 0

    // Every package it knows, the rows it lists of them, and the versions of those that have more than one.
    property var all: Rows.catalogue()
    property var shown: []
    property var versions: ({ chat_ui: ["0.4.0", "0.3.1"] })
    readonly property ListModel packages: ListModel {
        signal revisionChanged()
    }

    // What it answers instead of doing what it was asked: null, or `{ code, message }`.
    property var refusal: null
    // Answers wait here instead of coming at once, for the tests that care when they come.
    property var held: null

    property var calls: []
    function record(call) { calls = calls.concat([call]) }
    function called(prefix) { return calls.filter(c => c.indexOf(prefix) === 0) }

    function answer(method, request, value) {
        for (const event of ["packageDetailsLoaded", "requestSettled", "revealRequested", "errorOccurred", "loadFailed"])
            if (!(event in Contract.events)) throw new Error("no event `" + event + "` in the contract")
        if (!(method in Contract.methods)) throw new Error("no method `" + method + "` in the contract")
        Rows.known(request || {}, Contract.methods[method], method)
        const no = refusal
        return { then: (done, refused) => {
            const now = () => no ? refused(no) : value === undefined ? refused({ code: "not-found" }) : done(value)
            if (held) held.push(now)
            else now()
        } }
    }

    function available(r) { return r.installed || r.rowAction !== Types.RowAction.NotAvailable }

    function refilter() {
        const category = selectedCategoryIndex > 0 ? categories[selectedCategoryIndex] : ""
        const type = selectedTypeIndex > 0 ? availableTypes[selectedTypeIndex] : ""
        const query = searchText.toLowerCase()
        const out = all.filter(r => (showUnavailable || available(r))
                               && (!category || r.category === category)
                               && (!type || r.packageType === type)
                               && (installStateFilter === 0 || (installStateFilter === 1) === r.installed)
                               && (!query || r.displayName.toLowerCase().includes(query)))
        const by = { display_name: r => r.displayName.toLowerCase(), size: r => Number(r.sizeBytes) }[sortRole]
        if (sortRole) {
            const sign = sortOrder === 1 ? -1 : 1
            const key = by || (r => r.name)   // as the real one: by name, for what it does not sort by
            out.sort((a, b) => key(a) < key(b) ? -sign : key(a) > key(b) ? sign : 0)
        }
        shown = out
        packages.clear()
        for (const r of out) packages.append(r)
        totalPackages = out.length
        availableHere = all.filter(available).length
        packages.revisionChanged()
    }

    function find(r) { return all.find(row => row.name === r.name && row.repositoryUrl === (r.repositoryUrl || "")) }

    function setFilter(f) {
        const names = { searchText: "searchText", categoryIndex: "selectedCategoryIndex", typeIndex: "selectedTypeIndex",
                        installStateFilter: "installStateFilter", showUnavailable: "showUnavailable", sortRole: "sortRole",
                        sortOrder: "sortOrder", pageSize: "pageSize", currentPage: "currentPage" }
        const answered = answer("setFilter", f, {})
        for (const k in f) fake[names[k]] = f[k]
        refilter()
        return answered
    }
    function setCategory(c) {
        selectedCategoryIndex = c.categoryIndex
        refilter()
        return answer("setCategory", c, {})
    }
    function refresh() {
        record("refresh")
        refilter()
        return answer("refresh", {}, {})
    }
    function requestInstall(r) {
        record("install " + r.package + " " + r.version + " " + r.repositoryUrl)
        return answer("requestInstall", r, {})
    }
    function requestUninstall(r) {
        record("uninstall " + r.package)
        return answer("requestUninstall", r, {})
    }
    function setRowVersion(r) {
        record("version " + r.name + " " + r.versionIndex)
        setRow(r.name, { selectedVersionIndex: r.versionIndex, version: versions[r.name][r.versionIndex] })
        return answer("setRowVersion", r, {})
    }
    function getPackageDetails(r) {
        record("details " + r.name + " " + r.repositoryUrl)
        const row = find(r)
        if (!row) return answer("getPackageDetails", r, undefined)
        const answered = answer("getPackageDetails", r, Object.assign({}, Contract.details, {
            row: Object.assign({}, row), availableVersions: versions[row.name] || [row.version], dependencies: ["storage_module >=0.3.0"]
        }))
        // The real one says so to every view as well, with less in it.
        packageDetailsLoaded({ name: row.name, displayName: row.displayName, version: row.version, packageType: row.packageType,
                               category: row.category, trustStatus: row.trustStatus, signerFingerprint: row.signerFingerprint })
        return answered
    }
    function answerReveal(r) {
        record("reveal " + r.dispatch + " " + r.ok)
        return answer("answerReveal", r, {})
    }
    function manageRepositories() {
        record("manageRepositories")
        return answer("manageRepositories", {}, {})
    }

    // Changes `name`'s package, and its row if listed.
    function setRow(name, fields) {
        Rows.row(fields)
        Object.assign(all.find(r => r.name === name), fields)
        const i = shown.findIndex(r => r.name === name)
        if (i < 0) return
        for (const key in fields) packages.setProperty(i, key, fields[key])
        packages.revisionChanged()
    }

    Component.onCompleted: refilter()
}
