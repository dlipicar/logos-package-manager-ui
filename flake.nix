{
  description = "logos-package-manager-ui v2 — Sandboxed Qt-free C++20 package_manager_ui_backend + pure QML views packaged as signed LGX v1";

  inputs = {
    # logos-sdk-cpp: generated clients carry their contract root and schema response
    # (`route_request()`), 128-bit request keys (G339), each method's and event's declaration root for a
    # route's `access` (step12/access-roots af8508c, merged), and the route lease (`RouteLease`, on
    # logos-sdk-common 3686c61: docs/ROUTE-LEASE.md). logos-sdk-common follows it.
    logos-sdk-cpp.url = "github:logos-co/logos-sdk-cpp/f89ae02fec5881d21b38a349b711fd563779305e";
    logos-sdk-common.follows = "logos-sdk-cpp/logos-sdk-common";
    nixpkgs.follows = "logos-sdk-cpp/nixpkgs";
    logos-core-nim = {
      url = "github:logos-co/logos-core-nim/79721e63b8f2967d923bfa21fed11a4c7e62d386";
      inputs.logos-sdk-common.follows = "logos-sdk-common";
    };
    logos-view-module = {
      url = "github:logos-co/logos-view-module/logos-core-nim";
      inputs.logos-sdk-cpp.follows = "logos-sdk-cpp";
    };
    logos-view-module-runtime = {
      url = "github:logos-co/logos-view-module-runtime/logos-core-nim";
      inputs.logos-sdk-cpp.follows = "logos-sdk-cpp";
    };
    logos-module-builder = {
      url = "github:logos-co/logos-module-builder/87f8ac1dfc06168d225a6e1821dfd0720fd7a4a3";
      inputs.logos-sdk-cpp.follows = "logos-sdk-cpp";
      inputs.logos-sdk-common.follows = "logos-sdk-common";
      inputs.logos-core-nim.follows = "logos-core-nim";
      inputs.logos-view-module-v2.follows = "logos-view-module";
      inputs.logos-view-module-runtime-v2.follows = "logos-view-module-runtime";
    };
    basecamp-installer-common = {
      url = "github:logos-co/basecamp-installer-common/logos-core-nim";
      inputs.logos-sdk-cpp.follows = "logos-sdk-cpp";
      inputs.logos-view-module.follows = "logos-view-module";
    };
    # The controls that Basecamp's view host has: only the view tests take them, at App Manager's revision.
    logos-design-system = {
      url = "github:logos-co/logos-design-system/3154821d5eba598004b3e89208688183474e9c37";
      flake = false;
    };
  };

  outputs = { self, nixpkgs, logos-sdk-cpp, logos-sdk-common, logos-core-nim, logos-view-module, logos-view-module-runtime, logos-module-builder, basecamp-installer-common, logos-design-system }:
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
          installerClientHeaders = basecamp-installer-common.packages.${system}.clientHeaders;
          icuStaticPic = installerCoreStatic.icuStaticPic;
          mkLogosUiLgxPackage = logos-module-builder.lib.mkLogosUiLgxPackageFor system;
          mkLogosAppLgxPackage = logos-module-builder.lib.mkLogosAppLgxPackageFor system;

          readRoot = p: lib.removeSuffix "\n" (builtins.readFile p);
          # Generated from `basecamp-installer-common.packages.<system>.clientHeaders` and verified
          # live on every `checks.app-lgx-verify` run (B2-C4; never hand-typed).
          logosPackageManagerRoot = readRoot ./contracts/generated/logos_package_manager.root;
          lcnStorageFetchRoot = readRoot ./contracts/generated/lcn_storage_fetch.root;
          intentsModuleRoot = readRoot ./contracts/generated/intents_module.root;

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

          # [G1280, G1281, G1285, B2-C1, B2-C4, B2-C5] Qt6-free multi-module `qt-host.presentation.1`
          # `.lgx` package (`package_manager_ui_backend` + `package_manager_ui_view`), declaring
          # explicit single-cardinality `backendRequires` for every contract the backend calls
          # (`logos_package_manager`, `lcn.storage_fetch`, `intents_module` — read-only PM access;
          # `basecamp_shell` owns confirmation dialogs & PM mutations).
          appLgxArgs = {
            packageName = "logos-package-manager-ui";
            version = "2.0.0";
            src = srcBackend;
            moduleName = "package_manager_ui_backend";
            contractFile = ./contracts/package_manager_ui_backend.cddl;
            configurationFile = ./contracts/pm_ui_config.cddl;
            conformConfiguration = { intents = "conform_intents"; };
            supportFiles = [
              "${logosViewModule}/share/logos-view-module/contracts/lcn_ui_model.cddl"
            ];
            backendRequires = [
              {
                schemaRootHex = logosPackageManagerRoot;
                cardinality = "single";
              }
              {
                schemaRootHex = lcnStorageFetchRoot;
                cardinality = "single";
              }
              {
                schemaRootHex = intentsModuleRoot;
                cardinality = "single";
              }
            ];
            viewModuleName = "package_manager_ui_view";
            qmlDir = ./qml;
            iconsDir = ./icons;
            entry = "Main.qml";
            title = "Package Manager";
            icon = "app-icon.png";
            extraNativeBuildInputs = [ installerCoreStatic ];
            cmakeFlags = [
              "-DBasecampInstallerCommon_DIR=${installerCoreStatic}/lib/cmake/BasecampInstallerCommon"
            ];
            devSign = true;
            runConform = true;
          };
          appLgx = mkLogosAppLgxPackage appLgxArgs;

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

          # [G1280, B2-C1, B2-C4, B2-C5] Verify Qt6-free multi-module `qt-host.presentation.1` `.lgx`
          # (`package_manager_ui_backend` + `package_manager_ui_view`), stub digest, `logos-qml-check`,
          # mandatory `<view>/backend.{lcnbd,schema.cbor}`, and live-recomputed `backendRequires`.
          appLgxVerifyCheck = verifyAppLgx { inherit appLgx; };
          # Only a package for this system has a report: lcn-conform runs what it checks.
          verifyAppLgx = { appLgx, conformed ? true }: pkgs.runCommand "logos-package-manager-ui-app-lgx-verify-check" {
            nativeBuildInputs = [
              appLgx.lcnViewKit
              appLgx.lcnViewStub
              pkgs.b3sum
              pkgs.python3
            ];
          } ''
            set -euo pipefail
            mkdir -p $out
            test -s "${appLgx}/logos-package-manager-ui-2.0.0.lgx"
            test -s "${appLgx}/verify-report.txt"
            ${lib.optionalString conformed ''
            test -s "${appLgx}/conform-report.txt"
            grep -q '^\[PASS\] init' "${appLgx}/conform-report.txt"
            ! grep -q '^\[FAIL\]' "${appLgx}/conform-report.txt"
            ''}
            grep -q 'package: logos-package-manager-ui 2.0.0' "${appLgx}/verify-report.txt"
            grep -q 'module: package_manager_ui_backend' "${appLgx}/verify-report.txt"
            grep -q 'module: package_manager_ui_view' "${appLgx}/verify-report.txt"

            vdir="$(find "${appLgx}/staged/variants" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
            vid="$(basename "$vdir")"
            case "$vid" in
              linux-x86_64) stubPlat="linux-x86_64"; stubExt="so" ;;
              linux-aarch64) stubPlat="linux-aarch64"; stubExt="so" ;;
              darwin-aarch64) stubPlat="darwin-arm64"; stubExt="dylib" ;;
              windows-x86_64) stubPlat="windows-x86_64"; stubExt="dll" ;;
              *) echo "unexpected variant id: $vid" >&2; exit 1 ;;
            esac

            # Verify untouched deterministic format-1 view stub digest [STUB-FORMAT.md §6.1].
            want="$(lcn-viewstub digest --format 1 --platform "$stubPlat" package_manager_ui_view)"
            got="$(b3sum --no-names "$vdir/lib/libpackage_manager_ui_view.view.$stubExt")"
            [ "$want" = "$got" ] || { echo "stub digest mismatch: $got != $want" >&2; exit 1; }

            # Verify mandatory B2-C1 backend descriptor + schema response and staged view files.
            logos-qml-check --view-dir "$vdir/package_manager_ui_view"
            cmp "$vdir/package_manager_ui_view/backend.lcnbd" "${appLgx.generated}/package_manager_ui_backend.lcnbd"
            cmp "$vdir/package_manager_ui_view/backend.schema.cbor" "${appLgx.generated}/package_manager_ui_backend.schema.cbor"
            test -f "$vdir/package_manager_ui_view/Main.qml"
            test -f "$vdir/package_manager_ui_view/PackageManager.qml"
            test -f "$vdir/package_manager_ui_view/BackendStore.qml"
            test -f "$vdir/package_manager_ui_view/app-icon.png"
            test -f "$vdir/package_manager_ui_view/view.cbor"

            # Live-recompute required contract roots from `basecamp-installer-common` client headers
            # and verify both `contracts/generated/*.root` and `manifest.cbor` `requires` (B2-C4).
            python3 -I - \
              "${appLgx}/staged/manifest.cbor" \
              "${installerClientHeaders}" \
              "${./contracts/generated}" <<'PY'
