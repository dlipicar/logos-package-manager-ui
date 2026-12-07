#include "PackageManagerBackend.hpp"

#include <logos/installer/core/RowState.hpp>

#include <algorithm>

namespace logos::pm_ui_backend {

namespace {

using namespace ::logos::installer;
using ::logos::sdk::Result;

template <class Resp, class FailArm>
Resp makeFailureResp(::pm_ui::Error_code code, std::string msg) {
    FailArm f;
    f.failure.code = code;
    if (!msg.empty()) f.failure.message = std::move(msg);
    Resp r;
    r.arm = std::move(f);
    return r;
}

std::string truncate(std::string_view sv, std::size_t max_len) {
    if (sv.size() <= max_len) return std::string(sv);
    return std::string(sv.substr(0, max_len));
}

}  // namespace

PackageManagerUiBackend::PackageManagerUiBackend(const ::logos::sdk::Services& svc,
                                                 IPackageManagerClient* pm,
                                                 IStorageFetchClient* storage_fetch,
                                                 IIntentsClient* intents)
    : svc_(svc), pm_(pm), storage_fetch_(storage_fetch), intents_(intents) {
    packages_.bind_services_publisher(svc_, "pm_ui.packages_delta_event");
    if (pm_) {
        installer_ = std::make_unique<Installer>(*pm_, intents_, progress_, &catalog_.trustDocument());
    }
    progress_.setCallbacks({
        .on_active_names_changed = [this] {
            installing_ = !progress_.activeNames().empty();
            publishViewStateDelta();
        },
        .on_stage_changed = [this](const std::string&) {
            catalog_.applyProgress(progress_);
            rebuildAndPublish();
        },
        .on_error_changed = [this](const std::string&) {
            catalog_.applyProgress(progress_);
            rebuildAndPublish();
        },
        .on_download_progress_changed = [this](const std::string&) {
            catalog_.applyProgress(progress_);
            rebuildAndPublish();
        },
        .on_plan_stage_changed = nullptr,
    });
}

void PackageManagerUiBackend::setClients(IPackageManagerClient* pm,
                                         IStorageFetchClient* storage_fetch,
                                         IIntentsClient* intents) {
    pm_ = pm;
    storage_fetch_ = storage_fetch;
    intents_ = intents;
    if (pm_) {
        installer_ = std::make_unique<Installer>(*pm_, intents_, progress_, &catalog_.trustDocument());
    } else {
        installer_.reset();
    }
}

void PackageManagerUiBackend::setHostVariant(std::string variant) {
    host_variant_ = std::move(variant);
    if (!host_variant_.empty()) {
        catalog_.setValidVariants({host_variant_});
    } else {
        catalog_.setValidVariants({});
    }
    publishViewStateDelta();
}

void PackageManagerUiBackend::setTrustDocument(::logos::trust::TrustDocument doc, bool loaded) {
    catalog_.setTrustDocument(std::move(doc), loaded);
    if (installer_) installer_->setTrustDocument(&catalog_.trustDocument());
}

void PackageManagerUiBackend::setOnline(bool online) {
    online_ = online;
    publishViewStateDelta();
}

void PackageManagerUiBackend::setDownloadStatus(std::string download_source, std::string storage_state) {
    download_source_ = std::move(download_source);
    storage_state_ = std::move(storage_state);
    publishViewStateDelta();
}

void PackageManagerUiBackend::onPackageManagerProgress(std::string_view progress_key,
                                                       std::string_view phase,
                                                       std::uint64_t bytes_completed,
                                                       std::uint64_t bytes_total) {
    if (installer_) {
        installer_->handleOperationProgress(progress_key, phase, bytes_completed, bytes_total);
    }
}

void PackageManagerUiBackend::onInstalledPackagesChanged() {
    if (!pm_) return;
    if (auto res = catalog_.refresh(*pm_, storage_fetch_); res) {
        loaded_ = true;
        load_error_.clear();
        catalog_.applyProgress(progress_);
        rebuildAndPublish();
    }
}

void PackageManagerUiBackend::loadSnapshot(const std::vector<CatalogEntryRecord>& catalog,
                                           const std::vector<InstalledPackageInput>& installed,
                                           const std::optional<UiCatalogMetadata>& ui_meta) {
    catalog_.rebuildRows(catalog, installed, ui_meta);
    loaded_ = true;
    load_error_.clear();
    catalog_.applyProgress(progress_);
    rebuildAndPublish();
}

::pm_ui::Package_row PackageManagerUiBackend::toWireRow(const PackageRowData& row) const {
    ::pm_ui::Package_row out;
    out.name = truncate(row.name.empty() ? "unknown" : row.name, 128);
    out.module_name = truncate(row.module_name.empty() ? out.name : row.module_name, 128);
    out.display_name = truncate(row.display_name.empty() ? out.name : row.display_name, 128);
    out.description = truncate(row.description, 512);
    out.package_type = truncate(row.package_type.empty() ? "module" : row.package_type, 32);
    out.category = truncate(row.category.empty() ? "General" : row.category, 64);
    out.version = truncate(row.version, 128);
    out.installed_version = truncate(row.installed_version, 128);
    out.manifest_digest = truncate(row.manifest_digest, 128);
    out.repository_url = truncate(row.repository_url, 512);
    if (auto it = repo_labels_.find(row.repository_url); it != repo_labels_.end()) {
        out.repository_label = truncate(it->second, 128);
    } else if (!row.repository_name.empty()) {
        out.repository_label = truncate(row.repository_name, 128);
    } else {
        out.repository_label = localRepositoryLabel();
    }
    out.source_key = truncate(row.source_key.empty() ? "local" : row.source_key, 512);
    out.install_status = toUInt(row.install_status);
    out.install_stage = toUInt(row.install_stage);
    out.row_action = toUInt(row.row_action);
    out.not_available_reason = toUInt(row.not_available_reason);
    out.download_source = toUInt(row.download_source);
    out.installed = row.is_installed;
    out.can_uninstall = row.can_uninstall;
    out.update_available = row.has_update;
    out.checked = row.checked;
    out.selected_version_index = row.selected_version_index;
    out.version_total = static_cast<std::uint32_t>(row.available_versions.size());
    out.size_bytes = row.size_bytes;
    out.release_date = truncate(row.release_date, 64);
    out.download_received = row.download_received;
    out.download_total = row.download_total;
    out.download_transport = truncate(row.download_transport, 32);
    out.download_fell_back = row.download_fell_back;
    out.signer_kid = truncate(row.signer_kid, 128);
    out.signer_fingerprint = truncate(row.signer_fingerprint, 64);
    out.trust_status = truncate(row.trust_status.empty() ? "unknown" : row.trust_status, 32);
    out.claimed_signer_name = truncate(row.claimed_signer_name, 128);
    out.icon_url = truncate(row.icon_url, 512);
    out.error_message = truncate(row.error_message, 512);
    return out;
}

std::uint32_t PackageManagerUiBackend::computeRunnableActions() const {
    std::uint32_t n = 0;
    for (const auto& r : catalog_.rows()) {
        if (r.checked && r.row_action != RowAction::NoOp && r.row_action != RowAction::NotAvailable) {
            ++n;
        }
    }
    return n;
}

void PackageManagerUiBackend::rebuildAndPublish() {
    repo_labels_ = repositoryLabels(catalog_.repositories());
    repositories_total_ = static_cast<std::uint32_t>(catalog_.repositories().size());

    FilterCriteria fc;
    fc.search_text = search_text_;
    if (selected_category_index_ > 0 && selected_category_index_ < categories_.size()) {
        fc.category_filter = categories_[selected_category_index_];
    }
    if (selected_type_index_ > 0 && selected_type_index_ < available_types_.size()) {
        fc.type_filter = available_types_[selected_type_index_];
    }
    fc.install_state = static_cast<InstallStateFilter>(install_state_filter_);
    fc.show_unavailable = show_unavailable_;
    fc.source_order = sourceOrder(catalog_.repositories());
    fc.sort_role = sort_role_;
    fc.sort_direction = (sort_order_ == 1) ? SortDirection::Descending : SortDirection::Ascending;
    fc.page_size = page_size_;
    fc.current_page = current_page_;

    const FilterResult res = filterAndSortPackages(catalog_.rows(), fc);
    total_packages_ = res.total_matched;
    available_here_ = res.available_here_count;

    categories_ = {"All"};
    for (const auto& c : res.categories) categories_.push_back(c);
    if (selected_category_index_ >= categories_.size()) selected_category_index_ = 0;

    available_types_ = {"All"};
    for (const auto& t : res.types) available_types_.push_back(t);
    if (selected_type_index_ >= available_types_.size()) selected_type_index_ = 0;

    runnable_actions_ = computeRunnableActions();
    publishFilteredRows(packages_, res.rows, [this](const PackageRowData& r) { return toWireRow(r); });
    publishViewStateDelta();
}

void PackageManagerUiBackend::publishViewStateDelta() {
    ::pm_ui::View_state_changed_event ev;
    ev.loading = loading_;
    ev.loaded = loaded_;
    ev.load_error = load_error_;
    ev.installing = installing_;
    ev.online = online_;
    ev.download_source = download_source_;
    ev.storage_state = storage_state_;
    ev.host_variant = host_variant_;
    ev.categories = categories_;
    ev.selected_category_index = selected_category_index_;
    ev.available_types = available_types_;
    ev.selected_type_index = selected_type_index_;
    ev.search_text = search_text_;
    ev.install_state_filter = install_state_filter_;
    ev.show_unavailable = show_unavailable_;
    ev.page_size = page_size_;
    ev.current_page = current_page_;
    ev.total_packages = total_packages_;
    ev.available_here = available_here_;
    ev.repositories_total = repositories_total_;
    ev.sort_role = sort_role_;
    ev.sort_order = sort_order_;
    ev.runnable_actions = runnable_actions_;
    (void)svc_.publish("pm_ui.view_state_changed_event", ev);
}

Result<::pm_ui::Get_view_state_response> PackageManagerUiBackend::get_view_state(
    ::logos::sdk::Invocation&, const ::pm_ui::Get_view_state_request&) {
    ::pm_ui::Get_view_state_response resp;
    resp.loading = loading_;
    resp.loaded = loaded_;
    resp.load_error = load_error_;
    resp.installing = installing_;
    resp.online = online_;
    resp.download_source = download_source_;
    resp.storage_state = storage_state_;
    resp.host_variant = host_variant_;
    resp.categories = categories_;
    resp.selected_category_index = selected_category_index_;
    resp.available_types = available_types_;
    resp.selected_type_index = selected_type_index_;
    resp.search_text = search_text_;
    resp.install_state_filter = install_state_filter_;
    resp.show_unavailable = show_unavailable_;
    resp.page_size = page_size_;
    resp.current_page = current_page_;
    resp.total_packages = total_packages_;
    resp.available_here = available_here_;
    resp.repositories_total = repositories_total_;
    resp.sort_role = sort_role_;
    resp.sort_order = sort_order_;
    resp.runnable_actions = runnable_actions_;
    return resp;
}

Result<::pm_ui::Packages_snapshot_response> PackageManagerUiBackend::packages_snapshot(
    ::logos::sdk::Invocation&, const ::pm_ui::Packages_snapshot_request& req) {
    const auto snap = packages_.snapshot(req.offset.value_or(0), req.limit.value_or(0));
    ::pm_ui::Packages_snapshot_response resp;
    resp.revision = snap.revision;
    resp.total = snap.total_count;
    resp.rows = snap.rows;
    return resp;
}

Result<::pm_ui::Refresh_response> PackageManagerUiBackend::refresh(
    ::logos::sdk::Invocation&, const ::pm_ui::Refresh_request&) {
    if (!pm_) {
        load_error_ = "logos_package_manager route not connected";
        publishViewStateDelta();
        ::pm_ui::Load_failed_event lfe{load_error_};
        (void)svc_.publish("pm_ui.load_failed_event", lfe);
        return makeFailureResp<::pm_ui::Refresh_response, ::pm_ui::Refresh_response_AR_Map_failure>(
            ::pm_ui::Error_code::Not_connected, load_error_);
    }
    loading_ = true;
    publishViewStateDelta();
    auto res = catalog_.refresh(*pm_, storage_fetch_);
    loading_ = false;
    if (!res) {
        load_error_ = res.error().message.value_or("catalog refresh failed");
        publishViewStateDelta();
        ::pm_ui::Load_failed_event lfe{truncate(load_error_, 512)};
        (void)svc_.publish("pm_ui.load_failed_event", lfe);
        return makeFailureResp<::pm_ui::Refresh_response, ::pm_ui::Refresh_response_AR_Map_failure>(
            ::pm_ui::Error_code::Operation_failed, load_error_);
    }
    loaded_ = true;
    load_error_.clear();
    catalog_.applyProgress(progress_);
    rebuildAndPublish();

    ::pm_ui::Refresh_response_AR_Map_loaded_total_packages ok;
    ok.loaded = loaded_;
    ok.total_packages = total_packages_;
    ::pm_ui::Refresh_response resp;
    resp.arm = std::move(ok);
    return resp;
}

Result<::pm_ui::Resolve_package_response> PackageManagerUiBackend::resolve_package(
    ::logos::sdk::Invocation&, const ::pm_ui::Resolve_package_request& req) {
    if (!pm_) {
        return makeFailureResp<::pm_ui::Resolve_package_response, ::pm_ui::Resolve_package_response_AR_Map_failure>(
            ::pm_ui::Error_code::Not_connected, "logos_package_manager route not connected");
    }
    auto insp = pm_->inspectPackage(req.package, req.version.value_or(""));
    if (!insp) {
        return makeFailureResp<::pm_ui::Resolve_package_response, ::pm_ui::Resolve_package_response_AR_Map_failure>(
            ::pm_ui::Error_code::Not_found, insp.error().message.value_or("package inspection failed"));
    }
    ::pm_ui::Resolve_package_response_AR_Map_dependencies_manifest_digest_offered_variants_package_ui_app_version ok;
    ok.package = insp->package.empty() ? req.package : insp->package;
    ok.version = insp->version;
    ok.manifest_digest = insp->manifest_digest;
    ok.ui_app = isUiAppPackage(insp->artifacts) || insp->app_meta.has_value();
    ok.dependencies = renderDependencies(insp->dependencies);
    ok.offered_variants = insp->offered_variants;
    ::pm_ui::Resolve_package_response resp;
    resp.arm = std::move(ok);
    return resp;
}

Result<::pm_ui::Verify_package_response> PackageManagerUiBackend::verify_package(
    ::logos::sdk::Invocation&, const ::pm_ui::Verify_package_request& req) {
    if (!installer_) {
        return makeFailureResp<::pm_ui::Verify_package_response, ::pm_ui::Verify_package_response_AR_Map_failure>(
            ::pm_ui::Error_code::Not_connected, "logos_package_manager route not connected");
    }
    std::optional<PackageSourceSpec> src;
    if (req.source_kind && req.storage && req.object) {
        PackageSourceSpec s;
        s.kind = (*req.source_kind == ::pm_ui::Source_kind::Nix) ? "nix" : "lgx";
        s.storage = *req.storage;
        s.object = *req.object;
        src = std::move(s);
    }
    auto ver = installer_->verifyPackage(req.package, req.version.value_or(""), src);
    if (!ver) {
        return makeFailureResp<::pm_ui::Verify_package_response, ::pm_ui::Verify_package_response_AR_Map_failure>(
            ::pm_ui::Error_code::Operation_failed, ver.error().message.value_or("verification failed"));
    }
    ::pm_ui::Verify_package_response_AR_Map_authenticated_untrusted_claims ok;
    ok.authenticated.package_name = ver->authenticated.package_name;
    ok.authenticated.version = ver->authenticated.version;
    ok.authenticated.signing_profile = ver->authenticated.signing_profile;
    ok.authenticated.signer_kid = ver->authenticated.signer_kid;
    ok.authenticated.signer_fingerprint = ver->authenticated.signer_fingerprint;
    ok.authenticated.manifest_digest = ver->authenticated.manifest_digest;
    ok.authenticated.trust_status = ver->authenticated.trust_status;
    ok.authenticated.trusted_publisher_label = ver->authenticated.trusted_publisher_label;
    ok.authenticated.impersonates = ver->authenticated.impersonates;
    ok.authenticated.blocked = ver->authenticated.blocked;
    for (const auto& p : ver->authenticated.permissions) {
        ok.authenticated.permissions.push_back({p.is_elevated, p.normalized_scope, p.permission_id});
    }
    for (const auto& r : ver->authenticated.requirements) {
        ok.authenticated.requirements.push_back({r.cardinality, r.contract_root_hex, r.module_name});
    }
    ok.untrusted_claims.claimed_signer_name = ver->untrusted_claims.claimed_signer_name;
    ok.untrusted_claims.claimed_signer_url = ver->untrusted_claims.claimed_signer_url;
    ok.untrusted_claims.claimed_display_name = ver->untrusted_claims.claimed_display_name;
    ok.untrusted_claims.claimed_description = ver->untrusted_claims.claimed_description;

    ::pm_ui::Verify_package_response resp;
    resp.arm = std::move(ok);
    return resp;
}

Result<::pm_ui::Install_package_response> PackageManagerUiBackend::install_package(
    ::logos::sdk::Invocation&, const ::pm_ui::Install_package_request& req) {
    if (!installer_) {
        return makeFailureResp<::pm_ui::Install_package_response, ::pm_ui::Install_package_response_AR_Map_failure>(
            ::pm_ui::Error_code::Not_connected, "logos_package_manager route not connected");
    }
    std::optional<PackageSourceSpec> explicit_src;
    if (const auto* row = catalog_.findRow(req.package, req.repository_url.value_or(""))) {
        if (!row->available_versions.empty()) {
            const auto& v = row->available_versions[row->selected_version_index];
            if (!v.source_storage.empty() && !v.source_object.empty()) {
                explicit_src = PackageSourceSpec{v.source_kind, v.source_storage, v.source_object, {}, {}};
            }
        }
    }

    const auto outcome = installer_->installPackage(
        req.package, req.version.value_or(""), req.repository_url.value_or(""), explicit_src);
    const bool ok_done = (outcome.outcome == InstallOutcome::Done);
    ::pm_ui::Operation_progress_event prog_ev;
    prog_ev.progress_type = ok_done ? 4u : 5u;
    prog_ev.package_name = req.package;
    prog_ev.completed = ok_done ? 1u : 0u;
    prog_ev.total = 1u;
    prog_ev.success = ok_done;
    prog_ev.error = truncate(outcome.error, 512);
    (void)svc_.publish("pm_ui.operation_progress_event", prog_ev);

    if (ok_done) {
        onInstalledPackagesChanged();
        ::pm_ui::Install_package_response_AR_Map_outcome_package_version ok;
        ok.package = req.package;
        ok.version = outcome.installed ? outcome.installed->version : req.version.value_or("");
        ok.outcome = static_cast<std::uint32_t>(outcome.outcome);
        ::pm_ui::Install_package_response resp;
        resp.arm = std::move(ok);
        return resp;
    }
    const auto code = (outcome.outcome == InstallOutcome::Cancelled)
        ? ::pm_ui::Error_code::Cancelled
        : ::pm_ui::Error_code::Operation_failed;
    return makeFailureResp<::pm_ui::Install_package_response, ::pm_ui::Install_package_response_AR_Map_failure>(
        code, outcome.error.empty() ? "install failed" : outcome.error);
}

Result<::pm_ui::Install_from_source_response> PackageManagerUiBackend::install_from_source(
    ::logos::sdk::Invocation&, const ::pm_ui::Install_from_source_request& req) {
    if (!installer_) {
        return makeFailureResp<::pm_ui::Install_from_source_response, ::pm_ui::Install_from_source_response_AR_Map_failure>(
            ::pm_ui::Error_code::Not_connected, "logos_package_manager route not connected");
    }
    PackageSourceSpec src;
    src.kind = (req.source_kind == ::pm_ui::Source_kind::Nix) ? "nix" : "lgx";
    src.storage = req.storage;
    src.object = req.object;

    const auto outcome = installer_->installPackage(
        req.package, req.version.value_or(""), {}, src);
    const bool ok_done = (outcome.outcome == InstallOutcome::Done);
    if (ok_done) {
        onInstalledPackagesChanged();
        ::pm_ui::Install_from_source_response_AR_Map_outcome_package_version ok;
        ok.package = req.package;
        ok.version = outcome.installed ? outcome.installed->version : req.version.value_or("");
        ok.outcome = static_cast<std::uint32_t>(outcome.outcome);
        ::pm_ui::Install_from_source_response resp;
        resp.arm = std::move(ok);
        return resp;
    }
    const auto code = (outcome.outcome == InstallOutcome::Cancelled)
        ? ::pm_ui::Error_code::Cancelled
        : ::pm_ui::Error_code::Operation_failed;
    return makeFailureResp<::pm_ui::Install_from_source_response, ::pm_ui::Install_from_source_response_AR_Map_failure>(
        code, outcome.error.empty() ? "install_from_source failed" : outcome.error);
}

Result<::pm_ui::Update_package_response> PackageManagerUiBackend::update_package(
    ::logos::sdk::Invocation&, const ::pm_ui::Update_package_request& req) {
    if (!installer_) {
        return makeFailureResp<::pm_ui::Update_package_response, ::pm_ui::Update_package_response_AR_Map_failure>(
            ::pm_ui::Error_code::Not_connected, "logos_package_manager route not connected");
    }
    std::string current_ver;
    if (auto it = catalog_.installedByName().find(req.package); it != catalog_.installedByName().end()) {
        current_ver = it->second.version;
    }
    if (current_ver.empty()) {
        return makeFailureResp<::pm_ui::Update_package_response, ::pm_ui::Update_package_response_AR_Map_failure>(
            ::pm_ui::Error_code::Not_found, "package is not installed");
    }
    const auto outcome = installer_->updatePackage(
        req.package, current_ver, req.target_version.value_or(""), req.repository_url.value_or(""));
    const bool ok_done = (outcome.outcome == InstallOutcome::Done);
    if (ok_done) {
        onInstalledPackagesChanged();
        ::pm_ui::Update_package_response_AR_Map_outcome_package_version ok;
        ok.package = req.package;
        ok.version = outcome.installed ? outcome.installed->version : req.target_version.value_or("");
        ok.outcome = static_cast<std::uint32_t>(outcome.outcome);
        ::pm_ui::Update_package_response resp;
        resp.arm = std::move(ok);
        return resp;
    }
    const auto code = (outcome.outcome == InstallOutcome::Cancelled)
        ? ::pm_ui::Error_code::Cancelled
        : ::pm_ui::Error_code::Operation_failed;
    return makeFailureResp<::pm_ui::Update_package_response, ::pm_ui::Update_package_response_AR_Map_failure>(
        code, outcome.error.empty() ? "update failed" : outcome.error);
}

Result<::pm_ui::Uninstall_package_response> PackageManagerUiBackend::uninstall_package(
    ::logos::sdk::Invocation&, const ::pm_ui::Uninstall_package_request& req) {
    if (!installer_) {
        return makeFailureResp<::pm_ui::Uninstall_package_response, ::pm_ui::Uninstall_package_response_AR_Map_failure>(
            ::pm_ui::Error_code::Not_connected, "logos_package_manager route not connected");
    }
    auto it = catalog_.installedByName().find(req.package);
    if (it == catalog_.installedByName().end()) {
        return makeFailureResp<::pm_ui::Uninstall_package_response, ::pm_ui::Uninstall_package_response_AR_Map_failure>(
            ::pm_ui::Error_code::Not_found, "package is not installed");
    }
    const auto outcome = installer_->uninstallPackage(req.package, it->second.version);
    const bool ok_done = (outcome.outcome == InstallOutcome::Done);
    if (ok_done) {
        onInstalledPackagesChanged();
        ::pm_ui::Uninstall_package_response_AR_Map_outcome_package ok;
        ok.package = req.package;
        ok.outcome = static_cast<std::uint32_t>(outcome.outcome);
        ::pm_ui::Uninstall_package_response resp;
        resp.arm = std::move(ok);
        return resp;
    }
    const auto code = (outcome.outcome == InstallOutcome::Cancelled)
        ? ::pm_ui::Error_code::Cancelled
        : ::pm_ui::Error_code::Operation_failed;
    return makeFailureResp<::pm_ui::Uninstall_package_response, ::pm_ui::Uninstall_package_response_AR_Map_failure>(
        code, outcome.error.empty() ? "uninstall failed" : outcome.error);
}

Result<::pm_ui::Get_package_details_response> PackageManagerUiBackend::get_package_details(
    ::logos::sdk::Invocation&, const ::pm_ui::Get_package_details_request& req) {
    const auto* row = catalog_.findRow(req.name, req.repository_url.value_or(""));
    if (!row) {
        return makeFailureResp<::pm_ui::Get_package_details_response, ::pm_ui::Get_package_details_response_AR_Map_failure>(
            ::pm_ui::Error_code::Not_found, "package not found: " + req.name);
    }

    ::pm_ui::Get_package_details_response_AR_Map_available_versions_dependencies_permissions_requirements_row ok;
    ok.row = toWireRow(*row);
    ok.dependencies = renderDependencies(row->dependencies);
    for (const auto& v : row->available_versions) ok.available_versions.push_back(v.version);
    for (const auto& p : extractPackagePermissions(row->modules)) {
        ok.permissions.push_back({p.is_elevated, p.normalized_scope, p.permission_id});
    }
    for (const auto& r : extractPackageRequirements(row->modules)) {
        ok.requirements.push_back({r.cardinality, r.contract_root_hex, r.module_name});
    }

    ::pm_ui::Package_details_loaded_event ev;
    ev.name = ok.row.name;
    ev.display_name = ok.row.display_name;
    ev.version = ok.row.version;
    ev.package_type = ok.row.package_type;
    ev.category = ok.row.category;
    ev.trust_status = ok.row.trust_status;
    ev.signer_fingerprint = ok.row.signer_fingerprint;
    (void)svc_.publish("pm_ui.package_details_loaded_event", ev);

    ::pm_ui::Get_package_details_response resp;
    resp.arm = std::move(ok);
    return resp;
}

Result<::pm_ui::Set_filter_response> PackageManagerUiBackend::set_filter(
    ::logos::sdk::Invocation&, const ::pm_ui::Set_filter_request& req) {
    bool reset_page = false;
    if (req.search_text) {
        search_text_ = *req.search_text;
        reset_page = true;
    }
    if (req.category_index) {
        selected_category_index_ = *req.category_index;
        reset_page = true;
    }
    if (req.type_index) {
        selected_type_index_ = *req.type_index;
        reset_page = true;
    }
    if (req.install_state_filter) {
        install_state_filter_ = *req.install_state_filter;
        reset_page = true;
    }
    if (req.show_unavailable) {
        show_unavailable_ = *req.show_unavailable;
        reset_page = true;
    }
    if (req.sort_role) sort_role_ = *req.sort_role;
    if (req.sort_order) sort_order_ = *req.sort_order;
    if (req.page_size && *req.page_size > 0) page_size_ = *req.page_size;
    if (req.current_page && *req.current_page > 0) {
        current_page_ = *req.current_page;
    } else if (reset_page) {
        current_page_ = 1;
    }

    rebuildAndPublish();
    ::pm_ui::Set_filter_response resp;
    resp.total_packages = total_packages_;
    resp.current_page = current_page_;
    return resp;
}

Result<::pm_ui::Set_category_response> PackageManagerUiBackend::set_category(
    ::logos::sdk::Invocation&, const ::pm_ui::Set_category_request& req) {
    selected_category_index_ = req.category_index;
    current_page_ = 1;
    rebuildAndPublish();
    ::pm_ui::Set_category_response resp;
    resp.selected_category_index = selected_category_index_;
    resp.total_packages = total_packages_;
    return resp;
}

Result<::pm_ui::Set_row_version_response> PackageManagerUiBackend::set_row_version(
    ::logos::sdk::Invocation&, const ::pm_ui::Set_row_version_request& req) {
    auto* row = catalog_.findMutableRow(req.name, req.repository_url.value_or(""));
    if (!row) {
        return makeFailureResp<::pm_ui::Set_row_version_response, ::pm_ui::Set_row_version_response_AR_Map_failure>(
            ::pm_ui::Error_code::Not_found, "package not found");
    }
    selectVersion(*row, req.version_index);
    rebuildAndPublish();
    ::pm_ui::Set_row_version_response_AR_Map_updated_version ok;
    ok.updated = true;
    ok.version = row->version;
    ::pm_ui::Set_row_version_response resp;
    resp.arm = std::move(ok);
    return resp;
}

Result<::pm_ui::Toggle_package_response> PackageManagerUiBackend::toggle_package(
    ::logos::sdk::Invocation&, const ::pm_ui::Toggle_package_request& req) {
    if (auto* row = catalog_.findMutableRow(req.name, req.repository_url.value_or(""))) {
        row->checked = req.checked;
        rebuildAndPublish();
    }
    ::pm_ui::Toggle_package_response resp;
    resp.runnable_actions = runnable_actions_;
    return resp;
}

Result<::pm_ui::Answer_reveal_response> PackageManagerUiBackend::answer_reveal(
    ::logos::sdk::Invocation&, const ::pm_ui::Answer_reveal_request&) {
    ::pm_ui::Answer_reveal_response resp;
    resp.accepted = true;
    return resp;
}

}  // namespace logos::pm_ui_backend
