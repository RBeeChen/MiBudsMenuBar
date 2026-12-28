/**
 * Serialized async RCSP CommonConfig transport with confirmation & FF/0034 extended records.
 */

import { isSupportedTarget } from "./rcsp.js";

export function parseConfigRecords(data) {
  const records = new Map();
  let pos = 0;
  while (pos < data.length) {
    const length = data[pos];
    if (pos + 3 > data.length) {
      throw new Error("設定資料不完整");
    }
    const configId = (data[pos + 1] << 8) | data[pos + 2];
    let end;
    if (length === 0xff) {
      if (configId !== 0x0034 || pos + 5 > data.length) {
        throw new Error("無效的延伸設定欄位長度");
      }
      end = pos + 5 + ((data[pos + 3] << 8) | data[pos + 4]);
    } else {
      end = pos + 1 + length;
    }
    if (length < 2 || end > data.length || records.has(configId)) {
      throw new Error("設定記錄長度無效或重複");
    }
    records.set(configId, data.slice(pos + 3, end));
    pos = end;
  }
  return records;
}

export function encodeConfigRecord(configId, value) {
  const out = new Uint8Array(3 + value.length);
  out[0] = (value.length + 2) & 0xff;
  out[1] = (configId >> 8) & 0xff;
  out[2] = configId & 0xff;
  out.set(value, 3);
  return out;
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

export class RcspConfigTransport {
  constructor() {
    this._counter = 0xa0;
    this._generation = 0;
    this._revision = 0;
    this._values = new Map();
    this._pending = null;
    this._queue = Promise.resolve();
    this._waiters = new Set();
    this.isConnected = () => false;
    this.sendFrame = async () => {};
  }

  get generation() {
    return this._generation;
  }

  get revision() {
    return this._revision;
  }

  _wakeAll() {
    for (const resolve of this._waiters) resolve();
    this._waiters.clear();
  }

  _waitChange(ms) {
    return new Promise((resolve) => {
      const done = () => {
        clearTimeout(timer);
        this._waiters.delete(done);
        resolve();
      };
      const timer = setTimeout(done, Math.max(0, ms));
      this._waiters.add(done);
    });
  }

  reset(reason = "已中斷連線") {
    this._generation += 1;
    this._revision += 1;
    this._values.clear();
    if (this._pending) {
      const p = this._pending;
      this._pending = null;
      p.reject(new Error(reason));
    }
    this._wakeAll();
  }

  notify(session, records) {
    if (session !== this._generation) return;
    this._revision += 1;
    for (const [cfg, val] of records.entries()) {
      this._values.set(cfg, { revision: this._revision, value: val });
    }
    this._wakeAll();
  }

  feedPackets(packets) {
    let matched = false;
    for (const packet of packets) {
      const p = this._pending;
      if (
        !p ||
        packet.isCommand ||
        !isSupportedTarget(packet.flags) ||
        packet.opcode !== p.opcode ||
        packet.payload.length < 2
      ) {
        continue;
      }
      const status = packet.payload[0];
      const counter = packet.payload[1];
      if (counter !== p.counter) continue;

      const body = packet.payload.slice(2);
      if (status === 0 && p.opcode === 0xf3 && p.configId !== null) {
        if (!body.length) continue;
        try {
          const parsed = parseConfigRecords(body);
          if (!parsed.has(p.configId)) continue;
        } catch (err) {
          this._pending = null;
          p.reject(err);
          matched = true;
          continue;
        }
      }
      matched = true;
      this._pending = null;
      if (status !== 0) {
        p.reject(new Error(`[${p.namespace}] 裝置拒絕指令（狀態 0x${status.toString(16).toUpperCase().padStart(2, "0")}）`));
      } else {
        p.resolve(body);
      }
    }
    return matched;
  }

  withTransaction(fn) {
    const run = this._queue.then(fn, fn);
    this._queue = run.catch(() => {});
    return run;
  }

  async _exchangeRaw(opcode, builder, timeoutMs, session, configId, namespace) {
    if (session !== this._generation || !this.isConnected()) {
      throw new Error(`[${namespace}] 耳機尚未連線或工作階段已變更`);
    }
    const seq = this._counter;
    this._counter = (this._counter + 1) & 0xff;
    if (this._counter === 0x90) this._counter = 0x91;

    const frame = builder(seq);
    const resultPromise = new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        if (this._pending && this._pending.counter === seq && this._pending.opcode === opcode) {
          this._pending = null;
        }
        reject(new Error(`[${namespace}] 裝置回應逾時`));
      }, timeoutMs);

      this._pending = {
        opcode,
        counter: seq,
        configId,
        namespace,
        resolve: (data) => {
          clearTimeout(timer);
          resolve(data);
        },
        reject: (err) => {
          clearTimeout(timer);
          reject(err);
        },
      };
    });

    await this.sendFrame(frame);
    const data = await resultPromise;
    if (session !== this._generation) {
      throw new Error(`[${namespace}] 請求期間連線已變更`);
    }
    return data;
  }

  exchange(opcode, builder, timeoutMs, session, configId, namespace = "config") {
    return this.withTransaction(() =>
      this._exchangeRaw(opcode, builder, timeoutMs, session, configId, namespace)
    );
  }

  async confirm({ configId, parser, read, matches, timeoutMs, session, initialRevision, namespace }) {
    const deadline = performance.now() + timeoutMs;
    let lastRev = initialRevision;
    let actual = null;

    while (true) {
      if (session !== this._generation || !this.isConnected()) {
        throw new Error(`[${namespace}] 請求期間連線已變更`);
      }
      const cached = this._values.get(configId);
      if (cached && cached.revision > lastRev) {
        actual = parser(encodeConfigRecord(configId, cached.value));
        if (matches(actual)) return { confirmed: true, actual };
      }
      lastRev = this._revision;
      const remaining = deadline - performance.now();
      if (remaining <= 0) return { confirmed: false, actual };

      try {
        actual = await read(Math.min(450, remaining));
        if (session !== this._generation) {
          throw new Error(`[${namespace}] 請求期間連線已變更`);
        }
        if (performance.now() <= deadline && matches(actual)) {
          return { confirmed: true, actual };
        }
      } catch (err) {
        if (!String(err.message).includes("逾時")) throw err;
      }

      if (session === this._generation && this._revision === lastRev) {
        const waitMs = Math.min(200, Math.max(0, deadline - performance.now()));
        if (waitMs > 0) await this._waitChange(waitMs);
        else await sleep(10);
      }
    }
  }
}
