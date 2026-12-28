/**
 * Loads the offline, URL-stripped Xiaomi/Redmi device catalog.
 */

export class DeviceCatalog {
  constructor() {
    this.products = [];
    this._byVidPid = new Map();
  }

  async load(url = "./data/device_catalog.json") {
    const res = await fetch(url);
    if (!res.ok) throw new Error("無法載入離線裝置目錄");
    const json = await res.json();
    this.products = Array.isArray(json.products) ? json.products : [];
    this._byVidPid.clear();
    for (const product of this.products) {
      const vid = parseInt(product.vid, 16);
      const pid = parseInt(product.pid, 16);
      if (Number.isNaN(vid) || Number.isNaN(pid)) continue;
      const key = `${vid}:${pid}`;
      if (!this._byVidPid.has(key)) this._byVidPid.set(key, []);
      this._byVidPid.get(key).push(product);
    }
    return this;
  }

  static normalize(name = "") {
    return String(name).trim().split(/\s+/).join(" ").toLowerCase();
  }

  models(vid, pid) {
    return this._byVidPid.get(`${vid}:${pid}`) ?? [];
  }

  modelsByName(name) {
    const norm = DeviceCatalog.normalize(name);
    if (!norm) return [];
    return this.products.filter((p) => {
      if (DeviceCatalog.normalize(p.name) === norm) return true;
      return (p.aliases ?? []).some((a) => DeviceCatalog.normalize(a) === norm);
    });
  }

  deviceName(vid, pid) {
    const list = this.models(vid, pid);
    if (!list.length) return null;
    return [...new Set(list.map((m) => m.name))].join(" / ");
  }
}
