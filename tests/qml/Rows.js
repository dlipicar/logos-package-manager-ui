.pragma library
.import "../../qml/Types.js" as Types
.import "Contract.js" as Contract

// Rows as the backend's `packages` model has them. Each has every field of the contract's `pm_ui.package_row` and no other: a test that
// names one the contract does not have fails at that name.

var repo = "https://example.org/logos-repo.json"

function known(fields, names, what) {
    for (var k in fields)
        if (names.indexOf(k) < 0) throw new Error(what + " has no `" + k + "` in the contract")
}

function row(fields) {
    known(fields, Object.keys(Contract.packageRow), "package_row")
    for (var k in fields)
        if (typeof fields[k] !== typeof Contract.packageRow[k]) throw new Error("package_row's `" + k + "` is a " + typeof Contract.packageRow[k])
    return Object.assign({}, Contract.packageRow, fields)
}

// Not installed, in a repository's list: Install is its action.
function pkg(name, extra) {
    return row(Object.assign({
        name: name, moduleName: name, displayName: name, packageType: "module", category: "General",
        version: "1.0.0", manifestDigest: "ab12cd34ef56", versionTotal: 1, trustStatus: "untrusted",
        repositoryUrl: repo, sourceKey: repo, repositoryLabel: "Logos Modules",
        downloadSource: Types.DownloadSource.GitHub,
        installStatus: Types.InstallStatus.NotInstalled,
        rowAction: Types.RowAction.Install
    }, extra))
}

// Installed by the person, at the version its catalogue has.
function installed(name, extra) {
    const r = pkg(name, Object.assign({
        installed: true, canUninstall: true,
        installStatus: Types.InstallStatus.Installed,
        rowAction: Types.RowAction.NoOp
    }, extra))
    if (!r.installedVersion) r.installedVersion = r.version
    return r
}

// Of the offline catalogue, which has no repository's address.
function offline(extra) {
    return Object.assign({ repositoryUrl: "", sourceKey: "local", repositoryLabel: "Offline catalogue",
                           downloadSource: Types.DownloadSource.LocalFile }, extra)
}

// The packages of the tests' catalogue, no two alike.
function catalogue() {
    return [
        installed("waku_module", { displayName: "Waku", description: "Peer-to-peer messaging transport.", category: "Networking",
                                   version: "0.4.2", sizeBytes: "5300000", releaseDate: "2026-10-09T10:00:00Z" }),
        pkg("delivery_module", { displayName: "Delivery", description: "Reliable message delivery over Waku.", category: "Networking",
                                 version: "0.3.0", sizeBytes: "9500000", releaseDate: "2026-10-05T10:00:00Z" }),
        pkg("chat_module", { displayName: "Chat", description: "Private group chat over Waku.", category: "Chat",
                             version: "0.4.2", sizeBytes: "5100000", releaseDate: "2026-10-09T10:00:00Z" }),
        installed("chat_ui", { displayName: "Chat UI", description: "The chat app.", category: "Chat", packageType: "app",
                               version: "0.4.0", installedVersion: "0.3.1", versionTotal: 2, updateAvailable: true,
                               installStatus: Types.InstallStatus.UpgradeAvailable, rowAction: Types.RowAction.Upgrade,
                               sizeBytes: "3800000", releaseDate: "2026-09-30T10:00:00Z" }),
        installed("storage_module", { displayName: "Storage", description: "Decentralised file storage.", category: "Storage",
                                      version: "0.3.0", sizeBytes: "18000000", releaseDate: "2026-10-13T10:00:00Z" }),
        pkg("storage_ui", { displayName: "Storage UI", category: "Storage", packageType: "app",
                            description: "Browse and share files, a long description that a narrow table drops first.",
                            version: "0.3.0", sizeBytes: "4100000", releaseDate: "2026-10-11T10:00:00Z" }),
        installed("wallet_module", { displayName: "Wallet", description: "Keys and balances.", category: "Wallets",
                                     version: "1.2.1", sizeBytes: "9500000", releaseDate: "2026-10-05T10:00:00Z" }),
        pkg("wallet_ui", { displayName: "Wallet UI", description: "Send and receive tokens.", category: "Wallets", packageType: "app",
                           version: "1.2.1", sizeBytes: "47100000", releaseDate: "2026-10-06T10:00:00Z" }),
        // Comes with Basecamp.
        installed("accounts_module", { displayName: "Accounts", description: "Profiles and identities.", category: "Developer tools",
                                       version: "0.3.0", canUninstall: false, downloadSource: Types.DownloadSource.Builtin,
                                       sizeBytes: "2400000", releaseDate: "2026-10-13T10:00:00Z" }),
        pkg("lez_explorer_ui", { displayName: "LEZ Explorer", description: "Browse the execution zone.", category: "Developer tools",
                                 packageType: "app", version: "0.1.4", rowAction: Types.RowAction.NotAvailable,
                                 notAvailableReason: Types.NotAvailableReason.PlatformMismatch,
                                 sizeBytes: "6200000", releaseDate: "2026-10-02T10:00:00Z" })
    ]
}

// What a page holds of a row's details (`get_package_details_response`).
function details(row, extra) {
    known(extra, Object.keys(Contract.details), "get_package_details_response")
    return Object.assign({}, row, { dependencies: [], availableVersions: [row.version] }, extra)
}
