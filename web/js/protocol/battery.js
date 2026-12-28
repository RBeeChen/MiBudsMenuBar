/**
 * Battery telemetry decoder (0xFF = unknown, >=128 indicates charging).
 */

import { isSupportedTarget, parseInfoFields } from "./rcsp.js";

export const BATTERY_UNKNOWN = 0xff;
export const BATTERY_CHARGING_OFFSET = 128;

export function batteryState(raw) {
  if (typeof raw !== "number" || raw < 0 || raw >= BATTERY_UNKNOWN) return null;
  const isCharging = raw >= BATTERY_CHARGING_OFFSET;
  const percent = isCharging ? raw - BATTERY_CHARGING_OFFSET : raw;
  return percent <= 100 ? { percent, isCharging } : null;
}

export class BatteryStreamParser {
  constructor() {
    this.reset();
  }

  reset() {
    this._values = [BATTERY_UNKNOWN, BATTERY_UNKNOWN, BATTERY_UNKNOWN];
  }

  feedPackets(packets) {
    const statuses = [];
    for (const packet of packets) {
      if (!isSupportedTarget(packet.flags)) continue;
      let data;
      let kind;
      if (packet.opcode === 0x02 && !packet.isCommand) {
        if (packet.payload.length < 2 || packet.payload[0] !== 0) continue;
        data = packet.payload.slice(2);
        kind = 7;
      } else if (packet.opcode === 0x0e && packet.isCommand) {
        if (!packet.payload.length) continue;
        data = packet.payload.slice(1);
        kind = 0;
      } else {
        continue;
      }

      let values;
      try {
        values = parseInfoFields(data).get(kind);
      } catch {
        continue;
      }
      if (!values || values.length < 1 || values.length > 3) continue;
      const valid = Array.from(values).every((v) => v === BATTERY_UNKNOWN || batteryState(v) !== null);
      if (!valid) continue;

      for (let i = 0; i < values.length; i++) this._values[i] = values[i];
      statuses.push({
        rawLeft: this._values[0],
        rawRight: this._values[1],
        rawCase: this._values[2],
        left: batteryState(this._values[0]),
        right: batteryState(this._values[1]),
        chargingCase: batteryState(this._values[2]),
      });
    }
    return statuses;
  }
}
