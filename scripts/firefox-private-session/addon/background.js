const nativeHost = 'com.wirehelm.private_tabs';
const protocol = {
  version: 2,
  windowScopes: ['regular', 'private'],
  linkScopes: ['regular', 'private'],
  backupScopes: ['regular', 'private'],
};
let connected = false;
let pendingClose;

function restorable(url) {
  return url === 'about:blank' || url === 'about:privatebrowsing' ||
    (typeof url === 'string' && /^https?:\/\//i.test(url));
}

async function windowTabs(windowId) {
  return (await browser.tabs.query({ windowId })).sort((a, b) => a.index - b.index);
}

function clearPendingClose() {
  const previous = pendingClose;
  pendingClose = undefined;
  if (previous) clearTimeout(previous.timer);
  return previous;
}

async function browserWindows() {
  return (await browser.windows.getAll({ windowTypes: ['normal'], populate: true }))
    .filter(window => window.tabs?.length)
    .sort((a, b) => a.id - b.id);
}

async function privateWindows() {
  return (await browserWindows()).filter(window => window.incognito);
}

function counts(windows, includeTitle = false) {
  return windows.map(window => {
    const count = { id: window.id, tabCount: window.tabs.length };
    if (includeTitle && window.incognito === false) {
      const title = window.tabs.find(tab => tab.active)?.title;
      if (typeof title === 'string' && title.trim()) count.title = title.trim().slice(0, 256);
    }
    return count;
  });
}

function tabSnapshot(tabs, incognito) {
  if (!tabs.length || tabs.some(tab => tab.incognito !== incognito)) return null;
  const urls = tabs.map(tab => {
    if (incognito && tab.url === 'about:privatebrowsing') return 'about:blank';
    if (!incognito && (tab.url === 'about:newtab' || tab.url === 'about:home')) return 'about:blank';
    return tab.url;
  });
  if (!urls.every(url => url !== 'about:privatebrowsing' && restorable(url))) return null;
  return { urls, active: Math.max(0, tabs.findIndex(tab => tab.active)) };
}

async function saveRegularWindow({ windowId, expectedCount }) {
  if (!Number.isInteger(windowId) || !Number.isInteger(expectedCount) || expectedCount < 1) {
    return { status: 'window_changed' };
  }
  const window = (await browserWindows()).find(item => item.id === windowId && item.incognito === false);
  if (!window || window.tabs.length !== expectedCount) return { status: 'window_changed' };
  const tabs = await windowTabs(windowId);
  if (tabs.length !== expectedCount) return { status: 'window_changed' };
  const session = tabSnapshot(tabs, false);
  return session ? { status: 'captured', session } : { status: 'unsupported_tabs' };
}

async function savePrivateWindow(message) {
  clearPendingClose();
  let windowId;
  if (message.chooseWindow === true) {
    const available = await privateWindows();
    if (!available.length) return { status: 'no_private_window' };
    if (message.windowId === undefined && available.length > 1) {
      return {
        status: 'choose_private_window',
        windows: counts(available),
      };
    }
    const selected = message.windowId === undefined ? available[0]
      : available.find(window => window.id === message.windowId);
    if (!selected) return { status: 'private_window_changed' };
    windowId = selected.id;
  } else {
    const focused = await browser.windows.getLastFocused({ windowTypes: ['normal'] });
    windowId = focused.incognito ? focused.id : undefined;
    if (windowId === undefined) {
      const available = (await browser.windows.getAll({ windowTypes: ['normal'] }))
        .filter(window => window.incognito);
      if (available.length !== 1) return { status: 'select_private_window' };
      windowId = available[0].id;
    }
  }

  const tabs = await windowTabs(windowId);
  if (message.expectedCount !== undefined && tabs.length !== message.expectedCount) {
    return { status: 'private_window_changed' };
  }
  const session = tabSnapshot(tabs, true);
  if (!session) return { status: 'unsupported_tabs' };
  const response = { status: 'captured', session };
  if (message.closeAfterSave === true) {
    const token = crypto.randomUUID();
    pendingClose = {
      token,
      windowId,
      tabs: tabs.map(({ id, url }) => ({ id, url })),
      timer: setTimeout(clearPendingClose, 35000),
    };
    response.closeToken = token;
  }
  return response;
}

async function closeSavedWindow(token) {
  const saved = clearPendingClose();
  if (!saved || token !== saved.token) return { status: 'close_unconfirmed' };
  const window = await browser.windows.get(saved.windowId);
  if (!window.incognito) return { status: 'window_changed' };
  const tabs = await windowTabs(saved.windowId);
  if (tabs.length !== saved.tabs.length || tabs.some((tab, index) =>
    !tab.incognito || tab.id !== saved.tabs[index].id || tab.url !== saved.tabs[index].url)) {
    return { status: 'window_changed' };
  }
  await browser.windows.remove(saved.windowId);
  return { status: 'closed' };
}

async function restoreWindow(session, incognito) {
  const window = await browser.windows.create({ incognito, url: session.urls });
  if (window.incognito !== incognito) return { status: 'failed' };
  const tabs = await browser.tabs.query({ windowId: window.id });
  const selected = tabs.find(tab => tab.index === session.active);
  if (selected) await browser.tabs.update(selected.id, { active: true });
  return { status: 'restored' };
}

async function openTab(message, scope) {
  if (!protocol.linkScopes.includes(scope)) return { status: 'unsupported_scope' };
  if (typeof message.url !== 'string' || !/^https?:\/\//i.test(message.url)) {
    return { status: 'invalid_link' };
  }
  let url;
  try {
    url = new URL(message.url);
  } catch (_) {
    return { status: 'invalid_link' };
  }
  if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) {
    return { status: 'invalid_link' };
  }

  const incognito = scope === 'private';
  const changed = incognito ? 'private_window_changed' : 'window_changed';
  const available = (await browserWindows()).filter(window => window.incognito === incognito);
  if (message.windowId === undefined) {
    if (available.length) return { status: changed };
    const window = await browser.windows.create({ incognito, url: url.href });
    return { status: window.incognito === incognito ? 'tab_opened' : 'failed' };
  }
  const selected = available.find(window => window.id === message.windowId);
  if (!selected || selected.tabs.length !== message.expectedCount) {
    return { status: changed };
  }
  const tab = await browser.tabs.create({ windowId: selected.id, url: url.href });
  return { status: tab.incognito === incognito ? 'tab_opened' : 'failed' };
}

