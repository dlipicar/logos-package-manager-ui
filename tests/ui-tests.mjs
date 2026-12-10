#!/usr/bin/env node
// Usage:
//   node tests/ui-tests.mjs                   # against a running app
//   node tests/ui-tests.mjs --ci <binary>     # launch, test, kill
//   node tests/ui-tests.mjs <substring>       # filter tests by name
//
// Requires: nix build .#test-framework -o result-mcp

import { resolve } from "node:path";

const root = process.env.LOGOS_QT_MCP || new URL("../result-mcp", import.meta.url).pathname;
const { test, run } = await import(resolve(root, "test-framework/framework.mjs"));

// Reload is the most stable mount signal — always present, always rendered.
async function waitForPmuiLoaded(app, timeout = 15000) {
  await app.waitFor(
    async () => { await app.expectTexts(["Reload"]); },
    { timeout, interval: 500, description: "Package Manager UI to load" }
  );
}

// The view mounts before the catalog has loaded, and isLoading is what gates
// the controls and the last-set state (hostVariant). Wait for it before
// asserting on either.
async function waitForCatalogLoaded(app, timeout = 20000) {
  await app.waitFor(
    async () => {
      if (await storeProperty(app, "isLoading")) throw new Error("still loading");
    },
    { timeout, interval: 500, description: "catalog to finish loading" }
  );
}

// findByType doesn't match QML-declared types (Qt mangles them as
// <Type>_QMLTYPE_<n>). Anchor lookups on the QObject objectName instead —
// BackendStore.qml sets objectName: "pmui.BackendStore".
async function storeProperty(app, propName) {
  const res = await app.findByProperty("objectName", "pmui.BackendStore");
  if (res.error || !res.matches || res.matches.length === 0) {
    throw new Error('No object found with objectName "pmui.BackendStore"');
  }
  return propertyOf(app, res.matches[0].id, propName);
}

// Evaluates an expression on the BackendStore; a QML error throws.
async function storeEvaluator(app) {
  const store = await app.findByProperty("objectName", "pmui.BackendStore");
  if (!store.matches || store.matches.length === 0) {
    throw new Error('No object found with objectName "pmui.BackendStore"');
  }
  const storeId = store.matches[0].id;
  return async (expression) => {
    const res = await app.inspector.send("evaluate", { objectId: storeId, expression });
    if (res.error) throw new Error(`${expression}: ${res.error}`);
    return res.result;
  };
}

function waitForIdle(app, description) {
  return app.waitFor(
    async () => {
      if ((await storeProperty(app, "waitingRequests")) > 0) throw new Error("a request is still waiting");
    },
    { timeout: 30000, interval: 500, description }
  );
}

async function propertyOf(app, objectId, propName) {
  const res = await app.getProperties(objectId);
  if (res.error) throw new Error(`getProperties failed: ${res.error}`);
  const prop = res.properties.find((p) => p.name === propName);
  if (!prop) throw new Error(`property "${propName}" not found`);
  return prop.value;
}

test("smoke: PMUI loads and shows title", async (app) => {
  await waitForPmuiLoaded(app);
  await app.expectTexts(["Package Manager"]);
});

test("smoke: subtitle renders", async (app) => {
  await waitForPmuiLoaded(app);
  await app.expectTexts(["Manage your plugins and packages."]);
});

test("smoke: top-bar action labels render", async (app) => {
  await waitForPmuiLoaded(app);
  // Installing from the CATALOG is a per-row action (ActionPill), not a
  // top-bar button. The always-present top-bar buttons are Install Local
  // Package (file picker), Reload and Manage Repositories.
  await app.expectTexts(["Install Local Package", "Reload", "Manage Repositories"]);
});

test("structure: no install from a file on this machine", async (app) => {
  await waitForPmuiLoaded(app);
  await waitForCatalogLoaded(app);

  // A source is an lgx address only (never a local file): the button and its menu item are gone.
  for (const name of ["pmui.installLocalButton", "pmui.moreInstallLocalItem", "pmui.installLocalDialog"]) {
    const res = await app.findByProperty("objectName", name);
    if (!res.error && res.matches && res.matches.length > 0) {
      throw new Error(`"${name}" is still present`);
    }
  }
});

test("failure notice: a message surfaces and can be dismissed", async (app) => {
  await waitForPmuiLoaded(app);

  // Every confirmation failure — refused, unreachable, cancelled, unanswered —
  // reaches the user through store.lastMessage and nothing else. Before this
  // existed those outcomes were completely silent, so pin both directions.
  //
  // The message is injected rather than provoked: provoking one means raising
  // a real confirm intent, and there is no host here to service it.
  const store = await app.findByProperty("objectName", "pmui.BackendStore");
  if (!store.matches || store.matches.length === 0) {
    throw new Error('No object found with objectName "pmui.BackendStore"');
  }
  const storeId = store.matches[0].id;

  await app.inspector.send("evaluate", {
    objectId: storeId,
    expression: 'd.lastMessage = "test: could not reach the host"',
  });

  const notice = await app.findByProperty("objectName", "pmui.messageNotice");
  if (!notice.matches || notice.matches.length === 0) {
    throw new Error('No object found with objectName "pmui.messageNotice"');
  }
  const noticeId = notice.matches[0].id;

  await app.waitFor(
    async () => {
      const shown = await propertyOf(app, noticeId, "shown");
      if (shown !== true) throw new Error(`notice not shown, got ${shown}`);
    },
    { timeout: 5000, interval: 250, description: "failure notice to appear" }
  );

  const message = await propertyOf(app, noticeId, "message");
  if (message !== "test: could not reach the host") {
    throw new Error(`notice shows the wrong text: ${JSON.stringify(message)}`);
  }

  // Dismiss the way the USER does — LogosNotice.hide() is what its close button
  // calls. Going through dismissMessage() instead would miss the bug this
  // guards: hide() ASSIGNS shown, so binding it destroys the binding and the
  // notice never returns.
  await app.inspector.send("evaluate", {
    objectId: noticeId,
    expression: "hide()",
  });
  await app.waitFor(
    async () => {
      const msg = await storeProperty(app, "lastMessage");
      if (msg !== "") throw new Error(`lastMessage not cleared, got ${JSON.stringify(msg)}`);
      const shown = await propertyOf(app, noticeId, "shown");
      if (shown !== false) throw new Error("notice still shown after dismiss");
    },
    { timeout: 5000, interval: 250, description: "failure notice to clear" }
  );

  // The one that matters: a SECOND failure after a dismiss must still surface.
  await app.inspector.send("evaluate", {
    objectId: storeId,
    expression: 'd.lastMessage = "test: a second failure"',
  });
  await app.waitFor(
    async () => {
      const shown = await propertyOf(app, noticeId, "shown");
      if (shown !== true) throw new Error("notice did not re-show after a dismiss");
    },
    { timeout: 5000, interval: 250, description: "failure notice to re-appear" }
  );

  await app.inspector.send("evaluate", { objectId: storeId, expression: "dismissMessage()" });
});

// Every install, upgrade and uninstall asks Basecamp first: the backend has no
// way in that carries an approval of its own. The pipeline behind the asking
// (one request at a time, held to what Basecamp approved) is
// basecamp-installer-common's, tested there and in tests/cpp.
test("install: the backend has no way to install that skips Basecamp", async (app) => {
  await waitForPmuiLoaded(app);
  const evaluate = await storeEvaluator(app);
  for (const slot of ["performInstall", "performUpgrade", "performUninstall", "installSelected"]) {
    if (await evaluate(`typeof backend.${slot}`) !== "undefined") {
      throw new Error(`backend.${slot} is back: it changes what no one approved`);
    }
  }
  if (await evaluate("typeof backend.confirmInstall") !== "function") {
    throw new Error("backend.confirmInstall is missing");
  }
});

// The table's columns at any width; the rest drop out as it narrows.
const KEPT_COLUMNS = ["Package", "Available", "Action"];

test("structure: table headers render", async (app) => {
  await waitForPmuiLoaded(app);
  // The old single "Status" column was split into per-row version + "Action":
  // "Available" is the picker for what would be installed. The other columns
  // drop out as the table narrows, Description first (at the runner's 1024 px
  // so do Size and Released); tests/qml checks which go when.
  await app.expectTexts(KEPT_COLUMNS);
});

test("store: exposes the documented properties with sane defaults", async (app) => {
  await waitForPmuiLoaded(app);
  await waitForCatalogLoaded(app);

  // Values depend on fixture; only types and existence are pinned here.
  const isLoading = await storeProperty(app, "isLoading");
  const waitingRequests = await storeProperty(app, "waitingRequests");
  const requestsAvailable = await storeProperty(app, "requestsAvailable");
  const catalogState = await storeProperty(app, "catalogState");
  const pageSize = await storeProperty(app, "pageSize");
  const currentPage = await storeProperty(app, "currentPage");
  const repositoryCount = await storeProperty(app, "repositoryCount");

  if (typeof isLoading   !== "boolean") throw new Error(`isLoading not boolean: ${isLoading}`);
  if (typeof waitingRequests !== "number") throw new Error(`waitingRequests not number: ${waitingRequests}`);
  if (typeof requestsAvailable !== "boolean") throw new Error(`requestsAvailable not boolean: ${requestsAvailable}`);
  if (typeof catalogState !== "number") throw new Error(`catalogState not number: ${catalogState}`);
  if (typeof pageSize    !== "number")  throw new Error(`pageSize not number: ${pageSize}`);
  if (typeof currentPage !== "number")  throw new Error(`currentPage not number: ${currentPage}`);
  if (typeof repositoryCount !== "number") throw new Error(`repositoryCount not number: ${repositoryCount}`);
  if (currentPage < 1) throw new Error(`currentPage must be 1-indexed, got ${currentPage}`);
  if (repositoryCount < 0) throw new Error(`repositoryCount must be >= 0, got ${repositoryCount}`);

  // The two the "Nothing available for this platform" empty state binds to.
  // Nothing else reads them on a healthy fixture, so without this a .rep /
  // BackendStore typo would surface only on a host with no packages at all —
  // i.e. only for the user the empty state exists for.
  const availableHereCount = await storeProperty(app, "availableHereCount");
  const hostVariant = await storeProperty(app, "hostVariant");
  if (typeof availableHereCount !== "number") {
    throw new Error(`availableHereCount not number: ${availableHereCount}`);
  }
  if (availableHereCount < 0) {
    throw new Error(`availableHereCount must be >= 0, got ${availableHereCount}`);
  }
  if (typeof hostVariant !== "string") {
    throw new Error(`hostVariant not string: ${hostVariant}`);
  }
  // package_manager always reports at least the host's own spelling.
  if (hostVariant.indexOf("-") < 0) {
    throw new Error(`hostVariant is not an <os>-<arch> variant: "${hostVariant}"`);
  }
});

