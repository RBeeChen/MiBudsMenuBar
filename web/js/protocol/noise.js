/**
 * Noise control codec (Config 11: mode/level, Config 12: wear, Config 37: adaptive).
 */

import { buildCommandFrame } from "./rcsp.js";
import { parseConfigRecords } from "./transport.js";

export const CONFIG_NOISE = 11;
export const CONFIG_WEAR = 12;
export const CONFIG_ADAPTIVE = 37;

export const ANC_FUNCTIONS = [1002, 1003, 1006, 1007];
export const TRANSPARENCY_FUNCTIONS = [1004, 1005];
const OLD_ADAPTIVE_MODELS = new Set(["l76", "l77", "k73", "k73a", "l77s"]);
const SPECIAL_ANC_MODEL = "miwear.headphone.l71g";

export const NOISE_MODE_LABELS = {
  0: "關閉",
  1: "降噪",
  2: "通透",
};

export const ANC_LEVEL_LABELS = {
  0: "均衡",
  1: "輕度",
  2: "深度",
  3: "自適應",
  4: "抗風噪",
  5: "深度+",
};

export const TRANSPARENCY_LEVEL_LABELS = {
  0: "標準通透",
  1: "人聲增強",
  2: "環境聲增強",
  3: "人聲增強+",
};

export function firmwareAtLeast(current, required) {
  const parse = (v) => {
    if (typeof v !== "string") return null;
    const parts = v.split(".");
    if (parts.length !== 4) return null;
    const nums = parts.map((p) => Number(p));
    return nums.every((n) => Number.isInteger(n) && n >= 0) ? nums : null;
  };
  const c = parse(current);
  const r = parse(required);
  if (!c || !r) return false;
  for (let i = 0; i < 4; i++) {
    if (c[i] !== r[i]) return c[i] > r[i];
  }
  return true;
}

export function resolveNoiseCapabilities(caps) {
  const ancFid = ANC_FUNCTIONS.find((id) => caps.functions.has(id)) ?? null;
  const transFid = TRANSPARENCY_FUNCTIONS.find((id) => caps.functions.has(id)) ?? null;

  const gears = (fid) => {
    if (fid === null) return [];
    const raw = caps.options.get(fid)?.tws_gear;
    if (!Array.isArray(raw)) return [];
    return [...new Set(raw.filter((v) => Number.isInteger(v) && v >= 0 && v <= 255))];
  };

  const ancOpts = ancFid !== null ? (caps.options.get(ancFid) ?? {}) : {};
  const code = (caps.model.split(".").pop() ?? "").toLowerCase();
  const ancLevels = gears(ancFid);
  const transLevels = gears(transFid);

  let adaptiveTransport = "none";
  if (ancFid !== null && ancLevels.includes(3) && [...OLD_ADAPTIVE_MODELS].some((m) => code === m || code === m + "g")) {
    adaptiveTransport = "level";
  } else if (ancFid !== null && ancOpts.auto_fit === 1) {
    adaptiveTransport = "switch";
  }

  let wearType = ancOpts.anc_wear_type;
  if (["n76", "n76g", "k73", "k73g", "k73a", "k73ag", "k75", "k75g"].includes(code)) {
    wearType = 1;
  } else if (
    ["n77", "n77g", "m75a", "m75ag"].includes(code) ||
    (caps.model === SPECIAL_ANC_MODEL && firmwareAtLeast(caps.firmwareVersion, "2.5.6.4"))
  ) {
    wearType = 2;
  }
  wearType = [1, 2, 3].includes(wearType) ? wearType : null;

  let ancSchema = "unknown";
  if (caps.model === SPECIAL_ANC_MODEL) {
    ancSchema = "l71_special";
  } else if (ancLevels.length === 20 && ancLevels.every((v, i) => v === i)) {
    ancSchema = "multilevel_20";
  } else if (ancLevels.length > 0 && ancLevels.every((v) => v in ANC_LEVEL_LABELS)) {
    ancSchema = "discrete_legacy";
  }

  const transSchema =
    transLevels.length > 0 && transLevels.every((v) => v in TRANSPARENCY_LEVEL_LABELS)
      ? "discrete_legacy"
      : "unknown";

  const modes = [];
  if (ancFid !== null) modes.push(1); // 降噪
  if (transFid !== null) modes.push(2); // 通透
  if (ancFid !== null || transFid !== null) modes.push(0); // 關閉

  const levelsFor = (mode) => (mode === 1 ? ancLevels : mode === 2 ? transLevels : []);
  const specialLevels = (mode) =>
    mode === 1 && ancSchema === "discrete_legacy" ? ancLevels.filter((v) => v === 3 || v === 4) : [];
  const sliderLevels = (mode) => {
    const sp = new Set(specialLevels(mode));
    return levelsFor(mode).filter((v) => !sp.has(v));
  };
  const levelLabel = (mode, value) => {
    if (mode === 1 && ancSchema === "discrete_legacy" && value in ANC_LEVEL_LABELS) {
      return ANC_LEVEL_LABELS[value];
    }
    if (mode === 2 && transSchema === "discrete_legacy" && value in TRANSPARENCY_LEVEL_LABELS) {
      return TRANSPARENCY_LEVEL_LABELS[value];
    }
    const idx = levelsFor(mode).indexOf(value);
    return idx >= 0 ? `等級 ${idx + 1}` : `等級 ${value}`;
  };

  return {
    supported: modes.length > 0,
    modes,
    ancLevels,
    transLevels,
    adaptiveTransport,
    wearType,
    ancSchema,
    transSchema,
    levelsFor,
    specialLevels,
    sliderLevels,
    levelLabel,
  };
}

export function wearRequirement(noiseCaps, wear, mode) {
  if (mode === 0 || wear === null || wear === undefined || !noiseCaps.wearType || noiseCaps.wearType === 1) {
    return null;
  }
  const left = Boolean(wear & 8);
  const right = Boolean(wear & 4);
  if (!left && !right) return "請至少佩戴一隻耳機後再調整噪音控制。";
  if (mode === 1 && noiseCaps.wearType === 3 && !(left && right)) {
    return "請佩戴雙耳後再調整降噪模式。";
  }
  return null;
}

export const buildNoiseMode = (counter, mode) =>
  buildCommandFrame(0x08, counter, new Uint8Array([2, 4, mode & 0xff]));

export const buildNoiseLevel = (counter, mode, level) =>
  buildCommandFrame(0xf2, counter, new Uint8Array([4, 0, 11, mode & 0xff, level & 0xff]));

export const buildNoiseRead = (counter, configId = CONFIG_NOISE) =>
  buildCommandFrame(0xf3, counter, new Uint8Array([(configId >> 8) & 0xff, configId & 0xff]));

export const buildAdaptiveWrite = (counter, enabled) =>
  buildCommandFrame(0xf2, counter, new Uint8Array([3, 0, 37, enabled ? 1 : 0]));

export function parseNoiseState(data) {
  const val = parseConfigRecords(data).get(CONFIG_NOISE);
  if (!val || val.length < 2) throw new Error("缺少或不完整的噪音控制狀態");
  return { mode: val[0], level: val[1], extra: val.slice(2) };
}

export function parseAdaptiveState(data) {
  const val = parseConfigRecords(data).get(CONFIG_ADAPTIVE);
  if (!val || val.length !== 1 || val[0] > 1) throw new Error("無效的自適應降噪狀態");
  return val[0] === 1;
}
