// tests/cpp/tst_package_manager_ui_backend.cpp — Unit + C ABI dlopen contract tests
// for `package_manager_ui_backend` (Qt-free, placement: "sandbox", permissions: []).
#include "PackageManagerBackend.hpp"

#include "logos_types.h"

#include <logos/installer/core/Blake3.hpp>
#include <logos/sdk/abi.hpp>
#include <logos/sdk/cbor.hpp>

#include <dlfcn.h>

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <functional>
#include <future>
#include <iostream>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <variant>
#include <vector>

namespace {

using namespace logos::installer;
using namespace logos::pm_ui_backend;
namespace cbor = logos::sdk::cbor;
namespace trust = logos::trust;

int g_failures = 0;
int g_checks = 0;

#define CHECK(cond)                                                                      \
    do {                                                                                 \
        ++g_checks;                                                                      \
        if (!(cond)) {                                                                   \
            std::cerr << "FAIL [" << __FILE__ << ":" << __LINE__ << "]: " #cond << "\n"; \
            ++g_failures;                                                                \
        }                                                                                \
    } while (0)

std::vector<std::uint8_t> makePubKey48(std::uint8_t seed) {
    std::vector<std::uint8_t> pk(48);
    for (std::size_t i = 0; i < 48; ++i) pk[i] = static_cast<std::uint8_t>((seed * 19u + i * 5u) & 0xffu);
    return pk;
}

std::vector<std::uint8_t> bytesOf(std::string_view s) {
    return std::vector<std::uint8_t>(s.begin(), s.end());
}

class FakePm final : public IPackageManagerClient {
public:
    std::vector<CatalogEntryRecord> catalog;
    std::vector<InstalledPackageInput> installed;
    std::vector<std::uint8_t> pk = makePubKey48(7);
    std::optional<logos::sdk::Failure> fail_reads;
    int list_calls = 0;
    int inspections = 0;
    std::string nothing_here;  // the package that has no variant for this system
    int watch_starts = 0;
    std::function<void()> on_changed;

    logos::sdk::Result<std::vector<CatalogEntryRecord>> listPackages(std::string_view) override {
        ++list_calls;
        if (fail_reads) return logos::sdk::unexpected(*fail_reads);
        return catalog;
    }
    logos::sdk::Result<std::vector<InstalledPackageInput>> listInstalledPackages(std::string_view) override {
        if (fail_reads) return logos::sdk::unexpected(*fail_reads);
        return installed;
    }
    logos::sdk::Result<InspectResultRecord> inspectPackage(
        std::string_view package, std::string_view version, const std::optional<PackageSourceSpec>&) override {
        ++inspections;
        if (nothing_here == package)
            return logos::sdk::unexpected(logos::sdk::Failure(logos::sdk::ErrorCode::Module, "incompatible-platform"));
        InspectResultRecord rec;
        rec.package = std::string(package);
        rec.version = version.empty() ? "1.0.0" : std::string(version);
        rec.signing_profile = std::string(trust::kSigningProfileSlhDsa192s);
        rec.signer_kid = bytesOf("logos-2026");
        rec.signer_public_key = pk;
        rec.manifest_digest = "0123456789abcdef";
        rec.offered_variants = {"linux-x86_64", "darwin-arm64"};
        if (package == "storage-ui") {
            rec.artifacts.push_back({.id = "basecamp-app-meta", .kind = "data"});
            BasecampAppMeta m;
            m.display_name = "Storage App";
            m.description = "Decentralized storage UI";
            m.category = "Storage";
            m.backend_module = "storage_ui_backend";
            rec.app_meta = m;
        }
        ModuleDeclarationInfo mod;
        mod.module_name = std::string(package) + "_backend";
        mod.requested_permissions.push_back({.permission = "net-outbound", .constraints_cbor = {}, .constraints_summary = "tcp/443", .reason = "Fetch releases"});
        rec.modules.push_back(mod);
        return rec;
    }
    logos::sdk::Result<void> watchInstalledPackages(std::function<void()> cb) override {
        ++watch_starts;
        on_changed = std::move(cb);
        return {};
    }
    void stopWatching() noexcept override { on_changed = nullptr; }
};

class FakeFetch final : public IStorageFetchClient {
public:
    std::vector<std::vector<std::uint8_t>> asked;
    std::optional<FetchFailure> fail;
    std::vector<std::uint8_t> object;
    logos::sdk::Result<StatAnswer> statObject(std::span<const std::uint8_t> locator) override {
        asked.emplace_back(locator.begin(), locator.end());
        if (fail) return StatAnswer{0, fail};
        return StatAnswer{object.size(), std::nullopt};
    }
    logos::sdk::Result<ReadAnswer> readObject(std::span<const std::uint8_t> locator, std::uint64_t offset,
                                              std::uint32_t length) override {
        asked.emplace_back(locator.begin(), locator.end());
        if (fail) return ReadAnswer{{}, fail};
        const auto end = std::min<std::uint64_t>(object.size(), offset + length);
        return ReadAnswer{std::vector<std::uint8_t>(object.begin() + static_cast<std::ptrdiff_t>(offset),
                                                    object.begin() + static_cast<std::ptrdiff_t>(end)),
                          std::nullopt};
    }
};

class FakeIntents final : public IIntentsClient {
public:
    std::vector<InstallRequestFields> installs;
    std::vector<UpgradeRequestFields> upgrades;
    std::vector<UninstallRequestFields> uninstalls;
    std::vector<std::string> invoked_intents;
    std::vector<std::string> cancelled;
    std::map<std::string, IntentOutcomeRecord> outcomes;
    std::map<std::string, logos::sdk::Failure> failures;  // no answer, or intents_module's failure answer
    std::function<void()> while_asked;                     // runs inside `getIntentResult`, the question out
    Events events;
    int seq = 0;

