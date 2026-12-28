/**
 * Web Bluetooth (BLE GATT) transport for Xiaomi / Redmi Buds.
 * Works on Android Chrome, Windows/macOS Chrome & Edge, and iOS BLE browsers (e.g. Bluefy)
 * without triggering Chromium's Web Serial blocklist on 0000fd2d.
 *
 * Dynamically discovers write + notify characteristics under:
 *   - 0000fd2d-0000-1000-8000-00805f9b34fb (Xiaomi FD2D)
 *   - 0000af00-0000-1000-8000-00805f9b34fb (Xiaomi MMA BLE, e.g. af05/af06 or af07/af08)
 * Reuses the exact same RCSP framing, CommandAuthSession, and feature codecs.
 */

import {
  RcspStreamParser,
  buildIdentityRequest,
  buildNotificationAck,
  encodePacket,
  isSupportedTarget,
  parseIdentityFields,
} from "../protocol/rcsp.js";
import { RcspConfigTransport, encodeConfigRecord, parseConfigRecords } from "../protocol/transport.js";
import { CommandAuthSession } from "../protocol/auth-command.js";
import { BatteryStreamParser } from "../protocol/battery.js";
import {
  CONFIG_ADAPTIVE,
  CONFIG_NOISE,
  CONFIG_WEAR,
  buildAdaptiveWrite,
  buildNoiseLevel,
  buildNoiseMode,
  buildNoiseRead,
  parseAdaptiveState,
  parseNoiseState,
} from "../protocol/noise.js";
import {
  buildGestureAssignment,
  buildGestureRead,
  gestureConfigId,
  parseGestureRecords,
} from "../protocol/gestures.js";

export const BLE_SERVICES = {
  fd2d: "0000fd2d-0000-1000-8000-00805f9b34fb",
  af00: "0000af00-0000-1000-8000-00805f9b34fb",
  ae00: "0000ae00-0000-1000-8000-00805f9b34fb",
  fe95: "0000fe95-0000-1000-8000-00805f9b34fb",
  battery: "0000180f-0000-1000-8000-00805f9b34fb",
};

const KNOWN_CONTROL_PAIRS = [
  { write: "0000af05-0000-1000-8000-00805f9b34fb", notify: "0000af06-0000-1000-8000-00805f9b34fb" },
  { write: "0000af07-0000-1000-8000-00805f9b34fb", notify: "0000af08-0000-1000-8000-00805f9b34fb" },
  { write: "0000af01-0000-1000-8000-00805f9b34fb", notify: "0000af02-0000-1000-8000-00805f9b34fb" },
];

export function detectWebBluetoothSupport() {
  const hasBluetooth =
    typeof navigator !== "undefined" &&
    "bluetooth" in navigator &&
    typeof navigator.bluetooth?.requestDevice === "function";
  const isSecure =
    typeof window !== "undefined" &&
    (window.isSecureContext || location.hostname === "localhost");
  return {
    supported: hasBluetooth && isSecure,
    hasBluetooth,
    isSecure,
  };
}

function describeProps(props) {
  if (!props) return "";
  const list = [];
  if (props.read) list.push("read");
  if (props.write) list.push("write");
  if (props.writeWithoutResponse) list.push("writeNoResp");
  if (props.notify) list.push("notify");
  if (props.indicate) list.push("indicate");
  return list.join(",");
}

export class WebBluetoothBudsTransport {
  constructor(callbacks = {}) {
    this.cb = callbacks;
    this.configTransport = new RcspConfigTransport();
    this.configTransport.isConnected = () => this.phase === "ready" && this.authenticated;
    this.configTransport.sendFrame = (data) => this._writeRaw(data);

    this.phase = "disconnected";
    this.authenticated = false;
    this.serviceUuid = null;
    this.authPolicy = "command_auth";
    this.device = null;
    this.server = null;
    this.writeChar = null;
    this.notifyChar = null;
    this._auth = null;
    this._authTimer = null;
    this._ticking = false;
    this._writeQueue = Promise.resolve();
    this._identityCounter = 0x0b;
    this._streamParser = new RcspStreamParser();
    this._batteryParser = new BatteryStreamParser();
    this._onDisconnectedBound = () => this._handleGattDisconnect();
    this._onNotifyBound = (e) => this._handleNotification(e);
  }

