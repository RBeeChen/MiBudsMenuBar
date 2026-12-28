/**
 * Local-only preferences storage (localStorage, zero cloud sync).
 */

import { DEFAULT_THEME_ID } from "./theme.js";

const KEYS = {
  theme: "mibuds.web.theme",
  service: "mibuds.web.service",
  authMode: "mibuds.web.authMode",
  demoProfile: "mibuds.web.demoProfile",
};

export function loadPrefs() {
  try {
    return {
      theme: localStorage.getItem(KEYS.theme) || DEFAULT_THEME_ID,
      service: localStorage.getItem(KEYS.service) || "miui",
      authMode: localStorage.getItem(KEYS.authMode) || "auto",
      demoProfile: localStorage.getItem(KEYS.demoProfile) || "buds8lite",
    };
  } catch {
    return { theme: DEFAULT_THEME_ID, service: "miui", authMode: "auto", demoProfile: "buds8lite" };
  }
}

export function savePref(key, value) {
  try {
    if (key in KEYS) localStorage.setItem(KEYS[key], String(value));
  } catch {}
}
