/**
 * Catalog-driven capability resolver using the device's own func_list & extra_data.
 * No model allowlists or hardware certification gates.
 */

import { DeviceCatalog } from "./catalog.js";
import { ANC_FUNCTIONS, TRANSPARENCY_FUNCTIONS, firmwareAtLeast, resolveNoiseCapabilities } from "../protocol/noise.js";
import { GESTURE_FUNCTION_TYPES, actionsForGesture, gestureConfigId } from "../protocol/gestures.js";

export function emptyCapabilities() {
  return {
    model: "",
    name: "",
    functions: new Set(),
    options: new Map(),
    gestures: new Map(),
    firmwareVersion: null,
    supportsNoise: false,
    supportsGestures: false,
    noise: resolveNoiseCapabilities({ model: "", functions: new Set(), options: new Map(), firmwareVersion: null }),
  };
}

function resolveOptions(rawOptions, firmwareVersion) {
  const out = new Map();
  for (const [fid, val] of rawOptions.entries()) {
    const copy = structuredClone ? structuredClone(val) : JSON.parse(JSON.stringify(val));
    for (const [key, target] of [["ota_tws_gear", "tws_gear"]]) {
      const alts = copy[key];
      if (!Array.isArray(alts)) continue;
      for (const alt of alts) {
        if (!alt || typeof alt !== "object") continue;
        if (alt.app_version || !firmwareVersion) continue;
        if (firmwareAtLeast(firmwareVersion, alt.fw_version) && Array.isArray(alt.gears)) {
          copy[target] = alt.gears;
        }
      }
    }
    out.set(fid, copy);
  }
  return out;
}

export function resolveCapabilities(catalog, deviceName = "", identity = null) {
  const candidates = identity ? catalog.models(identity.vid, identity.pid) : catalog.modelsByName(deviceName);
  const norm = DeviceCatalog.normalize(deviceName);
  const exact = candidates.filter((c) => DeviceCatalog.normalize(c.name) === norm);
  const picked = exact.length ? exact : candidates;
  if (picked.length !== 1) return emptyCapabilities();

  const product = picked[0];
  const functions = new Set();
  const rawOptions = new Map();
  for (const fn of product.func_list ?? []) {
    if (typeof fn.func_id === "number") {
      functions.add(fn.func_id);
      rawOptions.set(fn.func_id, fn.extra_data && typeof fn.extra_data === "object" ? fn.extra_data : {});
    }
  }

  const firmwareVersion = identity?.firmwareVersion ?? null;
  const options = resolveOptions(rawOptions, firmwareVersion);

  const gestures = new Map();
  for (const [fidStr, gesture] of Object.entries(GESTURE_FUNCTION_TYPES)) {
    const fid = Number(fidStr);
    const clickAction = options.get(fid)?.click_action;
    if (Array.isArray(clickAction)) {
      const allowedTable = actionsForGesture(gesture);
      const allowed = [...new Set(clickAction.filter((a) => Number.isInteger(a) && a in allowedTable))];
      if (allowed.length) gestures.set(gesture, allowed);
    }
  }

  // Share action pool across same-codec gestures (except swipe = 5)
  const actionsByConfig = new Map();
  for (const [gesture, actions] of gestures.entries()) {
    if (gesture === 5) continue;
    const cfg = gestureConfigId(gesture);
    if (!actionsByConfig.has(cfg)) actionsByConfig.set(cfg, []);
    actionsByConfig.get(cfg).push(...actions);
  }
  for (const [fidStr, gesture] of Object.entries(GESTURE_FUNCTION_TYPES)) {
    const fid = Number(fidStr);
    if (functions.has(fid) && gesture !== 5) {
      const shared = actionsByConfig.get(gestureConfigId(gesture)) ?? [];
      if (shared.length) {
        const merged = [...new Set([...(gestures.get(gesture) ?? []), ...shared])];
        gestures.set(gesture, merged);
      }
    }
  }

  const noise = resolveNoiseCapabilities({
    model: product.model,
    functions,
    options,
    firmwareVersion,
  });
  const supportsNoise = [...ANC_FUNCTIONS, ...TRANSPARENCY_FUNCTIONS].some((id) => functions.has(id)) && noise.supported;
  const supportsGestures = Object.keys(GESTURE_FUNCTION_TYPES).some((id) => functions.has(Number(id)));

  return {
    model: product.model,
    name: product.name,
    functions,
    options,
    gestures,
    firmwareVersion,
    supportsNoise,
    supportsGestures,
    noise,
  };
}