  _log(msg) {
    this.cb.onLog?.(`[BLE] ${msg}`);
  }

  _setPhase(phase, message) {
    this.phase = phase;
    this.cb.onPhase?.(phase, message);
  }

  async connect(preferredService = "auto") {
    const support = detectWebBluetoothSupport();
    this._log(`瀏覽器 BLE 能力：bluetooth=${support.hasBluetooth} secure=${support.isSecure}`);
    if (!support.supported) {
      throw new Error(
        !support.isSecure
          ? "目前並非安全連線環境（HTTPS / localhost），無法使用 Web Bluetooth。"
          : "目前瀏覽器未提供 Web Bluetooth API（navigator.bluetooth）。"
      );
    }

    await this.disconnect(false);
    this._streamParser.reset();
    this._batteryParser.reset();

    const optionalServices = Object.values(BLE_SERVICES);
    this._setPhase("selecting", "請在藍牙裝置清單中選擇耳機…");

    let device;
    try {
      device = await navigator.bluetooth.requestDevice({
        acceptAllDevices: true,
        optionalServices,
      });
    } catch (err) {
      this._setPhase("disconnected", "已取消選擇裝置");
      throw err;
    }

    this.device = device;
    this.device.addEventListener("gattserverdisconnected", this._onDisconnectedBound);
    this._log(`已選定裝置：${device.name || "(未命名)"}`);

    try {
      this._setPhase("opening", "正在連線 BLE GATT 服務…");
      this.server = await device.gatt.connect();

      const candidates =
        preferredService === "af00"
          ? [BLE_SERVICES.af00, BLE_SERVICES.fd2d]
          : preferredService === "miui"
          ? [BLE_SERVICES.fd2d, BLE_SERVICES.af00]
          : [BLE_SERVICES.fd2d, BLE_SERVICES.af00, BLE_SERVICES.ae00];

      let chosen = null;
      for (const uuid of candidates) {
        try {
          const svc = await this.server.getPrimaryService(uuid);
          const chars = await svc.getCharacteristics();
          this._log(
            `發現服務 ${uuid}，特徵值：` +
              chars.map((c) => `${c.uuid.slice(4, 8)}(${describeProps(c.properties)})`).join(", ")
          );
          const pair = this._pickCharacteristics(chars);
          if (pair) {
            chosen = { uuid, ...pair };
            break;
          }
        } catch {
          this._log(`未找到服務 ${uuid}`);
        }
      }

      if (!chosen) {
        // Log standard battery service if present as diagnostic hint
        try {
          const batSvc = await this.server.getPrimaryService(BLE_SERVICES.battery);
          const batChars = await batSvc.getCharacteristics();
          this._log(`僅發現標準電量服務 180F：${batChars.map((c) => c.uuid.slice(4, 8)).join(", ")}`);
        } catch {}
        throw new Error(
          "此耳機的 BLE 介面未暴露可用的 FD2D / AF00 控制特徵值（可能僅走經典藍牙 RFCOMM，請參考本機偵錯日誌）。"
        );
      }

      this.serviceUuid = chosen.uuid;
      this.writeChar = chosen.writeChar;
      this.notifyChar = chosen.notifyChar;
      this.authPolicy = "command_auth";
      this._log(
        `使用服務 ${chosen.uuid} write=${chosen.writeChar.uuid.slice(4, 8)} notify=${chosen.notifyChar.uuid.slice(4, 8)}`
      );

      this.notifyChar.addEventListener("characteristicvaluechanged", this._onNotifyBound);
      await this.notifyChar.startNotifications();

      await this._startAuth();
    } catch (err) {
      await this.disconnect(false);
      this._setPhase("failed", err.message || "BLE 連線失敗");
      throw err;
    }
  }

  _pickCharacteristics(chars) {
    const byUuid = new Map(chars.map((c) => [c.uuid.toLowerCase(), c]));
    for (const known of KNOWN_CONTROL_PAIRS) {
      const w = byUuid.get(known.write);
      const n = byUuid.get(known.notify);
      if (w && n) return { writeChar: w, notifyChar: n };
    }
    const writeChar = chars.find((c) => c.properties?.writeWithoutResponse || c.properties?.write);
    const notifyChar = chars.find((c) => c.properties?.notify || c.properties?.indicate);
    if (writeChar && notifyChar) return { writeChar, notifyChar };
    return null;
  }

