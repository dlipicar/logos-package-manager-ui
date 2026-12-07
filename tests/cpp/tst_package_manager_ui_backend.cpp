// tests/cpp/tst_package_manager_ui_backend.cpp — Unit + C ABI dlopen contract tests
// for `package_manager_ui_backend` (Qt-free, placement: "sandbox", permissions: []).
#include "PackageManagerBackend.hpp"

#include <logos/installer/core/Blake3.hpp>
#include <logos/sdk/abi.hpp>
#include <logos/sdk/cbor.hpp>

#include <dlfcn.h>

#include <cstdint>
#include <cstring>
#include <iostream>
#include <string>
#include <vector>

namespace {

using namespace logos::installer;
using namespace logos::pm_ui_backend;
namespace cbor = logos::sdk::cbor;
namespace trust = logos::trust;

int g_failures = 0;

#define CHECK(cond)                                                                      \
    do {                                                                                 \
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

    logos::sdk::Result<std::vector<CatalogEntryRecord>> listPackages(std::string_view) override {
        return catalog;
    }
    logos::sdk::Result<std::vector<InstalledPackageInput>> listInstalledPackages(std::string_view) override {
        return installed;
    }
    logos::sdk::Result<InspectResultRecord> inspectPackage(
        std::string_view package, std::string_view version, const std::optional<PackageSourceSpec>&) override {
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
    logos::sdk::Result<InstalledPackageInput> installPackage(
        std::string_view package, std::string_view version,
        const std::optional<PackageSourceSpec>& src, std::string_view) override {
        InstalledPackageInput inst;
        inst.name = std::string(package);
        inst.version = version.empty() ? "1.0.0" : std::string(version);
        inst.manifest_digest = "0123456789abcdef";
        inst.source_storage = src ? src->storage : "https";
        inst.signer_profile = std::string(trust::kSigningProfileSlhDsa192s);
        inst.signer_kid = bytesOf("logos-2026");
        inst.signer_public_key = pk;
        if (package == "storage-ui") {
            inst.artifacts.push_back({.id = "basecamp-app-meta", .kind = "data"});
        }
        installed.push_back(inst);
        return inst;
    }
    logos::sdk::Result<InstalledPackageInput> updatePackage(
        std::string_view package, std::string_view, std::string_view target_version,
        const std::optional<PackageSourceSpec>&, std::string_view) override {
        for (auto& i : installed) {
            if (i.name == package) {
                i.version = std::string(target_version);
                return i;
            }
        }
        return logos::sdk::unexpected(logos::sdk::Failure(logos::sdk::ErrorCode::Module, "not installed"));
    }
    logos::sdk::Result<void> removePackage(std::string_view package, std::string_view, std::string_view) override {
        std::erase_if(installed, [&](const InstalledPackageInput& i) { return i.name == package; });
        return {};
    }
};

class FakeIntents final : public IIntentsClient {
public:
    bool approve = true;
    int confirm_install_calls = 0;
    int confirm_upgrade_calls = 0;
    int confirm_uninstall_calls = 0;

    logos::sdk::Result<IntentConsentResult> confirmInstall(
        std::string_view, std::string_view, std::string_view,
        const std::vector<std::string>&, std::string_view) override {
        ++confirm_install_calls;
        return IntentConsentResult{.approved = approve, .resolution = approve ? "approved" : "cancelled"};
    }
    logos::sdk::Result<IntentConsentResult> confirmUpgrade(
        std::string_view, std::string_view, std::string_view, std::string_view,
        const std::vector<std::string>&, std::string_view) override {
        ++confirm_upgrade_calls;
        return IntentConsentResult{.approved = approve, .resolution = approve ? "approved" : "cancelled"};
    }
    logos::sdk::Result<IntentConsentResult> confirmUninstall(
        std::string_view, std::string_view, std::string_view) override {
        ++confirm_uninstall_calls;
        return IntentConsentResult{.approved = approve, .resolution = approve ? "approved" : "cancelled"};
    }
    logos::sdk::Result<IntentConsentResult> invokeIntent(
        std::string_view, std::span<const std::uint8_t>, std::string_view) override {
        return IntentConsentResult{.approved = true, .resolution = "approved"};
    }
};

void testBackendLogic() {
    FakePm pm;
    FakeIntents intents;
    pm.catalog.push_back({.package = "storage-ui", .version = "1.0.0", .source = {.kind = "lgx", .storage = "https", .object = bytesOf("https://releases.logos.co/storage-ui.lgx")}});
    pm.catalog.push_back({.package = "storage-module", .version = "2.0.0", .source = {.kind = "lgx", .storage = "logos-storage", .object = bytesOf("zDv...")}});

    trust::TrustDocument doc;
    doc.revision = 1;
    doc.anchors = {{.kid = bytesOf("logos-2026"), .public_key = pm.pk, .packages = {"storage-module", "storage-ui"}, .development = false, .display_name = "Logos"}};

    logos::sdk::Services svc{};
    PackageManagerUiBackend backend(svc, &pm, nullptr, &intents);
    backend.setTrustDocument(doc, true);

    logos::sdk::Invocation inv(svc);

    // Refresh
    auto ref = backend.refresh(inv, {});
    CHECK(ref.has_value());
    CHECK(ref->kind() == ::pm_ui::Refresh_response_KIND::Map_loaded_total_packages);
    CHECK(std::get<::pm_ui::Refresh_response_AR_Map_loaded_total_packages>(ref->arm).total_packages == 2);

    // View state + snapshot
    auto vs = backend.get_view_state(inv, {});
    CHECK(vs.has_value() && vs->loaded && vs->total_packages == 2);

    auto snap = backend.packages_snapshot(inv, {});
    CHECK(snap.has_value() && snap->total == 2 && snap->rows.size() == 2);

    // Resolve distinguishes UI app via `basecamp-app-meta`
    auto res_ui = backend.resolve_package(inv, {.package = "storage-ui"});
    CHECK(res_ui.has_value());
    CHECK(std::get<::pm_ui::Resolve_package_response_AR_Map_dependencies_manifest_digest_offered_variants_package_ui_app_version>(res_ui->arm).ui_app == true);

    auto res_mod = backend.resolve_package(inv, {.package = "storage-module"});
    CHECK(res_mod.has_value());
    CHECK(std::get<::pm_ui::Resolve_package_response_AR_Map_dependencies_manifest_digest_offered_variants_package_ui_app_version>(res_mod->arm).ui_app == false);

    // Verify separates authenticated facts from untrusted claims (BC-C5)
    auto ver = backend.verify_package(inv, {.package = "storage-ui"});
    CHECK(ver.has_value());
    const auto& ver_ok = std::get<::pm_ui::Verify_package_response_AR_Map_authenticated_untrusted_claims>(ver->arm);
    CHECK(ver_ok.authenticated.trust_status == "trusted");
    CHECK(ver_ok.authenticated.signer_kid == "logos-2026");
    CHECK(ver_ok.authenticated.permissions.size() == 1);
    CHECK(ver_ok.untrusted_claims.claimed_display_name == "Storage App");

    // Install via catalog + intents_module
    auto inst = backend.install_package(inv, {.package = "storage-ui", .version = "1.0.0"});
    CHECK(inst.has_value());
    CHECK(intents.confirm_install_calls == 1);

    // Update -> 1.1.0
    auto upd = backend.update_package(inv, {.package = "storage-ui", .target_version = "1.1.0"});
    CHECK(upd.has_value());
    CHECK(intents.confirm_upgrade_calls == 1);

    // Standalone install_from_source ([BC-C9])
    auto ifs = backend.install_from_source(inv, {
        .object = bytesOf("https://releases.logos.co/delivery-demo-1.0.0.lgx"),
        .package = "delivery-demo",
        .source_kind = ::pm_ui::Source_kind::Lgx,
        .storage = "https",
        .version = "1.0.0",
    });
    CHECK(ifs.has_value());

    // Filter by search text
    auto flt = backend.set_filter(inv, {.search_text = std::string("storage-ui")});
    CHECK(flt.has_value() && flt->total_packages == 1);

    // Clear filter and uninstall
    (void)backend.set_filter(inv, {.search_text = std::string("")});
    auto uninst = backend.uninstall_package(inv, {.package = "storage-ui"});
    CHECK(uninst.has_value());
    CHECK(intents.confirm_uninstall_calls == 1);
}

void testCAbiDlopen(const char* lib_path) {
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
        static logos_result_t call(const logos_runtime_control_binding_t*, const char*,
                                   const std::uint8_t*, std::size_t, std::uint8_t**, std::size_t*) {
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
                                   std::size_t, const std::uint8_t*, logos_runtime_control_binding_t*) {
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
            out->runtime_instance_id = {reinterpret_cast<const std::uint8_t*>(kRt), sizeof(kRt) - 1u};
            out->module_instance_id = {reinterpret_cast<const std::uint8_t*>(kMod), sizeof(kMod) - 1u};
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

    void* ctx = nullptr;
    const logos_result_t r_init = fn_init(&init_in, &ctx);
    CHECK(r_init.code == LOGOS_OK && ctx != nullptr);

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

    fn_destroy(ctx);
    dlclose(handle);
}

}  // namespace

int main(int argc, char** argv) {
    testBackendLogic();
    if (argc >= 2) {
        testCAbiDlopen(argv[1]);
    }
    if (g_failures != 0) {
        std::cerr << "PM_UI_BACKEND_TESTS_FAILED: " << g_failures << " assertion(s)\n";
        return 1;
    }
    std::cout << "PM_UI_BACKEND_TESTS_OK\n";
    return 0;
}
