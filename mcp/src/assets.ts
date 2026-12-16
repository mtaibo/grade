// Grade icon assets embedded from web/site/{favicon,apple-touch-icon,icon}.png
// so mcp.grade.migueltaibo.com serves Grade's own favicon/icon to MCP clients (Claude, browsers, etc.)
// instead of falling back to the apex domain.

const FAVICON_PNG_B64 = "iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAIAAAD8GO2jAAAB3ElEQVR42u1Wq67CQBCd3W552JLwDwgSgkRCUDg8tgp+BIcAfoAQDAq+AYVBYytIITigobs7V0zSkFJoKam5YWwncx57dqcMESHL4pBx/QD+BYBSCgC01pGBZF/GVGvNOc9KgVKKcz6fz2u1WrfbdV0XEcOMMW1JKRFxu90yxmhUv99HRN/3H9tSKiCat9ut1+shYrFYDA4jojVFEU3btgHANE3GWLlcdhxHa62UeuyE1OYsl0sAEEIIIQBgtVoFn+IBtNa+7z93I6JSSmvtOE6pVOKcm6YJAIPB4Nn9RApCegkYEdvtNgDkcjkAqFarnudJKekqxABQ0+VyWSwWm80mpJqmD4dDst4wjHw+v9vtIs2JAKAj8jyv2WxSBMbjMSLe7/fHXAohDMMgc0aj0StzIgDIkP1+HxAEgOl0ShhSyuv1WqlUAnM6nc776S8VNBoNmkIYk8mEGkK5PBwOz7lMdAau69br9Ucds9lsvV4nyWV8iojR6XQKMOgxKBQKjLHYXCaKKfEKMIgyAJCa97lMeg9CGOSVECI2lx9ctBAGVWwuP7vJhHE8HlutlmVZtm0n504Vv9GCnXU+ny3L+vRhT7QyqYcxFrsgv9rJiBgsr0z+KlJM//14Jak/aMLIVEYYM4IAAAAASUVORK5CYII=";
const APPLE_TOUCH_ICON_PNG_B64 = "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";
const ICON_PNG_B64 = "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";

