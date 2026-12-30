#include "PackageManagerBackend.hpp"

#include <logos/installer/core/RowState.hpp>
#include <logos/sdk/cbor.hpp>

#include <algorithm>
#include <optional>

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

constexpr std::string_view kCatalogNotReady = "catalog not available yet";
constexpr std::string_view kNoConsent = "no intents_module route: requests cannot be asked";
constexpr std::string_view kManageRepositoriesIntent = "basecamp.repositories.manage";
constexpr std::string_view kOwnStoreBinding = "local";  // what `package_manager.storage` calls this machine's own store
constexpr std::string_view kNoCatalogueSource = "installed";

// Consent never fails open: with no intents client, nothing is requested.
std::optional<std::string> notConnected(const IPackageManagerClient* pm, const IIntentsClient* intents) {
    if (!pm) return std::string("logos_package_manager route not connected");
    if (!intents) return std::string(kNoConsent);
    return std::nullopt;
}

::pm_ui::Error_code errorCodeOf(const ::logos::sdk::Failure& f) {
    using ::logos::sdk::ErrorCode;
    const std::string msg = f.message.value_or("");
    if (msg.starts_with("trust-blocked")) return ::pm_ui::Error_code::Trust_blocked;
    switch (f.code) {
        case ErrorCode::NotReady: return ::pm_ui::Error_code::Not_ready;
        case ErrorCode::InvalidParams: return ::pm_ui::Error_code::Invalid_request;
        case ErrorCode::Cancelled: return ::pm_ui::Error_code::Cancelled;
        default: break;
    }
    if (msg.starts_with("package-not-found") || msg.starts_with("unknown-handle")) return ::pm_ui::Error_code::Not_found;
    return ::pm_ui::Error_code::Operation_failed;
}

std::string messageOf(const ::logos::sdk::Failure& f, std::string_view fallback) {
    return truncate(f.message.value_or(std::string(fallback)), 512);
}

std::string catalogErrorText(const CatalogClient::CatalogRead& read) {
    using State = CatalogClient::CatalogRead::State;
    switch (read.state) {
        case State::NotConfigured: return "";
        case State::Ok: return "";
        case State::NotReady: return std::string(kCatalogNotReady);
        case State::Failed: break;
    }
    // As the provider gave it: an unlisted host is shown, never retried.
    if (read.detail.empty()) return read.code;
    return read.code + ": " + read.detail;
}

}  // namespace

BackendSettings settingsOf(const ::pm_ui_config::Config& config) {
    BackendSettings settings;
    settings.intents = config.intents;
    if (config.catalog) {
        settings.catalog_provider = config.catalog->provider;
        settings.catalog_locator = config.catalog->locator;
    }
    return settings;
}

struct PackageManagerUiBackend::OwnedClients {
    std::unique_ptr<RoutePackageManagerClient> pm;
    std::unique_ptr<RouteStorageFetchClient> storage_fetch;
    std::unique_ptr<RouteIntentsClient> intents;
};

RouteOptions routeOptionsOf(const BackendSettings& settings) {
    RouteOptions routes;
    if (settings.catalog_provider && !settings.catalog_locator.empty()) {
        RouteClientOptions at_store;
        at_store.provider = ::logos::sdk::RouteProviderAddress{*settings.catalog_provider, std::nullopt};
        routes.storage_fetch = at_store;
    }
    // By contract: a route's provider is named by the id that the Runtime gave it, never by its instance.
    if (settings.intents) routes.intents = RouteClientOptions{};
    return routes;
}

std::unique_ptr<PackageManagerUiBackend> PackageManagerUiBackend::create(const ::logos::sdk::Services& svc,
                                                                         const BackendSettings& settings) {
    const RouteOptions routes = routeOptionsOf(settings);
    auto owned = std::make_unique<OwnedClients>();
    owned->pm = std::make_unique<RoutePackageManagerClient>(svc, routes.package_manager);
    if (routes.storage_fetch) owned->storage_fetch = std::make_unique<RouteStorageFetchClient>(svc, *routes.storage_fetch);
    if (routes.intents) {
        // Package Manager also invokes `basecamp.repositories.manage` (`invoke_intent`, B2).
        owned->intents = std::make_unique<RouteIntentsClient>(svc, *routes.intents, /*with_invoke=*/true);
    }
    return std::unique_ptr<PackageManagerUiBackend>(
        new PackageManagerUiBackend(svc, std::move(owned), settings.catalog_locator));
}