test("store: idle state — no request waiting once catalog has loaded", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => {
      const loading = await storeProperty(app, "isLoading");
      if (loading) throw new Error("still loading");
    },
    { timeout: 20000, interval: 500, description: "catalog to finish loading" }
  );
  const waiting = await storeProperty(app, "waitingRequests");
  if (waiting !== 0) throw new Error(`waitingRequests should be 0 at idle, got ${waiting}`);
});

test("search: typing into the search bar updates store.searchText", async (app) => {
  await waitForPmuiLoaded(app);

  const search = await app.findByProperty("placeholderText", "Search packages…");
  if (!search.matches || search.matches.length === 0) {
    throw new Error("Search bar not found");
  }
  const searchId = search.matches[0].id;

  // Drive via setProperty rather than typing — typing depends on the focus chain.
  await app.inspector.send("setProperty", {
    objectId: searchId, property: "text", value: "waku",
  });

  await app.waitFor(
    async () => {
      const t = await storeProperty(app, "searchText");
      if (t !== "waku") throw new Error(`searchText="${t}" (expected "waku")`);
    },
    { timeout: 5000, interval: 250, description: "store.searchText to mirror search bar" }
  );
}, { skip: ["offscreen"] });

test("search: clearing search resets totalCount to its pre-filter value", async (app) => {
  await waitForPmuiLoaded(app);

  const totalBefore = await storeProperty(app, "totalCount");

  const search = await app.findByProperty("placeholderText", "Search packages…");
  const searchId = search.matches[0].id;

  await app.inspector.send("setProperty", { objectId: searchId, property: "text", value: "nothing-matches-this-zzzzz" });
  await app.waitFor(
    async () => {
      const t = await storeProperty(app, "totalCount");
      // A fixture happening to contain this row is a fixture issue, not a test bug.
      if (t !== 0) throw new Error(`expected 0 results, got ${t}`);
    },
    { timeout: 5000, interval: 250, description: "filter to apply" }
  );

  await app.inspector.send("setProperty", { objectId: searchId, property: "text", value: "" });
  await app.waitFor(
    async () => {
      const t = await storeProperty(app, "totalCount");
      if (t !== totalBefore) throw new Error(`expected ${totalBefore} after clear, got ${t}`);
    },
    { timeout: 5000, interval: 250, description: "totalCount to recover" }
  );
}, { skip: ["offscreen"] });

// A hardcoded "⌘K" chip drew tofu on Windows and named the wrong key on Linux.
test("search: the shortcut chip shows the platform's text (⌘K on macOS, Ctrl+K elsewhere)", async (app) => {
  await waitForPmuiLoaded(app);

  // The page header's search and its bar both carry the hint; the bar's
  // inner text field matches the placeholder too, without one.
  const search = await app.findByProperty("placeholderText", "Search packages…");
  const hints = [];
  for (const m of search.matches ?? []) {
    const res = await app.getProperties(m.id);
    const prop = res.properties?.find((p) => p.name === "shortcutHint");
    if (prop) hints.push(prop.value);
  }
  const expected = process.platform === "darwin" ? "⌘K" : "Ctrl+K";
  if (hints.length === 0 || hints.some((hint) => hint !== expected)) {
    throw new Error(`shortcutHint=${JSON.stringify(hints)} (expected each "${expected}")`);
  }
});

test("filter tabs: All/Installed/Not Installed labels render", async (app) => {
  await waitForPmuiLoaded(app);
  await app.expectTexts(["All", "Installed", "Not Installed"]);
});

test("filter tabs: clicking 'Not Installed' updates store.installStateFilter", async (app) => {
  await waitForPmuiLoaded(app);

  // Wait for the catalog to finish loading before driving the tabs
  await app.waitFor(
    async () => {
      const loading = await storeProperty(app, "isLoading");
      if (loading) throw new Error("still loading");
    },
    { timeout: 20000, interval: 500, description: "catalog to finish loading" }
  );

  // Use exact matching: substring would let "Installed" match the "Not Installed"
  // tab, and the bare "All" matches the sidebar's Types entry before the tab.
  await app.click("Not Installed", { exact: true });
  await app.waitFor(
    async () => {
      const v = await storeProperty(app, "installStateFilter");
      if (v !== 2) throw new Error(`installStateFilter=${v} (expected 2)`);
    },
    { timeout: 5000, interval: 250, description: "filter state to switch" }
  );

  await app.click("Installed", { exact: true });
  await app.waitFor(
    async () => {
      const v = await storeProperty(app, "installStateFilter");
      if (v !== 1) throw new Error(`installStateFilter=${v} (expected 1)`);
    },
    { timeout: 5000, interval: 250, description: "filter to switch to Installed" }
  );
});

test("paginator: currentPage starts at 1 and is bounded by totalCount", async (app) => {
  await waitForPmuiLoaded(app);

  const total = await storeProperty(app, "totalCount");
  const pageSize = await storeProperty(app, "pageSize");
  const currentPage = await storeProperty(app, "currentPage");

  if (currentPage < 1) throw new Error(`currentPage must be 1-indexed, got ${currentPage}`);

  // Paginator is only visible when totalCount > 0; otherwise the bound check is moot.
  if (total > 0) {
    const maxPage = Math.max(1, Math.ceil(total / pageSize));
    if (currentPage > maxPage) {
      throw new Error(`currentPage=${currentPage} exceeds maxPage=${maxPage}`);
    }
  }
});

test("paginator: applying a filter resets currentPage to 1", async (app) => {
  await waitForPmuiLoaded(app);

  // PagingProxy resets currentPage on source-model reset, which a filter change triggers.
  // Use exact, unambiguous tab labels: bare "All" also matches the Types-sidebar
  // entry (a different-typed clickable the click router can't drive), so drive the
  // reset off the two unambiguous state tabs instead.
  await app.click("Not Installed", { exact: true });
  await app.click("Installed", { exact: true });
  await app.waitFor(
    async () => {
      const p = await storeProperty(app, "currentPage");
      if (p !== 1) throw new Error(`currentPage=${p} (expected 1 after filter change)`);
    },
    { timeout: 5000, interval: 250, description: "currentPage to reset to 1" }
  );
});

test("sort: clicking a column header updates store.sortRole", async (app) => {
  await waitForPmuiLoaded(app);

  await app.click("Type");
  await app.waitFor(
    async () => {
      const role = await storeProperty(app, "sortRole");
      if (role !== "type") throw new Error(`sortRole="${role}" (expected "type")`);
    },
    { timeout: 5000, interval: 250, description: "sortRole to update" }
  );
}, { skip: ["offscreen"] });

test("details panel: hidden by default (no selection)", async (app) => {
  await waitForPmuiLoaded(app);

  // DetailsPanel may still be in the tree but invisible; check `visible` per match
  // rather than asserting absence from the tree.
  const res = await app.findByProperty("text", "Details");
  if (res.matches && res.matches.length > 0) {
    let anyVisible = false;
    for (const m of res.matches) {
      try {
        const visible = await propertyOf(app, m.id, "visible");
        if (visible) { anyVisible = true; break; }
      } catch { /* property missing — skip */ }
    }
    if (anyVisible) {
      throw new Error("DetailsPanel header visible without a selected row");
    }
  }
});

// What packages.show does ("Show in Package Manager"): start the search for a
// package, then ask for its details at once, while the list is still being
// filtered. The details must be that package's. Asked for by row, they opened
// nothing, or the package that had moved into that row.
test("details panel: a package shown by name opens its own details while the list filters", async (app) => {
  await waitForPmuiLoaded(app);
  await waitForCatalogLoaded(app);
  const evaluate = await storeEvaluator(app);
  await evaluate("clearSelectedDetails()");
  await evaluate('setSearchText("")');
  await app.waitFor(async () => {
    if ((await evaluate("searchText")) !== "") throw new Error("search not cleared yet");
  }, { timeout: 10000, interval: 250, description: "the search to clear" });

  // The last package on the page: the search moves it to the top.
  const target = await evaluate(`(function () {
    var r = packageRoleIds, m = packagesModel;
    for (var i = m.rowCount() - 1; i > 0; i--) {
      var n = m.data(m.index(i, 0), r.name);
      if (n) return n;
    }
    return "";
  })()`);
  // No catalogue (Basecamp's standalone mode): nothing to search for. The QML
  // test test_details_open_for_the_package_named_not_its_row covers it there.
  if (!target) return;

  const name = JSON.stringify(target);
  await evaluate(`(setSearchText(${name}), showDetailsForName(${name}))`);
  try {
    await app.waitFor(async () => {
      const shown = await evaluate("selectedPackageDetails.name || ''");
      if (shown !== target) throw new Error(`details show "${shown}"`);
    }, { timeout: 10000, interval: 250, description: `${target}'s details` });
  } finally {
    await evaluate('setSearchText("")');
    await evaluate("clearSelectedDetails()");
  }
});

