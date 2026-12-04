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
      getAll: async () => [{ id: 1, incognito: false }, { id: 2, incognito: true }],
      create: async options => {
        events.push(JSON.parse(JSON.stringify(options)));
        return { id: 3 };
      },
    },
    tabs: {
      query: async ({ windowId }) => {
        assert.ok(windowId === 2 || windowId === 3);
        return [
          { id: 14, index: 1, incognito: true, url: syntheticSearch, active: true },
          { id: 12, index: 0, incognito: true, url: 'about:blank' },
        ];
      },
      update: async (id, { active }) => events.push({ id, active }),
    },
  };
  vm.runInNewContext(source, { browser });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(typeof receive, 'function');
  await receive({ action: 'save' });
  const session = { urls: ['about:blank', syntheticSearch], active: 1 };
  assert.deepEqual(result, { status: 'captured', session });
  await receive({ action: 'restore', session });
  assert.deepEqual(result, { status: 'restored' });
  assert.deepEqual(events, [{ incognito: true, url: session.urls }, { id: 14, active: true }]);
});