PackageManagerUiBackend::PackageManagerUiBackend(const ::logos::sdk::Services& svc,
                                                 std::unique_ptr<OwnedClients> owned,
                                                 std::vector<std::uint8_t> catalog_locator)
    : PackageManagerUiBackend(svc, owned->pm.get(), owned->storage_fetch.get(), owned->intents.get(),
                              std::move(catalog_locator)) {
    owned_ = std::move(owned);
}

PackageManagerUiBackend::PackageManagerUiBackend(const ::logos::sdk::Services& svc,
                                                 IPackageManagerClient* pm,
                                                 IStorageFetchClient* storage_fetch,
                                                 IIntentsClient* intents,
                                                 std::vector<std::uint8_t> catalog_locator)
    : svc_(svc),
      pm_(pm),
      storage_fetch_(storage_fetch),
      intents_(intents),
      catalog_locator_(std::move(catalog_locator)),
      requests_(pm, intents, &catalog_.trustDocument()) {
    packages_.bind_services_publisher(svc_, "pm_ui.packages_delta_event");
    if (intents_) {
        intents_->setEvents({
            .on_check = [this](const std::string& handle) { onRequestDue(handle); },
        });
    }
}

PackageManagerUiBackend::~PackageManagerUiBackend() {
    // The clients' threads call back into this backend: stop them before anything here goes.
    if (intents_) intents_->setEvents({});
    if (pm_) pm_->stopWatching();
    if (owned_) {
        if (owned_->intents) owned_->intents->close();
        if (owned_->storage_fetch) owned_->storage_fetch->close();
        if (owned_->pm) owned_->pm->close();
    }
}

void PackageManagerUiBackend::setHostVariant(std::string variant) {
    std::lock_guard lock(mu_);
    host_variant_ = std::move(variant);
    if (!host_variant_.empty()) {
        catalog_.setValidVariants({host_variant_});
    } else {
        catalog_.setValidVariants({});
    }
    publishViewStateDelta();
}

void PackageManagerUiBackend::setTrustDocument(::logos::trust::TrustDocument doc, bool loaded) {
    std::lock_guard lock(mu_);
    catalog_.setTrustDocument(std::move(doc), loaded);
    requests_.setTrustDocument(&catalog_.trustDocument());
}

void PackageManagerUiBackend::setOnline(bool online) {
    std::lock_guard lock(mu_);
    online_ = online;
    publishViewStateDelta();
}

void PackageManagerUiBackend::setDownloadStatus(std::string download_source, std::string storage_state) {
    std::lock_guard lock(mu_);
    download_source_ = std::move(download_source);
    storage_state_ = std::move(storage_state);
    publishViewStateDelta();
}

void PackageManagerUiBackend::onInstalledPackagesChanged() {
    std::lock_guard lock(mu_);
    if (!pm_) return;
    (void)refreshLocked();
}

// A request of this backend's is due to be asked about (the intents client's schedule). [Fable, fix round,
// point 1] The question is asked without the backend's lock: it may wait for the call's timeout, and the
// view's calls do not wait behind it. The requester guards its own requests; the lock is taken only to note
// an outcome.
void PackageManagerUiBackend::onRequestDue(const std::string& handle) {
    auto settled = requests_.settle(handle);
    if (!settled) return;
    std::lock_guard lock(mu_);
    noteSettledLocked(*settled);
}

// [G988; SPEC PKG l.1744-1745] The changed event arrives only through a pending watch's own call; the
// client keeps one pending and starts it again when it ends. Each start and each event reads again.
void PackageManagerUiBackend::startWatchLocked() {
    if (watching_ || !pm_) return;
    auto started = pm_->watchInstalledPackages([this] { onInstalledPackagesChanged(); });
    watching_ = started.has_value();
}