// The old top-bar bulk Install/Uninstall buttons (gated on
// hasInstallableSelection / hasUninstallableSelection) were replaced by a
// single dependency-aware per-row action flow. Those two booleans are gone;
// the surviving store-level invariants are runnableActionCount (drives the
// hidden "Run Actions (N)" button) and actionSummary (the per-category
// breakdown). With nothing selected, neither should report pending work.
test("actions: runnableActionCount is 0 with no selection", async (app) => {
  await waitForPmuiLoaded(app);
  const count = await storeProperty(app, "runnableActionCount");
  if (count !== 0) {
    throw new Error(`runnableActionCount=${count} on initial load (expected 0)`);
  }
});

test("actions: actionSummary reports no pending actions with no selection", async (app) => {
  await waitForPmuiLoaded(app);
  const summary = await storeProperty(app, "actionSummary");
  // actionSummary carries only non-zero category counts, so an empty/zero
  // total means nothing is queued.
  const total = summary && typeof summary === "object"
    ? Object.values(summary).reduce((a, b) => a + (Number(b) || 0), 0)
    : 0;
  if (total !== 0) {
    throw new Error(`actionSummary totals ${total} on initial load (expected 0): ${JSON.stringify(summary)}`);
  }
});

test("empty state: keyed on repositoryCount, not filtered totalCount", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => {
      const loading = await storeProperty(app, "isLoading");
      if (loading) throw new Error("still loading");
    },
    { timeout: 20000, interval: 500, description: "catalog to finish loading" }
  );

  const repoCount = await storeProperty(app, "repositoryCount");
  if (typeof repoCount !== "number") {
    throw new Error(`repositoryCount type=${typeof repoCount}`);
  }

  if (repoCount === 0) {
    // No repos configured — empty state is the correct surface.
    await app.expectTexts(["No repositories configured"]);
    await app.expectTexts(["Add a package repository to browse and install plugins and modules."]);
    return;
  }

  // Repos are configured. Filtering the package list to 0 must NOT show
  // the "No repositories configured" empty state (that used to flicker
  // on category / type / install-state switches because it keyed off
  // filtered totalCount).
  const totalBefore = await storeProperty(app, "totalCount");
  const search = await app.findByProperty("placeholderText", "Search packages…");
  if (!search.matches || search.matches.length === 0) throw new Error("Search bar not found");
  const searchId = search.matches[0].id;

  await app.inspector.send("setProperty", {
    objectId: searchId, property: "text", value: "nothing-matches-this-zzzzz",
  });
  await app.waitFor(
    async () => {
      const t = await storeProperty(app, "totalCount");
      if (t !== 0) throw new Error(`expected 0 results, got ${t}`);
    },
    { timeout: 5000, interval: 250, description: "filter to return 0 results" }
  );

  const repoAfterFilter = await storeProperty(app, "repositoryCount");
  if (repoAfterFilter === 0) {
    throw new Error("repositoryCount must stay > 0 when only the package filter is empty");
  }
  // Package list chrome stays mounted (empty state would hide it).
  await app.expectTexts(KEPT_COLUMNS);

  // Restore so later tests start from a clean state.
  await app.inspector.send("setProperty", { objectId: searchId, property: "text", value: "" });
  await app.waitFor(
    async () => {
      const t = await storeProperty(app, "totalCount");
      if (t !== totalBefore) throw new Error(`expected ${totalBefore} after clear, got ${t}`);
    },
    { timeout: 5000, interval: 250, description: "totalCount to recover" }
  );
}, { skip: ["offscreen"] });

test("empty state: install-state filter switches do not drop repositoryCount", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => {
      const loading = await storeProperty(app, "isLoading");
      if (loading) throw new Error("still loading");
    },
    { timeout: 20000, interval: 500, description: "catalog to finish loading" }
  );

  const repoBefore = await storeProperty(app, "repositoryCount");
  if (repoBefore === 0) return; // nothing to regress against

  await app.click("Not Installed", { exact: true });
  await app.click("Installed", { exact: true });
  await app.click("All", { exact: true });

  const repoAfter = await storeProperty(app, "repositoryCount");
  if (repoAfter !== repoBefore) {
    throw new Error(
      `repositoryCount changed during install-state filter switches: before=${repoBefore} after=${repoAfter}`
    );
  }
  await app.expectTexts(KEPT_COLUMNS);
}, { skip: ["offscreen"] });

test("reload: clicking the reload button triggers a refresh cycle", async (app) => {
  await waitForPmuiLoaded(app);

  // reloadCatalog is a no-op stub for empty fixtures; we only assert the click
  // doesn't error and the app settles back to not-loading.
  await app.click("Reload");
  await app.waitFor(
    async () => {
      const loading = await storeProperty(app, "isLoading");
      if (loading) throw new Error("still loading");
    },
    { timeout: 15000, interval: 500, description: "refresh cycle to settle" }
  );
});

test("regression: store.totalCount and pageSize are integers, not strings", async (app) => {
  // Old QtRO bug serialised int props as strings on macOS, silently breaking ceil arithmetic.
  await waitForPmuiLoaded(app);
  const total = await storeProperty(app, "totalCount");
  const pageSize = await storeProperty(app, "pageSize");
  if (typeof total !== "number")    throw new Error(`totalCount type=${typeof total}`);
  if (typeof pageSize !== "number") throw new Error(`pageSize type=${typeof pageSize}`);
});

test("regression: availableTypes always includes 'All' as the first entry", async (app) => {
  // The type sidebar must show 'All' even before packages load.
  await waitForPmuiLoaded(app);
  const types = await storeProperty(app, "availableTypes");
  if (!Array.isArray(types) || types.length === 0) {
    throw new Error(`availableTypes is empty: ${JSON.stringify(types)}`);
  }
  if (types[0] !== "All") {
    throw new Error(`availableTypes[0]="${types[0]}" (expected "All")`);
  }
});

test("regression: sortOrder is one of Qt.AscendingOrder/DescendingOrder", async (app) => {
  await waitForPmuiLoaded(app);
  const order = await storeProperty(app, "sortOrder");
  if (order !== 0 && order !== 1) {
    throw new Error(`sortOrder=${order} (expected 0 or 1)`);
  }
});

// ─── Row-click regression tests ────────────────────────────────────
async function firstVisibleRowLabel(app) {
  const total = await storeProperty(app, "totalCount");
  if (!total || total === 0) return null;

  const store = await app.findByProperty("objectName", "pmui.BackendStore");
  if (!store.matches || store.matches.length === 0) return null;
  const storeId = store.matches[0].id;

  const res = await app.inspector.send("evaluate", {
    objectId: storeId,
    expression: `(function() {
      var m = packagesModel;
      if (!m || m.rowCount() === 0) return "";
      var rn = m.roleNames();
      var role = -1;
      for (var k in rn) {
        if (String(rn[k]) === "displayName") { role = parseInt(k); break; }
      }
      if (role < 0) return "";
      return String(m.data(m.index(0, 0), role) || "");
    })()`,
  });
  if (res.error) return null;
  const label = res.result;
  return (typeof label === "string" && label.length > 0) ? label : null;
}

test("row click: single click populates selectedPackageDetails", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => {
      const loading = await storeProperty(app, "isLoading");
      if (loading) throw new Error("still loading");
    },
    { timeout: 10000, interval: 500, description: "catalog to load" }
  );

  const label = await firstVisibleRowLabel(app);
  if (!label) return;   // empty fixture — nothing to click

  await app.click(label, { exact: true });
  await app.waitFor(
    async () => {
      const details = await storeProperty(app, "selectedPackageDetails");
      if (!details || !details.name) {
        throw new Error(`no details after single click: ${JSON.stringify(details)}`);
      }
    },
    { timeout: 5000, interval: 250,
      description: "selectedPackageDetails to populate on first click" }
  );
});

// `packages.show` has no click in this view behind it, so it only shows the
// package: the person's click on Install is what asks for the install dialog.
// Delivered here the way the backend hands it over. An install asked for
// would put up Basecamp's install gate or, with nobody to ask, end in a
// "nothing was changed" message.
test("reveal: packages.show through intents_module shows the package and asks for nothing",
  async (app) => {
    await waitForPmuiLoaded(app);
    await waitForCatalogLoaded(app);
    await waitForIdle(app, "earlier installs to end");
    const evaluate = await storeEvaluator(app);
    const firstRow = "packagesModel.rowCount() > 0 ? String(packagesModel.data(" +
                     "packagesModel.index(0, 0), packageRoleIds.name) || '') : ''";
    const name = await evaluate(firstRow);
    // No catalogue (Basecamp's standalone mode): nothing to show. The QML
    // tests cover it there.
    if (!name) return;
    await evaluate("dismissMessage()");
    await evaluate("clearSelectedDetails()");
    // Filtered first, so the row stays where the reveal finds it.
    await evaluate(`setSearchText(${JSON.stringify(name)})`);
    await app.waitFor(async () => {
      const first = await evaluate(firstRow);
      if (first !== name || (await storeProperty(app, "searchText")) !== name) {
        throw new Error(`first row is ${JSON.stringify(first)}`);
      }
    }, { timeout: 10000, interval: 250, description: "the list to filter to the package" });

    const reveal = await app.findByProperty("objectName", "pmui.revealRequest");
    if (!reveal.matches || reveal.matches.length === 0) throw new Error("no pmui.revealRequest");
    const onReveal = async (expression) => {
      const res = await app.inspector.send("evaluate", { objectId: reveal.matches[0].id, expression });
      if (res.error) throw new Error(`${expression}: ${res.error}`);
      return res.result;
    };
    await onReveal(`begin("pmui-test-reveal", ${JSON.stringify(name)})`);

    await app.waitFor(async () => {
      const shown = await evaluate("selectedPackageDetails.name || ''");
      if (shown !== name) throw new Error(`the details show ${JSON.stringify(shown)}`);
    }, { timeout: 10000, interval: 250, description: "the package's details to open" });
    await new Promise((r) => setTimeout(r, 2000));   // room for a request to show

    const gate = await app.findByProperty("objectName", "confirmationDialog.installGate");
    const gateUp = !!gate.matches && gate.matches.length > 0
      && (await propertyOf(app, gate.matches[0].id, "visible")) === true;
    const message = String(await storeProperty(app, "lastMessage"));
    const answered = (await onReveal("d.requestId")) === "";
    if (gateUp) {
      const cancel = await app.findByProperty("objectName", "confirmationDialog.installGate.cancel");
      if (cancel.matches && cancel.matches.length > 0) {
        await app.inspector.send("click", { objectId: cancel.matches[0].id });
      }
    }
    await evaluate("dismissMessage()");
    await evaluate("setSearchText('')");
    if (gateUp) throw new Error("the install gate opened with no click behind the request");
    if (message.includes(name)) throw new Error(`an install was asked for: ${JSON.stringify(message)}`);
    if (!answered) throw new Error("the request was never answered");
  });

