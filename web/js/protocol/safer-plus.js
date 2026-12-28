/**
 * SAFER+ variant used by Xiaomi/Redmi Buds (128-bit key, 8 rounds).
 *
 * Ported from MiBudsClient (GNU GPL v3), upstream:
 * LeandroPG19/Buds commit e7e25b084114932ca962a61b35a37e5237702154
 * (originally referencing Gadgetbridge AGPL-3.0 and XiaomayEarbudsWin MIT).
 */

export const BLOCK_SIZE = 16;
const PATTERN = 0x9999;

export const SEQ = new Uint8Array([
  0x11, 0x22, 0x33, 0x33, 0x22, 0x11, 0x11, 0x22,
  0x33, 0x33, 0x22, 0x11, 0x11, 0x22, 0x33, 0x33,
]);

const COEFFICIENTS = [
  [2, 1, 1, 1, 4, 2, 1, 1, 2, 2, 4, 2, 4, 4, 16, 8],
  [2, 1, 1, 1, 4, 2, 1, 1, 1, 1, 2, 1, 2, 2, 8, 4],
  [1, 1, 4, 2, 2, 2, 4, 2, 16, 8, 4, 4, 2, 1, 1, 1],
  [1, 1, 4, 2, 1, 1, 2, 1, 8, 4, 2, 2, 2, 1, 1, 1],
  [16, 8, 2, 2, 4, 2, 4, 4, 1, 1, 4, 2, 1, 1, 2, 1],
  [8, 4, 1, 1, 2, 1, 2, 2, 1, 1, 4, 2, 1, 1, 2, 1],
  [2, 2, 4, 2, 4, 4, 16, 8, 2, 1, 1, 1, 4, 2, 1, 1],
  [1, 1, 2, 1, 2, 2, 8, 4, 2, 1, 1, 1, 4, 2, 1, 1],
  [4, 2, 4, 4, 16, 8, 2, 2, 1, 1, 2, 1, 1, 1, 4, 2],
  [2, 1, 2, 2, 8, 4, 1, 1, 1, 1, 2, 1, 1, 1, 4, 2],
  [4, 4, 16, 8, 1, 1, 2, 1, 4, 2, 1, 1, 4, 2, 2, 2],
  [2, 2, 8, 4, 1, 1, 2, 1, 4, 2, 1, 1, 2, 1, 1, 1],
  [1, 1, 2, 1, 1, 1, 4, 2, 4, 4, 16, 8, 2, 2, 4, 2],
  [1, 1, 2, 1, 1, 1, 4, 2, 2, 2, 8, 4, 1, 1, 2, 1],
  [4, 2, 1, 1, 2, 1, 1, 1, 4, 2, 2, 2, 16, 8, 4, 4],
  [4, 2, 1, 1, 2, 1, 1, 1, 2, 1, 1, 1, 8, 4, 2, 2],
];

function modPow(base, exp, mod) {
  let result = 1;
  let b = base % mod;
  let e = exp;
  while (e > 0) {
    if (e & 1) result = (result * b) % mod;
    b = (b * b) % mod;
    e >>= 1;
  }
  return result;
}

const EXP = new Uint8Array(256);
const LOG = new Uint8Array(256);
LOG[0] = 128;
for (let i = 0; i < 256; i++) {
  EXP[i] = i === 128 ? 0 : modPow(45, i, 257) & 0xff;
  if (i >= 1) {
    const val = modPow(45, i, 257);
    if (val !== 256) LOG[val] = i & 0xff;
  }
}

const BIAS = Array.from({ length: BLOCK_SIZE }, (_, i) => {
  const row = new Uint8Array(BLOCK_SIZE);
  for (let j = 0; j < BLOCK_SIZE; j++) {
    row[j] = modPow(45, modPow(45, 17 * (i + 2) + (j + 1), 257), 257) & 0xff;
  }
  return row;
});

const xorBit = (i) => Boolean(PATTERN & (1 << i));
const rotL3 = (v) => ((v << 3) | (v >> 5)) & 0xff;
const combine = (a, b, i) => (xorBit(i) ? (a ^ b) : ((a + b) & 0xff));

function keySchedule(key) {
  const first = new Uint8Array(key);
  first[15] ^= 6;
  let reg = new Uint8Array(17);
  reg.set(first, 0);
  for (let i = 0; i < BLOCK_SIZE; i++) reg[16] ^= first[i];

  const keys = [first];
  for (let ki = 1; ki <= 16; ki++) {
    const nextReg = new Uint8Array(17);
    for (let j = 0; j < 17; j++) nextReg[j] = rotL3(reg[j]);
    reg = nextReg;
    const sub = new Uint8Array(BLOCK_SIZE);
    for (let i = 0; i < BLOCK_SIZE; i++) {
      sub[i] = (reg[(ki + i) % 17] + BIAS[ki - 1][i]) & 0xff;
    }
    keys.push(sub);
  }
  return keys;
}

export function encrypt(plaintext, key) {
  if (plaintext.length !== BLOCK_SIZE || key.length !== BLOCK_SIZE) {
    throw new Error("SAFER+ works on 16-byte blocks and 16-byte keys");
  }
  const keys = keySchedule(key);
  let block = new Uint8Array(plaintext);

  for (let r = 0; r < 8; r++) {
    if (r === 2) {
      for (let i = 0; i < BLOCK_SIZE; i++) {
        block[i] = combine(block[i], plaintext[i], i);
      }
    }
    const evenKey = keys[2 * r];
    const oddKey = keys[2 * r + 1];
    for (let i = 0; i < BLOCK_SIZE; i++) {
      let v = combine(block[i], evenKey[i], i);
      v = xorBit(i) ? EXP[v] : LOG[v];
      block[i] = xorBit(i) ? ((oddKey[i] + v) & 0xff) : (oddKey[i] ^ v);
    }
    const next = new Uint8Array(BLOCK_SIZE);
    for (let i = 0; i < BLOCK_SIZE; i++) {
      const row = COEFFICIENTS[i];
      let sum = 0;
      for (let j = 0; j < BLOCK_SIZE; j++) sum += row[j] * block[j];
      next[i] = sum & 0xff;
    }
    block = next;
  }

  const finalKey = keys[16];
  for (let i = 0; i < BLOCK_SIZE; i++) {
    block[i] = xorBit(i) ? (finalKey[i] ^ block[i]) : ((finalKey[i] + block[i]) & 0xff);
  }
  return block;
}

export function challengeResponse(challenge) {
  return encrypt(SEQ, challenge);
}

export function randomBytes(length) {
  const out = new Uint8Array(length);
  crypto.getRandomValues(out);
  return out;
}

export function constantTimeEqual(a, b) {
  if (!a || !b || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}
