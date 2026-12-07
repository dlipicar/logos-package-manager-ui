.pragma library
.import "Types.js" as Pmu
.import "Stages.js" as Stages

// A package row can be uninstalled when the user installed it and it is on
// disk: a built-in module, or one not installed, can't be; nor one whose
// uninstall is approved already.
function canUninstall(r) {
    if (!r || r.installType !== "user" || Stages.removing(r.installStage | 0)) return false
    const s = r.installStatus | 0
    return s === Pmu.InstallStatus.Installed
        || s === Pmu.InstallStatus.UpgradeAvailable
        || s === Pmu.InstallStatus.DowngradeAvailable
        || s === Pmu.InstallStatus.DifferentHash
}
