/**
 * Gesture control codec (Config 0x0002 earbud gestures & swipe, Config 0x0050 MFB button).
 */

import { parseConfigRecords } from "./transport.js";

export const GESTURE_LABELS = {
  4: "按一下",
  1: "按兩下",
  2: "輕點三下",
  3: "長按",
  5: "滑動",
  4004: "捏按 ×2",
  4005: "捏按 ×3",
  4012: "按鈕 ×2",
  4013: "按鈕 ×3",
  4014: "長按按鈕",
  4018: "按鈕 ×1",
};

export const ACTION_LABELS = {
  0: "喚醒語音助手",
  1: "播放 / 暫停",
  2: "上一首",
  3: "下一首",
  4: "音量 +",
  5: "音量 -",
  6: "噪音控制",
  7: "遊戲模式",
  8: "無",
  9: "快速拍照",
  10: "錄音",
  11: "音量 + / -",
  12: "語音翻譯",
  13: "上下一首",
};

export const MFB_ACTION_LABELS = {
  0: "無",
  1: "播放 / 暫停",
  2: "音量 +",
  3: "音量 -",
  4: "上一首",
  5: "下一首",
  13: "喚醒語音助手",
  15: "噪音控制",
};

export const GESTURE_FUNCTION_TYPES = {
  4006: 4,
  4001: 1,
  4002: 2,
  4003: 3,
  4011: 5,
  4004: 4004,
  4005: 4005,
  4012: 4012,
  4013: 4013,
  4014: 4014,
  4018: 4018,
};

export const MFB_OPERATIONS = {
  4012: 2,
  4013: 3,
  4014: 4,
  4018: 1,
};

export const isMfb = (gesture) => gesture in MFB_OPERATIONS;
export const gestureConfigId = (gesture) => (isMfb(gesture) ? 80 : 2);
export const actionsForGesture = (gesture) => (isMfb(gesture) ? MFB_ACTION_LABELS : ACTION_LABELS);
export const gestureName = (gesture) => GESTURE_LABELS[gesture] ?? `手勢 ${gesture}`;
export const actionName = (gesture, action) =>
  actionsForGesture(gesture)[action] ?? `未知 (0x${action.toString(16).toUpperCase().padStart(2, "0")})`;

export function buildGestureRead(counter, configId = 2) {
  return new Uint8Array([0xfe, 0xdc, 0xba, 0xc4, 0xf3, 0x00, 0x03, counter & 0xff, 0x00, configId & 0xff, 0xef]);
}

export function buildGestureAssignment(counter, gesture, side, action) {
  if (!(gesture in GESTURE_LABELS) || !(action in actionsForGesture(gesture))) {
    throw new Error("不支援此手勢或動作");
  }
  if (isMfb(gesture)) {
    if (side !== "common") throw new Error("多功能按鈕為共用設定");
    return new Uint8Array([
      0xfe, 0xdc, 0xba, 0xc4, 0xf2, 0x00, 0x09, counter & 0xff,
      0x07, 0x00, 0x50, 0x00, 0x01, MFB_OPERATIONS[gesture], 0x00, action & 0xff, 0xef,
    ]);
  }
  if (side === "common") throw new Error("耳機手勢需指定左耳或右耳");
  const wireGesture = gesture === 4004 ? 1 : gesture === 4005 ? 2 : gesture;
  const left = side === "left" ? action : 0xff;
  const right = side === "right" ? action : 0xff;
  return new Uint8Array([
    0xfe, 0xdc, 0xba, 0xc4, 0xf2, 0x00, 0x07, counter & 0xff,
    0x05, 0x00, 0x02, wireGesture & 0xff, left & 0xff, right & 0xff, 0xef,
  ]);
}

export function parseGestureRecordMap(records, physical = true) {
  const result = new Map();
  let found = false;

  if (records.has(2)) {
    found = true;
    const val = records.get(2);
    if (val.length % 3 !== 0) throw new Error("手勢指派群組不完整");
    for (let i = 0; i < val.length; i += 3) {
      const g = val[i];
      const pair = { left: val[i + 1], right: val[i + 2] };
      result.set(g, pair);
      if (physical && g === 1) result.set(4004, { ...pair });
      if (physical && g === 2) result.set(4005, { ...pair });
    }
  }

  if (records.has(80)) {
    found = true;
    const val = records.get(80);
    if (val.length % 5 !== 0) throw new Error("多功能按鈕指派群組不完整");
    for (let i = 0; i < val.length; i += 5) {
      const [scene, key, op, duration, action] = val.slice(i, i + 5);
      if (scene !== 0 || key !== 1 || duration !== 0) continue;
      const hit = Object.entries(MFB_OPERATIONS).find(([, o]) => o === op);
      if (hit) result.set(Number(hit[0]), { left: action, right: action });
    }
  }

  if (!found) throw new Error("裝置回應中沒有手勢設定");
  return result;
}

export function parseGestureRecords(data, physical = true) {
  return parseGestureRecordMap(parseConfigRecords(data), physical);
}