// A catalog can draw packages from other catalogs; such a row is listed under
// the repository the user configured, so `repositoryName` alone cannot say
// whose bytes it carries. `originRepositoryName` is what answers that, and it
// has to survive the row transform, the model and the details hop to be worth
// anything.
//
// The fixture runs against a catalog that draws from nobody, so what is
// checkable here is the invariant that holds for every such row: origin is
// present and equals the repository. A row where the two silently differ, or
// where origin arrives empty, means the plumbing broke.
test("details: provenance fields are present and agree for a self-published row",
     async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => {
      const loading = await storeProperty(app, "isLoading");
      if (loading) throw new Error("still loading");
    },
    { timeout: 20000, interval: 500, description: "catalog to load" }
  );

  const label = await firstVisibleRowLabel(app);
  if (!label) return;   // empty fixture — nothing to click

  await app.click(label, { exact: true });
  let details;
  await app.waitFor(
    async () => {
      details = await storeProperty(app, "selectedPackageDetails");
      if (!details || !details.name) throw new Error("no details yet");
    },
    { timeout: 5000, interval: 250, description: "details to populate" }
  );

  const repo   = details.repositoryName || "";
  const origin = details.originRepositoryName || "";
  if (!repo) throw new Error(`row "${details.name}" has no repositoryName`);
  if (!origin) {
    throw new Error(
      `row "${details.name}" has no originRepositoryName — the row builder ` +
      `should fall back to repositoryName ("${repo}") when the catalog ` +
      `declares no origin`);
  }
  if (origin !== repo) {
    throw new Error(
      `row "${details.name}": origin "${origin}" differs from repository ` +
      `"${repo}", but this fixture's catalog draws from no other catalog`);
  }
  const originDisplay = details.originRepositoryDisplayName || "";
  if (!originDisplay) {
    throw new Error(`row "${details.name}" has no originRepositoryDisplayName`);
  }
});

// The Details panel is the only surface that names the source at all, so the
// line has to actually render — a field carried into `details` that no text
// ever shows is worth nothing to the reader.
test("details: the panel renders a Repository line", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => {
      const loading = await storeProperty(app, "isLoading");
      if (loading) throw new Error("still loading");
    },
    { timeout: 20000, interval: 500, description: "catalog to load" }
  );

  const label = await firstVisibleRowLabel(app);
  if (!label) return;

  await app.click(label, { exact: true });
  let details;
  await app.waitFor(
    async () => {
      details = await storeProperty(app, "selectedPackageDetails");
      if (!details || !details.name) throw new Error("no details yet");
    },
    { timeout: 5000, interval: 250, description: "details to populate" }
  );

  const label2 = details.repositoryDisplayName || details.repositoryName;
  await app.expectTexts([`Repository: ${label2}`]);
});

// The "drawn from" branch exists only for a package one catalog draws from
// another, which no live catalog produces yet — so the fixture can never reach
// it by clicking. Call the formatter directly instead, with a negative control
// on the same call so a formatter that ignored its input would fail one of them.
test("details: the Repository line names the origin only when it differs",
     async (app) => {
  await waitForPmuiLoaded(app);

  // The formatter object itself, not the panel root: a QML `id` is not in the
  // evaluate scope of the object that declares it.
  const fmt = await app.findByProperty("objectName", "pmui.DetailsPanel.formatter");
  if (!fmt.matches || fmt.matches.length === 0) {
    throw new Error('No object found with objectName "pmui.DetailsPanel.formatter"');
  }
  const fmtId = fmt.matches[0].id;

  async function format(detail) {
    const res = await app.inspector.send("evaluate", {
      objectId: fmtId,
      expression: `formatDetails(${JSON.stringify(detail)})`,
    });
    if (res.error) throw new Error(`evaluate failed: ${res.error}`);
    const out = res.result ?? res.value;
    if (typeof out !== "string") {
      throw new Error(`evaluate returned no string: ${JSON.stringify(res)}`);
    }
    return out;
  }

  const drawn = await format({
    name: "chat_module",
    repositoryDisplayName: "My Distro",
    originRepositoryDisplayName: "Team B",
  });
  if (!drawn.includes("Repository: My Distro (drawn from Team B)")) {
    throw new Error(`drawn-in row did not name its origin:\n${drawn}`);
  }

  // Negative control: same catalog on both sides must stay a bare line.
  const own = await format({
    name: "chat_module",
    repositoryDisplayName: "My Distro",
    originRepositoryDisplayName: "My Distro",
  });
  if (!own.includes("Repository: My Distro")) {
    throw new Error(`self-published row lost its Repository line:\n${own}`);
  }
  if (own.includes("drawn from")) {
    throw new Error(`self-published row claimed a foreign origin:\n${own}`);
  }
});

// ─── Categories sidebar scroll test ────────────────────────────────
// Bring the sidebar's Types section into view. It lives under Categories
// in a clipped Flickable; when the two together overflow, Types is not
// hittable until the Flickable is scrolled. No-op when there is no overflow.
async function scrollSidebarToBottom(app) {
  const scroll = await app.findByProperty("objectName", "pmui.CategorySidebar.scrollArea");
  if (!scroll.matches || scroll.matches.length === 0) return;
  const scrollId = scroll.matches[0].id;
  const res = await app.inspector.send("evaluate", {
    objectId: scrollId,
    expression: "contentY = Math.max(0, contentHeight - height); String(contentY)",
  });
  if (res.error) throw new Error(`sidebar scroll failed: ${res.error}`);
}

test("categories sidebar: scrollable when contents overflow", async (app) => {
  await waitForPmuiLoaded(app);

  const sidebar = await app.findByProperty("objectName", "pmui.CategorySidebar");
  if (!sidebar.matches || sidebar.matches.length === 0) {
    throw new Error("CategorySidebar not found via objectName");
  }
  const sidebarId = sidebar.matches[0].id;

  const scroll = await app.findByProperty("objectName", "pmui.CategorySidebar.scrollArea");
  if (!scroll.matches || scroll.matches.length === 0) {
    throw new Error("CategorySidebar.scrollArea not found");
  }
  const scrollId = scroll.matches[0].id;

  const clip           = await propertyOf(app, scrollId, "clip");
  const height         = await propertyOf(app, scrollId, "height");
  const contentHeight  = await propertyOf(app, scrollId, "contentHeight");
  const overflowing    = await propertyOf(app, sidebarId, "overflowing");

  if (clip !== true) {
    throw new Error(`scrollArea.clip=${clip} (expected true — content must not bleed)`);
  }
  if (typeof height !== "number" || height <= 0) {
    throw new Error(`scrollArea.height=${height} (expected positive number)`);
  }
  if (typeof contentHeight !== "number" || contentHeight <= 0) {
    throw new Error(`scrollArea.contentHeight=${contentHeight} (expected positive number)`);
  }
  // Sanity: the "overflowing" alias mirrors the underlying gate.
  const expectedOverflow = contentHeight > height;
  if (overflowing !== expectedOverflow) {
    throw new Error(
      `overflowing=${overflowing} but contentHeight(${contentHeight}) > height(${height}) => ${expectedOverflow}`);
  }

  if (overflowing) {
    const targetY = Math.min(50, contentHeight - height);
    await app.inspector.send("setProperty", {
      objectId: scrollId, property: "contentY", value: targetY,
    });
    await app.waitFor(
      async () => {
        const y = await propertyOf(app, scrollId, "contentY");
        if (Math.abs(y - targetY) > 1) {
          throw new Error(`contentY=${y} (expected ~${targetY}) — sidebar didn't scroll`);
        }
      },
      { timeout: 2000, interval: 100, description: "sidebar to scroll to targetY" }
    );
    await app.inspector.send("setProperty", {
      objectId: scrollId, property: "contentY", value: 0,
    });
  }
});