import os, re, sys

def dec_head(b, i):
    ib = b[i]; m, ai = ib >> 5, ib & 31; i += 1
    if ai < 24: return m, ai, i
    if ai == 24: return m, b[i], i + 1
    if ai == 25: return m, int.from_bytes(b[i:i+2], "big"), i + 2
    if ai == 26: return m, int.from_bytes(b[i:i+4], "big"), i + 4
    if ai == 27: return m, int.from_bytes(b[i:i+8], "big"), i + 8
    raise ValueError(ai)

def dec(b, i=0):
    m, n, i = dec_head(b, i)
    if m == 0: return n, i
    if m == 1: return -1 - n, i
    if m == 2: return bytes(b[i:i+n]), i + n
    if m == 3: return b[i:i+n].decode("utf-8"), i + n
    if m == 4:
        out = []
        for _ in range(n):
            v, i = dec(b, i); out.append(v)
        return out, i
    if m == 5:
        out = {}
        for _ in range(n):
            k, i = dec(b, i); v, i = dec(b, i); out[k] = v
        return out, i
    if m == 7:
        return ({20: False, 21: True, 22: None}[n]), i
    raise ValueError((m, n))

def extract_client_root(hpp_path):
    txt = open(hpp_path, "r", encoding="utf-8").read()
    m = re.search(r"contract_root\s*=\s*\{([^}]+)\}", txt)
    assert m, f"missing contract_root in {hpp_path}"
    vals = [int(x.strip(), 16) for x in m.group(1).split(",") if x.strip()]
    assert len(vals) == 32, f"expected 32 bytes in {hpp_path}, got {len(vals)}"
    return bytes(vals)

