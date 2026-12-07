.pragma library

// Enum values matching basecamp-installer-common/include/logos/installer/core/Types.hpp.
// Exposes both grouped objects (InstallStatus.*, RowAction.*, ...) and flat constants
// so migrated QML views (`import "Types.js" as PackageManagerUi`) require zero C++ enum plugins.

var InstallStatus = {
    NotInstalled: 0,
    Installing: 1,
    Installed: 2,
    Failed: 3,
    UpgradeAvailable: 4,
    DowngradeAvailable: 5,
    DifferentHash: 6
}

var InstallStage = {
    None: 0,
    Downloading: 1,
    Queued: 2,
    Installing: 3,
    Installed: 4,
    Failed: 5,
    Downloaded: 6,
    UninstallQueued: 7,
    Uninstalling: 8
}

var RowAction = {
    Install: 0,
    Upgrade: 1,
    Downgrade: 2,
    Reinstall: 3,
    Retry: 4,
    NotAvailable: 5,
    NoOp: 6
}

var NotAvailableReason = {
    Available: 0,
    NoVariantsPublished: 1,
    BuildFlavorMismatch: 2,
    PlatformMismatch: 3,
    NotOnLogosStorage: 4,
    NotOverHttp: 5
}

var DownloadSource = {
    NoSource: 0,
    Builtin: 1,
    GitHub: 2,
    Storage: 3,
    LocalFile: 4
}

var ErrorType = {
    NoError: 0,
    NoPackagesSelected: 3,
    PackageManagerNotConnected: 4,
    UninstallFailed: 5,
    PackageNotUninstallable: 6,
    LocalPackageInvalid: 7
}

var ProgressType = {
    IdleState: 0,
    Started: 2,
    InProgress: 3,
    Completed: 4,
    ProgressFailed: 5
}

// Flat aliases matching legacy PackageManagerUi.* references in migrated QML views
var NotInstalled = InstallStatus.NotInstalled
var Installing = InstallStatus.Installing
var Installed = InstallStatus.Installed
var Failed = InstallStatus.Failed
var UpgradeAvailable = InstallStatus.UpgradeAvailable
var DowngradeAvailable = InstallStatus.DowngradeAvailable
var DifferentHash = InstallStatus.DifferentHash

var Install = RowAction.Install
var Upgrade = RowAction.Upgrade
var Downgrade = RowAction.Downgrade
var Reinstall = RowAction.Reinstall
var Retry = RowAction.Retry
var NotAvailable = RowAction.NotAvailable
var NoOp = RowAction.NoOp

var NoSource = DownloadSource.NoSource
var Builtin = DownloadSource.Builtin
var GitHub = DownloadSource.GitHub
var Storage = DownloadSource.Storage
var LocalFile = DownloadSource.LocalFile

var NoError = ErrorType.NoError
var NoPackagesSelected = ErrorType.NoPackagesSelected
var PackageManagerNotConnected = ErrorType.PackageManagerNotConnected
var UninstallFailed = ErrorType.UninstallFailed
var PackageNotUninstallable = ErrorType.PackageNotUninstallable
var LocalPackageInvalid = ErrorType.LocalPackageInvalid
