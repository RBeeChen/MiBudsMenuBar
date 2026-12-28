/**
 * MiBuds Web — Main Application Controller
 * Pure static ES modules, 100% offline-capable PWA, zero Xiaomi server connections.
 */

import { DeviceCatalog } from "./catalog/catalog.js";
import { emptyCapabilities, resolveCapabilities } from "./catalog/capabilities.js";
import { WebSerialBudsTransport, detectWebSerialSupport } from "./transport/web-serial.js";
import { WebBluetoothBudsTransport, detectWebBluetoothSupport } from "./transport/web-bluetooth.js";
import { DEMO_PROFILES, DemoBudsTransport } from "./transport/demo-device.js";
import { icon } from "./ui/icons.js";
import { applyTheme } from "./ui/theme.js";
import { loadPrefs, savePref } from "./ui/storage.js";
import {
  escapeHtml,
  renderBatteryCard,
  renderGestureCard,
  renderNoiseCard,
  renderThemeSwatches,
} from "./ui/renderer.js";

const prefs = loadPrefs();
const support = detectWebSerialSupport();
const catalog = new DeviceCatalog();

const state = {
  theme: applyTheme(prefs.theme),
  transportKind: prefs.transport, // "ble" | "serial"
  preferredService: prefs.service,
  authMode: prefs.authMode,
  demoProfileId: prefs.demoProfile,
  mode: "idle", // "idle" | "live" | "demo"
  phase: "disconnected",
  statusMessage: "尚未連線",
  serviceUuid: null,
  authPolicy: null,
  deviceName: "MiBuds Web",
  identity: null,
  capabilities: emptyCapabilities(),
  battery: null,
  lastBatteryUpdated: null,
  noise: null,
  noiseBusy: false,
  noiseError: null,
  noiseLastManualAnc: null,
  gestures: new Map(),
  gestureBusy: false,
  gestureError: null,
  logs: [],
  pollTimer: null,
};

let transport = null;
let toastTimer = null;

function addLog(line) {
  const ts = new Date().toLocaleTimeString("zh-TW", { hour12: false });
  state.logs.push(`[${ts}] ${line}`);
  if (state.logs.length > 120) state.logs.splice(0, state.logs.length - 120);
  const box = document.getElementById("logBox");
  if (box) {
    box.textContent = state.logs.join("\n");
    box.scrollTop = box.scrollHeight;
  }
}

function showToast(message) {
  const el = document.getElementById("toast");
  if (!el) return;
  el.textContent = message;
  el.classList.add("show");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.classList.remove("show"), 2600);
}

function rememberManualAnc(noise) {
  if (!noise || noise.mode !== 1) return;
  const regular = state.capabilities.noise.sliderLevels(1);
  if (regular.includes(noise.level)) state.noiseLastManualAnc = noise.level;
}

function updateCapabilities() {
  const name = state.identity
    ? catalog.deviceName(state.identity.vid, state.identity.pid) || state.deviceName
    : state.deviceName;
  state.deviceName = name;
  state.capabilities = resolveCapabilities(catalog, name, state.identity);
}

function stopPolling() {
  if (state.pollTimer) {
    clearInterval(state.pollTimer);
    state.pollTimer = null;
  }
}

function startPolling() {
  stopPolling();
  if (state.mode !== "live") return;
  state.pollTimer = setInterval(() => {
    if (state.phase === "ready") transport?.requestBatteryAndIdentity().catch(() => {});
  }, 30000);
}