  _writeRaw(data) {
    const bytes = data instanceof Uint8Array ? data : new Uint8Array(data);
    const task = this._writeQueue.then(async () => {
      if (!this.writeChar) throw new Error("BLE 寫入特徵值尚未就緒");
      const canNoResp = Boolean(this.writeChar.properties?.writeWithoutResponse);
      const writeChunk = async (chunk) => {
        if (canNoResp && typeof this.writeChar.writeValueWithoutResponse === "function") {
          await this.writeChar.writeValueWithoutResponse(chunk);
        } else if (typeof this.writeChar.writeValueWithResponse === "function") {
          await this.writeChar.writeValueWithResponse(chunk);
        } else {
          await this.writeChar.writeValue(chunk);
        }
      };
      try {
        await writeChunk(bytes);
      } catch (err) {
        if (bytes.length > 20) {
          this._log(`單筆寫入 ${bytes.length}B 失敗，改以 20B 分段重試`);
          for (let i = 0; i < bytes.length; i += 20) {
            await writeChunk(bytes.slice(i, i + 20));
          }
        } else {
          throw err;
        }
      }
    });
    this._writeQueue = task.catch(() => {});
    return task;
  }

  async _startAuth() {
    this._setPhase("authenticating", "正在透過 BLE 與耳機進行雙向安全驗證…");
    this._log("Auth policy=command_auth state=authenticating");

    const send = (frame) => this._writeRaw(frame).catch((e) => this._log(`write 失敗: ${e.message}`));
    const trace = (line) => this._log(line);

    this._auth = new CommandAuthSession(send, { trace });
    await this._auth.start();

    this._authTimer = setInterval(async () => {
      if (!this._auth || this._auth.authenticated) {
        clearInterval(this._authTimer);
        this._authTimer = null;
        return;
      }
      if (this._ticking) return;
      this._ticking = true;
      try {
        await this._auth.tick();
      } catch (err) {
        await this._fail(`BLE 驗證失敗（${this.serviceUuid}）：${err.message}`);
      } finally {
        this._ticking = false;
      }
    }, 150);
  }

  async _handleNotification(event) {
    const dv = event?.target?.value;
    if (!dv || dv.byteLength === 0) return;
    const chunk = new Uint8Array(dv.buffer.slice(dv.byteOffset, dv.byteOffset + dv.byteLength));

    if (this.phase === "authenticating" && this._auth) {
      this._log(`Auth RX len=${chunk.length}`);
      try {
        const trailing = await this._auth.feed(chunk);
        if (this._auth.authenticated) {
          clearInterval(this._authTimer);
          this._authTimer = null;
          this.authenticated = true;
          this._setPhase("ready", "已透過 BLE 連線並完成驗證");
          this._log(`Session BLE ${this.serviceUuid} ready=true authenticated=true`);
          this.cb.onAuthenticated?.({
            serviceUuid: this.serviceUuid,
            authPolicy: this.authPolicy,
          });
          for (const frame of trailing) this._dispatchNormal(frame);
        }
      } catch (err) {
        await this._fail(`BLE 驗證失敗（${this.serviceUuid}）：${err.message}`);
      }
      return;
    }

    if (this.phase === "ready" && this.authenticated) {
      this._dispatchNormal(chunk);
    }
  }

