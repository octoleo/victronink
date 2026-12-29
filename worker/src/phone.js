// All text is static. Only fixed-format random values are interpolated.
// No scripts, third-party images, analytics or external stylesheets.
export function page(title, body, status = 200, cookie) {
  const headers = { "Content-Type": "text/html; charset=utf-8" };
  if (cookie) headers["Set-Cookie"] = cookie;
  return new Response(`<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>${title} · Victronink</title>
<style>
*{box-sizing:border-box}body{margin:0;background:#f3f5f6;color:#101416;
font:17px/1.5 system-ui,sans-serif}
main{max-width:440px;margin:6vh auto;padding:20px}
header{display:flex;gap:10px;align-items:center;font-weight:800;font-size:25px;letter-spacing:-1px}
section{border-radius:20px;padding:24px;background:white;margin:28px 0 20px;border:1px solid #dadddf}
h1{font-size:27px;letter-spacing:-.8px;line-height:1.15;margin:0 0 14px}
p{margin:0 0 16px;color:#465156}p:last-child{margin:0}
code{display:block;font:bold 35px/1.7 ui-monospace,monospace;letter-spacing:.12em;
text-align:center;background:#edf2f6;border-radius:12px;margin:20px 0}
button{font:inherit;font-weight:650;background:#0b141a;color:white;border:0;border-radius:12px;
width:100%;cursor:pointer;padding:14px}button:focus-visible{outline:3px solid #0674c7;outline-offset:3px}
footer{font-size:14px;color:#465156;margin:0 6px}
</style>
</head>
<body><main><header>
<svg aria-hidden="true" width="74" height="32" viewBox="64 170 184 77">
<path d="M72 215.5 H89 C103 215.5 104 181 126 181 C147 181 148 234 170.5 234 C187 234 189 207 203 207"
stroke="currentColor" stroke-width="14" stroke-linecap="round" fill="none"/>
<path d="M215 188 H223 Q227 188 227 192 V222 Q227 226 223 226 H215 C190 226 190 188 215 188 Z"/>
<path d="M222 198 H242 M222 214.5 H242" stroke="currentColor" stroke-width="6.5" stroke-linecap="round"/>
</svg>Victronink</header>
<section><h1>${title}</h1>${body}</section>
<footer>Only scan a QR code shown on your own reader. Sign in on Victron’s website.</footer>
</main></body></html>`, { status, headers });
}

export function confirm(match, csrf, cookie) {
  return page("Check your reader", `<p>Continue only if these digits match the code on your Xteink.</p>
<code>${match}</code>
<p>Victronink will request read-only access to your VRM installations.</p>
<form method="post"><input type="hidden" name="csrf" value="${csrf}">
<button type="submit">Continue to Victron</button></form>`, 200, cookie);
}

export function expired() {
  return page("Start again", "<p>Request a new QR code on your reader. Scan it and finish signing in using the same browser.</p>", 410);
}
