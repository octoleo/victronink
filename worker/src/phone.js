import { messages } from "./messages.js";

// Prefer the highest weight supported by the phone, keeping the first match on ties.
// Only supported language tags reach the HTML and response headers.
function languageFor(request) {
  const header = request.headers.get("Accept-Language") || "";
  let language = "en", best = 0;
  for (const item of header.toLowerCase().split(",")) {
    const match = /^([a-z]{2,8}(?:-[a-z0-9]{1,8})*)(?:\s*;\s*q=(0(?:\.\d{0,3})?|1(?:\.0{0,3})?))?$/.exec(item.trim());
    if (!match) continue;
    const weight = Number(match[2] ?? 1);
    if (weight <= best) continue;
    const tag = match[1];
    const key = /^zh-(?:hant|tw|hk|mo)(?:-|$)/.test(tag) ? "zh-TW" : tag.split("-")[0];
    if (!Object.hasOwn(messages, key)) continue;
    language = key;
    best = weight;
    if (best === 1) break;
  }
  return language;
}

// All text is static. Only fixed-format random values are interpolated.
// No scripts, third-party images, analytics or external stylesheets.
export function page(request, screen, { match, csrf, cookie } = {}) {
  const language = languageFor(request);
  const copy = messages[language];
  const { title, text, access, button } = copy[screen];
  const status = screen === "expired" ? 410 : 200;
  const headers = {
    "Content-Type": "text/html; charset=utf-8",
    "Content-Language": language,
    "Vary": "Accept-Language",
  };
  const form = screen === "confirm" ? `<code>${match}</code>
<p>${access}</p>
<form method="post"><input type="hidden" name="csrf" value="${csrf}">
<button type="submit">${button}</button></form>` : "";
  if (cookie) headers["Set-Cookie"] = cookie;
  return new Response(`<!doctype html>
<html lang="${language}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>${title} · Victronink</title>
<style>
*{box-sizing:border-box}body{margin:0;background:#f3f5f6;color:#101416;
font:17px/1.5 system-ui,sans-serif}
main{max-width:440px;margin:6vh auto;padding:20px;overflow-wrap:anywhere}
header{display:flex;gap:10px;align-items:center;font-weight:800;font-size:25px;letter-spacing:-1px}
section{border-radius:20px;padding:24px;background:white;margin:28px 0 20px;border:1px solid #dadddf}
h1{font-size:27px;letter-spacing:-.8px;line-height:1.15;margin:0 0 14px}
p{margin:0 0 16px;color:#465156}p:last-child{margin:0}
code{display:block;font:bold 35px/1.7 ui-monospace,monospace;letter-spacing:.12em;
text-align:center;background:#edf2f6;border-radius:12px;margin:20px 0}
button{font:inherit;font-weight:650;background:#0b141a;color:white;border:0;border-radius:12px;
width:100%;cursor:pointer;padding:14px}button:focus-visible{outline:3px solid #0674c7;outline-offset:3px}
footer{font-size:14px;color:#465156;margin:0 6px}footer a{display:inline-block;margin-top:12px;color:inherit}
</style>
</head>
<body><main><header>
<svg aria-hidden="true" width="74" height="32" viewBox="64 170 184 77">
<path d="M72 215.5 H89 C103 215.5 104 181 126 181 C147 181 148 234 170.5 234 C187 234 189 207 203 207"
stroke="currentColor" stroke-width="14" stroke-linecap="round" fill="none"/>
<path d="M215 188 H223 Q227 188 227 192 V222 Q227 226 223 226 H215 C190 226 190 188 215 188 Z"/>
<path d="M222 198 H242 M222 214.5 H242" stroke="currentColor" stroke-width="6.5" stroke-linecap="round"/>
</svg>Victronink</header>
<section><h1>${title}</h1><p>${text}</p>${form}</section>
<footer>${copy.footer}<br><a href="https://github.com/octoleo/victronink/blob/main/PRIVACY.md"
target="_blank" rel="noopener noreferrer" hreflang="en">${copy.privacy}</a></footer>
</main></body></html>`, { status, headers });
}
