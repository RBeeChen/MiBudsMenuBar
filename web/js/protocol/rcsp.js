/**
 * Length-framed RCSP packet codec, stream reassembler, and TLV identity parser.
 */

export const RCSP_HEADER = [0xfe, 0xdc, 0xba];
export const RCSP_TERMINATOR = 0xef;
const SUPPORTED_ROLES = new Set([0, 4, 7]);

export function isSupportedTarget(flags) {
  return SUPPORTED_ROLES.has(flags & 0x07);
}

export function buildIdentityRequest(counter) {
  return new Uint8Array([0xfe, 0xdc, 0xba, 0xc4, 0x02, 0x00, 0x05, counter & 0xff, 0xff, 0xff, 0xff, 0xff, 0xef]);
}

export function buildCommandFrame(opcode, counter, payload) {
  const bodyLen = 1 + payload.length;
  const frame = new Uint8Array(8 + bodyLen);
  frame[0] = 0xfe;
  frame[1] = 0xdc;
  frame[2] = 0xba;
  frame[3] = 0xc4;
  frame[4] = opcode & 0xff;
  frame[5] = (bodyLen >> 8) & 0xff;
  frame[6] = bodyLen & 0xff;
  frame[7] = counter & 0xff;
  frame.set(payload, 8);
  frame[frame.length - 1] = RCSP_TERMINATOR;
  return frame;
}

export function buildNotificationAck(opcode, sequence) {
  return new Uint8Array([0xfe, 0xdc, 0xba, 0x04, opcode & 0xff, 0x00, 0x02, 0x00, sequence & 0xff, 0xef]);
}

export function encodePacket(packet) {
  const len = packet.payload.length;
  const out = new Uint8Array(8 + len);
  out[0] = 0xfe;
  out[1] = 0xdc;
  out[2] = 0xba;
  out[3] = packet.flags & 0xff;
  out[4] = packet.opcode & 0xff;
  out[5] = (len >> 8) & 0xff;
  out[6] = len & 0xff;
  out.set(packet.payload, 7);
  out[out.length - 1] = RCSP_TERMINATOR;
  return out;
}

export function decodeVersion(bytes) {
  if (!bytes || bytes.length < 2) return null;
  const b0 = bytes[0];
  const b1 = bytes[1];
  return `${b0 >> 4}.${b0 & 0x0f}.${b1 >> 4}.${b1 & 0x0f}`;
}

export function parseInfoFields(data) {
  const fields = new Map();
  let pos = 0;
  while (pos < data.length) {
    const length = data[pos];
    const end = pos + 1 + length;
    if (length < 1 || end > data.length) {
      throw new Error("裝置屬性長度無效");
    }
    const kind = data[pos + 1];
    if (fields.has(kind)) {
      throw new Error("裝置屬性重複");
    }
    fields.set(kind, data.slice(pos + 2, end));
    pos = end;
  }
  return fields;
}

export function parseIdentityFields(data) {
  let pos = 0;
  let vid = null;
  let pid = null;
  let firmwareVersion = null;
  while (pos < data.length) {
    const length = data[pos];
    const end = pos + 1 + length;
    if (length < 1 || end > data.length) return null;
    const kind = data[pos + 1];
    const value = data.slice(pos + 2, end);
    if (kind === 0x01 && value.length >= 2 && firmwareVersion === null) {
      firmwareVersion = decodeVersion(value.slice(0, 2));
    } else if (kind === 0x03) {
      if (value.length !== 4 || vid !== null) return null;
      vid = (value[0] << 8) | value[1];
      pid = (value[2] << 8) | value[3];
    }
    pos = end;
  }
  if (vid === null || pid === null) return null;
  return {
    vid,
    pid,
    vidHex: vid.toString(16).toUpperCase().padStart(4, "0"),
    pidHex: pid.toString(16).toUpperCase().padStart(4, "0"),
    firmwareVersion,
  };
}

export function bytesToHex(bytes) {
  return Array.from(bytes, (b) => b.toString(16).toUpperCase().padStart(2, "0")).join(" ");
}

export class RcspStreamParser {
  constructor(clock = () => performance.now()) {
    this._buffer = [];
    this._incompleteSince = null;
    this._clock = clock;
  }

  reset() {
    this._buffer = [];
    this._incompleteSince = null;
  }

  takeBuffer() {
    const out = new Uint8Array(this._buffer);
    this.reset();
    return out;
  }

  _findHeader(from = 0) {
    const buf = this._buffer;
    for (let i = from; i <= buf.length - 3; i++) {
      if (buf[i] === 0xfe && buf[i + 1] === 0xdc && buf[i + 2] === 0xba) {
        return i;
      }
    }
    return -1;
  }

  feed(data) {
    if (data && data.length) {
      for (let i = 0; i < data.length; i++) this._buffer.push(data[i]);
    }
    const packets = [];
    while (this._buffer.length > 0) {
      const start = this._findHeader(0);
      if (start < 0) {
        if (this._buffer.length > 2) {
          this._buffer = this._buffer.slice(-2);
        }
        break;
      }
      if (start > 0) this._buffer.splice(0, start);
      if (this._buffer.length < 7) break;

      const payloadLength = (this._buffer[5] << 8) | this._buffer[6];
      const frameLength = 8 + payloadLength;
      if (this._buffer.length < frameLength) {
        const now = this._clock();
        if (this._incompleteSince === null) this._incompleteSince = now;
        if (now - this._incompleteSince >= 5000) {
          let recovered = false;
          let search = 3;
          while (search <= this._buffer.length - 7) {
            const cand = this._findHeader(search);
            if (cand < 0 || cand + 7 > this._buffer.length) break;
            const end = cand + 8 + ((this._buffer[cand + 5] << 8) | this._buffer[cand + 6]);
            if (end <= this._buffer.length && this._buffer[end - 1] === RCSP_TERMINATOR) {
              this._buffer.splice(0, cand);
              this._incompleteSince = null;
              recovered = true;
              break;
            }
            search = cand + 3;
          }
          if (recovered) continue;
        }
        break;
      }

      this._incompleteSince = null;
      if (this._buffer[frameLength - 1] !== RCSP_TERMINATOR) {
        this._buffer.shift();
        continue;
      }

      packets.push({
        flags: this._buffer[3],
        opcode: this._buffer[4],
        payload: new Uint8Array(this._buffer.slice(7, frameLength - 1)),
        isCommand: Boolean(this._buffer[3] & 0x80),
        requestsAck: Boolean(this._buffer[3] & 0x40),
      });
      this._buffer.splice(0, frameLength);
    }
    return packets;
  }
}
