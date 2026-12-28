/**
 * Pure rendering helpers for Material 3 cards: battery rings, noise controls, gesture editor.
 */

import { icon } from "./icons.js";
import { THEMES } from "./theme.js";
import { NOISE_MODE_LABELS, wearRequirement } from "../protocol/noise.js";
import { actionName, gestureName, isMfb } from "../protocol/gestures.js";

const RING_R = 27;
const RING_C = 2 * Math.PI * RING_R;

export function escapeHtml(str) {
  return String(str ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

export function renderThemeSwatches(activeId) {
  return THEMES.map(
    (t) => `
      <button
        type="button"
        class="swatch-btn ${t.id === activeId ? "active" : ""}"
        data-theme-choice="${t.id}"
        title="${t.label}"
        aria-label="切換配色為${t.label}"
        aria-pressed="${t.id === activeId}">
        <span style="background:${t.color}"></span>
      </button>`
  ).join("");
}

function renderBatteryTile(label, reading) {
  const pct = reading ? reading.percent : null;
  const offset = pct !== null ? RING_C * (1 - pct / 100) : RING_C;
  const colorClass = pct !== null && pct <= 20 ? "low" : pct !== null && pct <= 40 ? "mid" : "";
  const chargingBolt = reading?.isCharging ? '<span class="battery-bolt" title="充電中">⚡</span>' : "";
  const text = pct !== null ? `${pct}%` : "--";

  return `
    <div class="battery-tile">
      <div class="battery-ring-wrap">
        <svg class="battery-ring" viewBox="0 0 68 68" aria-hidden="true">
          <circle class="battery-ring-bg" cx="34" cy="34" r="${RING_R}"/>
          <circle
            class="battery-ring-fg ${colorClass}"
            cx="34" cy="34" r="${RING_R}"
            stroke-dasharray="${RING_C.toFixed(2)}"
            stroke-dashoffset="${offset.toFixed(2)}"/>
        </svg>
        <div class="battery-value">${chargingBolt}<span>${text}</span></div>
      </div>
      <div class="battery-label">${escapeHtml(label)}</div>
    </div>`;
}

export function renderBatteryCard(battery, lastUpdated) {
  const timeStr = lastUpdated
    ? lastUpdated.toLocaleTimeString("zh-TW", { hour12: false })
    : "等待耳機回報…";
  return `
    <section class="card card-hero" aria-label="電量狀態">
      <div class="card-header">
        <div class="card-title-group">
          <div class="card-icon">${icon("battery")}</div>
          <div>
            <h2 class="card-title">電量狀態</h2>
            <p class="card-subtitle">更新時間：${escapeHtml(timeStr)}</p>
          </div>
        </div>
        <button type="button" class="icon-btn" data-action="refresh-battery" title="重新整理電量" aria-label="重新整理電量">
          ${icon("refresh", "icon-sm")}
        </button>
      </div>
      <div class="battery-grid">
        ${renderBatteryTile("左耳", battery?.left ?? null)}
        ${renderBatteryTile("右耳", battery?.right ?? null)}
        ${renderBatteryTile("充電盒", battery?.chargingCase ?? null)}
      </div>
    </section>`;
}

export function renderNoiseCard(state) {
  const caps = state.capabilities.noise;
  const ns = state.noise;
  const activeMode = ns?.mode ?? null;
  const adaptiveOn = caps.adaptiveTransport === "switch" && ns?.adaptive === true;

  let summary = "尚未讀取";
  if (activeMode !== null) {
    if (activeMode === 0) {
      summary = "關閉";
    } else if (activeMode === 1 && adaptiveOn) {
      summary = "降噪 · 自適應";
    } else if (ns?.level !== null && ns?.level !== undefined && caps.levelsFor(activeMode).includes(ns.level)) {
      summary = `${NOISE_MODE_LABELS[activeMode]} · ${caps.levelLabel(activeMode, ns.level)}`;
    } else {
      summary = NOISE_MODE_LABELS[activeMode] ?? `模式 ${activeMode}`;
    }
  }

  const modeIcon = (m) => (m === 1 ? "anc" : m === 2 ? "transparency" : "off");
  const modeButtons = caps.modes
    .map(
      (m) => `
      <button
        type="button"
        class="mode-btn ${activeMode === m ? "active" : ""}"
        data-noise-mode="${m}"
        ${state.noiseBusy ? "disabled" : ""}
        aria-pressed="${activeMode === m}">
        ${icon(modeIcon(m))}
        <span>${NOISE_MODE_LABELS[m]}</span>
      </button>`
    )
    .join("");

  let subHtml = "";
  if (activeMode === 1 || activeMode === 2) {
    const sliderLvls = caps.sliderLevels(activeMode);
    const specialLvls = caps.specialLevels(activeMode);
    const specialActive = specialLvls.includes(ns?.level);
    const parts = [];

    if (sliderLvls.length > 6) {
      const idx = Math.max(0, sliderLvls.indexOf(ns?.level));
      const label = adaptiveOn ? "自適應" : caps.levelLabel(activeMode, sliderLvls[idx]);
      parts.push(`
        <div class="slider-row">
          <div class="slider-meta">
            <span>${NOISE_MODE_LABELS[activeMode]}強度</span>
            <strong id="noiseSliderLabel">${escapeHtml(label)}</strong>
          </div>
          <input
            type="range"
            class="m3-slider"
            id="noiseLevelSlider"
            min="0"
            max="${sliderLvls.length - 1}"
            step="1"
            value="${idx}"
            data-mode="${activeMode}"
            ${state.noiseBusy || adaptiveOn || specialActive ? "disabled" : ""} />
        </div>`);
    } else if (sliderLvls.length > 1) {
      const chips = sliderLvls
        .map(
          (lvl) => `
          <button
            type="button"
            class="chip-btn ${!adaptiveOn && ns?.level === lvl ? "active" : ""}"
            data-noise-level="${activeMode}:${lvl}"
            ${state.noiseBusy || adaptiveOn ? "disabled" : ""}>
            ${escapeHtml(caps.levelLabel(activeMode, lvl))}
          </button>`
        )
        .join("");
      parts.push(`<div class="chip-grid">${chips}</div>`);
    }

    if (activeMode === 1 && specialLvls.length > 0) {
      const spChips = specialLvls
        .map(
          (lvl) => `
          <button
            type="button"
            class="chip-btn ${ns?.level === lvl ? "active" : ""}"
            data-noise-special="${lvl}"
            ${state.noiseBusy ? "disabled" : ""}>
            ${icon(lvl === 3 ? "sparkles" : "wind", "icon-sm")}
            <span>${escapeHtml(caps.levelLabel(1, lvl))}</span>
          </button>`
        )
        .join("");
      parts.push(`<div class="chip-grid">${spChips}</div>`);
    }

    if (activeMode === 1 && caps.adaptiveTransport === "switch") {
      parts.push(`
        <label class="switch-row">
          <span>自適應降噪</span>
          <span class="m3-switch">
            <input type="checkbox" id="adaptiveToggle" ${adaptiveOn ? "checked" : ""} ${state.noiseBusy ? "disabled" : ""} />
            <span class="m3-switch-track"></span>
          </span>
        </label>`);
    }

    if (parts.length) {
      subHtml = `<div class="sub-controls">${parts.join("")}</div>`;
    }
  }

  const wearMsg = activeMode !== null ? wearRequirement(caps, ns?.wear, activeMode) : null;

  return `
    <section class="card" aria-label="噪音控制">
      <div class="card-header">
        <div class="card-title-group">
          <div class="card-icon">${icon("anc")}</div>
          <div>
            <h2 class="card-title">噪音控制</h2>
            <p class="card-subtitle">目前：${escapeHtml(summary)}${state.noiseBusy ? "（切換中…）" : ""}</p>
          </div>
        </div>
        <button type="button" class="icon-btn" data-action="refresh-noise" title="重新讀取噪音模式" ${state.noiseBusy ? "disabled" : ""}>
          ${icon("refresh", "icon-sm")}
        </button>
      </div>
      <div class="noise-modes">${modeButtons}</div>
      ${subHtml}
      ${wearMsg ? `<div class="inline-note">${escapeHtml(wearMsg)}</div>` : ""}
      ${
        state.noiseError
          ? `<div class="inline-error"><span>${escapeHtml(state.noiseError)}</span><button type="button" class="btn btn-tonal btn-sm" data-action="refresh-noise">重試</button></div>`
          : ""
      }
    </section>`;
}

export function renderGestureCard(state) {
  const gestureEntries = Array.from(state.capabilities.gestures.entries()).sort((a, b) => a[0] - b[0]);
  const rows = [];

  for (const [gesture, actions] of gestureEntries) {
    // Hide swipe unless actually returned by device
    if (gesture === 5 && !state.gestures.has(5)) continue;
    const assigned = state.gestures.get(gesture);

    const buildSelect = (side, currentVal) => {
      const options = actions
        .map(
          (act) => `
          <option value="${act}" ${currentVal === act ? "selected" : ""}>
            ${escapeHtml(actionName(gesture, act))}
          </option>`
        )
        .join("");
      const sideLabel = side === "left" ? "左耳" : side === "right" ? "右耳" : "多功能按鈕";
      return `
        <div class="gesture-field">
          <label for="g-${gesture}-${side}">${sideLabel}</label>
          <select id="g-${gesture}-${side}" data-gesture="${gesture}" data-side="${side}" ${state.gestureBusy ? "disabled" : ""}>
            ${options}
          </select>
        </div>`;
    };

    rows.push(`
      <div class="gesture-item">
        <div class="gesture-name">${escapeHtml(gestureName(gesture))}</div>
        <div class="gesture-sides ${isMfb(gesture) ? "common" : ""}">
          ${
            isMfb(gesture)
              ? buildSelect("common", assigned?.left ?? actions[0])
              : buildSelect("left", assigned?.left ?? actions[0]) + buildSelect("right", assigned?.right ?? actions[0])
          }
        </div>
      </div>`);
  }

  return `
    <section class="card span-full" aria-label="控制手勢編輯">
      <div class="card-header">
        <div class="card-title-group">
          <div class="card-icon">${icon("gesture")}</div>
          <div>
            <h2 class="card-title">控制手勢編輯</h2>
            <p class="card-subtitle">${state.gestureBusy ? "正在讀取或儲存設定…" : "變更會立即寫入耳機並驗證"}</p>
          </div>
        </div>
        <button type="button" class="icon-btn" data-action="refresh-gestures" title="重新讀取手勢" ${state.gestureBusy ? "disabled" : ""}>
          ${icon("refresh", "icon-sm")}
        </button>
      </div>
      ${
        rows.length
          ? `<div class="gesture-list">${rows.join("")}</div>`
          : `<p class="card-subtitle">尚未讀取到耳機手勢資訊，請點擊右上角重新整理按鈕。</p>`
      }
      ${
        state.gestureError
          ? `<div class="inline-error"><span>${escapeHtml(state.gestureError)}</span><button type="button" class="btn btn-tonal btn-sm" data-action="refresh-gestures">重試</button></div>`
          : ""
      }
    </section>`;
}