function makeCallbacks() {
  return {
    onLog: (line) => addLog(line),
    onPhase: (phase, message) => {
      state.phase = phase;
      state.statusMessage = message || phase;
      if (phase === "failed") showToast(state.statusMessage);
      render();
    },
    onAuthenticated: async ({ serviceUuid, authPolicy }) => {
      state.serviceUuid = serviceUuid;
      state.authPolicy = authPolicy;
      if (state.mode === "live") {
        await transport.requestBatteryAndIdentity().catch(() => {});
        startPolling();
      }
      render();
    },
    onIdentity: async (identity) => {
      const changed = !state.identity || state.identity.vid !== identity.vid || state.identity.pid !== identity.pid || state.identity.firmwareVersion !== identity.firmwareVersion;
      state.identity = identity;
      updateCapabilities();
      if (changed) {
        addLog(`裝置識別：${state.deviceName} (0x${identity.vidHex}/0x${identity.pidHex}) FW ${identity.firmwareVersion ?? "未知"}`);
        await refreshSupportedFeatures();
      }
      render();
    },
    onBattery: (battery) => {
      state.battery = battery;
      state.lastBatteryUpdated = new Date();
      render();
    },
    onNoiseState: (noise) => {
      state.noise = { ...(state.noise ?? {}), ...noise };
      rememberManualAnc(state.noise);
      render();
    },
    onNoiseAux: (aux) => {
      state.noise = { ...(state.noise ?? { mode: 0 }), ...aux };
      render();
    },
    onGestures: (map) => {
      for (const [k, v] of map.entries()) state.gestures.set(k, v);
      render();
    },
    onDisconnected: (reason) => {
      stopPolling();
      state.phase = "disconnected";
      state.statusMessage = reason || "已中斷連線";
      state.serviceUuid = null;
      state.authPolicy = null;
      state.noise = null;
      state.gestures = new Map();
      state.mode = "idle";
      render();
    },
  };
}

async function connectLive(kind = state.transportKind) {
  try {
    state.transportKind = kind;
    savePref("transport", kind);
    state.mode = "live";
    state.identity = null;
    state.battery = null;
    state.noise = null;
    state.noiseError = null;
    state.gestures = new Map();
    state.gestureError = null;
    state.capabilities = emptyCapabilities();
    if (kind === "ble") {
      transport = new WebBluetoothBudsTransport(makeCallbacks());
      await transport.connect(state.preferredService);
    } else {
      transport = new WebSerialBudsTransport(makeCallbacks());
      await transport.connect(state.preferredService, state.authMode);
    }
  } catch (err) {
    state.mode = "idle";
    if (err?.name !== "NotFoundError") {
      addLog(`連線失敗：${err.message}`);
      showToast(err.message || "連線失敗");
    }
    render();
  }
}

async function startDemo(profileId = state.demoProfileId) {
  state.demoProfileId = profileId;
  savePref("demoProfile", profileId);
  state.mode = "demo";
  state.identity = null;
  state.battery = null;
  state.noise = null;
  state.noiseError = null;
  state.gestures = new Map();
  state.gestureError = null;
  transport = new DemoBudsTransport(makeCallbacks(), profileId);
  await transport.connect(profileId);
}

async function disconnect() {
  stopPolling();
  await transport?.disconnect();
  transport = null;
  state.mode = "idle";
  state.phase = "disconnected";
  state.statusMessage = "已中斷連線";
  state.deviceName = "MiBuds Web";
  state.identity = null;
  state.battery = null;
  state.noise = null;
  state.gestures = new Map();
  state.capabilities = emptyCapabilities();
  render();
}

async function refreshSupportedFeatures() {
  if (state.phase !== "ready" || !transport) return;
  const tasks = [];
  if (state.capabilities.supportsNoise) tasks.push(refreshNoise());
  if (state.capabilities.supportsGestures) tasks.push(refreshGestures());
  await Promise.allSettled(tasks);
}

async function refreshNoise() {
  if (!transport || state.phase !== "ready" || !state.capabilities.supportsNoise) return;
  state.noiseBusy = true;
  state.noiseError = null;
  render();
  try {
    const st = await transport.readNoise(state.capabilities.noise);
    state.noise = st;
    rememberManualAnc(st);
  } catch (err) {
    state.noiseError = err.message;
  } finally {
    state.noiseBusy = false;
    render();
  }
}