function decodeBase64(b64: string): Uint8Array {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function buildIco(entries: Array<{ size: number; data: Uint8Array }>): Uint8Array {
  const headerSize = 6 + 16 * entries.length;
  let offset = headerSize;
  let total = headerSize;
  for (const e of entries) total += e.data.length;

  const out = new Uint8Array(total);
  const view = new DataView(out.buffer);
  view.setUint16(0, 0, true); // reserved
  view.setUint16(2, 1, true); // type = ICO
  view.setUint16(4, entries.length, true);

  for (let i = 0; i < entries.length; i++) {
    const e = entries[i];
    const pos = 6 + i * 16;
    out[pos] = e.size >= 256 ? 0 : e.size;
    out[pos + 1] = e.size >= 256 ? 0 : e.size;
    out[pos + 2] = 0;
    out[pos + 3] = 0;
    view.setUint16(pos + 4, 1, true); // color planes
    view.setUint16(pos + 6, 32, true); // bits per pixel
    view.setUint32(pos + 8, e.data.length, true);
    view.setUint32(pos + 12, offset, true);
    out.set(e.data, offset);
    offset += e.data.length;
  }
  return out;
}

let cachedFaviconPng: Uint8Array | null = null;
let cachedTouchIconPng: Uint8Array | null = null;
let cachedIconPng: Uint8Array | null = null;
let cachedFaviconIco: Uint8Array | null = null;

function faviconPng(): Uint8Array {
  return (cachedFaviconPng ??= decodeBase64(FAVICON_PNG_B64));
}

function appleTouchIconPng(): Uint8Array {
  return (cachedTouchIconPng ??= decodeBase64(APPLE_TOUCH_ICON_PNG_B64));
}

function iconPng(): Uint8Array {
  return (cachedIconPng ??= decodeBase64(ICON_PNG_B64));
}

function faviconIco(): Uint8Array {
  return (cachedFaviconIco ??= buildIco([
    { size: 32, data: faviconPng() },
    { size: 256, data: iconPng() },
  ]));
}

export function handleIconAsset(request: Request, path: string): Response | null {
  if (request.method !== "GET" && request.method !== "HEAD") return null;

  let bytes: Uint8Array;
  let contentType: string;

  if (path === "/favicon.ico") {
    bytes = faviconIco();
    contentType = "image/x-icon";
  } else if (path === "/favicon.png") {
    bytes = faviconPng();
    contentType = "image/png";
  } else if (path === "/icon.png") {
    bytes = iconPng();
    contentType = "image/png";
  } else if (path === "/apple-touch-icon.png") {
    bytes = appleTouchIconPng();
    contentType = "image/png";
  } else {
    return null;
  }

  return new Response(request.method === "HEAD" ? null : bytes, {
    status: 200,
    headers: {
      "Content-Type": contentType,
      "Content-Length": String(bytes.byteLength),
      "Cache-Control": "public, max-age=86400",
      "X-Content-Type-Options": "nosniff",
    },
  });
}

function escapeHtml(text: string): string {
  return text
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

export function handleRootPage(request: Request, origin: string): Response {
  const safeOrigin = escapeHtml(origin);
  const html = `<!doctype html>
<html lang="es">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>Grade MCP</title>
  <meta name="description" content="Conector MCP remoto para Grade." />
  <link rel="icon" href="/favicon.ico" sizes="any" />
  <link rel="icon" href="/favicon.png" type="image/png" sizes="32x32" />
  <link rel="icon" href="/icon.png" type="image/png" sizes="256x256" />
  <link rel="apple-touch-icon" href="/apple-touch-icon.png" sizes="180x180" />
  <meta property="og:title" content="Grade MCP" />
  <meta property="og:image" content="${safeOrigin}/icon.png" />
  <style>
    :root {
      color-scheme: light dark;
      --bg: #f5f5f7;
      --surface: #ffffff;
      --border: #e5e5ea;
      --text: #1d1d1f;
      --muted: #6e6e73;
      --accent: #007aff;
    }
    @media (prefers-color-scheme: dark) {
      :root {
        --bg: #0b0b0c;
        --surface: #1c1c1e;
        --border: #2c2c2e;
        --text: #f5f5f7;
        --muted: #a1a1a6;
        --accent: #0a84ff;
      }
    }
    * { box-sizing: border-box; }
    body {
      margin: 0; min-height: 100vh; display: grid; place-items: center; padding: 24px;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
      background: var(--bg); color: var(--text);
    }
    .card {
      width: 100%; max-width: 400px; padding: 28px; border-radius: 20px;
      background: var(--surface); border: 1px solid var(--border);
    }
    .brand { display: flex; align-items: center; gap: 12px; margin-bottom: 12px; }
    .brand img { width: 40px; height: 40px; border-radius: 10px; border: 1px solid var(--border); }
    h1 { margin: 0; font-size: 22px; font-weight: 600; letter-spacing: -0.02em; }
    p { margin: 0 0 12px; font-size: 15px; line-height: 1.45; color: var(--muted); }
    code { font-size: 13px; color: var(--text); }
    a { color: var(--accent); text-decoration: none; font-size: 14px; font-weight: 500; }
    a:hover { text-decoration: underline; }
  </style>
</head>
<body>
  <main class="card">
    <div class="brand">
      <img src="/icon.png" alt="Grade" width="40" height="40" />
      <h1>Grade MCP</h1>
    </div>
    <p>Servidor MCP remoto para conectar Grade con tus IAs desde <code>${safeOrigin}/mcp</code>.</p>
    <a href="https://grade.migueltaibo.com">grade.migueltaibo.com</a>
  </main>
</body>
</html>`;
  return new Response(request.method === "HEAD" ? null : html, {
    status: 200,
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": "public, max-age=3600",
      "X-Content-Type-Options": "nosniff",
      "Referrer-Policy": "no-referrer",
      "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; img-src 'self'; frame-ancestors 'none'",
    },
  });
}
