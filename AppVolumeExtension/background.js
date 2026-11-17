let ws = null;
let tabVolumes = {};
let isConnected = false;

// Load saved volumes
chrome.storage.local.get(["tabVolumes"], (res) => {
  if (res && res.tabVolumes) {
    tabVolumes = res.tabVolumes;
  }
});

function connectWebSocket() {
  if (ws && (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING)) {
    return;
  }

  try {
    ws = new WebSocket("ws://127.0.0.1:49280");
  } catch (e) {
    scheduleReconnect();
    return;
  }

  ws.onopen = () => {
    isConnected = true;
    console.log("[AppVolume] Connected to native AppVolume app!");
    syncTabs();
  };

  ws.onmessage = (event) => {
    try {
      const data = JSON.parse(event.data);
      if (data.type === "set_volume") {
        applyVolume(data.tabId, data.volume);
      } else if (data.type === "toggle_mute") {
        toggleMute(data.tabId);
      } else if (data.type === "request_sync") {
        syncTabs();
      }
    } catch (e) {
      console.error("[AppVolume] Failed to parse message:", e);
    }
  };

  ws.onclose = () => {
    isConnected = false;
    scheduleReconnect();
  };

  ws.onerror = () => {
    isConnected = false;
    try { ws.close(); } catch (_) {}
    scheduleReconnect();
  };
}

let reconnectTimeout = null;
function scheduleReconnect() {
  if (reconnectTimeout) return;
  reconnectTimeout = setTimeout(() => {
    reconnectTimeout = null;
    connectWebSocket();
  }, 3000);
}

connectWebSocket();

function cleanTitle(title) {
  if (!title) return "علامة تبويب";
  // Remove notification counts like "(2) "
  return title.replace(/^\(\d+\)\s*/, "").trim();
}

async function getAudioTabs() {
  try {
    const tabs = await chrome.tabs.query({});
    return tabs.filter(t => {
      if (!t.url || t.url.startsWith("chrome://") || t.url.startsWith("chrome-extension://")) return false;
      if (t.audible) return true;
      if (t.mutedInfo && t.mutedInfo.muted) return true;
      if (tabVolumes[t.id] !== undefined && Math.abs(tabVolumes[t.id] - 1.0) > 0.01) return true;
      const u = t.url.toLowerCase();
      return u.includes("youtube.com/watch") ||
             u.includes("meet.google.com") ||
             u.includes("web.whatsapp.com") ||
             u.includes("spotify.com") ||
             u.includes("soundcloud.com") ||
             u.includes("twitch.tv");
    }).map(t => ({
      id: t.id,
      title: cleanTitle(t.title),
      url: t.url,
      favIconUrl: t.favIconUrl || "",
      isAudible: !!t.audible,
      isMuted: !!(t.mutedInfo && t.mutedInfo.muted),
      volume: tabVolumes[t.id] !== undefined ? tabVolumes[t.id] : 1.0
    }));
  } catch (e) {
    return [];
  }
}

async function syncTabs() {
  const tabs = await getAudioTabs();
  if (ws && ws.readyState === WebSocket.OPEN) {
    ws.send(JSON.stringify({
      type: "tabs_update",
      tabs: tabs
    }));
  }
}

function applyVolume(tabId, volume) {
  tabVolumes[tabId] = volume;
  chrome.storage.local.set({ tabVolumes });

  chrome.scripting.executeScript({
    target: { tabId: tabId, allFrames: true },
    func: (vol) => {
      const elements = document.querySelectorAll('video, audio');
      elements.forEach(el => {
        el.volume = Math.min(1.0, Math.max(0.0, vol));
      });
      window.__appVolume = vol;
      if (!window.__appVolumeObserver) {
        window.__appVolumeObserver = new MutationObserver(() => {
          if (window.__appVolume !== undefined) {
            document.querySelectorAll('video, audio').forEach(el => {
              el.volume = window.__appVolume;
            });
          }
        });
        window.__appVolumeObserver.observe(document.body || document.documentElement, {
          childList: true,
          subtree: true
        });
      }
    },
    args: [volume]
  }).catch(() => {});

  syncTabs();
}

function toggleMute(tabId) {
  chrome.tabs.get(tabId, (tab) => {
    if (chrome.runtime.lastError || !tab) return;
    const newMuted = !(tab.mutedInfo && tab.mutedInfo.muted);
    chrome.tabs.update(tabId, { muted: newMuted }, () => {
      syncTabs();
    });
  });
}

// Events
chrome.tabs.onUpdated.addListener((tabId, changeInfo, tab) => {
  if (changeInfo.audible !== undefined || changeInfo.mutedInfo !== undefined || changeInfo.title !== undefined) {
    syncTabs();
  }
  // Re-apply volume if page reloaded
  if (changeInfo.status === "complete" && tabVolumes[tabId] !== undefined) {
    applyVolume(tabId, tabVolumes[tabId]);
  }
});

chrome.tabs.onRemoved.addListener((tabId) => {
  delete tabVolumes[tabId];
  chrome.storage.local.set({ tabVolumes });
  syncTabs();
});

// Communication with popup
chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (msg.type === "get_state") {
    getAudioTabs().then(tabs => {
      sendResponse({ tabs, isConnected });
    });
    return true;
  } else if (msg.type === "set_volume") {
    applyVolume(msg.tabId, msg.volume);
    sendResponse({ ok: true });
  } else if (msg.type === "toggle_mute") {
    toggleMute(msg.tabId);
    sendResponse({ ok: true });
  }
});
