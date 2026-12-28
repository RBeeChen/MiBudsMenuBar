/**
 * Offline simulated earbuds for UI preview on unsupported browsers (e.g. Safari/iOS WebKit)
 * or testing without hardware attached.
 */

export const DEMO_PROFILES = [
  {
    id: "buds8lite",
    name: "REDMI Buds 8 Lite",
    identity: { vid: 0x2717, pid: 0x50ef, vidHex: "2717", pidHex: "50EF", firmwareVersion: "1.0.4.2" },
    battery: { left: { percent: 100, isCharging: false }, right: { percent: 90, isCharging: false }, chargingCase: { percent: 76, isCharging: true } },
    noise: { mode: 2, level: 0, adaptive: false, wear: 0x0c },
    gestures: new Map([
      [4, { left: 1, right: 1 }],
      [1, { left: 3, right: 2 }],
      [2, { left: 4, right: 5 }],
      [3, { left: 6, right: 6 }],
    ]),
  },
  {
    id: "buds6pro",
    name: "Redmi Buds 6 Pro",
    identity: { vid: 0x2717, pid: 0x509e, vidHex: "2717", pidHex: "509E", firmwareVersion: "2.1.3.0" },
    battery: { left: { percent: 85, isCharging: false }, right: { percent: 82, isCharging: false }, chargingCase: { percent: 64, isCharging: false } },
    noise: { mode: 1, level: 12, adaptive: false, wear: 0x0c },
    gestures: new Map([
      [4, { left: 1, right: 1 }],
      [1, { left: 3, right: 3 }],
      [2, { left: 2, right: 0 }],
      [3, { left: 6, right: 6 }],
      [5, { left: 11, right: 11 }],
    ]),
  },
  {
    id: "buds3",
    name: "Xiaomi Buds 3",
    identity: { vid: 0x2717, pid: 0x502b, vidHex: "2717", pidHex: "502B", firmwareVersion: "3.0.1.8" },
    battery: { left: { percent: 72, isCharging: false }, right: { percent: 68, isCharging: false }, chargingCase: { percent: 95, isCharging: false } },
    noise: { mode: 1, level: 2, adaptive: false, wear: 0x0c },
    gestures: new Map([
      [4004, { left: 1, right: 3 }],
      [4005, { left: 2, right: 2 }],
      [3, { left: 6, right: 6 }],
    ]),
  },
];

const delay = (ms) => new Promise((r) => setTimeout(r, ms));

export class DemoBudsTransport {
  constructor(callbacks = {}, profileId = "buds8lite") {
    this.cb = callbacks;
    this.phase = "disconnected";
    this.authenticated = false;
    this.profile = DEMO_PROFILES.find((p) => p.id === profileId) ?? DEMO_PROFILES[0];
    this._state = structuredClone(this.profile);
  }

  async connect(profileId) {
    if (profileId) {
      this.profile = DEMO_PROFILES.find((p) => p.id === profileId) ?? this.profile;
      this._state = structuredClone(this.profile);
    }
    this.phase = "authenticating";
    this.cb.onPhase?.("authenticating", "展示模式：正在初始化虛擬耳機…");
    await delay(280);
    this.phase = "ready";
    this.authenticated = true;
    this.cb.onLog?.(`[Demo] 已啟動離線展示模式：${this._state.name}`);
    this.cb.onPhase?.("ready", "展示模式（模擬資料）");
    this.cb.onAuthenticated?.({ serviceUuid: "demo-offline-mode", authPolicy: "demo" });
    this.cb.onIdentity?.(this._state.identity);
    this.cb.onBattery?.(this._state.battery);
  }

  async disconnect() {
    this.phase = "disconnected";
    this.authenticated = false;
    this.cb.onPhase?.("disconnected", "已退出展示模式");
  }

  async requestBatteryAndIdentity() {
    await delay(120);
    this.cb.onBattery?.({ ...this._state.battery });
    this.cb.onIdentity?.({ ...this._state.identity });
  }

  async readNoise() {
    await delay(140);
    return { ...this._state.noise };
  }

  async setNoise(mode, level = null) {
    await delay(180);
    this._state.noise.mode = mode;
    if (level !== null) this._state.noise.level = level;
    this.cb.onLog?.(`[Demo] 噪音控制切換 mode=${mode} level=${this._state.noise.level}`);
    return { confirmed: true, actual: { ...this._state.noise } };
  }

  async setAdaptiveNoise(enabled) {
    await delay(180);
    this._state.noise.adaptive = enabled;
    this.cb.onLog?.(`[Demo] 自適應降噪 -> ${enabled}`);
    return { confirmed: true, actual: enabled };
  }

  async readGestures() {
    await delay(150);
    return new Map(Array.from(this._state.gestures.entries(), ([k, v]) => [k, { ...v }]));
  }

  async setGesture(gesture, side, action) {
    await delay(180);
    const cur = this._state.gestures.get(gesture) ?? { left: action, right: action };
    if (side === "common") {
      cur.left = action;
      cur.right = action;
    } else {
      cur[side] = action;
    }
    this._state.gestures.set(gesture, cur);
    this.cb.onLog?.(`[Demo] 手勢更新 gesture=${gesture} side=${side} action=${action}`);
    return {
      confirmed: true,
      actual: new Map(Array.from(this._state.gestures.entries(), ([k, v]) => [k, { ...v }])),
    };
  }
}