async function setNoise(mode, level = null) {
  if (!transport || state.phase !== "ready" || !state.capabilities.supportsNoise) return;
  state.noiseBusy = true;
  state.noiseError = null;
  render();
  try {
    const { confirmed, actual } = await transport.setNoise(mode, level);
    if (actual) {
      state.noise = { ...(state.noise ?? {}), ...actual };
      rememberManualAnc(state.noise);
    }
    if (!confirmed) {
      state.noiseError = "耳機未確認切換，請重試。";
    } else {
      showToast("已切換噪音控制");
    }
  } catch (err) {
    state.noiseError = err.message;
  } finally {
    state.noiseBusy = false;
    render();
  }
}

async function toggleSpecialAnc(level) {
  if (state.noise?.mode === 1 && state.noise?.level === level) {
    const regular = state.capabilities.noise.sliderLevels(1);
    const fallback = regular.includes(state.noiseLastManualAnc) ? state.noiseLastManualAnc : regular[0];
    if (fallback !== undefined) await setNoise(1, fallback);
    return;
  }
  await setNoise(1, level);
}

async function setAdaptive(enabled) {
  if (!transport || state.phase !== "ready") return;
  state.noiseBusy = true;
  state.noiseError = null;
  render();
  try {
    const { confirmed, actual } = await transport.setAdaptiveNoise(enabled);
    if (actual !== null && actual !== undefined) {
      state.noise = { ...(state.noise ?? { mode: 1 }), adaptive: actual };
    }
    if (!confirmed) state.noiseError = "耳機未確認自適應降噪設定。";
  } catch (err) {
    state.noiseError = err.message;
  } finally {
    state.noiseBusy = false;
    render();
  }
}

async function refreshGestures() {
  if (!transport || state.phase !== "ready" || !state.capabilities.supportsGestures) return;
  const keys = Array.from(state.capabilities.gestures.keys());
  if (!keys.length) return;
  state.gestureBusy = true;
  state.gestureError = null;
  render();
  try {
    state.gestures = await transport.readGestures(keys);
  } catch (err) {
    state.gestureError = err.message;
  } finally {
    state.gestureBusy = false;
    render();
  }
}

async function setGesture(gesture, side, action) {
  if (!transport || state.phase !== "ready") return;
  state.gestureBusy = true;
  state.gestureError = null;
  render();
  try {
    const { confirmed, actual } = await transport.setGesture(gesture, side, action);
    if (actual) {
      for (const [k, v] of actual.entries()) state.gestures.set(k, v);
    }
    if (!confirmed) {
      state.gestureError = "耳機未確認手勢指派變更。";
    } else {
      showToast("手勢設定已儲存");
    }
  } catch (err) {
    state.gestureError = err.message;
  } finally {
    state.gestureBusy = false;
    render();
  }
}

function renderTopBar() {
  const dotClass =
    state.phase === "ready"
      ? "ready"
      : ["selecting", "opening", "authenticating"].includes(state.phase)
      ? "busy"
      : state.phase === "failed"
      ? "error"
      : "";

  return `
    <header class="top-bar">
      <div class="top-bar-inner">
        <div class="brand">
          <div class="brand-badge">${icon("headphones")}</div>
          <div class="brand-text">
            <h1 class="brand-title">${escapeHtml(state.phase === "ready" ? state.deviceName : "MiBuds Web")}</h1>
            <div class="brand-sub">
              <span class="status-dot ${dotClass}"></span>
              <span>${escapeHtml(state.statusMessage)}</span>
            </div>
          </div>
        </div>
        <div class="top-actions">
          <span class="offline-chip" title="可離線安裝至主畫面，零伺服器連線">${icon("wifiOff", "icon-sm")}離線可用</span>
          ${
            state.phase === "ready"
              ? `<button type="button" class="icon-btn" data-action="disconnect" title="中斷連線" aria-label="中斷連線">${icon("disconnect", "icon-sm")}</button>`
              : ""
          }
        </div>
      </div>
    </header>`;
}

