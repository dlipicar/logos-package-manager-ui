cmake_minimum_required(VERSION 3.24)
project(package_manager_ui_backend LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

find_package(LogosSdk REQUIRED)
find_package(LogosViewModule REQUIRED)
find_package(BasecampInstallerCommon REQUIRED)

set(LOGOS_GENERATED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/generated" CACHE PATH "")
set(LOGOS_PLACEMENT "direct" CACHE STRING "")
option(LOGOS_SHARED_RUNTIME "" OFF)

add_library(package_manager_ui_backend SHARED
    "${LOGOS_GENERATED_DIR}/package_manager_ui_backend_module.cpp"
    src/PackageManagerBackend.cpp
    src/package_manager_ui_module.cpp
)

target_include_directories(package_manager_ui_backend PRIVATE
    "${LOGOS_GENERATED_DIR}"
    "${CMAKE_CURRENT_SOURCE_DIR}/src"
)

target_link_libraries(package_manager_ui_backend PRIVATE
    LogosViewModule::view_cbor
    BasecampInstaller::core
)

target_compile_options(package_manager_ui_backend PRIVATE -Wall -Wextra -Wpedantic -Werror)

logos_configure_module_target(
    TARGET package_manager_ui_backend
    EXPORTS_MAP "${LOGOS_GENERATED_DIR}/package_manager_ui_backend.map"
    EXPORTS_EXP "${LOGOS_GENERATED_DIR}/package_manager_ui_backend.exp"
    PLACEMENT "${LOGOS_PLACEMENT}"
)
