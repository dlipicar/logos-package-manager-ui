// src/package_manager_ui_module.cpp — Factory wiring `package_manager_ui_backend`
// into the Logos Core C ABI module entry points (`placement: "sandbox"`, `permissions: []`).
#include "PackageManagerBackend.hpp"

#include <memory>

namespace logos {
namespace module LOGOS_SDK_HIDDEN {

// [G1048] Where the routes go comes from this backend's protected configuration only
// (`contracts/pm_ui_config.cddl`): the intents_module instance, the catalog binding's provider and locator,
// and the Package Manager instance when one is named. No name is typed here.
::logos::sdk::Result<std::unique_ptr<PackageManagerUiBackendBase>> create_package_manager_ui_backend(
    const ::logos::sdk::ModuleInit& init, const ::pm_ui_config::Config& config) {
    return std::unique_ptr<PackageManagerUiBackendBase>(::logos::pm_ui_backend::PackageManagerUiBackend::create(
        init.services, ::logos::pm_ui_backend::settingsOf(config)));
}

}  // namespace module
}  // namespace logos
