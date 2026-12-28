/**
 * Inline SVG icons (zero external CDN requests, works 100% offline).
 */

const PATHS = {
  headphones:
    '<path d="M4 14v-2a8 8 0 0 1 16 0v2"/><rect x="3" y="13" width="4" height="7" rx="2"/><rect x="17" y="13" width="4" height="7" rx="2"/>',
  battery:
    '<rect x="2" y="7" width="17" height="10" rx="2.5"/><path d="M22 10v4"/><path d="M6 10.5v3M10 10.5v3M14 10.5v3"/>',
  anc:
    '<path d="M3 12h2l2-5 3 10 3-8 2 3h6"/>',
  transparency:
    '<path d="M6 10a6 6 0 1 1 12 0c0 4-3 5-3 8a2 2 0 0 1-4 0"/><path d="M10 10a2 2 0 1 1 4 0c0 1.5-1.5 2-1.5 3.5"/>',
  off:
    '<circle cx="12" cy="12" r="9"/><path d="M5.7 5.7 18.3 18.3"/>',
  gesture:
    '<path d="M12 11V4a2 2 0 0 1 4 0v5"/><path d="M16 9a2 2 0 0 1 4 0v4a7 7 0 0 1-7 7h-2a7 7 0 0 1-6.5-4.4L3 12.2a1.8 1.8 0 0 1 3.1-1.7L8 13V8a2 2 0 0 1 4 0"/>',
  refresh:
    '<path d="M21 12a9 9 0 1 1-2.64-6.36"/><path d="M21 3v6h-6"/>',
  bluetooth:
    '<path d="m7 7 10 10-5 5V2l5 5L7 17"/>',
  disconnect:
    '<path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4"/><path d="m16 17 5-5-5-5"/><path d="M21 12H9"/>',
  wifiOff:
    '<path d="m2 2 20 20"/><path d="M8.5 16.5a5 5 0 0 1 7 0"/><path d="M2 8.82a15 15 0 0 1 4.17-2.65"/><path d="M10.66 5c4.01-.36 8.14.9 11.34 3.76"/><path d="M16.85 11.25a10 10 0 0 1 2.22 1.68"/><path d="M5 12.86a10 10 0 0 1 5.17-2.69"/><circle cx="12" cy="20" r=".6" fill="currentColor"/>',
  sparkles:
    '<path d="M12 3l1.8 4.7L18.5 9.5l-4.7 1.8L12 16l-1.8-4.7L5.5 9.5l4.7-1.8z"/><path d="M19 16l.8 2.2L22 19l-2.2.8L19 22l-.8-2.2L16 19l2.2-.8z"/>',
  wind:
    '<path d="M9.59 4.59A2 2 0 1 1 11 8H2"/><path d="M12.59 19.41A2 2 0 1 0 14 16H2"/><path d="M17.73 7.73A2.5 2.5 0 1 1 19.5 12H2"/>',
  info:
    '<circle cx="12" cy="12" r="9"/><path d="M12 16v-4"/><circle cx="12" cy="8" r=".6" fill="currentColor"/>',
  palette:
    '<circle cx="13.5" cy="6.5" r="1" fill="currentColor"/><circle cx="17.5" cy="10.5" r="1" fill="currentColor"/><circle cx="8.5" cy="7.5" r="1" fill="currentColor"/><circle cx="6.5" cy="12.5" r="1" fill="currentColor"/><path d="M12 2C6.5 2 2 6.5 2 12s4.5 10 10 10c.9 0 1.6-.7 1.6-1.6 0-.4-.2-.8-.4-1.1-.3-.3-.4-.7-.4-1.1 0-.9.7-1.6 1.6-1.6H16c3.3 0 6-2.7 6-6 0-4.9-4.5-8.6-10-8.6z"/>',
  play:
    '<polygon points="6 4 20 12 6 20 6 4"/>',
  warn:
    '<path d="M10.3 3.9 1.8 18a2 2 0 0 0 1.7 3h17a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0z"/><path d="M12 9v4"/><circle cx="12" cy="17" r=".6" fill="currentColor"/>',
  chevronDown:
    '<path d="m6 9 6 6 6-6"/>',
};

export function icon(name, cls = "") {
  const body = PATHS[name] ?? PATHS.info;
  return `<svg class="icon ${cls}" viewBox="0 0 24 24" aria-hidden="true">${body}</svg>`;
}