::logos::sdk::Result<void> PackageManagerUiBackend::refreshLocked() {
    loading_ = true;
    publishViewStateDelta();
    auto res = catalog_.refresh(*pm_, storage_fetch_, catalog_locator_);
    loading_ = false;
    if (!res) {
        // A read that is not ready is not an empty catalog.
        load_error_ = res.error().code == ::logos::sdk::ErrorCode::NotReady
            ? std::string(kCatalogNotReady)
            : res.error().message.value_or("catalog refresh failed");
        publishViewStateDelta();
        ::pm_ui::Load_failed_event lfe{truncate(load_error_, 512)};
        (void)svc_.publish("pm_ui.load_failed_event", lfe);
        return res;
    }
    loaded_ = true;
    load_error_.clear();
    rebuildAndPublish();
    return {};
}

// The same request, still with the person. The view offers a button until the row says that Basecamp was asked, which waits while the
// list is being read: a second click in that time is this request, not another sheet.
std::optional<PendingRequest> PackageManagerUiBackend::waitingLocked(PendingRequest::Kind kind, const std::string& name,
                                                                       const std::string& version) const {
    const auto it = row_requests_.find(name);
    if (it == row_requests_.end() || it->second.state != RequestState::Waiting || it->second.kind != kind
        || it->second.version != version) return std::nullopt;
    const auto installed = catalog_.installedByName().find(name);
    const bool there = installed != catalog_.installedByName().end();
    if (it->second.doneWith(there, there ? installed->second.version : std::string{})) return std::nullopt;
    return PendingRequest{kind, it->second.handle, name, version};
}

void PackageManagerUiBackend::noteRequestLocked(const PendingRequest& req) {
    if (req.package_name.empty()) return;
    row_requests_[req.package_name] = RowRequest{RequestState::Waiting, req.handle, "waiting for approval", req.kind, req.version};
    rebuildAndPublish();
}

// A request looks into the version before the person is asked: with nothing for this system, its row says so from then on.
void PackageManagerUiBackend::noteRefusedLocked(std::string_view name, std::string_view version,
                                                const ::logos::sdk::Failure& why) {
    catalog_.noteInspection(name, version, why);
    rebuildAndPublish();
}

void PackageManagerUiBackend::noteSettledLocked(const SettledRequest& settled) {
    const auto& o = settled.outcome;
    const auto& r = settled.request;
    RequestState state = RequestState::Failed;
    if (o.approved) state = RequestState::Approved;
    else if (o.resolution == "denied") state = RequestState::Denied;
    else if (o.resolution == "cancelled") state = RequestState::Cancelled;
    else if (o.resolution == "expired") state = RequestState::Expired;
    else if (o.resolution == "unknown") state = RequestState::Unknown;
    std::string message = o.approved                     ? std::string("approved")
                          : state == RequestState::Unknown ? std::string("outcome not known")
                          : (o.resolution.empty() ? "failed" : o.resolution);
    if (!o.error_message.empty()) message += ": " + o.error_message;
    else if (!o.error_code.empty()) message += ": " + o.error_code;

    if (!r.package_name.empty()) {
        auto it = row_requests_.find(r.package_name);
        if (it == row_requests_.end() || it->second.handle == r.handle) {
            row_requests_[r.package_name] = RowRequest{state, r.handle, truncate(message, 512), r.kind, r.version};
        }
        ::pm_ui::Request_settled_event ev;
        ev.handle = truncate(r.handle, 128);
        ev.package = truncate(r.package_name, 128);
        ev.version = truncate(r.version, 128);
        ev.kind = static_cast<std::uint32_t>(r.kind);
        ev.resolution = truncate(o.resolution.empty() ? "failed" : o.resolution, 32);
        ev.approved = o.approved;
        ev.error = truncate(!o.error_message.empty() ? o.error_message : o.error_code, 512);
        (void)svc_.publish("pm_ui.request_settled_event", ev);
    }
    // An approved request is carried out by the shell; the watch brings what it changed. An outcome not
    // known may have been carried out too: read again.
    if (pm_ && (o.approved || state == RequestState::Unknown)) (void)refreshLocked();
    else rebuildAndPublish();
}