function renderThemeCard() {
  return `
    <section class="card span-full" aria-label="外觀主題">
      <div class="theme-bar">
        <div class="card-title-group">
          <div class="card-icon">${icon("palette", "icon-sm")}</div>
          <div>
            <h2 class="card-title" style="font-size:0.9rem">主題色彩</h2>
            <p class="card-subtitle">Material 3 · 預設淺藍，支援五色切換</p>
          </div>
        </div>
        <div class="theme-swatches">${renderThemeSwatches(state.theme)}</div>
      </div>
    </section>`;
}

function renderConnectView() {
  const bleSupport = detectWebBluetoothSupport();
  const serialSupport = detectWebSerialSupport();
  const compatBanner = `<div class="banner info span-full">
        ${icon("info")}
        <div>
          <strong>藍牙連線模式（無須關閉任何瀏覽器安全設定）</strong>
          已支援 <b>BLE GATT（FD2D / AF00）</b>（適用 Android Chrome、Windows/macOS Edge &amp; Chrome 與 iPhone BLE Browser），亦保留 <b>Web Serial（經典 SPP）</b>。偵測狀態：BLE=${bleSupport.supported ? "可用" : "無"} · Serial=${serialSupport.supported ? "可用" : "無"}。
        </div>
      </div>`;

  const errorBanner =
    state.phase === "failed" && state.statusMessage
      ? `<div class="banner error span-full">
          ${icon("warn")}
          <div>
            <strong>連線或驗證失敗</strong>
            ${escapeHtml(state.statusMessage)}
            <div style="margin-top:4px;font-size:0.78rem;opacity:0.9;">
              提示：若剛剛用到 SPP/Raw Auth 逾時，請確認上方「藍牙服務」選擇 <b>MIUI FD2D（推薦）</b>，再重新連線；若清單中看不到耳機，才切換成 XiaoAI 或標準 SPP。
            </div>
          </div>
        </div>`
      : "";

  const demoOptions = DEMO_PROFILES.map(
    (p) => `<option value="${p.id}" ${p.id === state.demoProfileId ? "selected" : ""}>${escapeHtml(p.name)}</option>`
  ).join("");

  const debugDetails = state.logs.length
    ? `<section class="card span-full">
        <details class="m3-details" ${state.phase === "failed" ? "open" : ""}>
          <summary>
            <span>本機偵錯日誌（${state.logs.length}）</span>
            ${icon("chevronDown", "icon-sm")}
          </summary>
          <div id="logBox" class="log-box">${escapeHtml(state.logs.join("\n"))}</div>
        </details>
      </section>`
    : "";

  return `
    ${compatBanner}
    ${errorBanner}
    <section class="card card-hero span-full connect-hero">
      <div class="hero-circle">${icon("headphones")}</div>
      <h2 class="hero-title">直接在瀏覽器控制 Xiaomi / Redmi 耳機</h2>
      <p class="hero-desc">
        不依賴小米官方 App、不經過任何雲端伺服器。完整支援電量監控（左耳 / 右耳 / 充電盒）、降噪與通透切換、以及控制手勢編輯。
      </p>
      <div class="hero-actions">
        <button type="button" class="btn btn-filled" data-action="connect-ble">
          ${icon("bluetooth", "icon-sm")}
          <span>BLE 連線（推薦・FD2D / AF00）</span>
        </button>
        <button type="button" class="btn btn-outlined" data-action="connect-serial">
          ${icon("bluetooth", "icon-sm")}
          <span>Serial 連線（SPP）</span>
        </button>
        <button type="button" class="btn btn-tonal" data-action="start-demo">
          ${icon("play", "icon-sm")}
          <span>離線展示模式</span>
        </button>
      </div>
      <div class="service-row">
        <label for="serviceSelect">優先服務：</label>
        <select id="serviceSelect" class="select-pill">
          <option value="miui" ${state.preferredService === "miui" || state.preferredService === "auto" ? "selected" : ""}>MIUI FD2D（優先）</option>
          <option value="af00" ${state.preferredService === "af00" ? "selected" : ""}>Xiaomi AF00（BLE MMA）</option>
          <option value="xiaoai" ${state.preferredService === "xiaoai" ? "selected" : ""}>XiaoAI（Serial）</option>
          <option value="spp" ${state.preferredService === "spp" ? "selected" : ""}>標準 SPP（Serial）</option>
          <option value="all" ${state.preferredService === "all" ? "selected" : ""}>全部服務</option>
        </select>
        <label for="authModeSelect">Serial 驗證：</label>
        <select id="authModeSelect" class="select-pill">
          <option value="auto" ${state.authMode === "auto" ? "selected" : ""}>依服務自動選擇</option>
          <option value="command_auth" ${state.authMode === "command_auth" ? "selected" : ""}>手動 Command Auth (RCSP)</option>
          <option value="raw_auth" ${state.authMode === "raw_auth" ? "selected" : ""}>手動 Raw Auth (SPP)</option>
        </select>
        <label for="demoSelect">展示機型：</label>
        <select id="demoSelect" class="select-pill">${demoOptions}</select>
      </div>
    </section>
    ${renderThemeCard()}
    ${debugDetails}`;
}