test("row click after type filter: details.type matches the filtered type", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => {
      const loading = await storeProperty(app, "isLoading");
      if (loading) throw new Error("still loading");
    },
    { timeout: 10000, interval: 500, description: "catalog to load" }
  );

  // Pick a real Type (not "All") from the sidebar. Skip if the fixture
  // hasn't produced more than the "All" sentinel.
  const types = await storeProperty(app, "availableTypes");
  if (!Array.isArray(types) || types.length < 2) return;
  const chosenType = types[1];

  // The sidebar's Types entries are labelled by the type string itself.
  // Types sits BELOW Categories inside a clipped Flickable, so with a
  // fixture that has several categories it starts out scrolled off the
  // bottom. The item is in the object tree either way, so a click resolves
  // and silently lands nowhere — scroll it into view first.
  await scrollSidebarToBottom(app);
  await app.click(chosenType, { exact: true });
  await app.waitFor(
    async () => {
      const idx = await storeProperty(app, "selectedTypeIndex");
      if (idx !== 1) throw new Error(`selectedTypeIndex=${idx} (expected 1)`);
    },
    { timeout: 5000, interval: 250, description: "type filter to apply" }
  );

  const label = await firstVisibleRowLabel(app);
  if (!label) return;   // no rows in this type — skip cleanly

  await app.click(label, { exact: true });
  await app.waitFor(
    async () => {
      const details = await storeProperty(app, "selectedPackageDetails");
      if (!details || !details.name) {
        throw new Error(`no details after click: ${JSON.stringify(details)}`);
      }
      if (details.type !== chosenType) {
        throw new Error(
          `details.type="${details.type}" (expected "${chosenType}") — ` +
          `clicked row belonged to a different type, backend acted on the ` +
          `raw model row instead of the filtered proxy row`);
      }
    },
    { timeout: 5000, interval: 250,
      description: "details to match the filtered type" }
  );

  // Hand the filter back. This test is the only one that deliberately
  // leaves a non-default type selected, and every later test that reads
  // the model would otherwise inherit it.
  await resetStoreFilters(app);
});

// ─── "Local" synthetic-repo tests ──────────────────────────────────
// PackageManagerBackend synthesises rows for installed packages the
// catalog doesn't publish. They carry repositoryUrl="" and
// repositoryDisplayName="Local", and sit in a section tier below all
// real repos. These tests assert the invariant without requiring a
// specific test fixture — they inspect the model in place.

async function inspectPackagesModel(app, expression) {
  const store = await app.findByProperty("objectName", "pmui.BackendStore");
  if (!store.matches || store.matches.length === 0) {
    throw new Error("BackendStore not found");
  }
  const storeId = store.matches[0].id;

  const res = await app.inspector.send("evaluate", {
    objectId: storeId,
    expression: `(function() {
      var m = packagesModel;
      if (!m) return null;
      ${expression}
    })()`,
  });
  // Surface eval errors verbatim — swallowing them into `null` made
  // every failure indistinguishable from "packagesModel is null".
  if (res.error) {
    throw new Error(`evaluate on packagesModel threw: ${res.error}`);
  }
  return res.result;
}

// Reset the store's filter state so a test can rely on the full model
// without inheriting whatever the previous test left behind (a type
// pick, a category, a search string). Uses the store's own setters —
// those go through push* over QtRO so the source-side proxy actually
// resets, not just the replica.
// Push showUnavailable and wait for the replica to echo it back — a push*
// issued is not a push* landed, and the caller reads totalCount right after.
async function setStoreShowUnavailable(app, show) {
  const store = await app.findByProperty("objectName", "pmui.BackendStore");
  if (!store.matches || store.matches.length === 0) return;
  await app.inspector.send("evaluate", {
    objectId: store.matches[0].id,
    expression: `setShowUnavailable(${show ? "true" : "false"})`,
  });
  await app.waitFor(
    async () => {
      const v = await storeProperty(app, "showUnavailable");
      if (v !== show) throw new Error(`showUnavailable=${v} (expected ${show})`);
    },
    { timeout: 5000, interval: 200, description: `showUnavailable to become ${show}` }
  );
}

async function resetStoreFilters(app) {
  const store = await app.findByProperty("objectName", "pmui.BackendStore");
  if (!store.matches || store.matches.length === 0) return;
  const storeId = store.matches[0].id;
  await app.inspector.send("evaluate", {
    objectId: storeId,
    expression: `(function() {
      selectType(0);
      selectCategory(0);
      setSearchText("");
      setInstallStateFilter(0);
      setShowUnavailable(false);
    })()`,
  });

  // Those are push* calls over QtRO — issuing them is not the same as
  // them landing. Without this wait a caller can read a model that is
  // still filtered by whatever the previous test left behind, pick a row
  // index from it, and then act on a different row once the reset
  // arrives. Poll the replica until the state it asked for is real.
  await app.waitFor(
    async () => {
      const type   = await storeProperty(app, "selectedTypeIndex");
      const cat    = await storeProperty(app, "selectedCategoryIndex");
      const search = await storeProperty(app, "searchText");
      const state  = await storeProperty(app, "installStateFilter");
      const unavail = await storeProperty(app, "showUnavailable");
      if (type !== 0 || cat !== 0 || search !== "" || state !== 0 || unavail !== false) {
        throw new Error(
          `filters not reset yet (type=${type} cat=${cat} ` +
          `search="${search}" state=${state} showUnavailable=${unavail})`);
      }
    },
    { timeout: 5000, interval: 100, description: "store filters to reset" }
  );

  // The properties flip immediately, but the proxies re-filter on a 30ms
  // debounce (m_filterApplyTimer), so for a moment the model still has the
  // PREVIOUS shape while the filter state already reads clean. A caller
  // that scans the model in that window picks a row index that then moves
  // under it — and acting on a stale index silently hits a different row.
  // Wait for the row count to hold steady across a gap wider than the
  // debounce before handing the model back.
  let lastCount = null;
  await app.waitFor(
    async () => {
      const now = await storeProperty(app, "totalCount");
      const settled = lastCount !== null && now === lastCount;
      lastCount = now;
      if (!settled) throw new Error(`totalCount still settling (${now})`);
    },
    { timeout: 5000, interval: 200, description: "model to settle after reset" }
  );
}

// Read the backend-exposed role name → int map for `packagesModel`. Must
// go through `evaluate` + JSON — `getProperties` on a `property var` /
// QVariantMap yields the string "<QJSValue>" instead of the map's
// entries (QML's property system wraps var-typed values in QJSValue,
// which the inspector can't unpack). Evaluate returns actual JS values,
// and JSON.stringify guarantees a plain-string transport.
async function fetchPackageRoleIds(app) {
  const store = await app.findByProperty("objectName", "pmui.BackendStore");
  if (!store.matches || store.matches.length === 0) {
    throw new Error("BackendStore not found");
  }
  const storeId = store.matches[0].id;
  const res = await app.inspector.send("evaluate", {
    objectId: storeId,
    expression: `(function() {
      var src = backend ? backend.packageRoleIds : null;
      if (!src) return "";
      var out = {};
      for (var k in src) out[k] = src[k];
      return JSON.stringify(out);
    })()`,
  });
  if (res.error) throw new Error(`packageRoleIds eval threw: ${res.error}`);
  if (!res.result || typeof res.result !== "string") return null;
  try { return JSON.parse(res.result); } catch (_) { return null; }
}

test("local section: any empty-repositoryUrl row is labelled 'local'", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => {
      const loading = await storeProperty(app, "isLoading");
      if (loading) throw new Error("still loading");
    },
    { timeout: 20000, interval: 500, description: "catalog to finish loading" }
  );
  await resetStoreFilters(app);
  const totalCount = await storeProperty(app, "totalCount");
  if (!totalCount || totalCount === 0) return;

  // roleNames() isn't Q_INVOKABLE on QAbstractItemModel, so we resolve
  // role IDs via the backend PROP exposed on the store as packageRoleIds
  // (populated once at backend construction from the model's roleNames).
  const roleIds = await fetchPackageRoleIds(app);
  if (!roleIds || typeof roleIds !== "object") {
    throw new Error(`packageRoleIds unavailable on BackendStore: ${JSON.stringify(roleIds)}`);
  }
  const urlRole  = roleIds.repositoryUrl;
  const dispRole = roleIds.repositoryDisplayName;
  const nameRole = roleIds.moduleName;
  if (typeof urlRole !== "number" || typeof dispRole !== "number") {
    throw new Error(
      "packageRoleIds is missing repositoryUrl / repositoryDisplayName: " +
      JSON.stringify(roleIds));
  }

  // Walk the whole packagesModel via QML JS — cheap even at fixture scale.
  // For every row where repositoryUrl is empty, the row MUST carry the
  // canonical lowercase "local" repositoryDisplayName. If no such row
  // exists the fixture has no local-only packages and the invariant is
  // vacuously satisfied (test returns "ok").
  const outcome = await inspectPackagesModel(app, `
    var URL = ${urlRole}, DISP = ${dispRole}, NAME = ${typeof nameRole === "number" ? nameRole : -1};
    var offenders = [];
    for (var i = 0; i < m.rowCount(); ++i) {
      var idx = m.index(i, 0);
      var url = String(m.data(idx, URL) || "");
      if (url.length > 0) continue;
      var disp = String(m.data(idx, DISP) || "");
      if (disp !== "local") {
        var name = NAME >= 0 ? String(m.data(idx, NAME) || "") : "";
        offenders.push(name + ": '" + disp + "'");
      }
    }
    return offenders.length === 0 ? "ok" : "bad:" + offenders.join(",");
  `);

  if (outcome === null) throw new Error("packagesModel is null on BackendStore");
  if (outcome !== "ok") {
    throw new Error("empty-repo rows with wrong repositoryDisplayName: " + outcome);
  }
});

test("local section: 'No repositories configured' hides when local rows exist", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => {
      const loading = await storeProperty(app, "isLoading");
      if (loading) throw new Error("still loading");
    },
    { timeout: 20000, interval: 500, description: "catalog to finish loading" }
  );

  const repoCount = await storeProperty(app, "repositoryCount");
  const totalCount = await storeProperty(app, "totalCount");
  // Empty-state CTA is visible iff repositoryCount === 0 AND totalCount === 0.
  // Any other combination should not surface the CTA — verify by absence of
  // its subtitle text.
  if (repoCount > 0 || totalCount > 0) {
    const res = await app.findByProperty(
      "text", "Add a package repository to browse and install plugins and modules.");
    if (res.matches && res.matches.length > 0) {
      for (const m of res.matches) {
        try {
          const visible = await propertyOf(app, m.id, "visible");
          if (visible) {
            throw new Error(
              `empty-state CTA visible with repositoryCount=${repoCount} ` +
              `and totalCount=${totalCount} — expected hidden`);
          }
        } catch (e) {
          if (String(e.message).startsWith("empty-state CTA")) throw e;
          // property missing on that match — skip
        }
      }
    }
  }
});