void PackageManagerUiBackend::loadSnapshot(const std::vector<CatalogEntryRecord>& catalog,
                                           const std::vector<InstalledPackageInput>& installed,
                                           const std::optional<UiCatalogMetadata>& ui_meta) {
    std::lock_guard lock(mu_);
    catalog_.rebuildRows(catalog, installed, ui_meta);
    loaded_ = true;
    load_error_.clear();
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
    if (row.is_local_only) {
        out.repository_label = "Installed, not in a catalogue";
    } else if (auto it = repo_labels_.find(row.repository_url); it != repo_labels_.end()) {
        out.repository_label = truncate(it->second, 128);
    } else if (!row.repository_name.empty() && row.repository_name != kOwnStoreBinding) {
        out.repository_label = truncate(row.repository_name, 128);
    } else {
        // As Basecamp's settings call it: a catalogue whose files are in this machine's own store.
        out.repository_label = "Offline catalogue";
    }
    // The view makes a section of each source.
    out.source_key = row.is_local_only ? std::string(kNoCatalogueSource)
                                       : truncate(row.source_key.empty() ? kOwnStoreBinding : row.source_key, 512);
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
    out.request_state = 0;
    if (auto it = row_requests_.find(row.name); it != row_requests_.end() && !it->second.doneWith(row.is_installed, row.installed_version)) {
        out.request_state = static_cast<std::uint32_t>(it->second.state);
        out.request_message = truncate(it->second.message, 512);
    }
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

    // What is in no catalogue is the last section, and only then is the list cut into pages.
    FilterResult res = filterAndSortPackages(catalog_.rows(), fc);
    std::stable_partition(res.rows.begin(), res.rows.end(), [](const PackageRowData& r) { return !r.is_local_only; });
    if (page_size_ > 0) {
        const std::size_t begin = std::min<std::size_t>(res.rows.size(), (std::max<std::size_t>(1, current_page_) - 1) * page_size_);
        const std::size_t count = std::min<std::size_t>(page_size_, res.rows.size() - begin);
        res.rows = std::vector<PackageRowData>(res.rows.begin() + static_cast<std::ptrdiff_t>(begin),
                                               res.rows.begin() + static_cast<std::ptrdiff_t>(begin + count));
    }
    total_packages_ = res.total_matched;
    available_here_ = res.available_here_count;

    categories_ = {"All"};
    for (const auto& c : res.categories) categories_.push_back(c);
    if (selected_category_index_ >= categories_.size()) selected_category_index_ = 0;

    available_types_ = {"All"};
    for (const auto& t : res.types) available_types_.push_back(t);
    if (selected_type_index_ >= available_types_.size()) selected_type_index_ = 0;

    runnable_actions_ = computeRunnableActions();
    std::vector<::pm_ui::Package_row> rows;
    rows.reserve(res.rows.size());
    for (const auto& r : res.rows) rows.push_back(toWireRow(r));
    // The same rows in the same places change where they are. A reset has the view build each of them anew: a press on one that is under
    // way never becomes a click, and an open menu goes. The list is read again after every install, often without a change.
    const auto samePlace = [](const ::pm_ui::Package_row& a, const ::pm_ui::Package_row& b) {
        return a.source_key == b.source_key && a.name == b.name && a.repository_url == b.repository_url;
    };
    if (!rows.empty() && std::ranges::equal(packages_.rows(), rows, samePlace)) packages_.update_range(0, std::move(rows));
    else packages_.reset(std::move(rows));
    publishViewStateDelta();
}

