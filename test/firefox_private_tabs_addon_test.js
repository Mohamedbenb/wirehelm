const { strict: assert } = require('node:assert');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');

test('save queries only the private window and restore opens a private window', async () => {
  const source = readFileSync(join(__dirname, '../scripts/firefox-private-session/addon/background.js'), 'utf8');
  const events = [];
  let receive;
  let result;
  let changed = false;
  let multiple = false;
  const protocol = { version: 2, windowScopes: ['regular', 'private'], linkScopes: ['regular', 'private'], backupScopes: ['regular', 'private'] };
  const regularWindows = [{ id: 1, tabCount: 1, title: 'Synthetic regular title' }];
  const syntheticSearch = 'https://example.test/search?q=synthetic-query';
  const browser = {
    extension: { isAllowedIncognitoAccess: async () => true },
    runtime: {
      onStartup: { addListener: () => {} },
      onInstalled: { addListener: () => {} },
      connectNative: () => ({
        onMessage: { addListener: callback => { receive = callback; } },
        onDisconnect: { addListener: () => {} },
        postMessage: response => { result = JSON.parse(JSON.stringify(response)); },
      }),
    },
    windows: {
      getLastFocused: async () => ({ id: 1, incognito: false }),
      getAll: async () => [
        { id: 1, incognito: false, tabs: [{ id: 11, title: 'Synthetic regular title', active: true }] },
        { id: 2, incognito: true, tabs: [{ id: 12 }, { id: 14, active: true, title: 'Synthetic private title' }] },
        ...(multiple ? [{ id: 4, incognito: true, tabs: [{ id: 40, title: 'Synthetic', url: syntheticSearch }] }] : []),
      ],
      get: async id => ({ id, incognito: id === 2 }),
      remove: async id => events.push({ removed: id }),
      create: async options => {
        events.push(JSON.parse(JSON.stringify(options)));
        return { id: 3, incognito: options.incognito };
      },
    },
    tabs: {
      create: async options => {
        events.push(JSON.parse(JSON.stringify(options)));
        return { incognito: options.windowId === 2 };
      },
      query: async ({ windowId }) => {
        if (windowId === 1) return [{ id: 11, index: 0, incognito: false, active: true, url: 'about:newtab' }];
        assert.ok(windowId === 2 || windowId === 3);
        return [
          { id: 14, index: 1, incognito: true,
            url: changed ? 'https://example.test/changed' : syntheticSearch, active: true },
          { id: 12, index: 0, incognito: true, url: 'about:blank' },
        ];
      },
      update: async (id, { active }) => events.push({ id, active }),
    },
  };
  vm.runInNewContext(source, { browser, URL, setTimeout, clearTimeout, crypto: require('node:crypto').webcrypto });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(typeof receive, 'function');
  await receive({ action: 'windows' });
  assert.deepEqual(result, { status: 'windows', windows: [{ id: 2, tabCount: 2 }], regularWindows, protocol });
  await receive({ action: 'saveRegular', windowId: 2, expectedCount: 2 });
  assert.deepEqual(result, { status: 'window_changed' });
  await receive({ action: 'saveRegular', windowId: 1, expectedCount: 1 });
  assert.deepEqual(result, { status: 'captured', session: { urls: ['about:blank'], active: 0 } });
  await receive({ action: 'restoreRegular', session: result.session });
  assert.deepEqual(result, { status: 'restored' });
  assert.deepEqual(events.at(-2), { incognito: false, url: ['about:blank'] });
  events.length = 0;
  multiple = true;
  await receive({ action: 'windows' });
  assert.deepEqual(result, { status: 'windows', windows: [{ id: 2, tabCount: 2 }, { id: 4, tabCount: 1 }], regularWindows, protocol });
  multiple = false;
  const original = browser.windows.getAll;
  browser.windows.getAll = async () => [{ id: 1, incognito: false }];
  await receive({ action: 'windows' });
  assert.deepEqual(result, { status: 'windows', windows: [], regularWindows: [], protocol });
  browser.windows.getAll = original;
  await receive({ action: 'save', chooseWindow: true, windowId: 2, expectedCount: 3 });
  assert.equal(result.status, 'private_window_changed');
  await receive({ action: 'save' });
  const session = { urls: ['about:blank', syntheticSearch], active: 1 };
  assert.deepEqual(result, { status: 'captured', session });
  await receive({ action: 'restore', session });
  assert.deepEqual(result, { status: 'restored' });
  assert.deepEqual(events, [{ incognito: true, url: session.urls }, { id: 14, active: true }]);

  await receive({ action: 'save', closeAfterSave: true });
  const token = result.closeToken;
  assert.equal(events.length, 2);
  changed = true;
  await receive({ action: 'closeSavedWindow', token });
  assert.deepEqual(result, { status: 'window_changed' });
  assert.equal(events.length, 2);

  await receive({ action: 'save', closeAfterSave: true });
  const latest = result.closeToken;
  await receive({ action: 'closeSavedWindow', token: latest });
  assert.deepEqual(result, { status: 'closed' });
  assert.deepEqual(events[2], { removed: 2 });
  await receive({ action: 'closeSavedWindow', token: latest });
  assert.deepEqual(result, { status: 'close_unconfirmed' });

  multiple = true;
  await receive({ action: 'save', chooseWindow: true });
  assert.deepEqual(result, {
    status: 'choose_private_window',
    windows: [{ id: 2, tabCount: 2 }, { id: 4, tabCount: 1 }],
  });
  await receive({ action: 'save', chooseWindow: true, windowId: 1 });
  assert.deepEqual(result, { status: 'private_window_changed' });
  await receive({ action: 'save', chooseWindow: true, windowId: 2 });
  assert.equal(result.status, 'captured');
  const link = 'https://example.test/send';
  await receive({ action: 'openTab', url: link, windowId: 1, expectedCount: 1 });
  assert.deepEqual(result, { status: 'private_window_changed' });
  await receive({ action: 'openTab', url: link, windowId: 2, expectedCount: 1 });
  assert.deepEqual(result, { status: 'private_window_changed' });
  await receive({ action: 'openTab', url: link, windowId: 2, expectedCount: 2 });
  assert.deepEqual(result, { status: 'tab_opened' });
  assert.deepEqual(events.at(-1), { url: link, windowId: 2 });
  await receive({ action: 'openScopedTab', scope: 'regular', url: link, windowId: 2, expectedCount: 2 });
  assert.deepEqual(result, { status: 'window_changed' });
  await receive({ action: 'openScopedTab', scope: 'regular', url: link, windowId: 1, expectedCount: 1 });
  assert.deepEqual(result, { status: 'tab_opened' });
  assert.deepEqual(events.at(-1), { url: link, windowId: 1 });
  await receive({ action: 'openScopedTab', scope: 'unknown', url: link });
  assert.deepEqual(result, { status: 'unsupported_scope' });
  await receive({ action: 'openTab', url: 'javascript:alert(1)', windowId: 2, expectedCount: 2 });
  assert.deepEqual(result, { status: 'invalid_link' });
  browser.windows.getAll = async () => [{ id: 1, incognito: false }];
  await receive({ action: 'openTab', url: link });
  assert.deepEqual(result, { status: 'tab_opened' });
  assert.deepEqual(events.at(-1), { url: link, incognito: true });

});
