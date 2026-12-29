"""No JavaScript, remote fonts, external assets or user-supplied HTML."""
from html import escape

from fastapi.responses import HTMLResponse

STYLE = """
*{box-sizing:border-box}body{margin:0;background:#f2f4f1;color:#142520;
font:17px/1.48 system-ui,sans-serif;letter-spacing:-.015em}
main{max-width:460px;margin:5vh auto;padding:24px}
header{display:flex;gap:.7rem;align-items:center;font-weight:850;font-size:17px;
letter-spacing:.05em;margin:0 0 30px}
mark{margin-left:auto;font-size:12px;letter-spacing:.08em;border-radius:4px;
background:#f4ce67;padding:4px 7px}
section{border-radius:20px;background:#fff;padding:24px;border:1px solid #dbe1dc}
h1{font-size:29px;line-height:1.12;margin:0 0 14px;overflow-wrap:anywhere}
p{margin:0 0 20px;color:#43584e}p:last-child{margin-bottom:0}
code{display:block;text-align:center;font-size:32px;letter-spacing:.13em;
background:#eef4ee;padding:13px 5px;border-radius:12px;font-weight:bold;margin:18px 0}
button,select{display:block;cursor:pointer;font:inherit;width:100%;
border:1px solid #b6c6bf;border-radius:11px;padding:14px}
select{margin-top:7px;background:white;color:#142520}
label{font-size:15px;font-weight:600;display:block}
button{margin-top:14px;border:0;font-weight:bold;background:#163c2c;color:white}
button.secondary{background:#edf0ee;color:#2d4539}
button.danger{background:#f8eeeb;color:#862606}
button:focus-visible,select:focus-visible{outline:3px solid #317cd4;outline-offset:3px}
footer{font-size:14px;margin:20px 8px;color:#53685e}
@media(max-width:370px){main{padding:12px}section{padding:18px}h1{font-size:26px}}
"""


def page(title, body, demo, status=200):
    badge = "<mark>DEMO</mark>" if demo else ""
    description = ("This local demo uses sample readings. It never connects to Victron."
                   if demo else "victronink can read VRM data while connected. "
                   "Each reader can display one installation. You can revoke access at any time.")
    return HTMLResponse(f"""<!doctype html><html lang="en">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>{escape(title)} · victronink</title><style>{STYLE}</style></head>
<body><main><header><svg viewBox="0 0 36 36" width="34" height="34" aria-hidden="true">
<rect width="36" height="36" rx="10" fill="#163c2c"/><path fill="none" stroke="white"
stroke-linejoin="round" stroke-width="2.3" d="M6 17 18 7l12 10M10 14v13h16V14M17 27v-8h4v8"/>
</svg>victronink{badge}</header><section><h1>{escape(title)}</h1>{body}</section>
<footer>{description}</footer></main></body></html>""", status_code=status)


def form(session, action, label, inner="", style=""):
    return (f'<form method="post" action="/phone/{action}">'
            f'<input type="hidden" name="csrf" value="{session.csrf}">'
            f'{inner}<button type="submit" class="{style}">{escape(label)}</button></form>')


def start(session, row, demo):
    if session.manage:
        text = (f'<p>This reader displays <strong>{escape(row["name"])}</strong>. '
                'Choose another installation by authorizing a new connection.</p>')
        text += form(session, "connect", "Change installation")
        text += form(session, "disconnect", "Disconnect reader", style="danger")
        return page("Manage reader", text, demo)
    text = (f'<p>Check that this code matches the one on your reader.</p><code>{row["code"]}</code>'
            + ("<p>Select a sample installation to test this reader.</p>" if demo else
               "<p>Sign in on Victron’s website to allow read-only access. "
               "Then choose which installation to show.</p>"))
    text += form(session, "connect", "Try demo" if demo else "Connect Victron")
    text += form(session, "cancel", "Cancel", style="secondary")
    return page("Connect your reader", text, demo)


def choose(session, row, demo):
    cancel = form(session, "cancel", "Cancel", style="secondary")
    if not session.sites:
        return page("No installations found", "<p>This account has no accessible installations.</p>"
                    + cancel, demo)
    choices = "".join(f'<option value="{index}">{escape(name)}</option>'
                      for index, name in enumerate(session.sites.values()))
    text = "<p>This reader will show the selected installation.</p>"
    if not session.manage:
        text += f'<p>Confirm the code on your reader.</p><code>{row["code"]}</code>'
    select = f'<label>Installation<select name="choice" required>{choices}</select></label>'
    text += form(session, "confirm", "Confirm installation", select)
    return page("Choose installation", text + cancel, demo)