void PackageManagerUiBackend::publishViewStateDelta() {
    ::pm_ui::View_state_changed_event ev;
    ev.loading = loading_;
    ev.loaded = loaded_;
    ev.load_error = load_error_;
    ev.waiting_requests = static_cast<std::uint32_t>(requests_.pending().size());
    ev.requests_available = intents_ != nullptr;
    ev.catalog_state = static_cast<std::uint32_t>(catalog_.lastCatalogRead().state);
    ev.catalog_error = truncate(catalogErrorText(catalog_.lastCatalogRead()), 512);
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
    std::lock_guard lock(mu_);
    ::pm_ui::Get_view_state_response resp;
    resp.loading = loading_;
    resp.loaded = loaded_;
    resp.load_error = load_error_;
    resp.waiting_requests = static_cast<std::uint32_t>(requests_.pending().size());
    resp.requests_available = intents_ != nullptr;
    resp.catalog_state = static_cast<std::uint32_t>(catalog_.lastCatalogRead().state);
    resp.catalog_error = truncate(catalogErrorText(catalog_.lastCatalogRead()), 512);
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
    std::lock_guard lock(mu_);
    const auto snap = packages_.snapshot(req.offset.value_or(0), req.limit.value_or(0));
    ::pm_ui::Packages_snapshot_response resp;
    resp.revision = snap.revision;
    resp.total = snap.total_count;
    resp.rows = snap.rows;
    return resp;
}

Result<::pm_ui::Refresh_response> PackageManagerUiBackend::refresh(
    ::logos::sdk::Invocation&, const ::pm_ui::Refresh_request&) {
    std::lock_guard lock(mu_);
    if (!pm_) {
        load_error_ = "logos_package_manager route not connected";
        publishViewStateDelta();
        ::pm_ui::Load_failed_event lfe{load_error_};
        (void)svc_.publish("pm_ui.load_failed_event", lfe);
        return makeFailureResp<::pm_ui::Refresh_response, ::pm_ui::Refresh_response_AR_Map_failure>(
            ::pm_ui::Error_code::Not_connected, load_error_);
    }
    startWatchLocked();
    catalog_.forgetInspections();
    if (auto res = refreshLocked(); !res) {
        return makeFailureResp<::pm_ui::Refresh_response, ::pm_ui::Refresh_response_AR_Map_failure>(
            errorCodeOf(res.error()), load_error_);
    }
    ::pm_ui::Refresh_response_AR_Map_loaded_total_packages ok;
    ok.loaded = loaded_;
    ok.total_packages = total_packages_;
    ::pm_ui::Refresh_response resp;
    resp.arm = std::move(ok);
    return resp;
}

Result<::pm_ui::Resolve_package_response> PackageManagerUiBackend::resolve_package(
    ::logos::sdk::Invocation&, const ::pm_ui::Resolve_package_request& req) {
    std::lock_guard lock(mu_);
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
    ok.ui_app = isUiAppPackage(insp->artifacts, insp->modules) || insp->app_meta.has_value();
    ok.dependencies = renderDependencies(insp->dependencies);
    ok.offered_variants = insp->offered_variants;
    ::pm_ui::Resolve_package_response resp;
    resp.arm = std::move(ok);
    return resp;
}