// ─── Picker-driven size/date change ────────────────────────────────
// setRowVersion mirrors the picked version's catalog size/releasedAt
// into pkg["size"]/pkg["dateUpdated"] via rowaction::applyPickedSizeAndDate.
// Guard: moving the picker on a multi-version package must update at
// least one of size/dateUpdated. Skips cleanly if no fixture package has
// multiple versions (offscreen / empty catalog).
test("picker: switching version updates size/dateUpdated", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => { if (await storeProperty(app, "isLoading")) throw new Error("loading"); },
    { timeout: 20000, interval: 500, description: "catalog to finish loading" }
  );
  // Empty fixture on offscreen CI → skip. Same reason as the local-section
  // test above.
  await resetStoreFilters(app);
  const totalCount = await storeProperty(app, "totalCount");
  if (!totalCount || totalCount === 0) return;

  const roleIds = await fetchPackageRoleIds(app);
  if (!roleIds || typeof roleIds !== "object") {
    throw new Error(`packageRoleIds unavailable on BackendStore: ${JSON.stringify(roleIds)}`);
  }
  const sizeRole   = roleIds.size;
  const dateRole   = roleIds.dateUpdated;
  const avRole     = roleIds.availableVersions;
  const selVerRole = roleIds.selectedVersionIndex;
  if (typeof sizeRole !== "number" || typeof dateRole !== "number" ||
      typeof avRole !== "number" || typeof selVerRole !== "number") {
    throw new Error(
      "packageRoleIds missing size/dateUpdated/availableVersions/selectedVersionIndex: " +
      JSON.stringify(roleIds));
  }

  const store = await app.findByProperty("objectName", "pmui.BackendStore");
  if (!store.matches || store.matches.length === 0) throw new Error("BackendStore not found");
  const storeId = store.matches[0].id;

  async function evalOnStore(expression, label) {
    const res = await app.inspector.send("evaluate", { objectId: storeId, expression });
    if (res.error) throw new Error(`${label}: evaluate threw: ${res.error}`);
    return res.result;
  }

  // Pick a row where availableVersions[0] and [1] DIFFER in size or date.
  // Skipping fixture-degenerate rows here — where two versions coincidentally
  // share both fields — is what makes this test non-flaky: the assertion at
  // the bottom can only prove the wiring works if the picked row's versions
  // produce observably different values.
  const initial = await evalOnStore(`(function() {
      var m = packagesModel;
      if (!m) return "no-model";
      var AV = ${avRole}, SIZE = ${sizeRole}, DATE = ${dateRole};
      for (var i = 0; i < m.rowCount(); ++i) {
        var idx = m.index(i, 0);
        var av  = m.data(idx, AV);
        if (!av || av.length < 2) continue;
        var v0 = av[0] || {}, v1 = av[1] || {};
        if (String(v0.size) === String(v1.size) &&
            String(v0.releasedAt) === String(v1.releasedAt)) continue;
        return String(i) + "|" +
               String(m.data(idx, SIZE) || "") + "|" +
               String(m.data(idx, DATE) || "");
      }
      return "no-usable-row";
    })()`, "initial sample");
  if (initial === "no-usable-row") return;   // no distinguishable multi-version row
  if (typeof initial !== "string" || initial.startsWith("no-")) {
    throw new Error(`could not sample initial state: ${initial}`);
  }
  const [rowStr, size0, date0] = initial.split("|");
  const rowIndex = parseInt(rowStr, 10);

  // Move the picker to index 1.
  await evalOnStore(`setRowVersion(${rowIndex}, 1)`, "setRowVersion(1)");

  await app.waitFor(async () => {
    const idx = await evalOnStore(
      `packagesModel.data(packagesModel.index(${rowIndex}, 0), ${selVerRole})`,
      "selectedVersionIndex poll");
    if (Number(idx) !== 1) throw new Error(`selectedVersionIndex=${idx}, expected 1`);
  }, { timeout: 5000, interval: 100, description: "setRowVersion to propagate to replica" });

  const after = await evalOnStore(`(function() {
      var m = packagesModel;
      var idx = m.index(${rowIndex}, 0);
      return String(m.data(idx, ${sizeRole}) || "") + "|" +
             String(m.data(idx, ${dateRole}) || "");
    })()`, "post-switch sample");
  const [size1, date1] = String(after).split("|");

  // Restore (fire-and-forget — no other test observes this row's picker).
  await evalOnStore(`setRowVersion(${rowIndex}, 0)`, "setRowVersion(0)");

  // The write landed (gate above proved it). If size/date still match v0
  // the row-build → applyPickedSizeAndDate wiring is broken.
  if (size0 === size1 && date0 === date1) {
    throw new Error(
      `setRowVersion landed (selectedVersionIndex=1) but size/date didn't ` +
      `update: v0 size=${size0} date=${date0} · v1 read-back size=${size1} date=${date1}. ` +
      `The picked version's size and date don't reach the row.`);
  }
});

// ─── Installed-version column ────────────────────────────────────────────
//
// The version on disk used to be reachable only by opening Details or by
// hovering the small update marker — the Version cell next to it is a
// ComboBox for the INSTALL TARGET, which reads as state and isn't. These
// pin the dedicated column: the role reaches QML, and each cell renders the
// row's own installedVersion (or an em dash when nothing is installed).

test("installed column: model exposes the installedVersion role", async (app) => {
  await waitForPmuiLoaded(app);
  const roleIds = await fetchPackageRoleIds(app);
  if (typeof roleIds?.installedVersion !== "number") {
    throw new Error(
      "The packages model must expose an installedVersion role (the Installed " +
      "column binds to it); got: " + JSON.stringify(roleIds));
  }
});

test("installed column: each cell shows its row's installed version", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => { if (await storeProperty(app, "isLoading")) throw new Error("loading"); },
    { timeout: 20000, interval: 500, description: "catalog to finish loading" }
  );
  await resetStoreFilters(app);

  const cells = await app.findByProperty("objectName", "pmui.installedVersionCell");
  const cellCount = (cells.matches || []).length;
  // Distinguish "empty fixture" from "the column stopped rendering". The
  // offscreen fixture carries rows, so zero cells against a non-zero
  // totalCount is a regression, not a skip.
  if (cellCount === 0) {
    const total = await storeProperty(app, "totalCount");
    if (total > 0) throw new Error(`${total} packages but no Installed cells rendered`);
    return;
  }

  for (const m of cells.matches.slice(0, 10)) {
    // `installed` is the cell's own property (mirrors rowItem.installedVersion),
    // so this reads both sides of the binding without needing row scope.
    const res = await app.inspector.send("evaluate", {
      objectId: m.id,
      expression: "text + '|' + installed",
    });
    if (res.error) throw new Error(`evaluate threw: ${res.error}`);
    const [shown, installed] = String(res.result).split("|");
    const expected = installed.length > 0 ? installed : "—";
    if (shown !== expected) {
      throw new Error(
        `Installed cell renders "${shown}" but the row's installedVersion is ` +
        `"${installed}" (expected "${expected}")`);
    }
  }
});

test("action pill: the tooltip names the version it would install", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => { if (await storeProperty(app, "isLoading")) throw new Error("loading"); },
    { timeout: 20000, interval: 500, description: "catalog to finish loading" }
  );
  await resetStoreFilters(app);

  const pills = await app.findByProperty("objectName", "pmui.ActionPill");
  if (!pills.matches || pills.matches.length === 0) {
    const total = await storeProperty(app, "totalCount");
    if (total > 0) throw new Error(`${total} packages but no ActionPills rendered`);
    return;
  }

  for (const m of pills.matches.slice(0, 10)) {
    // The pill label is the bare verb, so the tooltip is the ONLY place the
    // target version appears on the action itself. If tooltipText stops
    // naming it, "Upgrade" is back to not saying what it would install.
    const res = await app.inspector.send("evaluate", {
      objectId: m.id,
      expression: `(function() {
        var runnable = [PackageManagerUi.Install, PackageManagerUi.Upgrade,
                        PackageManagerUi.Downgrade, PackageManagerUi.Reinstall];
        if (installing || runnable.indexOf(action) < 0) return "skip";
        var to = modelData && modelData.version ? String(modelData.version) : "";
        if (to === "") return "skip";
        var tip = d.tooltipText(modelData, action);
        return tip.indexOf(to) >= 0 ? "ok" : ("missing|" + tip + "|" + to);
      })()`,
    });
    if (res.error) throw new Error(`evaluate threw: ${res.error}`);
    const result = String(res.result);
    if (result.startsWith("missing")) {
      const [, tip, version] = result.split("|");
      throw new Error(
        `runnable pill's tooltip reads "${tip}" but it would install ` +
        `"${version}" — the tooltip is the only surface naming the target`);
    }
  }
});

// ─── Download progress on the install pill ───────────────────────────────
//
// The full byte-progress path needs a real download (package_downloader
// emitting downloadProgress over IPC), which the offscreen fixture has no
// network for. What IS assertable here is the contract the rendering hangs
// off: the two model roles exist and reach QML, and the pill derives its
// non-downloading state from them correctly. A role rename or a missing
// roleNames() entry — the realistic regression — fails these.

