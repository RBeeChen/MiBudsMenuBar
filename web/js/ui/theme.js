/**
 * Material 3 — 5 color palettes (Default: sky / 淺藍色).
 */

export const THEMES = [
  { id: "sky", label: "淺藍", color: "#38bdf8", metaLight: "#f4f9fc", metaDark: "#0b141a" },
  { id: "mint", label: "薄荷", color: "#34d399", metaLight: "#f3faf8", metaDark: "#0a1412" },
  { id: "lavender", label: "薰衣草", color: "#a78bfa", metaLight: "#f8f6fc", metaDark: "#100d17" },
  { id: "peach", label: "暖橘", color: "#fb923c", metaLight: "#fdf8f4", metaDark: "#140f0b" },
  { id: "slate", label: "霧灰", color: "#94a3b8", metaLight: "#f5f7f9", metaDark: "#0d1117" },
];

export const DEFAULT_THEME_ID = "sky";

export function applyTheme(themeId) {
  const found = THEMES.find((t) => t.id === themeId) ?? THEMES[0];
  document.documentElement.setAttribute("data-theme", found.id);
  const isDark = window.matchMedia?.("(prefers-color-scheme: dark)").matches;
  const meta = document.querySelector('meta[name="theme-color"]');
  if (meta) {
    meta.setAttribute("content", isDark ? found.metaDark : found.metaLight);
  }
  return found.id;
}
