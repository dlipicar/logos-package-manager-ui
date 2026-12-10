// src/package_manager_ui_module.cpp — Factory wiring `package_manager_ui_backend`
// into the Logos Core C ABI module entry points (`placement: "sandbox"`, `permissions: []`).
#include "PackageManagerBackend.hpp"

#include <memory>

namespace logos {
namespace module LOGOS_SDK_HIDDEN {

// The Package Manager reads go to `package_manager` [G988]. The intents_module instance and the catalog
// (its binding's provider and locator) come from this backend's protected configuration only, which the
// package does not declare yet (logos-module-builder's `mkLogosUiLgxPackage` passes no configuration to
// `lcn-common describe` or `lcn-pkg pack`). Until it does, nothing names them: no request is raised
// (consent never fails open) and no catalog metadata is read.
::logos::sdk::Result<std::unique_ptr<PackageManagerUiBackendBase>> create_package_manager_ui_backend(
    const ::logos::sdk::ModuleInit& init) {
    ::logos::pm_ui_backend::BackendSettings settings;
    return std::unique_ptr<PackageManagerUiBackendBase>(
        ::logos::pm_ui_backend::PackageManagerUiBackend::create(init.services, settings));
}

}  // namespace module
}  // namespace logos
