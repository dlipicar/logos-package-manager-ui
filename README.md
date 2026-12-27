# logos-package-manager-ui

A Qt/QML UI plugin that browses **multi-repository** module catalogs and lets users install, upgrade, downgrade, sidegrade, and uninstall packages. The catalog comes from the [`package_downloader`](https://github.com/logos-co/logos-package-downloader-module) module (merged across every configured repository); the UI also manages the repository list (add / remove / enable / disable). `package_downloader` does nothing until a consumer starts it, so the view calls its `start()` once both modules are connected, before its first catalog load, and again before the next if that start didn't succeed. A read that fails is not an empty catalog: a first load that failed says what it couldn't read, with Try again, and a reload that failed keeps the list it had and says so.

> 📖 Catalog formats (`logos-repo.json` / `index.json`):
> [logos-modules-release-tool/docs/catalog-format.md](https://github.com/logos-co/logos-modules-release-tool/blob/main/docs/catalog-format.md).

## Architecture

Each catalog row's primary action is resolved against its **currently
selected version** (Install / Upgrade / Downgrade / Reinstall / Retry /
Installed / Not available) and pinned to that row's **source repository**,
so a package name published by two repos can't cross-wire.

### Source vs origin

A catalog can draw packages from other catalogs (`includesUrl` in its
`logos-repo.json`). Such a row is listed — and sectioned — under the
repository the **user configured**, because that is the one they added and
grouping on anything else would render an aggregate catalog as no section at
all. So `repositoryName` is the shelf a package sits on, not necessarily who
put it there.

`originRepositoryName` is who put it there, carried per row **and per
version**: after a merge one package's versions can come from several
catalogs, so it follows the version picker. The Details panel is the surface
that says so — `Repository: My Distro (drawn from Team B)` — and it is the
only one, since the table groups by the configured repository. For a catalog
that draws from nobody the two are equal by definition, and so they are for
any row from a downloader predating the field.

### Built on basecamp-installer-common

The rows, filters, catalog loading and install pipeline are
[basecamp-installer-common](https://github.com/logos-co/basecamp-installer-common)'s,
shared with App Manager and compiled in. `src/Packages.*` is the page on it
(what the list shows, the checked rows' plan, the actions), with no module
calls of its own; `src/ModuleCalls.*` reaches package_downloader and
package_manager through the backend's typed wrappers, and
`src/PackageManagerBackend.*` mirrors `Packages` into the `.rep` and forwards
the modules' events. `src/qml/Installer` is a copy of the library's
JavaScript, the words both apps share: change them there, then run
`scripts/sync-installer-common.sh`.

### Basecamp confirms and carries out every change

The backend (`package_manager_ui_backend`) changes nothing on its own and writes nothing to the
package store. Install and uninstall each raise `confirm_install` / `confirm_uninstall` with
intents_module and answer the request's handle at once; the row says "Waiting for approval" until
the person answers in Basecamp. Then `request_settled_event` carries the outcome, which the backend
pulls with `get_intent_result` and the receipt only it holds. Basecamp carries out an approved
change; the list follows the Package Manager's `installed_packages_changed_event`, which the backend
keeps a `watch_installed_packages` call pending for.

- A source is an `lgx` address only (`request_install_from_source`), never a file on this machine.
- `request_upgrade` asks `confirm_upgrade`, never `update_package`; no view offers it yet: upgrades
  come in a later release.
- With no intents_module route nothing is asked, and the view says installing is not available:
  consent never fails open.

Where each route goes comes from the backend's configuration (G1048, `contracts/pm_ui_config.cddl`), protected
input a deployment writes, and from nothing else: the intents_module instance its requests go to (required),
and the catalog binding's provider and locator (without them no catalog metadata is read). The routes to
intents_module and to the Package Manager name no provider: the Runtime takes the one that the deployment's
rules allow, so those rules name the instance. A read that is not ready
is "catalog not available yet"; any other failure (an unlisted host, say) is shown as the provider gave it
and not retried. Each route asks only for the methods and events it uses.

`intent_resolved_event` is not used: it is a broadcast no rule lets a backend receive. The backend asks
`get_intent_result` about each request it raised and that is not settled, 1 s after it, 2 s later, then
every 4 s, until intents_module answers about it; while asks get no answer, less often, up to every 30 s.
If intents_module no longer knows a request (a restart, or a result kept too long), the outcome is not
known: the row says so (`request_state` 7, never "failed") and the list is read again.

The rest of this README still describes the Qt plugin before v2.

## How to Build

### Using Nix (Recommended)

#### Build Complete UI Plugin

```bash
# Build everything (default)
nix build

# Or explicitly
nix build '.#default'
```

The result will include:
- `/lib/package_manager_ui.dylib` (or `.so` on Linux) - The Package Manager UI plugin

#### Build Individual Components

```bash
# Build only the library (plugin)
nix build '.#lib'

# Build the standalone Qt application
nix build '.#app'
```

#### Development Shell

```bash
# Enter development shell with all dependencies
nix develop
```

**Note:** In zsh, you need to quote the target (e.g., `'.#default'`) to prevent glob expansion.

If you don't have flakes enabled globally, add experimental flags:

```bash
nix build --extra-experimental-features 'nix-command flakes'
```

The compiled artifacts can be found at `result/`

#### Running the Standalone App

After building the app with `nix build '.#app'`, you can run it:

```bash
# Run the standalone Qt application
# you need sudo if you install packages due to the permissions needed on `./result/` which is a nix mounted folder
sudo ./result/bin/logos-package-manager-ui-app
```

note: installed packages will go to `./result/modules`

#### Nix Organization

The nix build system is organized into modular files in the `/nix` directory:
- `nix/default.nix` - Common configuration (dependencies, flags, metadata)
- `nix/lib.nix` - UI plugin compilation
- `nix/app.nix` - Standalone Qt application compilation

## Output Structure

When built with Nix:

**Library build (`nix build '.#lib'`):**
```
result/
└── lib/
    └── package_manager_ui.dylib    # Logos Package Manager UI plugin
```

**App build (`nix build '.#app'`):**
```
result/
├── bin/
│   ├── logos-package-manager-ui-app    # Standalone Qt application
│   ├── logos_host                       # Logos host executable (for plugins)
│   └── logoscore                        # Logos core executable
├── lib/
│   ├── liblogos_core.dylib              # Logos core library
│   └── liblogos_sdk.dylib               # Logos SDK library
├── modules/
│   ├── capability_module_plugin.dylib
│   └── package_manager_plugin.dylib
└── package_manager_ui.dylib             # Qt plugin (loaded by app)
```

## Testing

### Unit tests

```bash
nix build .#checks.<system>.unit-tests -L              # e.g. aarch64-darwin
nix build .#checks.<system>.shared-installer-words -L
nix build .#checks.<system>.theme-literals -L
```

`tests/cpp` runs `src/Packages` on the library with fake package modules and
a fake Basecamp, and checks the sources make no raw module calls.
`shared-installer-words` checks `src/qml/Installer` is the pinned library's
JavaScript and that no view writes out a phrase it says (exceptions, with
reasons, in `tests/shared-words-allow.txt`). `theme-literals` checks the
views take colours and sizes from the design system's `Theme` (literals no
token fits, with reasons, in `tests/theme-literals-allow.txt`).

### View tests (QML)

```bash
nix run .#qml-tests
LOGOS_DESIGN_SYSTEM=../logos-design-system nix run .#qml-tests   # a local checkout
```

`tests/qml` runs the views headless, from a phone's width to a desktop's, on a
stand-in for the backend (`tests/qml/stubs`): nothing reaches past the sides,
and the sidebar, toolbar, table and details adapt as the design system's
layouts measure. They run on the design system Basecamp's master pins, as the
views do in it (`LOGOS_BASECAMP` names another Basecamp).

### UI integration tests

UI integration tests use [logos-qt-mcp](https://github.com/logos-co/logos-qt-mcp) to drive the plugin UI inside [logos-standalone-app](https://github.com/logos-co/logos-standalone-app) (headless).

### Hermetic CI test (one command)

```bash
nix build .#integration-test -L
```

This builds everything (including logos-standalone-app and the QML inspector), launches the plugin in headless mode, and runs the UI tests automatically. No extra inputs needed — the test infrastructure is provided by logos-module-builder via logos-standalone-app.

### Interactive testing

```bash
# 1. Build the plugin
nix build

# 2. Build the test framework (one-time)
nix build .#test-framework -o result-mcp

# 3. Run the plugin in logos-standalone-app (inspector starts on :3768)
nix run

# 4. Run the tests against the running app
node tests/ui-tests.mjs
```


## Windows

The app's package for x86_64 Windows is built on x86_64 Linux: `nix build .#app-lgx-windows`, and `.#app-lgx-verify-windows`
verifies it. The backend's tests are in `nix build .#tests-windows`: copy the folder to a Windows machine and run
`run-tests.ps1` there. A repository that gives a compiler of its own, as Basecamp does, takes
`lib.x86_64-linux.windowsFor { windowsPkgs = …; }`.

## Requirements

### Build Tools
- CMake (3.16 or later)
- Ninja build system
- pkg-config

### Dependencies
- Qt6 (qtbase)
- Qt6 Widgets (included in qtbase)
- Qt6 Remote Objects (qtremoteobjects)
- Qt6 Declarative (qtdeclarative)
- logos-liblogos
- logos-cpp-sdk (for header generation)
- logos-package-manager-module
- logos-capability-module
- zstd
- krb5
- abseil-cpp
