/**
 * Local-only preferences storage (localStorage, zero cloud sync).
 */

import { DEFAULT_THEME_ID } from "./theme.js";

const KEYS = {
  theme: "mibuds.web.theme",
  service: "mibuds.web.service",
  demoProfile: "mibuds.web.demoProfile",
};

export function loadPrefs() {
  try {
    return {
      theme: localStorage.getItem(KEYS.theme) || DEFAULT_THEME_ID,
      service: localStorage.getItem(KEYS.service) || "auto",
      demoProfile: localStorage.getItem(KEYS.demoProfile) || "buds8lite",
    };
  } catch {
    return { theme: DEFAULT_THEME_ID, service: "auto", demoProfile: "buds8lite" };
  }
}

export function savePref(key, value) {
  try {
    if (key in KEYS) localStorage.setItem(KEYS[key], String(value));
  } catch {}
}
