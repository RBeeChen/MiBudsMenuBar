/**
 * Mutual RCSP 0x50/0x51 command authentication for the MIUI FD2D service.
 */

import { RcspStreamParser, encodePacket, isSupportedTarget } from "./rcsp.js";
import { challengeResponse, constantTimeEqual, randomBytes } from "./safer-plus.js";

function decodeAuth(packet) {
  if (packet.opcode !== 0x50 && packet.opcode !== 0x51) return null;
  if (!isSupportedTarget(packet.flags)) return null;
  const isRequest = packet.isCommand;
  const minLen = isRequest ? 1 : 2;
  if (packet.payload.length < minLen) throw new Error("驗證封包長度過短");
  return {
    isRequest,
    opcode: packet.opcode,
    status: isRequest ? 0 : packet.payload[0],
    sequence: isRequest ? packet.payload[0] : packet.payload[1],
    data: packet.payload.slice(minLen),
  };
}

function encodeAuth(opcode, sequence, data, isRequest = true, status = 0) {
  const flags = isRequest ? 0xc4 : 0x04;
  const body = isRequest
    ? new Uint8Array([sequence & 0xff, ...data])
    : new Uint8Array([status & 0xff, sequence & 0xff, ...data]);
  return encodePacket({ flags, opcode, payload: body });
}

export class CommandAuthSession {
  constructor(send, { timeoutMs = 25000, trace = null } = {}) {
    this._send = send;
    this._timeoutMs = timeoutMs;
    this._trace = trace;
    this._parser = new RcspStreamParser();
    this.reset();
  }

  get authenticated() {
    return this.state === "authenticated";
  }

  reset() {
    this.state = "idle";
    this.error = "";
    this._counter = 0;
    this._pending = new Map();
    this._replies = new Map();
    this._expected = null;
    this._deadline = null;
    this._parser.reset();
  }

  abort(reason = "驗證已取消") {
    this.reset();
    this.state = "failed";
    this.error = reason;
  }

  _fail(reason) {
    this._trace?.(`command_auth failed: ${reason}`);
    this.abort(reason);
    throw new Error(reason);
  }

  _nextSeq() {
    const s = this._counter;
    this._counter = (s + 1) & 0xff;
    return s;
  }

  async _request(opcode, payload, retryMs) {
    const seq = this._nextSeq();
    const frame = encodeAuth(opcode, seq, payload, true);
    this._pending.set(`${opcode}:${seq}`, {
      frame,
      opcode,
      seq,
      retryMs,
      nextAt: performance.now() + retryMs,
      retries: 0,
    });
    this._trace?.(`command_auth tx req 0x${opcode.toString(16).toUpperCase()} seq=${seq}`);
    await this._send(frame);
  }

  async start() {
    if (this.state !== "idle") throw new Error("驗證工作階段已啟動");
    const challenge = randomBytes(16);
    this._expected = challengeResponse(challenge);
    this._deadline = performance.now() + this._timeoutMs;
    this.state = "waiting_answer";
    await this._request(0x50, new Uint8Array([0x01, ...challenge]), 2000);
  }

  async tick() {
    if (["idle", "failed", "authenticated"].includes(this.state)) return;
    const now = performance.now();
    if (this._deadline !== null && now >= this._deadline) {
      this._fail("驗證工作階段逾時");
    }
    for (const entry of this._pending.values()) {
      if (now >= entry.nextAt) {
        if (entry.retries >= 3) this._fail("驗證回應逾時");
        entry.retries += 1;
        entry.nextAt = now + entry.retryMs;
        this._trace?.(`command_auth retry 0x${entry.opcode.toString(16).toUpperCase()} seq=${entry.seq} #${entry.retries}`);
        await this._send(entry.frame);
      }
    }
  }

  async feed(data) {
    await this.tick();
    const normal = [];
    const packets = this._parser.feed(data);

    for (const packet of packets) {
      const frame = decodeAuth(packet);
      if (frame && frame.isRequest) {
        const key = `${frame.opcode}:${frame.sequence}`;
        const cached = this._replies.get(key);
        if (cached) {
          if (!constantTimeEqual(frame.data, cached.reqData)) {
            this._fail("驗證請求重複使用序號但資料不同");
          }
          if (cached.count < 3) {
            cached.count += 1;
            await this._send(cached.reply);
          }
          continue;
        }
      }

      if (this.state === "authenticated") {
        if (packet.opcode !== 0x50 && packet.opcode !== 0x51) {
          normal.push(encodePacket(packet));
        }
        continue;
      }

      if (this.state === "idle" || this.state === "failed") {
        throw new Error("驗證工作階段未啟用");
      }
      if (!frame) continue;

      if (!frame.isRequest) {
        const key = `${frame.opcode}:${frame.sequence}`;
        if (!this._pending.has(key)) continue;
        if (frame.status !== 0) this._fail("耳機回傳驗證錯誤狀態");
        this._pending.delete(key);

        if (frame.opcode === 0x51) {
          if (frame.data.length !== 1 || frame.data[0] !== 1) {
            this._fail("無效的驗證結果確認");
          }
          continue;
        }
        if (this.state !== "waiting_answer") this._fail("未預期的驗證回應階段");
        if (frame.data.length !== 17 || frame.data[0] !== 1) {
          this._fail("驗證回答長度或版本無效");
        }
        if (!constantTimeEqual(frame.data.slice(1), this._expected)) {
          await this._send(encodeAuth(0x51, this._nextSeq(), new Uint8Array([0x01, 0x01]), true));
          this._fail("耳機驗證回答不符");
        }
        this._expected = null;
        this.state = "waiting_challenge";
        await this._request(0x51, new Uint8Array([0x01, 0x00]), 12000);
      } else if (frame.opcode === 0x50) {
        if (this.state !== "waiting_challenge") this._fail("耳機挑戰封包順序錯誤");
        if (frame.data.length !== 17 || frame.data[0] !== 1) {
          this._fail("耳機挑戰長度或版本無效");
        }
        const answer = challengeResponse(frame.data.slice(1));
        this.state = "waiting_result";
        const reply = encodeAuth(0x50, frame.sequence, new Uint8Array([0x01, ...answer]), false);
        this._replies.set(`80:${frame.sequence}`, { reqData: frame.data, reply, count: 0 });
        await this._send(reply);
      } else {
        if (this.state !== "waiting_result" || frame.data.length !== 2 || frame.data[0] !== 1) {
          this._fail("耳機驗證結果格式或階段無效");
        }
        const reply = encodeAuth(0x51, frame.sequence, new Uint8Array([0x01]), false);
        this._replies.set(`81:${frame.sequence}`, { reqData: frame.data, reply, count: 0 });
        await this._send(reply);
        if (frame.data[1] !== 0) this._fail("耳機拒絕了驗證");
        this.state = "authenticated";
        this._pending.clear();
        this._expected = null;
        this._trace?.("command_auth authenticated");
      }
    }

    if (this.state === "authenticated") {
      const tail = this._parser.takeBuffer();
      if (tail.length) normal.push(tail);
    }
    return normal;
  }
}
