// src/PackageManagerBackend.hpp — Qt-free C++20 Package Manager UI backend module
// (`package_manager_ui_backend`, placement: "sandbox", permissions: []).
#pragma once

#include "package_manager_ui_backend.hpp"

#include <logos/installer/core/Installer.hpp>
#include <logos/installer/core/PackageFilter.hpp>
#include <logos/installer/core/PackageTrust.hpp>
#include <logos/installer/core/RepositoryLabels.hpp>
#include <logos/view/cbor_list_source.hpp>

#include <cstdint>
#include <map>
#include <memory>
#include <string>
#include <vector>

namespace logos::pm_ui_backend {

class PackageManagerUiBackend final : public ::logos::module::PackageManagerUiBackendBase {
public:
    explicit PackageManagerUiBackend(const ::logos::sdk::Services& svc,
                                     ::logos::installer::IPackageManagerClient* pm = nullptr,
                                     ::logos::installer::IStorageFetchClient* storage_fetch = nullptr,
                                     ::logos::installer::IIntentsClient* intents = nullptr);

    // For runtime wiring / unit test dependency injection
    void setClients(::logos::installer::IPackageManagerClient* pm,
                    ::logos::installer::IStorageFetchClient* storage_fetch = nullptr,
                    ::logos::installer::IIntentsClient* intents = nullptr);
    void setHostVariant(std::string variant);
    void setTrustDocument(::logos::trust::TrustDocument doc, bool loaded = true);
    void setOnline(bool online);
    void setDownloadStatus(std::string download_source, std::string storage_state);

    // Event forwarding from logos_package_manager subscriptions
    void onPackageManagerProgress(std::string_view progress_key,
                                  std::string_view phase,
                                  std::uint64_t bytes_completed,
                                  std::uint64_t bytes_total);
    void onInstalledPackagesChanged();

    // Seed catalog & installed records directly (for tests or snapshot bootstrap)
    void loadSnapshot(const std::vector<::logos::installer::CatalogEntryRecord>& catalog,
                      const std::vector<::logos::installer::InstalledPackageInput>& installed,
                      const std::optional<::logos::installer::UiCatalogMetadata>& ui_meta = std::nullopt);

    // ── PackageManagerUiBackendBase RPC handlers ────────────────────────────
    ::logos::sdk::Result<::pm_ui::Get_view_state_response> get_view_state(
        ::logos::sdk::Invocation&, const ::pm_ui::Get_view_state_request&) override;

    ::logos::sdk::Result<::pm_ui::Packages_snapshot_response> packages_snapshot(
        ::logos::sdk::Invocation&, const ::pm_ui::Packages_snapshot_request&) override;

    ::logos::sdk::Result<::pm_ui::Refresh_response> refresh(
        ::logos::sdk::Invocation&, const ::pm_ui::Refresh_request&) override;

    ::logos::sdk::Result<::pm_ui::Resolve_package_response> resolve_package(
        ::logos::sdk::Invocation&, const ::pm_ui::Resolve_package_request&) override;

    ::logos::sdk::Result<::pm_ui::Verify_package_response> verify_package(
        ::logos::sdk::Invocation&, const ::pm_ui::Verify_package_request&) override;

    ::logos::sdk::Result<::pm_ui::Install_package_response> install_package(
        ::logos::sdk::Invocation&, const ::pm_ui::Install_package_request&) override;

    ::logos::sdk::Result<::pm_ui::Install_from_source_response> install_from_source(
        ::logos::sdk::Invocation&, const ::pm_ui::Install_from_source_request&) override;

    ::logos::sdk::Result<::pm_ui::Update_package_response> update_package(
        ::logos::sdk::Invocation&, const ::pm_ui::Update_package_request&) override;

    ::logos::sdk::Result<::pm_ui::Uninstall_package_response> uninstall_package(
        ::logos::sdk::Invocation&, const ::pm_ui::Uninstall_package_request&) override;

    ::logos::sdk::Result<::pm_ui::Get_package_details_response> get_package_details(
        ::logos::sdk::Invocation&, const ::pm_ui::Get_package_details_request&) override;

    ::logos::sdk::Result<::pm_ui::Set_filter_response> set_filter(
        ::logos::sdk::Invocation&, const ::pm_ui::Set_filter_request&) override;

    ::logos::sdk::Result<::pm_ui::Set_category_response> set_category(
        ::logos::sdk::Invocation&, const ::pm_ui::Set_category_request&) override;

    ::logos::sdk::Result<::pm_ui::Set_row_version_response> set_row_version(
        ::logos::sdk::Invocation&, const ::pm_ui::Set_row_version_request&) override;

    ::logos::sdk::Result<::pm_ui::Toggle_package_response> toggle_package(
        ::logos::sdk::Invocation&, const ::pm_ui::Toggle_package_request&) override;

    ::logos::sdk::Result<::pm_ui::Answer_reveal_response> answer_reveal(
        ::logos::sdk::Invocation&, const ::pm_ui::Answer_reveal_request&) override;

    const ::logos::view::CborListSource<::pm_ui::Package_row>& packagesSource() const noexcept {
        return packages_;
    }

private:
    void rebuildAndPublish();
    void publishViewStateDelta();
    ::pm_ui::Package_row toWireRow(const ::logos::installer::PackageRowData& row) const;
    std::uint32_t computeRunnableActions() const;

    ::logos::sdk::Services svc_;
    ::logos::installer::IPackageManagerClient* pm_ = nullptr;
    ::logos::installer::IStorageFetchClient* storage_fetch_ = nullptr;
    ::logos::installer::IIntentsClient* intents_ = nullptr;

    ::logos::installer::CatalogClient catalog_;
    ::logos::installer::InstallProgress progress_;
    std::unique_ptr<::logos::installer::Installer> installer_;
    ::logos::view::CborListSource<::pm_ui::Package_row> packages_;

    // Reactive view state
    bool loading_ = false;
    bool loaded_ = false;
    std::string load_error_;
    bool installing_ = false;
    bool online_ = true;
    std::string download_source_ = "https";
    std::string storage_state_ = "ready";
    std::string host_variant_;

    std::vector<std::string> categories_ = {"All"};
    std::uint32_t selected_category_index_ = 0;
    std::vector<std::string> available_types_ = {"All"};
    std::uint32_t selected_type_index_ = 0;
    std::string search_text_;
    std::uint32_t install_state_filter_ = 0;
    bool show_unavailable_ = false;
    std::uint32_t page_size_ = 20;
    std::uint32_t current_page_ = 1;
    std::uint32_t total_packages_ = 0;
    std::uint32_t available_here_ = 0;
    std::uint32_t repositories_total_ = 0;
    std::string sort_role_;
    std::uint32_t sort_order_ = 0;
    std::uint32_t runnable_actions_ = 0;
    std::map<std::string, std::string> repo_labels_;
};

}  // namespace logos::pm_ui_backend
