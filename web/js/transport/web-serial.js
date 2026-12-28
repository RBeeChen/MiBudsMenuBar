/**
 * Chromium Web Serial API transport for Bluetooth Classic RFCOMM.
 * Resolves exact 128-bit service UUIDs in APK order:
 *   1. MIUI FD2D    -> command_auth (RCSP 0x50/0x51)
 *   2. XiaoAI       -> raw_auth     (00/01/02 pass)
 *   3. Standard SPP -> raw_auth     (00/01/02 pass)
 * No channel guessing and no silent auth fallback.
 */

import { RcspStreamParser, buildIdentityRequest, buildNotificationAck, encodePacket, isSupportedTarget, parseIdentityFields } from "../protocol/rcsp.js";
import { RcspConfigTransport, encodeConfigRecord, parseConfigRecords } from "../protocol/transport.js";
import { CommandAuthSession } from "../protocol/auth-command.js";
import { RawAuthSession } from "../protocol/auth-raw.js";
import { BatteryStreamParser } from "../protocol/battery.js";
import { CONFIG_ADAPTIVE, CONFIG_NOISE, CONFIG_WEAR, buildAdaptiveWrite, buildNoiseLevel, buildNoiseMode, buildNoiseRead, parseAdaptiveState, parseNoiseState } from "../protocol/noise.js";
import { buildGestureAssignment, buildGestureRead, gestureConfigId, parseGestureRecords } from "../protocol/gestures.js";

export const SERVICE_UUIDS = {
  miui: "0000fd2d-0000-1000-8000-00805f9b34fb",
  xiaoai: "00001101-0000-1000-8000-008584d01810",
  spp: "00001101-0000-1000-8000-00805f9b34fb",
};

const UUID_AUTH_POLICY = {
  [SERVICE_UUIDS.miui]: "command_auth",
  [SERVICE_UUIDS.xiaoai]: "raw_auth",
  [SERVICE_UUIDS.spp]: "raw_auth",
};

export function detectWebSerialSupport() {
  const ua = navigator.userAgent || "";
  const hasSerial =
    typeof navigator !== "undefined" &&
    "serial" in navigator &&
    typeof navigator.serial?.requestPort === "function";
  const hasBluetooth =
    typeof navigator !== "undefined" &&
    "bluetooth" in navigator &&
    typeof navigator.bluetooth?.requestDevice === "function";
  const isSecure =
    typeof window !== "undefined" &&
    (window.isSecureContext || location.hostname === "localhost");
  return {
    supported: hasSerial && isSecure,
    hasSerial,
    hasBluetooth,
    isSecure,
    isAndroid: /Android/i.test(ua),
  };
}

export class WebSerialBudsTransport {
  constructor(callbacks = {}) {
    this.cb = callbacks;
    this.configTransport = new RcspConfigTransport();
    this.configTransport.isConnected = () => this.phase === "ready" && this.authenticated;
    this.configTransport.sendFrame = (data) => this._writeRaw(data);

    this.phase = "disconnected";
    this.authenticated = false;
    this.serviceUuid = null;
    this.authPolicy = null;
    this.port = null;
    this._reader = null;
    this._writer = null;
    this._auth = null;
    this._authTimer = null;
    this._identityCounter = 0x0b;
    this._streamParser = new RcspStreamParser();
    this._batteryParser = new BatteryStreamParser();
    this._readLoopActive = false;
  }

  _log(msg) {
    this.cb.onLog?.(`[BT] ${msg}`);
  }

  _setPhase(phase, message) {
    this.phase = phase;
    this.cb.onPhase?.(phase, message);
  }