async function connectPrivateTabs() {
  if (!await browser.extension.isAllowedIncognitoAccess() || connected) return;
  connected = true;
  const port = browser.runtime.connectNative(nativeHost);
  port.onMessage.addListener(async message => {
    let response;
    try {
      switch (message.action) {
        case 'windows': {
          const windows = await browserWindows();
          response = {
            status: 'windows',
            windows: counts(windows.filter(window => window.incognito)),
            regularWindows: counts(windows.filter(window => window.incognito === false), true),
            protocol,
          };
          break;
        }
        case 'openTab': response = await openTab(message, 'private'); break;
        case 'openScopedTab': response = await openTab(message, message.scope); break;
        case 'save': response = await savePrivateWindow(message); break;
        case 'saveRegular': response = await saveRegularWindow(message); break;
        case 'closeSavedWindow': response = await closeSavedWindow(message.token); break;
        case 'restore': response = await restoreWindow(message.session, true); break;
        case 'restoreRegular': response = await restoreWindow(message.session, false); break;
        default: response = { status: 'failed' };
      }
    } catch (_) {
      // Firefox error strings can include a URL.
      response = { status: 'failed' };
    }
    port.postMessage(response);
  });
  port.onDisconnect.addListener(() => {
    // Read lastError so Firefox does not report an unhandled native error.
    void browser.runtime.lastError;
    clearPendingClose();
    connected = false;
  });
}

function start() {
  void connectPrivateTabs().catch(() => { connected = false; });
}

browser.runtime.onStartup.addListener(start);
browser.runtime.onInstalled.addListener(start);
start();