raw = open(sys.argv[1], "rb").read()
manifest, end = dec(raw)
assert end == len(raw)

client_dir = sys.argv[2]
gen_dir = sys.argv[3]
expected = {
    "logos_package_manager": extract_client_root(os.path.join(client_dir, "logos_package_manager_client.hpp")),
    "lcn_storage_fetch": extract_client_root(os.path.join(client_dir, "lcn_NS_storage_fetch_client.hpp")),
    "intents_module": extract_client_root(os.path.join(client_dir, "intents_module_client.hpp")),
}
for name, want_bytes in expected.items():
    committed = open(os.path.join(gen_dir, f"{name}.root"), "r", encoding="utf-8").read().strip()
    assert committed == want_bytes.hex(), (
        f"contracts/generated/{name}.root stale: {committed} != {want_bytes.hex()}"
    )

mods = {m["module"]: m for m in manifest["modules"]}
assert set(mods.keys()) == {"package_manager_ui_backend", "package_manager_ui_view"}

bmod = mods["package_manager_ui_backend"]
breqs = bmod.get("requires", [])
assert len(breqs) == len(expected), f"expected {len(expected)} backend requires, got {len(breqs)}"
for name, want_bytes in expected.items():
    assert any(
        r.get("cardinality") == "single" and r.get("contract", {}).get("schema_root") == want_bytes
        for r in breqs
    ), f"package_manager_ui_backend missing single-cardinality requires for {name}"