Result<::pm_ui::Verify_package_response> PackageManagerUiBackend::verify_package(
    ::logos::sdk::Invocation&, const ::pm_ui::Verify_package_request& req) {
    std::lock_guard lock(mu_);
    if (!pm_) {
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
    auto ver = requests_.verifyPackage(req.package, req.version.value_or(""), src);
    if (!ver) {
        return makeFailureResp<::pm_ui::Verify_package_response, ::pm_ui::Verify_package_response_AR_Map_failure>(
            errorCodeOf(ver.error()), ver.error().message.value_or("verification failed"));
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

Result<::pm_ui::Request_install_response> PackageManagerUiBackend::request_install(
    ::logos::sdk::Invocation&, const ::pm_ui::Request_install_request& req) {
    using Resp = ::pm_ui::Request_install_response;
    using Fail = ::pm_ui::Request_install_response_AR_Map_failure;
    std::lock_guard lock(mu_);
    if (auto refusal = notConnected(pm_, intents_)) return makeFailureResp<Resp, Fail>(::pm_ui::Error_code::Not_connected, *refusal);
    // A catalog install: the shell installs the catalog's release; no source is passed.
    std::string version = req.version.value_or("");
    if (version.empty()) {
        if (const auto* row = catalog_.findRow(req.package, req.repository_url.value_or(""))) version = row->version;
    }
    const auto waiting = waitingLocked(PendingRequest::Kind::Install, req.package, version);
    auto asked = waiting ? Result<PendingRequest>(*waiting) : requests_.requestInstall(req.package, version);
    if (!asked) noteRefusedLocked(req.package, version, asked.error());
    if (!asked) return makeFailureResp<Resp, Fail>(errorCodeOf(asked.error()), messageOf(asked.error(), "install request failed"));
    noteRequestLocked(*asked);
    ::pm_ui::Request_install_response_AR_Map_handle_package_version ok;
    ok.package = req.package;
    ok.version = truncate(asked->version, 128);
    ok.handle = truncate(asked->handle, 128);
    Resp resp;
    resp.arm = std::move(ok);
    return resp;
}

Result<::pm_ui::Request_install_from_source_response> PackageManagerUiBackend::request_install_from_source(
    ::logos::sdk::Invocation&, const ::pm_ui::Request_install_from_source_request& req) {
    using Resp = ::pm_ui::Request_install_from_source_response;
    using Fail = ::pm_ui::Request_install_from_source_response_AR_Map_failure;
    std::lock_guard lock(mu_);
    PackageSourceSpec src;
    src.kind = "lgx";
    src.storage = req.storage;
    src.object = req.object;
    // An address only: a file on this machine is refused before anything is asked.
    if (auto refusal = addressRefusal(src); !refusal.empty()) {
        return makeFailureResp<Resp, Fail>(::pm_ui::Error_code::Invalid_request, refusal);
    }
    if (auto refusal = notConnected(pm_, intents_)) return makeFailureResp<Resp, Fail>(::pm_ui::Error_code::Not_connected, *refusal);
    auto asked = requests_.requestInstall(req.package, req.version.value_or(""), src);
    if (!asked) return makeFailureResp<Resp, Fail>(errorCodeOf(asked.error()), messageOf(asked.error(), "install request failed"));
    noteRequestLocked(*asked);
    ::pm_ui::Request_install_from_source_response_AR_Map_handle_package_version ok;
    ok.package = req.package;
    ok.version = truncate(asked->version, 128);
    ok.handle = truncate(asked->handle, 128);
    Resp resp;
    resp.arm = std::move(ok);
    return resp;
}

// [Owner 2026-12-10] The views offer no upgrade until core's (b) store step has one; this path is here
// and tested. It asks `confirm_upgrade`, never `update_package`.
Result<::pm_ui::Request_upgrade_response> PackageManagerUiBackend::request_upgrade(
    ::logos::sdk::Invocation&, const ::pm_ui::Request_upgrade_request& req) {
    using Resp = ::pm_ui::Request_upgrade_response;
    using Fail = ::pm_ui::Request_upgrade_response_AR_Map_failure;
    std::lock_guard lock(mu_);
    if (auto refusal = notConnected(pm_, intents_)) return makeFailureResp<Resp, Fail>(::pm_ui::Error_code::Not_connected, *refusal);
    std::string from_version;
    if (auto it = catalog_.installedByName().find(req.package); it != catalog_.installedByName().end()) {
        from_version = it->second.version;
    }
    if (from_version.empty()) return makeFailureResp<Resp, Fail>(::pm_ui::Error_code::Not_found, "package is not installed");
    std::string to_version = req.target_version.value_or("");
    if (to_version.empty()) {
        if (const auto* row = catalog_.findRow(req.package, req.repository_url.value_or(""))) to_version = row->version;
    }
    if (to_version.empty() || to_version == from_version) {
        return makeFailureResp<Resp, Fail>(::pm_ui::Error_code::Invalid_request, "no other version to upgrade to");
    }
    const auto waiting = waitingLocked(PendingRequest::Kind::Upgrade, req.package, to_version);
    auto asked = waiting ? Result<PendingRequest>(*waiting) : requests_.requestUpgrade(req.package, from_version, to_version);
    if (!asked) noteRefusedLocked(req.package, to_version, asked.error());
    if (!asked) return makeFailureResp<Resp, Fail>(errorCodeOf(asked.error()), messageOf(asked.error(), "upgrade request failed"));
    noteRequestLocked(*asked);
    ::pm_ui::Request_upgrade_response_AR_Map_from_version_handle_package_to_version ok;
    ok.package = req.package;
    ok.from_version = truncate(from_version, 128);
    ok.to_version = truncate(to_version, 128);
    ok.handle = truncate(asked->handle, 128);
    Resp resp;
    resp.arm = std::move(ok);
    return resp;
}

Result<::pm_ui::Request_uninstall_response> PackageManagerUiBackend::request_uninstall(
    ::logos::sdk::Invocation&, const ::pm_ui::Request_uninstall_request& req) {
    using Resp = ::pm_ui::Request_uninstall_response;
    using Fail = ::pm_ui::Request_uninstall_response_AR_Map_failure;
    std::lock_guard lock(mu_);
    if (auto refusal = notConnected(pm_, intents_)) return makeFailureResp<Resp, Fail>(::pm_ui::Error_code::Not_connected, *refusal);
    auto it = catalog_.installedByName().find(req.package);
    if (it == catalog_.installedByName().end()) {
        return makeFailureResp<Resp, Fail>(::pm_ui::Error_code::Not_found, "package is not installed");
    }
    const auto waiting = waitingLocked(PendingRequest::Kind::Uninstall, req.package, it->second.version);
    auto asked = waiting ? Result<PendingRequest>(*waiting) : requests_.requestUninstall(req.package, it->second.version);
    if (!asked) return makeFailureResp<Resp, Fail>(errorCodeOf(asked.error()), messageOf(asked.error(), "uninstall request failed"));
    noteRequestLocked(*asked);
    ::pm_ui::Request_uninstall_response_AR_Map_handle_package_version ok;
    ok.package = req.package;
    ok.version = truncate(asked->version, 128);
    ok.handle = truncate(asked->handle, 128);
    Resp resp;
    resp.arm = std::move(ok);
    return resp;
}

Result<::pm_ui::Cancel_request_response> PackageManagerUiBackend::cancel_request(
    ::logos::sdk::Invocation&, const ::pm_ui::Cancel_request_request& req) {
    using Resp = ::pm_ui::Cancel_request_response;
    using Fail = ::pm_ui::Cancel_request_response_AR_Map_failure;
    std::lock_guard lock(mu_);
    if (!intents_) return makeFailureResp<Resp, Fail>(::pm_ui::Error_code::Not_connected, std::string(kNoConsent));
    auto done = requests_.cancel(req.handle);
    if (!done) return makeFailureResp<Resp, Fail>(errorCodeOf(done.error()), messageOf(done.error(), "cancel failed"));
    ::pm_ui::Cancel_request_response_AR_Map_cancelled ok;
    ok.cancelled = *done;
    Resp resp;
    resp.arm = std::move(ok);
    return resp;
}

Result<::pm_ui::Get_package_details_response> PackageManagerUiBackend::get_package_details(
    ::logos::sdk::Invocation&, const ::pm_ui::Get_package_details_request& req) {
    std::lock_guard lock(mu_);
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
    std::lock_guard lock(mu_);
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
    std::lock_guard lock(mu_);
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
    std::lock_guard lock(mu_);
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
    std::lock_guard lock(mu_);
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

Result<::pm_ui::Manage_repositories_response> PackageManagerUiBackend::manage_repositories(
    ::logos::sdk::Invocation&, const ::pm_ui::Manage_repositories_request&) {
    using Resp = ::pm_ui::Manage_repositories_response;
    using Fail = ::pm_ui::Manage_repositories_response_AR_Map_failure;
    std::lock_guard lock(mu_);
    if (!intents_) return makeFailureResp<Resp, Fail>(::pm_ui::Error_code::Not_connected, std::string(kNoConsent));
    const auto params = ::logos::sdk::cbor::encode(::logos::sdk::cbor::Value::map({}));
    auto asked = requests_.requestIntent(kManageRepositoriesIntent, params);
    if (!asked) {
        return makeFailureResp<Resp, Fail>(
            errorCodeOf(asked.error()), messageOf(asked.error(), "manage repositories request failed"));
    }
    ::pm_ui::Manage_repositories_response_AR_Map_handle ok;
    ok.handle = truncate(asked->handle, 128);
    Resp resp;
    resp.arm = std::move(ok);
    return resp;
}

}  // namespace logos::pm_ui_backend