function renderDeviceView() {
  const demoBanner =
    state.mode === "demo"
      ? `<div class="banner info span-full" style="align-items:center;justify-content:space-between;flex-wrap:wrap;">
          <div style="display:flex;gap:10px;align-items:center;">
            ${icon("sparkles", "icon-sm")}
            <span>目前為 <b>離線展示模式</b>（${escapeHtml(state.deviceName)}），所有操作皆為本機模擬。</span>
          </div>
          <select id="demoSwitchSelect" class="select-pill" aria-label="切換展示機型">
            ${DEMO_PROFILES.map((p) => `<option value="${p.id}" ${p.id === state.demoProfileId ? "selected" : ""}>${escapeHtml(p.name)}</option>`).join("")}
          </select>
        </div>`
      : "";

  const noiseCard = state.capabilities.supportsNoise ? renderNoiseCard(state) : "";
  const gestureCard = state.capabilities.supportsGestures ? renderGestureCard(state) : "";

  const infoCard = `
    <section class="card span-full">
      <details class="m3-details">
        <summary>
          <span>裝置資訊與本機偵錯日誌（${state.logs.length}）</span>
          ${icon("chevronDown", "icon-sm")}
        </summary>
        <div style="margin-top:12px">
          <div class="info-grid">
            <span class="info-key">裝置名稱</span><span class="info-val">${escapeHtml(state.deviceName)}</span>
            <span class="info-key">目錄型號</span><span class="info-val">${escapeHtml(state.capabilities.model || "—")}</span>
            <span class="info-key">VID / PID</span><span class="info-val">${state.identity ? `0x${state.identity.vidHex} / 0x${state.identity.pidHex}` : "—"}</span>
            <span class="info-key">韌體版本</span><span class="info-val">${escapeHtml(state.identity?.firmwareVersion || "—")}</span>
            <span class="info-key">驗證方式</span><span class="info-val">${escapeHtml(state.authPolicy || "—")}</span>
            <span class="info-key">服務 UUID</span><span class="info-val">${escapeHtml(state.serviceUuid || "—")}</span>
          </div>
          <div id="logBox" class="log-box">${escapeHtml(state.logs.join("\n") || "尚無日誌")}</div>
        </div>
      </details>
    </section>`;

  return `
    ${demoBanner}
    ${renderBatteryCard(state.battery, state.lastBatteryUpdated)}
    ${noiseCard}
    ${gestureCard}
    ${renderThemeCard()}
    ${infoCard}`;
}

function render() {
  const root = document.getElementById("app");
  if (!root) return;
  const isReady = state.phase === "ready";
  root.innerHTML = `
    ${renderTopBar()}
    <main class="container ${isReady ? "has-device" : ""}">
      ${isReady ? renderDeviceView() : renderConnectView()}
    </main>
    <footer class="footer">
      MiBuds Web · 開源授權 GNU GPL v3 · 完全離線運行，不含追蹤或小米伺服器連線<br/>
      協定研究源自 <a href="https://github.com/CesurPolat/MiBudsClient" target="_blank" rel="noreferrer">MiBudsClient</a>，本專案與小米無關。
    </footer>`;

  bindEvents();
}

