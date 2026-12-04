const nativeHost = 'com.wirehelm.private_tabs';
let connected = false;

function restorable(url) {
  return url === 'about:blank' || url === 'about:privatebrowsing' ||
    (typeof url === 'string' && /^https?:\/\//i.test(url));
}

async function savePrivateWindow() {
  const focused = await browser.windows.getLastFocused({ windowTypes: ['normal'] });
  let windowId = focused.incognito ? focused.id : undefined;
  if (windowId === undefined) {
    const available = (await browser.windows.getAll({ windowTypes: ['normal'] }))
      .filter(window => window.incognito);
    if (available.length !== 1) return { status: 'select_private_window' };
    windowId = available[0].id;
  }

  const tabs = (await browser.tabs.query({ windowId })).sort((a, b) => a.index - b.index);
  if (!tabs.length || tabs.some(tab => !tab.incognito || !restorable(tab.url))) {
    return { status: 'unsupported_tabs' };
  }
  const urls = tabs.map(tab => tab.url === 'about:privatebrowsing' ? 'about:blank' : tab.url);
  return {
    status: 'captured',
    session: { urls, active: Math.max(0, tabs.findIndex(tab => tab.active)) },
  };
}

async function restorePrivateWindow(session) {
  const window = await browser.windows.create({ incognito: true, url: session.urls });
  const tabs = await browser.tabs.query({ windowId: window.id });
  const selected = tabs.find(tab => tab.index === session.active);
  if (selected) await browser.tabs.update(selected.id, { active: true });
  return { status: 'restored' };
}

async function connectPrivateTabs() {
  if (!await browser.extension.isAllowedIncognitoAccess() || connected) return;
  connected = true;
  const port = browser.runtime.connectNative(nativeHost);
  port.onMessage.addListener(async message => {
    let response;
    try {
      switch (message.action) {
        case 'save': response = await savePrivateWindow(); break;
        case 'restore': response = await restorePrivateWindow(message.session); break;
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
    connected = false;
  });
}

function start() {
  void connectPrivateTabs().catch(() => { connected = false; });
}

browser.runtime.onStartup.addListener(start);
browser.runtime.onInstalled.addListener(start);
start();