  _dispatchNormal(chunk) {
    const packets = this._streamParser.feed(chunk);
    if (!packets.length) return;
    const sessionGen = this.configTransport.generation;

    for (const pkt of packets) {
      if (pkt.opcode === 0x02 && !pkt.isCommand && isSupportedTarget(pkt.flags)) {
        if (pkt.payload.length >= 2 && pkt.payload[0] === 0) {
          const identity = parseIdentityFields(pkt.payload.slice(2));
          if (identity) this.cb.onIdentity?.(identity);
        }
      }
    }

    this.configTransport.feedPackets(packets);

    const batteries = this._batteryParser.feedPackets(packets);
    if (batteries.length) {
      this.cb.onBattery?.(batteries[batteries.length - 1]);
    }

    for (const pkt of packets) {
      if (pkt.opcode === 0x50 || pkt.opcode === 0x51) {
        if (this._auth instanceof CommandAuthSession && this._auth.authenticated) {
          this._auth.feed(encodePacket(pkt)).catch(() => {});
        }
        continue;
      }
      if (!isSupportedTarget(pkt.flags)) continue;

      if (pkt.opcode === 0xf4) {
        const offset = pkt.isCommand ? 1 : 2;
        if (pkt.payload.length < offset) continue;
        if (offset === 2 && pkt.payload[0] !== 0) continue;
        try {
          const records = parseConfigRecords(pkt.payload.slice(offset));
          this.configTransport.notify(sessionGen, records);

          if (records.has(CONFIG_NOISE)) {
            const st = parseNoiseState(encodeConfigRecord(CONFIG_NOISE, records.get(CONFIG_NOISE)));
            this.cb.onNoiseState?.(st);
          }
          if (records.has(CONFIG_WEAR)) {
            const w = records.get(CONFIG_WEAR);
            if (w.length === 1) this.cb.onNoiseAux?.({ wear: w[0] });
          }
          if (records.has(CONFIG_ADAPTIVE)) {
            const a = records.get(CONFIG_ADAPTIVE);
            if (a.length === 1 && a[0] <= 1) this.cb.onNoiseAux?.({ adaptive: a[0] === 1 });
          }
          if (records.has(2) || records.has(80)) {
            const cfg = records.has(2) ? 2 : 80;
            const g = parseGestureRecords(encodeConfigRecord(cfg, records.get(cfg)), true);
            this.cb.onGestures?.(g);
          }
        } catch {
          continue;
        }
      } else if (pkt.opcode !== 0x0e) {
        continue;
      }

      if (pkt.isCommand && pkt.requestsAck && pkt.payload.length > 0) {
        this._writeRaw(buildNotificationAck(pkt.opcode, pkt.payload[0])).catch(() => {});
      }
    }
  }

  _handleGattDisconnect() {
    if (this.phase === "disconnected" || this.phase === "failed") return;
    this._log("BLE GATT 已中斷連線");
    this.disconnect(true);
  }

  async _fail(reason) {
    this._log(reason);
    await this.disconnect(false);
    this._setPhase("failed", reason);
    this.cb.onDisconnected?.(reason);
  }

  async disconnect(notify = true) {
    if (this._authTimer) {
      clearInterval(this._authTimer);
      this._authTimer = null;
    }
    this._ticking = false;
    this._auth?.abort();
    this._auth = null;
    this.authenticated = false;
    this.configTransport.reset("已中斷連線");

    if (this.notifyChar) {
      try {
        this.notifyChar.removeEventListener("characteristicvaluechanged", this._onNotifyBound);
        await this.notifyChar.stopNotifications();
      } catch {}
    }
    this.notifyChar = null;
    this.writeChar = null;

    if (this.device) {
      try {
        this.device.removeEventListener("gattserverdisconnected", this._onDisconnectedBound);
        if (this.device.gatt?.connected) this.device.gatt.disconnect();
      } catch {}
    }
    this.device = null;
    this.server = null;
    this.serviceUuid = null;
    this._streamParser.reset();
    this._batteryParser.reset();

    if (notify) {
      this._setPhase("disconnected", "已中斷連線");
      this.cb.onDisconnected?.(null);
    }
  }

  // MARK: - High-level Commands (shared contract with WebSerialBudsTransport)

  async requestBatteryAndIdentity() {
    if (this.phase !== "ready") return;
    this._identityCounter = (this._identityCounter + 1) & 0xff;
    if (this._identityCounter === 0x90) this._identityCounter = 0x91;
    await this._writeRaw(buildIdentityRequest(this._identityCounter));
  }