test("progress: model exposes downloadReceived/downloadTotal roles", async (app) => {
  await waitForPmuiLoaded(app);
  const roleIds = await fetchPackageRoleIds(app);
  if (!roleIds || typeof roleIds !== "object") {
    throw new Error(`packageRoleIds unavailable: ${JSON.stringify(roleIds)}`);
  }
  if (typeof roleIds.downloadReceived !== "number" ||
      typeof roleIds.downloadTotal !== "number") {
    throw new Error(
      "The packages model must expose downloadReceived/downloadTotal roles " +
      "(ActionPill binds to them for the install progress bar); got: " +
      JSON.stringify(roleIds));
  }
});

test("progress: idle rows report zero bytes on both roles", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => { if (await storeProperty(app, "isLoading")) throw new Error("loading"); },
    { timeout: 20000, interval: 500, description: "catalog to finish loading" }
  );
  await resetStoreFilters(app);
  const totalCount = await storeProperty(app, "totalCount");
  if (!totalCount || totalCount === 0) return;   // empty offscreen fixture

  const roleIds = await fetchPackageRoleIds(app);
  const recvRole = roleIds.downloadReceived;
  const totalRole = roleIds.downloadTotal;

  const store = await app.findByProperty("objectName", "pmui.BackendStore");
  if (!store.matches || store.matches.length === 0) throw new Error("BackendStore not found");
  const res = await app.inspector.send("evaluate", {
    objectId: store.matches[0].id,
    expression: `(function() {
      var m = packagesModel;
      if (!m) return "no-model";
      for (var i = 0; i < m.rowCount(); ++i) {
        var idx = m.index(i, 0);
        var r = m.data(idx, ${recvRole}), t = m.data(idx, ${totalRole});
        if (r === undefined || t === undefined) return "undefined-at-row-" + i;
        if (Number(r) !== 0 || Number(t) !== 0) return "nonzero-at-row-" + i;
      }
      return "ok";
    })()`,
  });
  if (res.error) throw new Error(`evaluate threw: ${res.error}`);
  if (res.result !== "ok") {
    throw new Error(
      "nothing is installing, so every row must report 0/0 download bytes; got: " +
      res.result);
  }
});

test("progress: pill shows no progress bar when nothing is downloading", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => { if (await storeProperty(app, "isLoading")) throw new Error("loading"); },
    { timeout: 20000, interval: 500, description: "catalog to finish loading" }
  );
  await resetStoreFilters(app);
  const totalCount = await storeProperty(app, "totalCount");
  if (!totalCount || totalCount === 0) return;

  const pills = await app.findByProperty("objectName", "pmui.ActionPill");
  if (!pills.matches || pills.matches.length === 0) return;   // offscreen: no delegates

  // showProgress gates both the byte label and the fill. With no
  // install in flight it must be false on every pill, otherwise idle rows
  // would render a stuck bar.
  for (const m of pills.matches.slice(0, 10)) {
    const res = await app.inspector.send("evaluate", {
      objectId: m.id,
      expression: "String(showProgress) + '|' + String(downloadTotal)",
    });
    if (res.error) throw new Error(`evaluate threw: ${res.error}`);
    const [showing, total] = String(res.result).split("|");
    if (showing !== "false") {
      throw new Error(`idle ActionPill reports showProgress=${showing} (total=${total})`);
    }
  }
});

// ─── Repository section identity ─────────────────────────────────────────
//
// Rows group into section headers by `sourceKey`, which is the
// repo's logos-repo.json URL (or "local" for the synthetic bucket) — NOT
// its displayName or its manifest `name`. Both of those come out of a
// remote manifest and carry no uniqueness guarantee: a repo that copies
// another's logos-repo.json verbatim shares them, and grouping on either
// silently merges the two repos into one section, hiding the fact that a
// second repo is even configured.
//
// The fixture has a single repository, so these can't observe the merge
// itself. What they pin is the property that makes the merge impossible:
// the section key tracks the URL, and nothing else.

test("sections: model exposes the sourceKey role", async (app) => {
  await waitForPmuiLoaded(app);
  const roleIds = await fetchPackageRoleIds(app);
  if (!roleIds || typeof roleIds !== "object") {
    throw new Error(`packageRoleIds unavailable: ${JSON.stringify(roleIds)}`);
  }
  if (typeof roleIds.sourceKey !== "number") {
    throw new Error(
      "The packages model must expose a sourceKey role (PackageList " +
      "binds ListView.section.property to it); got: " + JSON.stringify(roleIds));
  }
});

test("sections: section key is the repo URL, never its display name", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => { if (await storeProperty(app, "isLoading")) throw new Error("loading"); },
    { timeout: 20000, interval: 500, description: "catalog to finish loading" }
  );
  await resetStoreFilters(app);
  const totalCount = await storeProperty(app, "totalCount");
  if (!totalCount || totalCount === 0) return;

  const roleIds = await fetchPackageRoleIds(app);
  const urlRole  = roleIds?.repositoryUrl;
  const keyRole  = roleIds?.sourceKey;
  const dispRole = roleIds?.repositoryDisplayName;
  const nameRole = roleIds?.moduleName;
  if (typeof urlRole !== "number" || typeof keyRole !== "number" ||
      typeof dispRole !== "number") {
    throw new Error(
      "packageRoleIds missing repositoryUrl / sourceKey / " +
      "repositoryDisplayName: " + JSON.stringify(roleIds));
  }

  // Per row: a catalog row's key MUST equal its repositoryUrl, and a
  // local row's (no URL) MUST be the literal "local". A key that instead
  // tracked displayName would fail the first clause on every catalog row.
  const outcome = await inspectPackagesModel(app, `
    var URL = ${urlRole}, KEY = ${keyRole}, DISP = ${dispRole};
    var NAME = ${typeof nameRole === "number" ? nameRole : -1};
    var offenders = [];
    for (var i = 0; i < m.rowCount(); ++i) {
      var idx = m.index(i, 0);
      var url = String(m.data(idx, URL) || "");
      var key = String(m.data(idx, KEY) || "");
      var expected = url.length > 0 ? url : "local";
      if (key !== expected) {
        var name = NAME >= 0 ? String(m.data(idx, NAME) || "") : String(i);
        offenders.push(name + ": key='" + key + "' expected='" + expected +
                       "' disp='" + String(m.data(idx, DISP) || "") + "'");
      }
    }
    return offenders.length === 0 ? "ok" : "bad:" + offenders.join(" | ");
  `);

  if (outcome === null) throw new Error("packagesModel is null on BackendStore");
  if (outcome !== "ok") {
    throw new Error(
      "sourceKey must mirror repositoryUrl (or be 'local'). " +
      "Grouping on a remote-supplied display name lets two repos collapse " +
      "into one section. Offenders — " + outcome);
  }
});

test("sections: two repos never share a section key", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => { if (await storeProperty(app, "isLoading")) throw new Error("loading"); },
    { timeout: 20000, interval: 500, description: "catalog to finish loading" }
  );
  await resetStoreFilters(app);
  const totalCount = await storeProperty(app, "totalCount");
  if (!totalCount || totalCount === 0) return;

  const roleIds = await fetchPackageRoleIds(app);
  const urlRole = roleIds?.repositoryUrl;
  const keyRole = roleIds?.sourceKey;
  if (typeof urlRole !== "number" || typeof keyRole !== "number") {
    throw new Error("packageRoleIds missing repositoryUrl / sourceKey");
  }

  // The mapping URL → section key must be injective. Two distinct repo
  // URLs sharing a key IS the bug: their rows would render under one
  // header and the second repo would look like it was never added.
  const outcome = await inspectPackagesModel(app, `
    var URL = ${urlRole}, KEY = ${keyRole};
    var urlByKey = {};
    var collisions = [];
    for (var i = 0; i < m.rowCount(); ++i) {
      var idx = m.index(i, 0);
      var url = String(m.data(idx, URL) || "");
      if (url.length === 0) continue;
      var key = String(m.data(idx, KEY) || "");
      if (urlByKey[key] === undefined) urlByKey[key] = url;
      else if (urlByKey[key] !== url)
        collisions.push(key + " <- " + urlByKey[key] + " AND " + url);
    }
    return collisions.length === 0 ? "ok" : "bad:" + collisions.join(" | ");
  `);

  if (outcome === null) throw new Error("packagesModel is null on BackendStore");
  if (outcome !== "ok") {
    throw new Error("distinct repositories collapsed onto one section key: " + outcome);
  }
});

test("sections: every section key has a header label", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => { if (await storeProperty(app, "isLoading")) throw new Error("loading"); },
    { timeout: 20000, interval: 500, description: "catalog to finish loading" }
  );
  await resetStoreFilters(app);
  const totalCount = await storeProperty(app, "totalCount");
  if (!totalCount || totalCount === 0) return;

  const roleIds = await fetchPackageRoleIds(app);
  const keyRole = roleIds?.sourceKey;
  if (typeof keyRole !== "number") {
    throw new Error("packageRoleIds missing sourceKey");
  }

  // repositoryLabels is a QVariantMap; read over the inspector as a
  // property it arrives as an opaque "<QJSValue>", so index it inside QML
  // and return a plain string. inspectPackagesModel evaluates against the
  // store, which is where repositoryLabels lives, so both are in scope.
  //
  // Section keys are URLs, so the header depends on this map to render
  // anything human. A key with no entry falls back to "(unresolved
  // repository)" — correct for a repo that failed to fetch, a bug for one
  // that loaded packages fine.
  const outcome = await inspectPackagesModel(app, `
    var KEY = ${keyRole};
    var labels = repositoryLabels;
    if (!labels) return "no-labels";
    var seen = {};
    var unlabelled = [];
    for (var i = 0; i < m.rowCount(); ++i) {
      var key = String(m.data(m.index(i, 0), KEY) || "");
      if (key.length === 0 || seen[key]) continue;
      seen[key] = true;
      if (!labels[key]) unlabelled.push(key);
    }
    return unlabelled.length === 0 ? "ok" : "bad:" + unlabelled.join(" | ");
  `);

  if (outcome === null) throw new Error("packagesModel is null on BackendStore");
  if (outcome === "no-labels") {
    throw new Error(
      "BackendStore.repositoryLabels is unset — the section header has no " +
      "way to turn a repo URL back into its display name");
  }
  if (outcome !== "ok") {
    throw new Error(
      "section keys with no repositoryLabels entry (headers would read " +
      "'(unresolved repository)'): " + outcome.replace(/^bad:/, ""));
  }
});