  async connect(preferredService = "miui", authOverride = "auto") {
    const support = detectWebSerialSupport();
    this._log(
      `瀏覽器能力：serial=${support.hasSerial} bluetooth(BLE)=${support.hasBluetooth} secure=${support.isSecure}`
    );
    if (!support.supported) {
      if (!support.isSecure) {
        throw new Error("目前並非安全連線環境（HTTPS / localhost），瀏覽器禁止使用藍牙 API。");
      }
      if (support.hasBluetooth) {
        throw new Error(
          "目前瀏覽器僅支援 Web Bluetooth（BLE GATT），未提供 Web Serial（經典藍牙 RFCOMM）。Xiaomi / Redmi 耳機控制協定目前需要 RFCOMM 連線。"
        );
      }
      throw new Error(
        "目前瀏覽器未提供 Web Serial API（navigator.serial），無法直接建立經典藍牙 RFCOMM 連線。"
      );
    }

    await this.disconnect(false);
    this._streamParser.reset();
    this._batteryParser.reset();

    const orderedUuids =
      preferredService === "xiaoai"
        ? [SERVICE_UUIDS.xiaoai]
        : preferredService === "spp"
        ? [SERVICE_UUIDS.spp]
        : preferredService === "all"
        ? [SERVICE_UUIDS.miui, SERVICE_UUIDS.xiaoai, SERVICE_UUIDS.spp]
        : [SERVICE_UUIDS.miui]; // Default & "auto": strictly select MIUI FD2D first (matches APK order)

    this._setPhase("selecting", "請在瀏覽器視窗中選擇已配對的耳機…");
    this._log(`請求藍牙服務：${orderedUuids.join(", ")}`);
    let port;
    try {
      port = await navigator.serial.requestPort({
        filters: orderedUuids.map((id) => ({ bluetoothServiceClassId: id })),
        allowedBluetoothServiceClassIds: orderedUuids,
      });
    } catch (err) {
      this._setPhase("disconnected", "已取消選擇裝置");
      throw err;
    }

    const info = port.getInfo?.() ?? {};
    const uuid = typeof info.bluetoothServiceClassId === "string"
      ? info.bluetoothServiceClassId.toLowerCase()
      : null;
    this._log(`port.getInfo() = ${JSON.stringify(info)}`);

    if (!uuid || !(uuid in UUID_AUTH_POLICY)) {
      const msg = `找不到有效的藍牙控制服務 UUID（收到：${uuid ?? "無"}）。已中止連線。`;
      this._log(msg);
      this._setPhase("failed", msg);
      throw new Error(msg);
    }

    this.port = port;
    this.serviceUuid = uuid;
    this.authPolicy =
      authOverride === "command_auth" || authOverride === "raw_auth"
        ? authOverride
        : UUID_AUTH_POLICY[uuid];
    this._log(`已選定服務 UUID=${uuid} auth=${this.authPolicy}${authOverride !== "auto" ? " (手動指定)" : ""}`);

    try {
      this._setPhase("opening", "正在開啟藍牙 RFCOMM 通道…");
      await port.open({ baudRate: 115200 });
      this._writer = port.writable.getWriter();
      this._reader = port.readable.getReader();

      this._startReadLoop();
      await this._startAuth();
    } catch (err) {
      await this.disconnect(false);
      this._setPhase("failed", err.message || "無法建立藍牙連線");
      throw err;
    }
  }

  async _writeRaw(data) {
    if (!this._writer) throw new Error("藍牙寫入通道尚未就緒");
    const bytes = data instanceof Uint8Array ? data : new Uint8Array(data);
    await this._writer.write(bytes);
  }

  async _startAuth() {
    this._setPhase("authenticating", "正在與耳機進行雙向安全驗證…");
    this._log(`Auth policy=${this.authPolicy} state=authenticating`);

    const send = (frame) => this._writeRaw(frame).catch((e) => this._log(`write 失敗: ${e.message}`));
    const trace = (line) => this._log(line);

    this._auth =
      this.authPolicy === "command_auth"
        ? new CommandAuthSession(send, { trace })
        : new RawAuthSession(send, { trace });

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
        await this._fail(`耳機驗證失敗（${this.authPolicy} / ${this.serviceUuid}）：${err.message}`);
      } finally {
        this._ticking = false;
      }
    }, 150);
  }

  async _startReadLoop() {
    if (this._readLoopActive) return;
    this._readLoopActive = true;
    try {
      while (this._reader) {
        const { value, done } = await this._reader.read();
        if (done) break;
        if (!value || !value.length) continue;
        await this._handleIncoming(value);
      }
    } catch (err) {
      if (this.phase !== "disconnected" && this.phase !== "failed") {
        await this._fail(`藍牙連線中斷：${err.message}`);
      }
    } finally {
      this._readLoopActive = false;
    }
  }

  async _handleIncoming(chunk) {
    if (this.phase === "authenticating" && this._auth) {
      // Log framing length only (never auth challenge or answer bytes).
      this._log(`Auth RX len=${chunk.length} policy=${this.authPolicy}`);
      try {
        const trailing = await this._auth.feed(chunk);
        if (this._auth.authenticated) {
          clearInterval(this._authTimer);
          this._authTimer = null;
          this.authenticated = true;
          this._setPhase("ready", "已連線並完成驗證");
          this._log(`Session policy=${this.authPolicy} ready=true authenticated=true`);
          this.cb.onAuthenticated?.({
            serviceUuid: this.serviceUuid,
            authPolicy: this.authPolicy,
          });
          for (const frame of trailing) {
            this._dispatchNormal(frame);
          }
        }
      } catch (err) {
        await this._fail(`耳機驗證失敗（${this.authPolicy} / ${this.serviceUuid}）：${err.message}`);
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

    // Identity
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
            const g = parseGestureRecords(
              encodeConfigRecord(records.has(2) ? 2 : 80, records.get(records.has(2) ? 2 : 80)),
              true
            );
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

    try {
      await this._reader?.cancel();
    } catch {}
    try {
      this._reader?.releaseLock();
    } catch {}
    this._reader = null;

    try {
      this._writer?.releaseLock();
    } catch {}
    this._writer = null;

    try {
      await this.port?.close();
    } catch {}
    this.port = null;
    this.serviceUuid = null;
    this.authPolicy = null;
    this._streamParser.reset();
    this._batteryParser.reset();

    if (notify) {
      this._setPhase("disconnected", "已中斷連線");
      this.cb.onDisconnected?.(null);
    }
  }

  // MARK: - High-level Commands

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