vmod = mods["package_manager_ui_view"]
assert "primary_contract" not in vmod
vcfg = vmod["configuration"]
assert vcfg["root"] == "qt_view.config"
assert "default_artifact" not in vcfg
assert "live_reconfiguration" not in vcfg
broot = bmod["primary_contract"]["schema_root"]
vreqs = vmod.get("requires", [])
assert any(
    r.get("cardinality") == "single" and r.get("contract", {}).get("schema_root") == broot
    for r in vreqs
), "package_manager_ui_view missing single-cardinality requires on package_manager_ui_backend"

print("verified manifest.cbor: 3 live-computed backendRequires + view invariants (B2-C4)")
PY

            {
              echo "variant: $vid"
              echo "package_manager_ui_view stub ($stubPlat): $got"
              cat "${appLgx}/verify-report.txt"
              echo "---"
              ${lib.optionalString conformed ''cat "${appLgx}/conform-report.txt"''}
              echo "PASSED logos-package-manager-ui-app-lgx-verify-check"
            } | tee "$out/report.txt"
          '';

          # The views in `tests/qml/tst_*.qml`, on a stand-in backend and a stand-in `Logos.View`. `nix run .#qml-tests` runs the same.
          # First that views and tests read what the contract has: a name it lacks is `undefined` in QML, and no test would see it.
          # Each file runs by itself, and none may be left out: a file that does not compile fails.
          qmlTests = pkgs.writeShellApplication {
            name = "qml-tests";
            runtimeInputs = [ pkgs.qt6.qtdeclarative pkgs.python3 ];
            text = ''
              cd ${lib.fileset.toSource { root = ./.; fileset = lib.fileset.unions [ ./qml ./tests/qml ./contracts/package_manager_ui_backend.cddl ]; }}
              python3 tests/qml/contract.py --check
              export QT_QPA_PLATFORM=offscreen
              export QT_QUICK_CONTROLS_STYLE=Basic
              export QML_IMPORT_PATH="${pkgs.qt6.qtdeclarative}/lib/qt-6/qml"
              export QT_PLUGIN_PATH="${pkgs.qt6.qtbase}/lib/qt-6/plugins:${pkgs.qt6.qtsvg}/lib/qt-6/plugins"
              failed=""
              for test in tests/qml/tst_*.qml; do
                qmltestrunner -platform offscreen -import "${logos-design-system}/src/qml" \
                  -import tests/qml/stand-in -input "$test" || failed="$failed $test"
              done
              if [ -n "$failed" ]; then echo "qml-tests: failed:$failed" >&2; exit 1; fi
            '';
          };
          qmlTestsCheck = pkgs.runCommand "logos-package-manager-ui-qml-tests" { } ''
            set -euo pipefail
            mkdir -p $out
            HOME="$TMPDIR" ${lib.getExe qmlTests} 2>&1 | tee "$out/report.txt"
          '';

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
              cat "${appLgxVerifyCheck}/report.txt"
              echo "---"
              cat "${unitAndContractTests}/report.txt"
              echo "PASSED logos-package-manager-ui v2"
            } | tee "$out/report.txt"
          '';
          # The package for x86_64 Windows and the backend's tests, built on x86_64 Linux with the compiler of `windowsPkgs`:
          # Basecamp, whose package has this one in it, gives its own set. The tests run on a Windows machine
          # (tests/windows/run-tests.ps1).
          windowsFor =
            { windowsPkgs }:
            let
              installerCore = (basecamp-installer-common.lib.${system}.windowsFor { inherit windowsPkgs; }).core-static-icu;
              icu = installerCore.icuStaticPic;
            in
            rec {
              app-lgx = mkLogosAppLgxPackage (
                appLgxArgs
                // {
                  inherit windowsPkgs;
                  extraNativeBuildInputs = [ ];
                  cmakeFlags = [ "-DBasecampInstallerCommon_DIR=${installerCore}/lib/cmake/BasecampInstallerCommon" ];
                }
              );
              app-lgx-verify = verifyAppLgx { appLgx = app-lgx; conformed = false; };
              tests = windowsPkgs.stdenv.mkDerivation {
                name = "package-manager-ui-backend-tests-windows";
                dontUnpack = true;
                buildPhase = ''
                  set -eo pipefail
                  $CXX -std=c++20 -O2 -fvisibility=hidden -Wall -Wextra -Wpedantic -Werror -Wno-missing-field-initializers -static \
                    -I${./tests/windows} \
                    -I${./src} \
                    -I${app-lgx.generated} \
                    -I${logosSdkCpp}/include \
                    -I${logosViewModule}/include \
                    -I${installerCore}/include \
                    -isystem ${icu}/include \
                    -o tst_package_manager_ui_backend.exe \
                    ${./tests/cpp/tst_package_manager_ui_backend.cpp} \
                    ${./src/PackageManagerBackend.cpp} \
                    ${installerCore}/lib/libbasecamp_installer_core.a \
                    ${icu}/lib/libicui18n.a \
                    ${icu}/lib/libicuuc.a \
                    ${icu}/lib/libicudata.a \
                    -lbcrypt
                '';
                installPhase = ''
                  mkdir -p $out
                  cp tst_package_manager_ui_backend.exe ${app-lgx}/lib/libpackage_manager_ui_backend.dll $out/
                  cp ${./tests/windows/run-tests.ps1} $out/run-tests.ps1
                '';
              };
            };
          onWindows = windowsFor { windowsPkgs = pkgs.pkgsCross.ucrt64; };
          buildsForWindows = system == "x86_64-linux";
          # Each of them is a check too: `nix flake check` on x86_64 Linux says when one does not build. It cannot start the tests.
          windowsPackages = lib.optionalAttrs buildsForWindows {
            app-lgx-windows = onWindows.app-lgx;
            app-lgx-verify-windows = onWindows.app-lgx-verify;
            tests-windows = onWindows.tests;
          };
        in
        {
          lib = lib.optionalAttrs buildsForWindows { inherit windowsFor; };
          packages = {
            app-lgx = appLgx;
            lgx = uiLgx;
            backend = uiLgx.backendModule;
            default = uiLgx;
            qml-tests = qmlTests;
          }
          // windowsPackages;
          checks = {
            app-lgx-verify = appLgxVerifyCheck;
            lgx = uiLgx;
            lcn-conform = uiLgx.conformCheck;
            unit-and-contract-tests = unitAndContractTests;
            qml-tests = qmlTestsCheck;
            default = allChecks;
          }
          // windowsPackages;
          devShells.default = pkgs.mkShell {
            packages = [ pkgs.cmake pkgs.ninja logosSdkCpp logosViewModule installerCoreStatic ];
          };
        };

      bySystem = lib.genAttrs systems perSystem;
    in
    {
      lib = lib.genAttrs systems (s: bySystem.${s}.lib);
      packages = lib.genAttrs systems (s: bySystem.${s}.packages);
      checks = lib.genAttrs systems (s: bySystem.${s}.checks);
      devShells = lib.genAttrs systems (s: bySystem.${s}.devShells);
    };
}
