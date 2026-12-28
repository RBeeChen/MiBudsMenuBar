/**
 * Mutual raw SPP authentication for XiaoAI and standard SPP services.
 * Wire messages: 00 + challenge[16], 01 + answer[16], 02 + ASCII "pass".
 */

import { challengeResponse, constantTimeEqual, randomBytes } from "./safer-plus.js";

const AUTH_PASS = new Uint8Array([0x02, 0x70, 0x61, 0x73, 0x73]);

function rawResponse(msg) {
  if (msg.length !== 17 || msg[0] !== 0x00) {
    throw new Error("Raw 驗證挑戰格式無效");
  }
  return new Uint8Array([0x01, ...challengeResponse(msg.slice(1))]);
}

export class RawAuthSession {
  constructor(send, { timeoutMs = 9500, trace = null } = {}) {
    this._send = send;
    this._timeoutMs = timeoutMs;
    this._trace = trace;
    this.reset();
  }

  get authenticated() {
    return this.state === "authenticated";
  }

  reset() {
    this.state = "idle";
    this.error = "";
    this._buffer = [];
    this._challenge = null;
    this._expected = null;
    this._ownAnswer = null;
    this._peerChallenge = null;
    this._peerAnswer = null;
    this._deadline = null;
    this._nextSend = null;
    this._attempts = 0;
    this._replays = 0;
  }

  abort(reason = "驗證已取消") {
    this.reset();
    this.state = "failed";
    this.error = reason;
  }

  _fail(reason) {
    this._trace?.(`raw_auth failed: ${reason}`);
    this.abort(reason);
    throw new Error(reason);
  }

  async start() {
    if (this.state !== "idle") throw new Error("Raw 驗證工作階段已啟動");
    const challenge = randomBytes(16);
    this._challenge = new Uint8Array([0x00, ...challenge]);
    this._expected = rawResponse(this._challenge);
    const now = performance.now();
    this._deadline = now + this._timeoutMs;
    this._nextSend = now + 500;
    this.state = "waiting_answer";
    this._trace?.("raw_auth started");
  }

  async tick() {
    if (["idle", "failed", "authenticated"].includes(this.state)) return;
    const now = performance.now();
    if (this._deadline !== null && now >= this._deadline) {
      this._fail("Raw 驗證工作階段逾時");
    }
    if (this.state === "waiting_answer" && this._attempts < 3 && now >= this._nextSend) {
      this._attempts += 1;
      this._nextSend = now + 3000;
      this._trace?.(`raw_auth tx challenge #${this._attempts}`);
      await this._send(this._challenge);
    }
  }

  async feed(data) {
    await this.tick();
    if (this.state === "authenticated") return data.length ? [data] : [];
    if (this.state === "idle" || this.state === "failed") {
      throw new Error("Raw 驗證工作階段未啟用");
    }
    for (let i = 0; i < data.length; i++) this._buffer.push(data[i]);

    while (this._buffer.length > 0) {
      const kind = this._buffer[0];
      const cached =
        kind === 1 && this._ownAnswer
          ? [this._ownAnswer, AUTH_PASS]
          : kind === 0 && this._peerChallenge
          ? [this._peerChallenge, this._peerAnswer]
          : null;

      if (cached) {
        if (this._buffer.length < 17) break;
        const chunk = new Uint8Array(this._buffer.slice(0, 17));
        if (!constantTimeEqual(chunk, cached[0])) this._fail("Raw 驗證重試資料不符");
        this._buffer.splice(0, 17);
        if (this._replays < 3) {
          this._replays += 1;
          await this._send(cached[1]);
        }
        continue;
      }

      const expectedType =
        this.state === "waiting_answer" ? 1 : this.state === "waiting_challenge" ? 0 : 2;
      if (kind !== expectedType) this._fail("收到未預期的 Raw 驗證訊息或階段錯誤");

      const size = expectedType === 2 ? 5 : 17;
      if (expectedType === 2) {
        const prefixLen = Math.min(size, this._buffer.length);
        for (let i = 0; i < prefixLen; i++) {
          if (this._buffer[i] !== AUTH_PASS[i]) {
            this._fail("耳機拒絕了 Raw 驗證或回傳無效結果");
          }
        }
      }
      if (this._buffer.length < size) break;

      const msg = new Uint8Array(this._buffer.splice(0, size));
      if (this.state === "waiting_answer") {
        if (!constantTimeEqual(msg, this._expected)) this._fail("Raw 驗證回答不符");
        this._ownAnswer = msg;
        this._challenge = null;
        this._expected = null;
        this._nextSend = null;
        this.state = "waiting_challenge";
        await this._send(AUTH_PASS);
      } else if (this.state === "waiting_challenge") {
        const answer = rawResponse(msg);
        this._peerChallenge = msg;
        this._peerAnswer = answer;
        this.state = "waiting_result";
        await this._send(answer);
      } else {
        this.state = "authenticated";
        this._deadline = null;
        this._nextSend = null;
        const tail = new Uint8Array(this._buffer);
        this._buffer = [];
        this._trace?.("raw_auth authenticated");
        return tail.length ? [tail] : [];
      }
    }
    return [];
  }
}