  async readNoise(noiseCaps) {
    const gen = this.configTransport.generation;
    const raw = await this.configTransport.exchange(
      0xf3,
      (c) => buildNoiseRead(c, CONFIG_NOISE),
      2500,
      gen,
      CONFIG_NOISE,
      "noise"
    );
    const state = parseNoiseState(raw);
    try {
      const wearRaw = await this.configTransport.exchange(
        0xf3,
        (c) => buildNoiseRead(c, CONFIG_WEAR),
        600,
        gen,
        CONFIG_WEAR,
        "noise"
      );
      const w = parseConfigRecords(wearRaw).get(CONFIG_WEAR);
      if (w && w.length === 1) state.wear = w[0];
    } catch {}

    if (noiseCaps?.adaptiveTransport === "switch") {
      try {
        const adapRaw = await this.configTransport.exchange(
          0xf3,
          (c) => buildNoiseRead(c, CONFIG_ADAPTIVE),
          600,
          gen,
          CONFIG_ADAPTIVE,
          "noise"
        );
        state.adaptive = parseAdaptiveState(adapRaw);
      } catch {}
    }
    return state;
  }

  async setNoise(mode, level = null) {
    const gen = this.configTransport.generation;
    const rev = this.configTransport.revision;
    if (level !== null) {
      await this.configTransport.exchange(
        0xf2,
        (c) => buildNoiseLevel(c, mode, level),
        2000,
        gen,
        null,
        "noise"
      );
    } else {
      await this.configTransport.exchange(
        0x08,
        (c) => buildNoiseMode(c, mode),
        2000,
        gen,
        null,
        "noise"
      );
    }
    return this.configTransport.confirm({
      configId: CONFIG_NOISE,
      parser: (d) => parseNoiseState(d),
      read: async (ms) => {
        const raw = await this.configTransport.exchange(
          0xf3,
          (c) => buildNoiseRead(c, CONFIG_NOISE),
          ms,
          gen,
          CONFIG_NOISE,
          "noise"
        );
        return parseNoiseState(raw);
      },
      matches: (st) => st.mode === mode && (level === null || st.level === level),
      timeoutMs: 2500,
      session: gen,
      initialRevision: rev,
      namespace: "noise",
    });
  }

  async setAdaptiveNoise(enabled) {
    const gen = this.configTransport.generation;
    const rev = this.configTransport.revision;
    await this.configTransport.exchange(
      0xf2,
      (c) => buildAdaptiveWrite(c, enabled),
      2000,
      gen,
      CONFIG_ADAPTIVE,
      "noise"
    );
    return this.configTransport.confirm({
      configId: CONFIG_ADAPTIVE,
      parser: (d) => parseAdaptiveState(d),
      read: async (ms) => {
        const raw = await this.configTransport.exchange(
          0xf3,
          (c) => buildNoiseRead(c, CONFIG_ADAPTIVE),
          ms,
          gen,
          CONFIG_ADAPTIVE,
          "noise"
        );
        return parseAdaptiveState(raw);
      },
      matches: (val) => val === enabled,
      timeoutMs: 2500,
      session: gen,
      initialRevision: rev,
      namespace: "noise",
    });
  }

  async readGestures(gestureKeys) {
    const gen = this.configTransport.generation;
    const configs = [...new Set(gestureKeys.map((g) => gestureConfigId(g)))].sort((a, b) => a - b);
    const merged = new Map();
    for (const cfg of configs) {
      const raw = await this.configTransport.exchange(
        0xf3,
        (c) => buildGestureRead(c, cfg),
        2500,
        gen,
        cfg,
        "gesture"
      );
      const parsed = parseGestureRecords(raw, true);
      for (const [k, v] of parsed.entries()) merged.set(k, v);
    }
    return merged;
  }

  async setGesture(gesture, side, action) {
    const gen = this.configTransport.generation;
    const cfg = gestureConfigId(gesture);
    const rev = this.configTransport.revision;
    await this.configTransport.exchange(
      0xf2,
      (c) => buildGestureAssignment(c, gesture, side, action),
      2500,
      gen,
      cfg,
      "gesture"
    );
    return this.configTransport.confirm({
      configId: cfg,
      parser: (d) => parseGestureRecords(d, true),
      read: async (ms) => {
        const raw = await this.configTransport.exchange(
          0xf3,
          (c) => buildGestureRead(c, cfg),
          ms,
          gen,
          cfg,
          "gesture"
        );
        return parseGestureRecords(raw, true);
      },
      matches: (map) => {
        const pair = map.get(gesture);
        if (!pair) return false;
        if (side === "left") return pair.left === action;
        if (side === "right") return pair.right === action;
        return pair.left === action;
      },
      timeoutMs: 2500,
      session: gen,
      initialRevision: rev,
      namespace: "gesture",
    });
  }
}