function bindEvents() {
  document.querySelectorAll("[data-theme-choice]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const id = btn.getAttribute("data-theme-choice");
      state.theme = applyTheme(id);
      savePref("theme", state.theme);
      render();
    });
  });

  document.querySelectorAll("[data-action]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const act = btn.getAttribute("data-action");
      if (act === "connect-ble") connectLive("ble");
      else if (act === "connect-serial" || act === "connect") connectLive("serial");
      else if (act === "start-demo") startDemo();
      else if (act === "disconnect") disconnect();
      else if (act === "refresh-battery") transport?.requestBatteryAndIdentity();
      else if (act === "refresh-noise") refreshNoise();
      else if (act === "refresh-gestures") refreshGestures();
    });
  });

  document.getElementById("serviceSelect")?.addEventListener("change", (e) => {
    state.preferredService = e.target.value;
    savePref("service", state.preferredService);
  });

  document.getElementById("authModeSelect")?.addEventListener("change", (e) => {
    state.authMode = e.target.value;
    savePref("authMode", state.authMode);
  });

  document.getElementById("demoSelect")?.addEventListener("change", (e) => {
    state.demoProfileId = e.target.value;
    savePref("demoProfile", state.demoProfileId);
  });

  document.getElementById("demoSwitchSelect")?.addEventListener("change", (e) => {
    startDemo(e.target.value);
  });

  document.querySelectorAll("[data-noise-mode]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const mode = Number(btn.getAttribute("data-noise-mode"));
      if (state.noise?.mode === mode) refreshNoise();
      else setNoise(mode);
    });
  });

  document.querySelectorAll("[data-noise-level]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const [mode, level] = btn.getAttribute("data-noise-level").split(":").map(Number);
      setNoise(mode, level);
    });
  });

  document.querySelectorAll("[data-noise-special]").forEach((btn) => {
    btn.addEventListener("click", () => {
      toggleSpecialAnc(Number(btn.getAttribute("data-noise-special")));
    });
  });

  const slider = document.getElementById("noiseLevelSlider");
  if (slider) {
    const mode = Number(slider.getAttribute("data-mode"));
    const levels = state.capabilities.noise.sliderLevels(mode);
    slider.addEventListener("input", () => {
      const lvl = levels[Number(slider.value)];
      const labelEl = document.getElementById("noiseSliderLabel");
      if (labelEl && lvl !== undefined) {
        labelEl.textContent = state.capabilities.noise.levelLabel(mode, lvl);
      }
    });
    slider.addEventListener("change", () => {
      const lvl = levels[Number(slider.value)];
      if (lvl !== undefined) setNoise(mode, lvl);
    });
  }

  document.getElementById("adaptiveToggle")?.addEventListener("change", (e) => {
    setAdaptive(Boolean(e.target.checked));
  });

  document.querySelectorAll("select[data-gesture]").forEach((sel) => {
    sel.addEventListener("change", () => {
      const gesture = Number(sel.getAttribute("data-gesture"));
      const side = sel.getAttribute("data-side");
      const action = Number(sel.value);
      setGesture(gesture, side, action);
    });
  });
}

async function init() {
  try {
    await catalog.load("./data/device_catalog.json");
    addLog(`已載入離線裝置目錄（${catalog.products.length} 款型號）`);
  } catch (err) {
    addLog(`目錄載入失敗：${err.message}`);
  }

  // Keep theme-color meta synced with OS dark/light mode changes
  window.matchMedia?.("(prefers-color-scheme: dark)").addEventListener("change", () => {
    applyTheme(state.theme);
  });

  if ("serviceWorker" in navigator) {
    navigator.serviceWorker.register("./sw.js").catch(() => {});
  }

  render();
}

init();