async function filterIconColor(app) {
  const btn = await app.findByProperty("objectName", "pmui.filterButton");
  if (!btn.matches || btn.matches.length === 0) throw new Error("filter button not found");
  const res = await app.inspector.send("evaluate", {
    objectId: btn.matches[0].id, expression: "String(iconColor)",
  });
  if (res.error) throw new Error(`evaluate iconColor threw: ${res.error}`);
  return String(res.result);
}

// The control itself, not just the backend flag behind it. The icon is a
// PMUI-local asset, and an untracked/misnamed one fails as a console warning
// and an invisible button — nothing that any other assertion would catch.
test("filter: the filter button renders with its icon", async (app) => {
  await waitForPmuiLoaded(app);

  const btn = await app.findByProperty("objectName", "pmui.filterButton");
  if (!btn.matches || btn.matches.length === 0) {
    throw new Error("filter button not found in the header");
  }
  const res = await app.inspector.send("evaluate", {
    objectId: btn.matches[0].id,
    // iconImage is LogosIconButton's alias for the underlying Image.
    expression: `(function() {
      if (!iconImage) return "no-image";
      return String(iconImage.status) + ":" + String(iconImage.source);
    })()`,
  });
  if (res.error) throw new Error(`evaluate on filter button threw: ${res.error}`);
  const [status, ...rest] = String(res.result).split(":");
  const source = rest.join(":");
  if (!source.endsWith("filter.svg")) {
    throw new Error(`filter button icon source is "${source}"`);
  }
  // Image.Ready === 1; Image.Error === 3.
  if (status !== "1") {
    throw new Error(
      `filter.svg did not load (Image.status=${status}, source=${source}) — ` +
      "is the asset tracked by git so nix packages it?");
  }
});

// The whole chain a user actually drives: button -> menu -> checkable item ->
// signal -> push* -> proxy. The store-level test below covers the filtering
// itself; this covers the wiring that exposes it.
test("filter: the menu toggles showUnavailable", async (app) => {
  await waitForPmuiLoaded(app);
  await resetStoreFilters(app);

  const btn = await app.findByProperty("objectName", "pmui.filterButton");
  if (!btn.matches || btn.matches.length === 0) {
    throw new Error("filter button not found in the header");
  }
  await app.inspector.send("evaluate", {
    objectId: btn.matches[0].id, expression: "clicked()",
  });

  const restingColor = await filterIconColor(app);

  await app.click("Show unavailable", { exact: true });
  await app.waitFor(
    async () => {
      const v = await storeProperty(app, "showUnavailable");
      if (v !== true) throw new Error(`showUnavailable=${v} (expected true)`);
    },
    { timeout: 5000, interval: 200, description: "menu item to turn the filter on" }
  );

  // Active and merely-hovered share a background fill, so the tint is the only
  // thing distinguishing "filter on" once the cursor leaves. If these match,
  // an active filter is invisible.
  const activeColor = await filterIconColor(app);
  if (activeColor === restingColor) {
    throw new Error(
      `filter icon did not change when the filter turned on (both ${activeColor}) — ` +
      "an active filter would be indistinguishable from an untouched one");
  }

  await resetStoreFilters(app);
});

// The reported defect: a checked item painted its tick straight through the
// label, because LogosMenuItem's label starts at leftPadding and the style's
// indicator lands at the same x. Geometry, not appearance — the two boxes must
// not share horizontal space.
test("filter: the menu's check indicator does not overlap its label", async (app) => {
  await waitForPmuiLoaded(app);
  await resetStoreFilters(app);
  // Checked is the state that regressed; an unchecked item hides the tick.
  await setStoreShowUnavailable(app, true);

  const btn = await app.findByProperty("objectName", "pmui.filterButton");
  if (!btn.matches || btn.matches.length === 0) throw new Error("filter button not found");
  await app.inspector.send("evaluate", {
    objectId: btn.matches[0].id, expression: "clicked()",
  });

  const item = await app.findByProperty("objectName", "pmui.showUnavailableItem");
  if (!item.matches || item.matches.length === 0) {
    throw new Error("Show unavailable menu item not found");
  }
  const res = await app.inspector.send("evaluate", {
    objectId: item.matches[0].id,
    expression: `(function() {
      if (!indicator || !contentItem) return "missing";
      return [checked, indicator.visible, indicator.x, indicator.width,
              contentItem.leftPadding].join(",");
    })()`,
  });
  if (res.error) throw new Error(`evaluate on menu item threw: ${res.error}`);
  if (res.result === "missing") throw new Error("menu item has no indicator/contentItem");

  const [checked, visible, x, width, leftPadding] = String(res.result).split(",");
  if (checked !== "true" || visible !== "true") {
    throw new Error(`indicator not shown while checked (checked=${checked} visible=${visible})`);
  }
  const indicatorRight = Number(x) + Number(width);
  if (!(indicatorRight <= Number(leftPadding))) {
    throw new Error(
      `check indicator overlaps the label: indicator ends at ${indicatorRight}, ` +
      `label starts at ${leftPadding}`);
  }

  await resetStoreFilters(app);
});

// The escape hatch. Availability is its own axis, so turning it on must ADD
// rows without disturbing the install-state tab the user is on.
test("filter: showUnavailable adds back the rows the list hides", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => {
      const loading = await storeProperty(app, "isLoading");
      if (loading) throw new Error("still loading");
    },
    { timeout: 20000, interval: 500, description: "catalog to finish loading" }
  );
  await resetStoreFilters(app);

  const off = await storeProperty(app, "totalCount");
  const stateBefore = await storeProperty(app, "installStateFilter");

  await setStoreShowUnavailable(app, true);
  const on = await storeProperty(app, "totalCount");
  const stateAfter = await storeProperty(app, "installStateFilter");

  if (on < off) {
    throw new Error(`showUnavailable REMOVED rows: ${off} -> ${on}`);
  }
  if (stateAfter !== stateBefore) {
    throw new Error(
      `showUnavailable disturbed the install-state tab: ${stateBefore} -> ${stateAfter}`);
  }

  // And back off restores exactly the original set — the two axes compose
  // rather than one clobbering the other.
  await setStoreShowUnavailable(app, false);
  const backOff = await storeProperty(app, "totalCount");
  if (backOff !== off) {
    throw new Error(`toggling showUnavailable off did not restore: ${off} -> ${backOff}`);
  }
});

// ── Platform availability ──────────────────────────────────────────────────
//
// Catalogs are published per OS/arch AND per build flavor, so on many hosts
// most of the catalog is packages that host cannot install. The library's
// PackageFilter drops them; `hasInstallableVersion` is the whole-row flag it
// filters on.
//
// This guards the proxy's role wiring specifically. The rule itself is unit
// tested against QVariantMaps (basecamp-installer-common's tst_package_rows); what can only
// break here is the role-name lookup, which fails silently — an unresolved
// role filters nothing and every other test still passes.
test("availability: no listed row is uninstallable on this host", async (app) => {
  await waitForPmuiLoaded(app);
  await app.waitFor(
    async () => {
      const loading = await storeProperty(app, "isLoading");
      if (loading) throw new Error("still loading");
    },
    { timeout: 20000, interval: 500, description: "catalog to finish loading" }
  );
  // resetStoreFilters leaves showUnavailable false, which is the state this
  // invariant is about: with it ON the uninstallable rows are meant to be here.
  await resetStoreFilters(app);
  const totalCount = await storeProperty(app, "totalCount");
  if (!totalCount || totalCount === 0) return;

  const roleIds = await fetchPackageRoleIds(app);
  if (!roleIds || typeof roleIds !== "object") {
    throw new Error(`packageRoleIds unavailable on BackendStore: ${JSON.stringify(roleIds)}`);
  }
  const availRole = roleIds.hasInstallableVersion;
  const nameRole  = roleIds.moduleName;
  const instRole  = roleIds.installedVersion;
  const typeRole  = roleIds.installType;
  if (typeof availRole !== "number") {
    throw new Error(
      "packageRoleIds is missing hasInstallableVersion — the proxy resolves " +
      "the same role by name, so it is filtering nothing: " + JSON.stringify(roleIds));
  }

  const outcome = await inspectPackagesModel(app, `
    var AVAIL = ${availRole};
    var NAME = ${typeof nameRole === "number" ? nameRole : -1};
    var INST = ${typeof instRole === "number" ? instRole : -1};
    var ITYPE = ${typeof typeRole === "number" ? typeRole : -1};
    var offenders = [];
    for (var i = 0; i < m.rowCount(); ++i) {
      var idx = m.index(i, 0);
      if (m.data(idx, AVAIL) === true) continue;
      // Installed rows are exempt: the catalog can drop our variant after the
      // fact, and hiding the row would take its Uninstall button with it.
      var installed =
        (INST >= 0 && String(m.data(idx, INST) || "").length > 0)
        || (ITYPE >= 0 && String(m.data(idx, ITYPE) || "").length > 0);
      if (installed) continue;
      offenders.push(NAME >= 0 ? String(m.data(idx, NAME) || "?") : "?");
    }
    return offenders.length === 0 ? "ok" : "bad:" + offenders.join(", ");
  `);

  if (outcome === null) throw new Error("packagesModel is null on BackendStore");
  if (outcome !== "ok") {
    throw new Error(
      "rows this host cannot install are still listed: " +
      outcome.replace(/^bad:/, ""));
  }
});

run();