    IntentTicket next() {
        ++seq;
        return IntentTicket{"h" + std::to_string(seq), "r" + std::to_string(seq), false};
    }
    logos::sdk::Result<IntentTicket> confirmInstall(const InstallRequestFields& f) override {
        installs.push_back(f);
        return next();
    }
    logos::sdk::Result<IntentTicket> confirmUpgrade(const UpgradeRequestFields& f) override {
        upgrades.push_back(f);
        return next();
    }
    logos::sdk::Result<IntentTicket> confirmUninstall(const UninstallRequestFields& f) override {
        uninstalls.push_back(f);
        return next();
    }
    logos::sdk::Result<IntentTicket> invokeIntent(std::string_view intent, std::span<const std::uint8_t>, std::string_view) override {
        invoked_intents.emplace_back(intent);
        return next();
    }
    logos::sdk::Result<IntentOutcomeRecord> getIntentResult(std::string_view handle, std::string_view) override {
        if (while_asked) while_asked();
        if (auto f = failures.find(std::string(handle)); f != failures.end()) return logos::sdk::unexpected(f->second);
        auto it = outcomes.find(std::string(handle));
        if (it == outcomes.end()) return IntentOutcomeRecord{};
        return it->second;
    }
    logos::sdk::Result<bool> cancelIntent(std::string_view handle, std::string_view) override {
        cancelled.emplace_back(handle);
        return true;
    }
    void setEvents(Events e) override { events = std::move(e); }
};

template <class Arm, class Resp>
const Arm* armOf(const logos::sdk::Result<Resp>& r) {
    return r ? std::get_if<Arm>(&r->arm) : nullptr;
}
template <class Resp>
std::optional<::pm_ui::Error_code> failureOf(const logos::sdk::Result<Resp>& r) {
    if (!r) return std::nullopt;
    return std::visit(
        [](const auto& a) -> std::optional<::pm_ui::Error_code> {
            if constexpr (requires { a.failure.code; }) return a.failure.code;
            else return std::nullopt;
        },
        r->arm);
}

std::optional<::pm_ui::Package_row> rowNamed(PackageManagerUiBackend& b, logos::sdk::Invocation& inv, std::string_view name) {
    auto snap = b.packages_snapshot(inv, {});
    if (!snap) return std::nullopt;
    for (const auto& r : snap->rows) if (r.name == name) return r;
    return std::nullopt;
}

trust::TrustDocument trustFor(const FakePm& pm) {
    trust::TrustDocument doc;
    doc.revision = 1;
    doc.anchors = {{.kid = bytesOf("logos-2026"), .public_key = pm.pk, .packages = {"storage-module", "storage-ui"}, .development = false, .display_name = "Logos"}};
    return doc;
}

void seedCatalog(FakePm& pm) {
    pm.catalog.push_back({.package = "storage-ui", .version = "1.1.0", .source = {.kind = "lgx", .storage = "https", .object = bytesOf("https://releases.logos.co/storage-ui.lgx")}});
    pm.catalog.push_back({.package = "storage-module", .version = "2.0.0", .source = {.kind = "lgx", .storage = "logos-storage", .object = bytesOf("zDv...")}});
}

void testReads() {
    std::cout << "[reads] the list, the watch, and nothing shown as empty that was not read...\n";
    FakePm pm;
    seedCatalog(pm);
    FakeIntents intents;
    logos::sdk::Services svc{};
    logos::sdk::Invocation inv(svc);
    PackageManagerUiBackend backend(svc, &pm, nullptr, &intents);
    backend.setTrustDocument(trustFor(pm), true);

    auto ref = backend.refresh(inv, {});
    const auto* loaded = armOf<::pm_ui::Refresh_response_AR_Map_loaded_total_packages>(ref);
    CHECK(loaded && loaded->total_packages == 2);
    auto vs = backend.get_view_state(inv, {});
    CHECK(vs && vs->loaded && vs->total_packages == 2 && vs->requests_available && vs->waiting_requests == 0);
    CHECK(vs && vs->catalog_state == 0);  // no locator configured

    // The watch is started once and each event reads again.
    CHECK(pm.watch_starts == 1);
    (void)backend.refresh(inv, {});
    CHECK(pm.watch_starts == 1);
    const int before = pm.list_calls;
    CHECK(pm.on_changed != nullptr);
    if (pm.on_changed) pm.on_changed();
    CHECK(pm.list_calls == before + 1);

    // Resolve distinguishes UI app via `basecamp-app-meta`
    auto res_ui = backend.resolve_package(inv, {.package = "storage-ui"});
    CHECK(res_ui && std::get<::pm_ui::Resolve_package_response_AR_Map_dependencies_manifest_digest_offered_variants_package_ui_app_version>(res_ui->arm).ui_app);

    // Verify separates authenticated facts from untrusted claims (BC-C5)
    auto ver = backend.verify_package(inv, {.package = "storage-ui"});
    const auto* ver_ok = armOf<::pm_ui::Verify_package_response_AR_Map_authenticated_untrusted_claims>(ver);
    CHECK(ver_ok && ver_ok->authenticated.trust_status == "trusted");
    CHECK(ver_ok && ver_ok->authenticated.signer_kid == "logos-2026");
    CHECK(ver_ok && ver_ok->untrusted_claims.claimed_display_name == "Storage App");

    // [Fable F4] A view's source is refused as a request's is, before anything is inspected.
    {
        const int inspected = pm.inspections;
        for (const auto& [storage, object] : std::vector<std::pair<std::string, std::string>>{
                 {"local", "x.lgx"}, {"https", "file:///home/me/x.lgx"}, {"logos-storage", "/nix/store/0000-x/x.lgx"}}) {
            auto v = backend.verify_package(inv, {.object = bytesOf(object), .package = "storage-ui",
                                                  .source_kind = ::pm_ui::Source_kind::Lgx, .storage = storage});
            CHECK(failureOf(v) == ::pm_ui::Error_code::Invalid_request);
        }
        auto vnix = backend.verify_package(inv, {.object = bytesOf("github:x/y"), .package = "storage-ui",
                                                 .source_kind = ::pm_ui::Source_kind::Nix, .storage = std::string("x")});
        CHECK(failureOf(vnix) == ::pm_ui::Error_code::Invalid_request);
        CHECK(pm.inspections == inspected);
        auto vaddr = backend.verify_package(inv, {.object = bytesOf("https://releases.logos.co/storage-ui.lgx"),
                                                  .package = "storage-ui", .source_kind = ::pm_ui::Source_kind::Lgx,
                                                  .storage = std::string("https")});
        CHECK((armOf<::pm_ui::Verify_package_response_AR_Map_authenticated_untrusted_claims>(vaddr) != nullptr));
        CHECK(pm.inspections == inspected + 1);
    }

    auto flt = backend.set_filter(inv, {.search_text = std::string("storage-ui")});
    CHECK(flt && flt->total_packages == 1);

    // Control: no Package Manager client is `not-connected`, never an empty list.
    PackageManagerUiBackend none(svc, nullptr, nullptr, &intents);
    auto nref = none.refresh(inv, {});
    CHECK(failureOf(nref) == ::pm_ui::Error_code::Not_connected);
    auto nvs = none.get_view_state(inv, {});
    CHECK(nvs && !nvs->loaded && !nvs->load_error.empty());

    // A read that is not ready: "catalog not available yet", not an empty catalog.
    FakePm starting;
    starting.fail_reads = logos::sdk::Failure(logos::sdk::ErrorCode::NotReady, "starting");
    PackageManagerUiBackend early(svc, &starting, nullptr, &intents);
    auto eref = early.refresh(inv, {});
    CHECK(failureOf(eref) == ::pm_ui::Error_code::Not_ready);
    auto evs = early.get_view_state(inv, {});
    CHECK(evs && !evs->loaded && evs->load_error == "catalog not available yet");
}

void testCatalogLocator() {
    std::cout << "[catalog] the configured locator only, its failures as given...\n";
    FakePm pm;
    seedCatalog(pm);
    FakeIntents intents;
    logos::sdk::Services svc{};
    logos::sdk::Invocation inv(svc);
    UiCatalogMetadata meta;
    meta.sequence = 3;
    UiCatalogMetadataEntry e;
    e.package = "storage-ui";
    e.version = "1.1.0";
    e.display_name = "Storage";
    e.standalone_source = PackageSourceSpec{.kind = "lgx", .storage = "https", .object = bytesOf("https://elsewhere.example/ui.cbor")};
    meta.entries.push_back(e);
    const auto locator = bytesOf("https://catalog.logos.co/ui-catalog.cbor");

    FakeFetch fetch;
    fetch.object = encodeUiCatalogMetadataCbor(meta);
    PackageManagerUiBackend configured(svc, &pm, &fetch, &intents, locator);
    CHECK(configured.refresh(inv, {}).has_value());
    CHECK(!fetch.asked.empty());
    for (const auto& l : fetch.asked) CHECK(l == locator);
    auto vs = configured.get_view_state(inv, {});
    CHECK(vs && vs->catalog_state == 1 && vs->catalog_error.empty());
    auto row = rowNamed(configured, inv, "storage-ui");
    CHECK(row && row->display_name == "Storage");

    // Control: with no locator configured nothing is fetched, whatever the catalog names.
    FakeFetch idle;
    idle.object = fetch.object;
    PackageManagerUiBackend unconfigured(svc, &pm, &idle, &intents);
    CHECK(unconfigured.refresh(inv, {}).has_value());
    CHECK(idle.asked.empty());

    FakeFetch notready;
    notready.fail = FetchFailure{"not-ready", "starting"};
    PackageManagerUiBackend early(svc, &pm, &notready, &intents, locator);
    CHECK(early.refresh(inv, {}).has_value());
    auto evs = early.get_view_state(inv, {});
    CHECK(evs && evs->catalog_state == 2 && evs->catalog_error == "catalog not available yet");

    FakeFetch unlisted;
    unlisted.fail = FetchFailure{"unavailable", "host not in allowed_hosts"};
    PackageManagerUiBackend refused(svc, &pm, &unlisted, &intents, locator);
    CHECK(refused.refresh(inv, {}).has_value());
    auto rvs = refused.get_view_state(inv, {});
    CHECK(rvs && rvs->catalog_state == 3 && rvs->catalog_error == "unavailable: host not in allowed_hosts");
    CHECK(unlisted.asked.size() == 1);  // asked once, never again
}

void testRequests() {
    std::cout << "[requests] confirmations to the person, answered with a handle...\n";
    FakePm pm;
    seedCatalog(pm);
    FakeIntents intents;
    logos::sdk::Services svc{};
    logos::sdk::Invocation inv(svc);
    PackageManagerUiBackend backend(svc, &pm, nullptr, &intents);
    backend.setTrustDocument(trustFor(pm), true);
    CHECK(backend.refresh(inv, {}).has_value());

    auto inst = backend.request_install(inv, {.package = "storage-ui"});
    const auto* asked = armOf<::pm_ui::Request_install_response_AR_Map_handle_package_version>(inst);
    CHECK(asked && asked->handle == "h1" && asked->version == "1.1.0");
    CHECK(intents.installs.size() == 1);
    if (!intents.installs.empty()) {
        const auto& f = intents.installs[0];
        CHECK(f.package_name == "storage-ui" && f.version == "1.1.0");
        CHECK(!f.signer_kid.empty());
        CHECK(f.requested_permissions == std::vector<std::string>{"net-outbound"});
        CHECK(!f.source.has_value());  // a catalog install names no source
    }
    auto row = rowNamed(backend, inv, "storage-ui");
    CHECK(row && row->request_state == 1 && row->request_message == "waiting for approval");
    auto vs = backend.get_view_state(inv, {});
    CHECK(vs && vs->waiting_requests == 1);

    // Settled: the outcome, pulled once intents_module names the handle.
    intents.outcomes["h1"] = IntentOutcomeRecord{.resolved = true, .approved = false, .resolution = "denied"};
    CHECK(static_cast<bool>(intents.events.on_check));
    if (intents.events.on_check) intents.events.on_check("h1");
    row = rowNamed(backend, inv, "storage-ui");
    CHECK(row && row->request_state == 3 && row->request_message == "denied");
    vs = backend.get_view_state(inv, {});
    CHECK(vs && vs->waiting_requests == 0);

    // A version that has nothing for this system: refused before anybody is asked, and its row says so, until the person
    // asks to read the list again.
    CHECK(row && row->row_action == 0 && row->not_available_reason == 0);
    pm.nothing_here = "storage-ui";
    CHECK(failureOf(backend.request_install(inv, {.package = "storage-ui"})).has_value());
    row = rowNamed(backend, inv, "storage-ui");
    CHECK(row && row->row_action == 5 && row->not_available_reason == 3);
    pm.nothing_here.clear();
    CHECK(backend.refresh(inv, {}).has_value());
    row = rowNamed(backend, inv, "storage-ui");
    CHECK(row && row->row_action == 0 && row->not_available_reason == 0);
    CHECK(intents.installs.size() == 1);

    // From an address: passed as given. A file on this machine is refused before anything is asked.
    auto src = backend.request_install_from_source(inv, {
        .object = bytesOf("https://releases.logos.co/delivery-demo-1.0.0.lgx"),
        .package = "delivery-demo",
        .storage = "https",
        .version = "1.0.0",
    });
    CHECK((armOf<::pm_ui::Request_install_from_source_response_AR_Map_handle_package_version>(src) != nullptr));
    CHECK(intents.installs.size() == 2 && intents.installs[1].source &&
          intents.installs[1].source->object == bytesOf("https://releases.logos.co/delivery-demo-1.0.0.lgx"));
    auto local = backend.request_install_from_source(inv, {.object = bytesOf("/home/me/x.lgx"), .package = "x", .storage = "local"});
    CHECK(failureOf(local) == ::pm_ui::Error_code::Invalid_request);
    auto file = backend.request_install_from_source(inv, {.object = bytesOf("file:///home/me/x.lgx"), .package = "x", .storage = "https"});
    CHECK(failureOf(file) == ::pm_ui::Error_code::Invalid_request);
    CHECK(intents.installs.size() == 2);

    // Upgrade: `confirm_upgrade` from the installed version, never the store's `update_package`.
    InstalledPackageInput old;
    old.name = "storage-ui";
    old.version = "1.0.0";
    old.signer_kid = bytesOf("logos-2026");
    old.signer_public_key = pm.pk;
    pm.installed = {old};
    CHECK(backend.refresh(inv, {}).has_value());
    auto up = backend.request_upgrade(inv, {.package = "storage-ui"});
    const auto* up_ok = armOf<::pm_ui::Request_upgrade_response_AR_Map_from_version_handle_package_to_version>(up);
    CHECK(up_ok && up_ok->from_version == "1.0.0" && up_ok->to_version == "1.1.0");
    CHECK(intents.upgrades.size() == 1 && intents.upgrades[0].from_version == "1.0.0" && intents.upgrades[0].to_version == "1.1.0");
    auto same = backend.request_upgrade(inv, {.package = "storage-ui", .target_version = std::string("1.0.0")});
    CHECK(failureOf(same) == ::pm_ui::Error_code::Invalid_request);

    auto un = backend.request_uninstall(inv, {.package = "storage-ui"});
    const auto* un_ok = armOf<::pm_ui::Request_uninstall_response_AR_Map_handle_package_version>(un);
    CHECK(un_ok && un_ok->version == "1.0.0");
    CHECK(intents.uninstalls.size() == 1 && intents.uninstalls[0].package_name == "storage-ui");
    auto not_inst = backend.request_uninstall(inv, {.package = "storage-module"});
    CHECK(failureOf(not_inst) == ::pm_ui::Error_code::Not_found);

    if (un_ok) {
        auto c = backend.cancel_request(inv, {.handle = un_ok->handle});
        CHECK((armOf<::pm_ui::Cancel_request_response_AR_Map_cancelled>(c) != nullptr));
        CHECK(!intents.cancelled.empty() && intents.cancelled.back() == un_ok->handle);
    }

    // An approval is followed by a read: the shell carried it out.
    const int reads = pm.list_calls;
    if (up_ok) {
        intents.outcomes[up_ok->handle] = IntentOutcomeRecord{.resolved = true, .approved = true, .resolution = "approved"};
        if (intents.events.on_check) intents.events.on_check(up_ok->handle);
    }
    CHECK(pm.list_calls > reads);

    // [Fable F2] intents_module no longer knows a request: the outcome is not known, never "failed", and the
    // list is read again (the shell may have carried it out). A call with no answer changes nothing.
    if (un_ok) {
        intents.failures[un_ok->handle] = logos::sdk::Failure(logos::sdk::ErrorCode::Transport, "route ended");
        if (intents.events.on_check) intents.events.on_check(un_ok->handle);
        auto still = rowNamed(backend, inv, "storage-ui");
        CHECK(still && still->request_state == 1);
        const int before_unknown = pm.list_calls;
        intents.failures[un_ok->handle] = logos::sdk::Failure(logos::sdk::ErrorCode::Module, "unknown-handle");
        if (intents.events.on_check) intents.events.on_check(un_ok->handle);
        auto lost = rowNamed(backend, inv, "storage-ui");
        CHECK(lost && lost->request_state == 7 && lost->request_message.starts_with("outcome not known"));
        CHECK(pm.list_calls > before_unknown);
    }

    // [Fable, fix round, point 1] The backend's lock is not held while a request is asked about: a view call
    // answers while the question is out (before, it waited for the question's answer or its timeout).
    {
        auto again = backend.request_uninstall(inv, {.package = "storage-ui"});
        const auto* again_ok = armOf<::pm_ui::Request_uninstall_response_AR_Map_handle_package_version>(again);
        CHECK(again_ok != nullptr);
        std::future<bool> view_call;
        bool answered_while_out = false;
        intents.while_asked = [&] {
            view_call = std::async(std::launch::async, [&] { return rowNamed(backend, inv, "storage-ui").has_value(); });
            answered_while_out = view_call.wait_for(std::chrono::seconds(3)) == std::future_status::ready;
        };
        if (again_ok && intents.events.on_check) intents.events.on_check(again_ok->handle);
        intents.while_asked = nullptr;
        CHECK(view_call.valid() && view_call.get());
        CHECK(answered_while_out);
    }

    // Manage Repositories routes through intents_module (`basecamp.repositories.manage`, B2).
    {
        auto mr = backend.manage_repositories(inv, {});
        const auto* mr_ok = armOf<::pm_ui::Manage_repositories_response_AR_Map_handle>(mr);
        CHECK(mr_ok != nullptr && !mr_ok->handle.empty());
        CHECK(intents.invoked_intents.size() == 1 && intents.invoked_intents[0] == "basecamp.repositories.manage");
    }

    // Control: no intents client, no request; consent never fails open.
    FakePm pm2;
    seedCatalog(pm2);
    PackageManagerUiBackend alone(svc, &pm2, nullptr, nullptr);
    CHECK(alone.refresh(inv, {}).has_value());
    auto vs2 = alone.get_view_state(inv, {});
    CHECK(vs2 && !vs2->requests_available);
    CHECK(failureOf(alone.request_install(inv, {.package = "storage-ui"})) == ::pm_ui::Error_code::Not_connected);
    CHECK(failureOf(alone.request_install_from_source(inv, {.object = bytesOf("https://releases.logos.co/a.lgx"), .package = "a", .storage = "https"})) ==
          ::pm_ui::Error_code::Not_connected);
    CHECK(failureOf(alone.request_uninstall(inv, {.package = "storage-ui"})) == ::pm_ui::Error_code::Not_connected);
    CHECK(failureOf(alone.request_upgrade(inv, {.package = "storage-ui"})) == ::pm_ui::Error_code::Not_connected);
    CHECK(failureOf(alone.cancel_request(inv, {.handle = "h1"})) == ::pm_ui::Error_code::Not_connected);
    CHECK(failureOf(alone.manage_repositories(inv, {})) == ::pm_ui::Error_code::Not_connected);
}

// The person said yes and Basecamp did it: the watch brings the package before the request's answer is read. The row must not wait on.
void testDoneBeforeItsAnswer() {
    std::cout << "[requests] nothing waits once what was asked for is there...\n";
    FakePm pm;
    seedCatalog(pm);
    FakeIntents intents;
    logos::sdk::Services svc{};
    logos::sdk::Invocation inv(svc);
    PackageManagerUiBackend backend(svc, &pm, nullptr, &intents);
    CHECK(backend.refresh(inv, {}).has_value());

    CHECK(backend.request_install(inv, {.package = "storage-ui"}).has_value());
    auto row = rowNamed(backend, inv, "storage-ui");
    CHECK(row && row->request_state == 1 && !row->installed);

    // Another change of the list, the request still with Basecamp.
    if (pm.on_changed) pm.on_changed();
    row = rowNamed(backend, inv, "storage-ui");
    CHECK(row && row->request_state == 1);

    InstalledPackageInput storage;
    storage.name = "storage-ui";
    storage.version = "1.1.0";
    storage.install_type = "user";
    pm.installed = {storage};
    if (pm.on_changed) pm.on_changed();
    row = rowNamed(backend, inv, "storage-ui");
    CHECK(row && row->installed && row->can_uninstall && row->request_state == 0);

    CHECK(backend.request_uninstall(inv, {.package = "storage-ui"}).has_value());
    row = rowNamed(backend, inv, "storage-ui");
    CHECK(row && row->installed && row->request_state == 1);
    pm.installed.clear();
    if (pm.on_changed) pm.on_changed();
    row = rowNamed(backend, inv, "storage-ui");
    CHECK(row && !row->installed && row->request_state == 0);
}

// Two clicks, the second before the row said that Basecamp was asked: one request, and one sheet. Once it is done or answered, the next
// click asks again.
void testTheSecondClick() {
    std::cout << "[requests] a second click is the same request...\n";
    FakePm pm;
    seedCatalog(pm);
    FakeIntents intents;
    logos::sdk::Services svc{};
    logos::sdk::Invocation inv(svc);
    PackageManagerUiBackend backend(svc, &pm, nullptr, &intents);
    CHECK(backend.refresh(inv, {}).has_value());
    const auto install = [&]() -> std::string {
        auto r = backend.request_install(inv, {.package = "storage-ui"});
        const auto* ok = armOf<::pm_ui::Request_install_response_AR_Map_handle_package_version>(r);
        return ok ? ok->handle + " " + ok->version : "";
    };
    const auto uninstall = [&]() -> std::string {
        auto r = backend.request_uninstall(inv, {.package = "storage-ui"});
        const auto* ok = armOf<::pm_ui::Request_uninstall_response_AR_Map_handle_package_version>(r);
        return ok ? ok->handle + " " + ok->version : "";
    };
    const auto answer = [&](const std::string& handle, const char* resolution) {
        intents.outcomes[handle] = IntentOutcomeRecord{.resolved = true, .approved = false, .resolution = resolution};
        if (intents.events.on_check) intents.events.on_check(handle);
    };

    CHECK(install() == "h1 1.1.0");
    CHECK(install() == "h1 1.1.0");
    CHECK(intents.installs.size() == 1);
    auto row = rowNamed(backend, inv, "storage-ui");
    CHECK(row && row->request_state == 1);
    // Another version is another request.
    CHECK(backend.request_install(inv, {.package = "storage-ui", .version = std::string("1.0.0")}).has_value());
    CHECK(intents.installs.size() == 2);
    answer("h2", "denied");
    CHECK(install() == "h3 1.1.0");
    CHECK(intents.installs.size() == 3);

    // There, and its answer not read yet: Uninstall is offered, and a request of its own.
    InstalledPackageInput there;
    there.name = "storage-ui";
    there.version = "1.1.0";
    there.install_type = "user";
    pm.installed = {there};
    if (pm.on_changed) pm.on_changed();
    CHECK(uninstall() == "h4 1.1.0");
    CHECK(uninstall() == "h4 1.1.0");
    CHECK(intents.uninstalls.size() == 1);
    answer("h4", "cancelled");
    CHECK(uninstall() == "h5 1.1.0");
    CHECK(intents.uninstalls.size() == 2);
}

// What the view is told to do with its rows. One that is only changed keeps its place, and whatever a person is doing to it.
void testRowsStayWhereTheyAre() {
    std::cout << "[rows] what is still in its place is changed there...\n";
    FakePm pm;
    seedCatalog(pm);
    FakeIntents intents;
    std::string told;
    logos_module_init_input_t instance{};
    instance.publish_user_data = &told;
    instance.publish = [](void* told_to, const char* event, const std::uint8_t* data, std::size_t size) -> logos_error_code_t {
        if (std::string_view(event) != "pm_ui.packages_delta_event") return LOGOS_OK;
        const auto delta = cbor::decode({data, size});
        const auto* ops = delta ? delta->find("ops") : nullptr;
        for (std::size_t i = 0; ops && i < ops->items().size(); ++i)
            *static_cast<std::string*>(told_to) += std::string(ops->items()[i].find("op")->text_view()) + " ";
        return LOGOS_OK;
    };
    const auto core = std::make_shared<logos::sdk::detail::InstanceCore>(instance, false);
    logos::sdk::Services svc(core.get());
    logos::sdk::Invocation inv(svc);
    PackageManagerUiBackend backend(svc, &pm, nullptr, &intents);
    const auto after = [&](const auto& change) { told.clear(); change(); return told; };
    CHECK(after([&] { CHECK(backend.refresh(inv, {}).has_value()); }) == "reset ");
    CHECK(after([&] { CHECK(backend.refresh(inv, {}).has_value()); }) == "update ");
    CHECK(after([&] { CHECK(backend.request_install(inv, {.package = "storage-ui"}).has_value()); }) == "update ");
    auto row = rowNamed(backend, inv, "storage-ui");
    CHECK(row && row->request_state == 1);

    InstalledPackageInput there;
    there.name = "storage-ui";
    there.version = "1.1.0";
    there.install_type = "user";
    pm.installed = {there};
    CHECK(after([&] { if (pm.on_changed) pm.on_changed(); }) == "update ");
    row = rowNamed(backend, inv, "storage-ui");
    CHECK(row && row->installed && row->request_state == 0);

    // Fewer rows, and as many again of others: nothing is where it was.
    CHECK(after([&] { CHECK(backend.set_filter(inv, {.search_text = "storage-module"}).has_value()); }) == "reset ");
    CHECK(after([&] { CHECK(backend.set_filter(inv, {.search_text = "nothing has this name"}).has_value()); }) == "reset ");
    CHECK(after([&] { CHECK(backend.refresh(inv, {}).has_value()); }) == "reset ");
}

// The same package in three catalogues, one of them without a repository's address: what is asked for is the version of the row that was
// pressed, and its details are that row's.
void testTheRowThatWasPressed() {
    std::cout << "[requests] a package of three catalogues, one without an address...\n";
    FakePm pm;
    const auto source = PackageSourceSpec{.kind = "lgx", .storage = "https", .object = bytesOf("https://x.example/s.lgx")};
    for (const char* version : {"1.1.0", "1.0.0", "0.9.0"}) {
        pm.catalog.push_back({.package = "storage-ui", .version = version, .source = {.kind = "lgx", .storage = "https", .object = source.object}});
    }
    FakeIntents intents;
    logos::sdk::Services svc{};
    logos::sdk::Invocation inv(svc);
    PackageManagerUiBackend backend(svc, &pm, nullptr, &intents);

    const std::string online = "https://catalog.logos.co/repo.json";
    const std::string other = "https://other.example/repo.json";
    UiCatalogMetadata meta;
    const auto entry = [&](std::string version, std::string repository_url) {
        UiCatalogMetadataEntry e;
        e.package = "storage-ui";
        e.version = std::move(version);
        e.repository_url = std::move(repository_url);
        e.standalone_source = source;
        meta.entries.push_back(e);
    };
    entry("1.1.0", online);
    entry("1.0.0", "");
    entry("0.9.0", other);
    backend.loadSnapshot(pm.catalog, {}, meta);

    std::map<std::string, std::string> by_address;
    auto snap = backend.packages_snapshot(inv, {});
    CHECK(snap.has_value());
    if (snap) for (const auto& r : snap->rows) by_address[r.repository_url] = r.version;
    CHECK((by_address == std::map<std::string, std::string>{{"", "1.0.0"}, {online, "1.1.0"}, {other, "0.9.0"}}));

    for (const auto& [address, version] : by_address) {
        auto details = backend.get_package_details(inv, {.name = "storage-ui", .repository_url = address});
        const auto* shown = armOf<::pm_ui::Get_package_details_response_AR_Map_available_versions_dependencies_permissions_requirements_row>(details);
        CHECK(shown && shown->row.repository_url == address && shown->row.version == version);
        // As the page asks: with the row's version, and its address even where that is empty.
        CHECK(backend.request_install(inv, {.package = "storage-ui", .repository_url = address, .version = version}).has_value());
        CHECK(!intents.installs.empty() && intents.installs.back().version == version);
        CHECK(backend.request_install(inv, {.package = "storage-ui", .repository_url = address}).has_value());
        CHECK(!intents.installs.empty() && intents.installs.back().version == version);
    }
    // Each was asked for twice, which is one request.
    CHECK(intents.installs.size() == 3);
}

// The sources, as a person reads them: the offline catalogue by the name that Basecamp's settings give it, a repository by its own, and
// last what is installed and in no catalogue. On every page of a long list.
void testSections() {
    std::cout << "[sections] by where the packages come from...\n";
    FakePm pm;
    FakeIntents intents;
    logos::sdk::Services svc{};
    logos::sdk::Invocation inv(svc);
    PackageManagerUiBackend backend(svc, &pm, nullptr, &intents);
    using Rows = std::vector<std::string>;
    const auto listed = [&] {
        Rows out;
        std::string source;
        auto snap = backend.packages_snapshot(inv, {});
        if (snap) for (const auto& r : snap->rows) {
            if (r.source_key != source) out.push_back("# " + r.repository_label);
            source = r.source_key;
            out.push_back(r.name);
        }
        return out;
    };

    InstalledPackageInput chat;
    chat.name = "chat-ui";
    chat.version = "0.9.0";
    chat.install_type = "user";
    const auto offered = [](std::string storage) {
        std::vector<CatalogEntryRecord> out;
        for (const char* name : {"storage-ui", "wallet-ui"}) {
            out.push_back({.package = name, .version = "2.0.0", .source = {.kind = "lgx", .storage = storage, .object = bytesOf(name)}});
        }
        return out;
    };
    // By name "chat-ui" is the first, and still it is after the others: its section is the last.
    backend.loadSnapshot(offered("local"), {chat}, std::nullopt);
    CHECK((listed() == Rows{"# Offline catalogue", "storage-ui", "wallet-ui", "# Installed, not in a catalogue", "chat-ui"}));
    CHECK(backend.set_filter(inv, {.page_size = 2}).has_value());
    CHECK((listed() == Rows{"# Offline catalogue", "storage-ui", "wallet-ui"}));
    CHECK(backend.set_filter(inv, {.current_page = 2}).has_value());
    CHECK((listed() == Rows{"# Installed, not in a catalogue", "chat-ui"}));
    CHECK(backend.set_filter(inv, {.current_page = 9}).has_value());
    CHECK(listed().empty());
    auto vs = backend.get_view_state(inv, {});
    CHECK(vs && vs->total_packages == 3);
    CHECK(backend.set_filter(inv, {.current_page = 1, .page_size = 50}).has_value());

    // Files elsewhere are not the offline catalogue's.
    backend.loadSnapshot(offered("https"), {}, std::nullopt);
    CHECK((listed() == Rows{"# https", "storage-ui", "wallet-ui"}));

    UiCatalogMetadata meta;
    meta.repositories.push_back({.url = "https://catalog.logos.co/repo.json", .name = "logos", .display_name = "Logos"});
    UiCatalogMetadataEntry e;
    e.package = "wallet-ui";
    e.version = "2.0.0";
    e.repository_url = "https://catalog.logos.co/repo.json";
    meta.entries.push_back(e);
    backend.loadSnapshot(offered("local"), {chat}, meta);
    CHECK((listed() == Rows{"# Logos", "wallet-ui", "# Offline catalogue", "storage-ui", "# Installed, not in a catalogue", "chat-ui"}));
}

// [G1048] Where the routes go comes from the configuration, field by field, and from nothing else.
void testConfiguration() {
    std::cout << "[config] the routes follow the configuration, and no instance name is given as a provider...\n";
    ::pm_ui_config::Config full;
    full.intents = "cfg_intents";
    ::pm_ui_config::Catalog catalog;
    catalog.provider = "cfg_store";
    catalog.locator = {0x01, 0x02, 0x03};
    full.catalog = catalog;
    full.package_manager = "cfg_pm";
    const auto s = settingsOf(full);
    CHECK(s.intents == std::optional<std::string>("cfg_intents"));
    CHECK(s.catalog_provider == std::optional<std::string>("cfg_store"));
    CHECK((s.catalog_locator == std::vector<std::uint8_t>{0x01, 0x02, 0x03}));
    const auto r = routeOptionsOf(s);
    // An instance's name is no provider's id: a route that names one finds nobody (NOT_READY).
    CHECK(!r.package_manager.provider.has_value());
    CHECK(r.storage_fetch && r.storage_fetch->provider && r.storage_fetch->provider->provider == "cfg_store");
    CHECK(r.intents && !r.intents->provider.has_value());
    // The route requests carry them.
    CHECK(!packageManagerReadRoute(r.package_manager).provider.has_value());
    CHECK(storageFetchReadRoute(*r.storage_fetch).provider->provider == "cfg_store");
    CHECK(!intentsRequestRoute(*r.intents, true).provider.has_value());

    // Only the intents instance: the Package Manager's route names no provider (the Runtime picks), and
    // no catalog is read.
    ::pm_ui_config::Config bare;
    bare.intents = "cfg_intents";
    const auto b = settingsOf(bare);
    CHECK(b.intents == std::optional<std::string>("cfg_intents"));
    CHECK(!b.catalog_provider.has_value() && b.catalog_locator.empty());
    const auto rb = routeOptionsOf(b);
    CHECK(!rb.package_manager.provider.has_value());
    CHECK(!packageManagerReadRoute(rb.package_manager).provider.has_value());
    CHECK(!rb.storage_fetch.has_value());
    CHECK(rb.intents && !rb.intents->provider.has_value());

    // No settings at all (tests' backends): no intents route, so no request.
    CHECK(!routeOptionsOf(BackendSettings{}).intents.has_value());
}

// A `logos.module_configuration.configuration_input` (CONFIG §6) for this module's schema, as the Runtime
// hands one to `init`; the roots from the generated header.
std::vector<std::uint8_t> configInput(const std::vector<std::uint8_t>& value) {
    const auto& roots = logos::sdk::gen::desc_package_manager_ui_backend::configuration_roots;
    std::vector<cbor::Entry> commit;
    commit.push_back({cbor::Value::text("commitment_model"), cbor::Value::text(LOGOS_SCHEMA_COMMITMENT_COMMITMENT_MODEL_LITERAL)});
    commit.push_back({cbor::Value::text("hash_profile"), cbor::Value::text(LOGOS_SCHEMA_COMMITMENT_HASH_PROFILE_LITERAL)});
    commit.push_back({cbor::Value::text("hash_suite"), cbor::Value::text(LOGOS_SCHEMA_COMMITMENT_HASH_SUITE_LITERAL)});
    commit.push_back({cbor::Value::text("schema_root"), cbor::Value::bytes(roots.schema_root)});
    commit.push_back({cbor::Value::text("schema_subtree_root"), cbor::Value::bytes(roots.subtree_root)});
    std::vector<cbor::Entry> env;
    env.push_back({cbor::Value::text("schema_commitment"), cbor::Value::map(std::move(commit))});
    env.push_back({cbor::Value::text("value"), cbor::Value::bytes(value)});
    env.push_back({cbor::Value::text("value_revision"), cbor::Value::uint(1u)});
    return cbor::encode(cbor::Value::map(std::move(env)));
}

// What the shipped module asks the Runtime for: each `establish_route` request it sends.
std::mutex g_rc_mu;
std::vector<std::vector<std::uint8_t>> g_establish_requests;

std::string failureCodeIn(const std::uint8_t* p, std::size_t n) {
    auto dec = cbor::decode({p, n});
    if (!dec) return "";
    const auto* f = dec->find("failure");
    const auto* c = f ? f->find("code") : nullptr;
    return c ? std::string(c->text_view()) : "";
}

void testCAbiDlopen(const char* lib_path) {
    std::cout << "[abi] the shipped module: its routes' provider and access, and fail-closed requests...\n";
    void* handle = dlopen(lib_path, RTLD_NOW | RTLD_LOCAL);
    CHECK(handle != nullptr);
    if (!handle) {
        std::cerr << "dlopen error: " << dlerror() << "\n";
        return;
    }

    using NameFn = const char* (*)();
    using InitFn = logos_result_t (*)(const logos_module_init_input_t*, void**);
    using DispatchFn = logos_result_t (*)(void*, const char*, const std::uint8_t*, std::size_t,
                                          std::uint8_t**, std::size_t*);
    using FreeFn = void (*)(void*, std::uint8_t*);
    using DestroyFn = void (*)(void*);

    auto fn_name = reinterpret_cast<NameFn>(dlsym(handle, "logos_package_manager_ui_backend_MODULE_name"));
    auto fn_init = reinterpret_cast<InitFn>(dlsym(handle, "logos_package_manager_ui_backend_MODULE_init"));
    auto fn_dispatch = reinterpret_cast<DispatchFn>(dlsym(handle, "logos_package_manager_ui_backend_MODULE_dispatch"));
    auto fn_free = reinterpret_cast<FreeFn>(dlsym(handle, "logos_package_manager_ui_backend_MODULE_free"));
    auto fn_destroy = reinterpret_cast<DestroyFn>(dlsym(handle, "logos_package_manager_ui_backend_MODULE_destroy"));

    CHECK(fn_name && fn_init && fn_dispatch && fn_free && fn_destroy);
    if (!fn_name || !fn_init || !fn_dispatch || !fn_free || !fn_destroy) {
        dlclose(handle);
        return;
    }

    CHECK(std::strcmp(fn_name(), "package_manager_ui_backend") == 0);

    std::vector<std::string> emitted_events;
    auto publish_cb = [](void* ud, const char* ev_id, const std::uint8_t*, std::size_t) -> logos_error_code_t {
        static_cast<std::vector<std::string>*>(ud)->emplace_back(ev_id);
        return LOGOS_OK;
    };

    struct StubRc {
        static logos_result_t call(const logos_runtime_control_binding_t*, const char* method,
                                   const std::uint8_t* req, std::size_t len, std::uint8_t**, std::size_t*) {
            if (method != nullptr && std::strcmp(method, "establish_route") == 0) {
                std::lock_guard lock(g_rc_mu);
                g_establish_requests.emplace_back(req, req + len);
            }
            return {LOGOS_ERR_NOT_READY, nullptr, nullptr, 0};
        }
        static void rel_resp(const logos_runtime_control_binding_t*, std::uint8_t*, std::size_t) {}
        static logos_result_t sub(const logos_runtime_control_binding_t*, const char*,
                                  logos_event_handler_t, void*, std::uint64_t*) {
            return {LOGOS_ERR_NOT_READY, nullptr, nullptr, 0};
        }
        static logos_result_t unsub(const logos_runtime_control_binding_t*, std::uint64_t) {
            return {LOGOS_OK, nullptr, nullptr, 0};
        }
        static logos_result_t mat(const logos_runtime_control_binding_t*, const char*,
                                  const std::uint8_t*, const std::uint8_t*,
                                  std::size_t, logos_route_handle_t*) {
            return {LOGOS_ERR_NOT_READY, nullptr, nullptr, 0};
        }
        static logos_result_t conn(const logos_runtime_control_binding_t*, const std::uint8_t*,
                                   std::size_t, const std::uint8_t*, logos_runtime_control_binding_t*,
                                   std::uint64_t*) {
            return {LOGOS_ERR_NOT_READY, nullptr, nullptr, 0};
        }
        static void rel(logos_runtime_control_binding_t*) {}
        static logos_result_t prep(const logos_runtime_control_binding_t*, const char*,
                                   const std::uint8_t*, std::size_t, const logos_async_options_t*,
                                   const logos_async_callbacks_t*, logos_async_call_t*) {
            return {LOGOS_ERR_NOT_READY, nullptr, nullptr, 0};
        }
        static logos_result_t obs(const logos_runtime_control_binding_t*,
                                  logos_subscription_end_handler_t, void*) {
            return {LOGOS_OK, nullptr, nullptr, 0};
        }
        static logos_result_t caller(const logos_invocation_context_t*, logos_caller_view_t* out) {
            static const char kRt[] = "test-rt";
            static const char kMod[] = "basecamp_bridge";
            out->kind = LOGOS_CALLER_MODULE;
            out->value.module.runtime_instance_id = {reinterpret_cast<const std::uint8_t*>(kRt), sizeof(kRt) - 1u};
            out->value.module.module_instance_id = {reinterpret_cast<const std::uint8_t*>(kMod), sizeof(kMod) - 1u};
            return {LOGOS_OK, nullptr, nullptr, 0};
        }
        static bool is_cancelled(const logos_invocation_context_t*) { return false; }
        static logos_result_t inv_pub(const logos_invocation_context_t*, const char*,
                                      const std::uint8_t*, std::size_t) {
            return {LOGOS_OK, nullptr, nullptr, 0};
        }
        static const logos_invocation_context_t* current(void* st) {
            return static_cast<const logos_invocation_context_t*>(st);
        }
    };

    logos_runtime_control_vtable_t rc_vt{};
    rc_vt.abi_version = logos::sdk::kRuntimeControlVtableAbiVersion;
    rc_vt.struct_size = sizeof(rc_vt);
    std::memcpy(rc_vt.schema_root, logos::sdk::gen::desc_package_manager_ui_backend::expected_rc_schema_root.data(),
                sizeof(rc_vt.schema_root));
    rc_vt.call = &StubRc::call;
    rc_vt.release_response = &StubRc::rel_resp;
    rc_vt.subscribe = &StubRc::sub;
    rc_vt.unsubscribe = &StubRc::unsub;
    rc_vt.materialize_route = &StubRc::mat;
    rc_vt.connect_remote = &StubRc::conn;
    rc_vt.release = &StubRc::rel;
    rc_vt.prepare_call = &StubRc::prep;
    rc_vt.observe_subscription_end = &StubRc::obs;
    logos_runtime_control_binding_t rc_binding{&rc_vt, &rc_vt};

    logos_invocation_context_vtable_t inv_vt{};
    inv_vt.abi_version = logos::sdk::kInvocationContextAbiVersion;
    inv_vt.struct_size = sizeof(inv_vt);
    inv_vt.caller = &StubRc::caller;
    inv_vt.is_cancelled = &StubRc::is_cancelled;
    inv_vt.publish = &StubRc::inv_pub;
    logos_invocation_context_t inv_ctx{&inv_vt, &inv_vt};

    logos_module_init_input_t init_in{};
    init_in.abi_version = logos::sdk::kModuleInitAbiVersion;
    init_in.struct_size = sizeof(init_in);
    init_in.runtime_control = &rc_binding;
    init_in.publish = publish_cb;
    init_in.publish_user_data = &emitted_events;
    init_in.invocation_access = logos_invocation_access_t{&inv_ctx, &StubRc::current};

    // [G1048] The configuration is required: without one, or with a value the schema refuses, init fails.
    {
        void* none = nullptr;
        const logos_result_t r = fn_init(&init_in, &none);
        CHECK(r.code != LOGOS_OK && none == nullptr);
        if (none) fn_destroy(none);
    }
    {
        const auto bad = configInput(cbor::encode(cbor::Value::map({{cbor::Value::text("intents"), cbor::Value::uint(7)}})));
        init_in.configuration_cbor = bad.data();
        init_in.configuration_cbor_len = bad.size();
        void* c = nullptr;
        const logos_result_t r = fn_init(&init_in, &c);
        CHECK(r.code != LOGOS_OK && c == nullptr);
        if (c) fn_destroy(c);
    }

    ::pm_ui_config::Config cfg;
    cfg.intents = "cfg_intents";
    cfg.package_manager = "cfg_pm";
    const auto cfg_bytes = configInput(*logos::sdk::encode(cfg));
    init_in.configuration_cbor = cfg_bytes.data();
    init_in.configuration_cbor_len = cfg_bytes.size();
    void* ctx = nullptr;
    const logos_result_t r_init = fn_init(&init_in, &ctx);
    CHECK(r_init.code == LOGOS_OK && ctx != nullptr);
    if (!ctx) {
        dlclose(handle);
        return;
    }

    const auto empty_map = cbor::encode(cbor::Value::map({}));
    std::uint8_t* resp_ptr = nullptr;
    std::size_t resp_len = 0;

    const logos_result_t r_vs = fn_dispatch(ctx, "get_view_state", empty_map.data(), empty_map.size(), &resp_ptr, &resp_len);
    CHECK(r_vs.code == LOGOS_OK && resp_ptr != nullptr && resp_len > 0);
    if (resp_ptr) {
        auto dec = cbor::decode({resp_ptr, resp_len});
        CHECK(dec.has_value() && dec->kind() == cbor::Kind::Map);
        CHECK(dec->find("online") != nullptr);
        fn_free(ctx, resp_ptr);
    }

    resp_ptr = nullptr;
    resp_len = 0;
    const logos_result_t r_snap = fn_dispatch(ctx, "packages_snapshot", empty_map.data(), empty_map.size(), &resp_ptr, &resp_len);
    CHECK(r_snap.code == LOGOS_OK && resp_ptr != nullptr && resp_len > 0);
    if (resp_ptr) {
        auto dec = cbor::decode({resp_ptr, resp_len});
        CHECK(dec.has_value() && dec->kind() == cbor::Kind::Map);
        CHECK(dec->find("revision") != nullptr);
        fn_free(ctx, resp_ptr);
    }

    // Trigger set_filter -> emits pm_ui.packages_delta_event & pm_ui.view_state_changed_event
    const auto flt_req = cbor::encode(cbor::Value::map({
        {cbor::Value::text("search_text"), cbor::Value::text("storage")},
    }));
    resp_ptr = nullptr;
    resp_len = 0;
    const logos_result_t r_flt = fn_dispatch(ctx, "set_filter", flt_req.data(), flt_req.size(), &resp_ptr, &resp_len);
    CHECK(r_flt.code == LOGOS_OK && resp_ptr != nullptr);
    if (resp_ptr) fn_free(ctx, resp_ptr);
    CHECK(!emitted_events.empty());

    // The shipped factory: Package Manager reads on a route of their own, at the configured instance, asking
    // for the reads and the watch only. The Runtime is not ready here: the read answers `not-ready`, not an
    // empty list.
    resp_ptr = nullptr;
    resp_len = 0;
    const logos_result_t r_ref = fn_dispatch(ctx, "refresh", empty_map.data(), empty_map.size(), &resp_ptr, &resp_len);
    CHECK(r_ref.code == LOGOS_OK && resp_ptr != nullptr);
    if (resp_ptr) {
        CHECK(failureCodeIn(resp_ptr, resp_len) == "not-ready");
        fn_free(ctx, resp_ptr);
    }
    {
        const auto expected = logos::installer::packageManagerReadRoute({});
        std::lock_guard lock(g_rc_mu);
        // Each request the shipped module sent (the watch thread adds some, so how many varies):
        // the first one that is not as expected, or none.
        auto problemIn = [&](const std::vector<std::uint8_t>& bytes) -> std::string {
            auto dec = cbor::decode(bytes);
            if (!dec) return "not CBOR";
            if (dec->find("provider")) return "names a provider";
            const auto* access = dec->find("access");
            const auto* methods = access ? access->find("methods") : nullptr;
            const auto* subs = access ? access->find("subscribe_events") : nullptr;
            const auto* pubs = access ? access->find("publish_events") : nullptr;
            // list_packages, list_installed_packages, inspect_package, watch_installed_packages: no write.
            if (!methods || methods->items().size() != 4u) return "not the four read methods";
            if (!expected.access.methods || methods->items().size() != expected.access.methods->size())
                return "not the read route's methods";
            for (std::size_t i = 0; i < methods->items().size(); ++i) {
                const auto got = methods->items()[i].data();
                const auto& want = (*expected.access.methods)[i];
                if (!std::equal(got.begin(), got.end(), want.begin(), want.end())) return "a method root differs";
            }
            if (!subs || subs->items().size() != 1u) return "not the one changed event";
            // [Fable F1] Left out: an empty list would let the provider deliver nothing, the watch's hint
            // included (RUNTIME l.2923-2925, l.2937).
            if (pubs) return "limits the provider's events (publish_events)";
            return "";
        };
        CHECK(!g_establish_requests.empty());
        std::string problem;
        for (const auto& bytes : g_establish_requests) {
            problem = problemIn(bytes);
            if (!problem.empty()) break;
        }
        if (!problem.empty()) std::cerr << "establish_route: " << problem << "\n";
        CHECK(problem.empty());
    }

    // The intents instance is configured, and the Package Manager is not ready: the request stops at the
    // package's check, and is refused, never answered as done.
    const auto inst_req = cbor::encode(cbor::Value::map({
        {cbor::Value::text("package"), cbor::Value::text("storage-ui")},
    }));
    resp_ptr = nullptr;
    resp_len = 0;
    const logos_result_t r_inst = fn_dispatch(ctx, "request_install", inst_req.data(), inst_req.size(), &resp_ptr, &resp_len);
    CHECK(r_inst.code == LOGOS_OK && resp_ptr != nullptr);
    if (resp_ptr) {
        const auto code = failureCodeIn(resp_ptr, resp_len);
        if (code != "not-ready") std::cerr << "request_install: " << code << "\n";
        CHECK(code == "not-ready");
        fn_free(ctx, resp_ptr);
    }
    fn_destroy(ctx);

    // Only the intents instance configured: the Package Manager's route names no provider; nothing names
    // `package_manager` or any other instance.
    {
        std::lock_guard lock(g_rc_mu);
        g_establish_requests.clear();
    }
    ::pm_ui_config::Config bare;
    bare.intents = "cfg_intents";
    const auto bare_bytes = configInput(*logos::sdk::encode(bare));
    init_in.configuration_cbor = bare_bytes.data();
    init_in.configuration_cbor_len = bare_bytes.size();
    void* ctx2 = nullptr;
    const logos_result_t r_init2 = fn_init(&init_in, &ctx2);
    CHECK(r_init2.code == LOGOS_OK && ctx2 != nullptr);
    if (ctx2) {
        resp_ptr = nullptr;
        resp_len = 0;
        const logos_result_t r2 = fn_dispatch(ctx2, "refresh", empty_map.data(), empty_map.size(), &resp_ptr, &resp_len);
        CHECK(r2.code == LOGOS_OK && resp_ptr != nullptr);
        if (resp_ptr) fn_free(ctx2, resp_ptr);
        std::lock_guard lock(g_rc_mu);
        CHECK(!g_establish_requests.empty());
        bool any_provider = false;
        for (const auto& bytes : g_establish_requests) {
            auto dec = cbor::decode(bytes);
            if (!dec || dec->find("provider") != nullptr) any_provider = true;
        }
        CHECK(!any_provider);
    }
    if (ctx2) fn_destroy(ctx2);
    dlclose(handle);
}

}  // namespace

int main(int argc, char** argv) {
    testReads();
    testCatalogLocator();
    testRequests();
    testDoneBeforeItsAnswer();
    testTheSecondClick();
    testTheRowThatWasPressed();
    testRowsStayWhereTheyAre();
    testSections();
    testConfiguration();
    if (argc >= 2) {
        testCAbiDlopen(argv[1]);
    }
    if (g_failures != 0) {
        std::cerr << "PM_UI_BACKEND_TESTS_FAILED: " << g_failures << " assertion(s)\n";
        return 1;
    }
    std::cout << "PM_UI_BACKEND_TESTS_OK (" << g_checks << " checks passed)\n";
    return 0;
}
