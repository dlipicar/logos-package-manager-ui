{
  description = "logos-package-manager-ui v2 — Sandboxed Qt-free C++20 package_manager_ui_backend + pure QML views packaged as signed LGX v1";

  inputs = {
    # logos-sdk-cpp master 7b55e84: generated clients carry their contract root and schema response
    # (`route_request()`), 128-bit request keys (G339), each method's and event's declaration root for a
    # route's `access` (step12/access-roots af8508c, merged), and the route lease (`RouteLease`, on
    # logos-sdk-common 3686c61: docs/ROUTE-LEASE.md). logos-sdk-common follows it.
    logos-sdk-cpp.url = "github:logos-co/logos-sdk-cpp/7b55e8460867f928dcba8763bdfc63502c25f1cc";
    logos-sdk-common.follows = "logos-sdk-cpp/logos-sdk-common";
    nixpkgs.follows = "logos-sdk-cpp/nixpkgs";
    # No `inputs.logos-sdk-common.follows` on core: core's nimble-deps guard holds logos-sdk-common at its
    # nimble.lock (v0.1.11, e701e580), so core keeps the one its own flake.lock holds (e701e580) while the
    # SDK and the clients take 3686c61 through logos-sdk-cpp (e701e580..3686c61: README,
    # docs/ROUTE-LEASE.md, lcn_conform.nim and testing/* only). The follow comes back once core's lock
    # moves to a common at or after 3686c61 (after the core hold lifts).
    logos-core-nim = {
      url = "github:logos-co/logos-core-nim/d8f754ccd553f42e6cd0d87668da932daf3e7cbb";
    };
    logos-view-module = {
      url = "github:logos-co/logos-view-module/logos-core-nim";
      inputs.logos-sdk-cpp.follows = "logos-sdk-cpp";
    };
    logos-view-module-runtime = {
      url = "github:logos-co/logos-view-module-runtime/logos-core-nim";
      inputs.logos-sdk-cpp.follows = "logos-sdk-cpp";
    };
    # LOCAL PIN until it is pushed: bc-apps/clients, `mkLogosUiLgxPackage`'s `configurationFile` (the
    # backend's configuration, G1048), the per-app pairing facts, and a qmldir found as logosd finds it
    # (bc-apps/clients 87337ed).
    logos-module-builder = {
      url = "git+file:///Volumes/lcn-apfs/bc-apps/logos-module-builder?ref=bc-apps/clients&rev=87337ed5269e9c6706d7bd20984bc4790f4e0074";
      inputs.logos-sdk-cpp.follows = "logos-sdk-cpp";
      inputs.logos-core-nim.follows = "logos-core-nim";
      inputs.logos-view-module-v2.follows = "logos-view-module";
      inputs.logos-view-module-runtime-v2.follows = "logos-view-module-runtime";
    };
    # LOCAL PIN until it is pushed: the reading half, the typed route clients, and requests asked about
    # rather than waited for, one question per request at a time; each route held by the SDK's lease
    # (bc-apps/clients 1802533).
    basecamp-installer-common = {
      url = "git+file:///Volumes/lcn-apfs/bc-apps/basecamp-installer-common?ref=bc-apps/clients&rev=1802533a86dfe820dc9efb56399b2441507e3aed";
      inputs.logos-sdk-cpp.follows = "logos-sdk-cpp";
      inputs.logos-view-module.follows = "logos-view-module";
    };
  };

  outputs = { self, nixpkgs, logos-sdk-cpp, logos-sdk-common, logos-core-nim, logos-view-module, logos-view-module-runtime, logos-module-builder, basecamp-installer-common }:
    let
      inherit (nixpkgs) lib;
      systems = [ "aarch64-darwin" "x86_64-linux" "aarch64-linux" ];

      perSystem = system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
          ext = if isDarwin then "dylib" else "so";
          stdenv = if isDarwin then pkgs.llvmPackages_21.stdenv else pkgs.gcc15Stdenv;

          logosSdkCpp = logos-sdk-cpp.packages.${system}.logos-sdk-cpp;
          logosViewModule = logos-view-module.packages.${system}.logos-view-module;
          installerCoreStatic = basecamp-installer-common.packages.${system}.core-static-icu;
          icuStaticPic = installerCoreStatic.icuStaticPic;
          mkLogosUiLgxPackage = logos-module-builder.lib.mkLogosUiLgxPackageFor system;

          srcBackend = lib.fileset.toSource {
            root = ./.;
            fileset = lib.fileset.unions [
              ./CMakeLists.txt
              ./src
            ];
          };

          # Signed `.lgx` v1 UI app package (runs `lcn-common describe`, `logos-cpp-gen`,
          # `logos-module-check`, `lcn-conform`, `logos-qt-gen`, and `lcn-pkg pack` + `verify`).
          uiLgx = mkLogosUiLgxPackage {
            packageName = "logos-package-manager-ui";
            version = "2.0.0";
            src = srcBackend;
            moduleName = "package_manager_ui_backend";
            contractFile = ./contracts/package_manager_ui_backend.cddl;
            # [G1048] Where the routes go: the intents_module instance, the catalog, the Package Manager.
            configurationFile = ./contracts/pm_ui_config.cddl;
            # lcn-conform's init: a value for this check only; a deployment writes its own.
            conformConfiguration = { intents = "conform_intents"; };
            supportFiles = [
              "${logosViewModule}/share/logos-view-module/contracts/lcn_ui_model.cddl"
            ];
            qmlDir = ./qml;
            iconsDir = ./icons;
            appMeta = {
              display_name = "Package Manager";
              description = "Manage Logos Core modules and Basecamp UI applications (Logos Core Team)";
              category = "system";
              main_qml = "Main.qml";
              icon = "app-icon.png";
              intent_actions = [ "packages.show" "packages.install" ];
            };
            extraNativeBuildInputs = [ installerCoreStatic ];
            cmakeFlags = [
              "-DBasecampInstallerCommon_DIR=${installerCoreStatic}/lib/cmake/BasecampInstallerCommon"
            ];
            devSign = true;
            runConform = true;
          };

          # Unit + C ABI dlopen contract tests + zero-Qt verification
          unitAndContractTests = stdenv.mkDerivation {
            pname = "package-manager-ui-backend-tests";
            version = "2.0.0";
            dontUnpack = true;
            nativeBuildInputs = if isDarwin then [ pkgs.darwin.cctools ] else [ pkgs.binutils ];
            buildPhase = ''
              set -euo pipefail
              $CXX -std=c++20 -O2 -fvisibility=hidden -Wall -Wextra -Wpedantic -Werror -Wno-missing-field-initializers -pthread \
                -I${./src} \
                -I${uiLgx.generated} \
                -I${logosSdkCpp}/include \
                -I${logosViewModule}/include \
                -I${installerCoreStatic}/include \
                -isystem ${icuStaticPic}/include \
                -o tst_package_manager_ui_backend \
                ${./tests/cpp/tst_package_manager_ui_backend.cpp} \
                ${./src/PackageManagerBackend.cpp} \
                ${installerCoreStatic}/lib/libbasecamp_installer_core.a \
                ${icuStaticPic}/lib/libicui18n.a \
                ${icuStaticPic}/lib/libicuuc.a \
                ${icuStaticPic}/lib/libicudata.a \
                ${lib.optionalString (!isDarwin) "-ldl"}
              ./tst_package_manager_ui_backend "${uiLgx}/lib/libpackage_manager_ui_backend.${ext}" | tee report.txt
              grep -q '^PM_UI_BACKEND_TESTS_OK' report.txt
              # Double-check zero Qt linkage on built module shared library
              ${if isDarwin then ''
                if otool -L "${uiLgx}/lib/libpackage_manager_ui_backend.${ext}" | grep -qiE 'Qt|qt6'; then
                  echo "FAIL: package_manager_ui_backend linked Qt!" >&2
                  exit 1
                fi
              '' else ''
                if readelf -dW "${uiLgx}/lib/libpackage_manager_ui_backend.${ext}" | grep -qiE 'Qt|qt6'; then
                  echo "FAIL: package_manager_ui_backend linked Qt!" >&2
                  exit 1
                fi
              ''}
            '';
            installPhase = ''
              mkdir -p $out
              cp report.txt $out/
            '';
          };

          # Extract contract root + verify `.lgx`, `.qmltypes`, `conform-report.txt`, `verify-report.txt`
          allChecks = pkgs.runCommand "logos-package-manager-ui-all-checks" {
            nativeBuildInputs = [ pkgs.python3 ];
          } ''
            set -euo pipefail
            mkdir -p $out
            test -s "${uiLgx}/logos-package-manager-ui-2.0.0.lgx"
            test -s "${uiLgx}/verify-report.txt"
            test -s "${uiLgx}/conform-report.txt"
            test -s "${uiLgx}/qmltypes/package_manager_ui_backend.qmltypes"
            test -s "${uiLgx}/qmltypes/qmldir"
            grep -q 'package: logos-package-manager-ui 2.0.0' "${uiLgx}/verify-report.txt"
            grep -q 'module: package_manager_ui_backend' "${uiLgx}/verify-report.txt"
            grep -q 'name: "PackageManagerUiBackendReplica"' "${uiLgx}/qmltypes/package_manager_ui_backend.qmltypes"
            grep -q 'name: "PackageManagerUiBackendPackagesListModel"' "${uiLgx}/qmltypes/package_manager_ui_backend.qmltypes"
            python3 - "${uiLgx.generated}/package_manager_ui_backend_types.h" "LOGOS_DOCUMENT_pm_ui_ROOT" "$out/contract.root" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
prefix = sys.argv[2]
words = [re.search(rf"#define {prefix}_{i} 0x([0-9a-fA-F]+)ULL", text).group(1).zfill(16) for i in range(4)]
open(sys.argv[3], "w").write("".join(words).lower() + "\n")
PY
            {
              echo "contract_root: $(cat $out/contract.root)"
              cat "${uiLgx}/verify-report.txt"
              echo "---"
              cat "${uiLgx}/conform-report.txt"
              echo "---"
              cat "${unitAndContractTests}/report.txt"
              echo "PASSED logos-package-manager-ui v2"
            } | tee "$out/report.txt"
          '';
        in
        {
          packages = {
            lgx = uiLgx;
            backend = uiLgx.backendModule;
            default = uiLgx;
          };
          checks = {
            lgx = uiLgx;
            lcn-conform = uiLgx.conformCheck;
            unit-and-contract-tests = unitAndContractTests;
            default = allChecks;
          };
          devShells.default = pkgs.mkShell {
            packages = [ pkgs.cmake pkgs.ninja logosSdkCpp logosViewModule installerCoreStatic ];
          };
        };

      bySystem = lib.genAttrs systems perSystem;
    in
    {
      packages = lib.genAttrs systems (s: bySystem.${s}.packages);
      checks = lib.genAttrs systems (s: bySystem.${s}.checks);
      devShells = lib.genAttrs systems (s: bySystem.${s}.devShells);
    };
}
