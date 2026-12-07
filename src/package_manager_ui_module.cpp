// src/package_manager_ui_module.cpp — Factory wiring `package_manager_ui_backend`
// into the Logos Core C ABI module entry points (`placement: "sandbox"`, `permissions: []`).
#include "PackageManagerBackend.hpp"

#include <memory>

namespace logos {
namespace module LOGOS_SDK_HIDDEN {

::logos::sdk::Result<std::unique_ptr<PackageManagerUiBackendBase>> create_package_manager_ui_backend(
    const ::logos::sdk::ModuleInit& init) {
    return std::unique_ptr<PackageManagerUiBackendBase>(
        std::make_unique<::logos::pm_ui_backend::PackageManagerUiBackend>(init.services));
}

}  // namespace module
}  // namespace logos
