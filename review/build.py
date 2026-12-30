"""Create an offline, script-free walkthrough from Lua canvas recordings."""
from pathlib import Path
import argparse
import re
from canvas import Canvas, configure


SCENES = {"board":"Exporting", "importing":"Importing", "unavailable":"Missing data", "locked":"Sleep screen"}
NOTES = {
  'board': 'The panels produce 8.40 kW. The battery charges while 4.80 kW goes to the grid.',
  'importing': 'The battery supplies 920 W and the grid supplies 1.48 kW. Essential loads use 1.64 kW and non-essential loads use 760 W.',
  'unavailable': 'Dashes mark missing readings. Compare them with the measured zero on the importing screen.',
  'locked': 'The sleep screen shows the last report time and larger daily totals. Choose another view to return to the interactive dashboard.'
}
DETAILS = ['Summary','Solar','Battery','Grid','Consumption']
BOXES = [(10,130,225,213), (245,130,225,213), (10,350,225,202), (245,350,225,202), (11,730,224,58), (245,730,224,58)]
DEFS={}
def glyph(m):
    transform,outline=m.groups()
    ident=DEFS.setdefault(outline,"glyph-"+str(len(DEFS)))
    return f'<use transform="{transform}" href="#{ident}"/>'

def art(key):
    c=Canvas()
    c.draw(key)
    if c.issues: raise ValueError((key,c.issues))
    content="".join(c.svg[1:-1])
    content=re.sub(r'<path transform="([^"]+)" d="([^"]+)"/>',glyph,content)
    contents=" · ".join(re.findall(r"<title>(.*?)</title>",content))
    return f'<svg viewBox="0 0 480 800" role="img" aria-label="{contents}">{content}</svg>'

def hotspot(target,title,rect):
    x,y,w,h=rect
    style=f'left:{x/4.8:.5f}%;top:{y/8:.5f}%;width:{w/4.8:.5f}%;height:{h/8:.5f}%'
    return f'<a class="hot" style="{style}" href="#{target}" title="{title}" aria-label="{title}"></a>'

def controls(scene,page):
    if scene=="locked": return ""
    if page is None:
        return "".join(hotspot(f"{scene}-{i}",label,rect) for i,label,rect in zip(
            [1,2,3,4,0,5],DETAILS[1:]+["Details","Settings"],BOXES))
    out=hotspot(scene,"Back to dashboard",(0,0,68,70))
    if page<5:
        nxt=(page+1)%5
        return out+hotspot(scene,"Dashboard",(12,717,222,56))+hotspot(f"{scene}-{nxt}",DETAILS[nxt],(246,717,222,56))
    return out+hotspot("locked","View sleep screen",(12,88,456,67))+hotspot(
        f"{scene}-{11-page}","Preview awake mode "+("on" if page==5 else "off"),(12,155,456,67))+hotspot(scene,"Back",(12,723,222,55))

def make_frame(scene,page):
    key=scene if page is None else f"{scene}-{page}"
    title=SCENES[scene] if page is None else DETAILS[page] if page<5 else "Settings"
    note=NOTES[scene]
    if page is None:
        action="Select a card for details or open Settings." if scene!="locked" else "The locked screen is read-only."
    elif page>=5:
        note="Preview the sleep screen or switch between the two awake settings. The other rows show the layout only."
        action="Use Back to return to the dashboard."
    else:
        action="Use the bottom buttons to browse readings or return to the dashboard."
    nav="".join(f'<a href="#{item}"'+(' aria-current="page"' if item==scene else '')+f'>{label}</a>' for item,label in SCENES.items())
    return f'''<section id="{key}" class="frame" tabindex="-1" aria-label="{title} view">
  <aside>
    <div class="eyebrow"><svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="5"/><path d="M12 1v3m0 16v3M1 12h3m16 0h3M4 4l2 2m12 12 2 2M4 20l2-2M18 6l2-2"/></svg> Xteink X4 &nbsp; / &nbsp; Design review</div>
    <h1>Victronink</h1>
    <p class="lead">Offline walkthrough with illustrative readings. Nothing connects to VRM or changes your reader.</p>
    <nav aria-label="Choose a dashboard view">{nav}</nav>
    <div class="explain"><h2>{title}</h2><p>{note}</p><p class="action">{action}</p></div>
    <div class="source">Recorded from the Lua layout · 480 × 800<br>Reader fonts and rendering may vary.</div>
  </aside>
  <div class="display">{art(key)}{controls(scene,page)}</div>
</section>'''

HEADER='''<!doctype html>
<html lang="en"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<title>Victronink | Offline Xteink X4 design review</title>
<style>
*{box-sizing:border-box}
:root{color-scheme:light;--ink:#192923;--sub:#52635b;--accent:#175645;--soft:#e4eee6;--line:#ced8cf}
body{margin:0;background:#f1f4ee;color:var(--ink);font:16px/1.5 system-ui,sans-serif}
.frame{display:none;width:min(100%,984px);min-height:100svh;margin:auto;padding:32px;grid-template-columns:minmax(300px,350px) minmax(300px,480px);align-items:center;justify-content:center;gap:clamp(36px,7vw,90px);outline:none}
.frame:target,#board{display:grid}
.frame:target~#board{display:none}
aside{align-self:center}
.eyebrow{font-size:11px;font-weight:720;text-transform:uppercase;letter-spacing:.14em;display:flex;align-items:center;gap:10px;color:var(--accent)}
h1{font:normal clamp(42px,5.1vw,58px)/1.05 Georgia,serif;letter-spacing:-.055em;margin:22px 0 14px}
h2{font-weight:650;letter-spacing:-.03em;margin:0 0 7px;font-size:22px}
p{margin:0;color:var(--sub)}
nav{margin:30px 0;display:grid;grid-template-columns:1fr 1fr;gap:8px}
nav a{display:block;padding:12px 2px;text-align:center;text-decoration:none;font-size:14px;font-weight:620;border-radius:9px;border:1px solid var(--line);color:var(--ink);background:#fff}
nav a:hover{background:var(--soft);border-color:var(--accent)}
nav a[aria-current]{background:var(--accent);color:white;border-color:var(--accent)}
nav a:focus-visible{outline:3px solid #8e6531;outline-offset:2px}
.explain{border-top:1px solid var(--line);padding-top:24px}
.action{margin-top:12px;color:var(--ink);font-weight:540}
.source{font-size:13px;line-height:1.55;color:var(--sub);margin-top:36px}
.display{position:relative;width:min(100%,max(320px,calc(60svh - 38.4px)));aspect-ratio:3/5;background:white;justify-self:center;border-radius:6px;box-shadow:0 0 0 1px #b7c0ba,0 10px 32px #2d473516}
.display svg{display:block;width:100%;height:100%;border-radius:inherit;pointer-events:none}
.hot{display:block;position:absolute;cursor:pointer;border-radius:6px}
.hot:hover,.hot:focus-visible{outline:3px solid #288363;outline-offset:-3px;background:#28836312}
@media(max-width:760px){
.frame{grid-template-columns:minmax(0,480px);padding:18px 14px 26px;gap:15px;align-content:center}
.eyebrow{font-size:10px}.eyebrow svg{width:18px;height:18px}
h1{font-size:32px;letter-spacing:-.04em;margin:7px 0 4px}
.lead{font-size:13px;line-height:1.3}
nav{display:flex;gap:5px;flex-wrap:wrap;margin:12px 0 0}
nav a{padding:8px 4px;flex:1 0 auto;font-size:12px;border-radius:7px}
.explain{border:0;padding:0}.explain h2,.explain p:not(.action),.source{display:none}.action{font-size:12px;margin:8px 0 0}
.display{width:100%}}
@media(max-width:382px){nav{display:grid;grid-template-columns:1fr 1fr}}
@media print{.display{box-shadow:none;width:100%}.hot{display:none}aside{display:none}.frame{grid-template-columns:480px;min-height:0;padding:0}}
</style>
</head><body>'''

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--font",type=Path,help="Path to the regular Inter TTF")
    parser.add_argument("--output",type=Path,default=Path("victronink-review.html"))
    args=parser.parse_args()
    configure(args.font)
    destination=args.output
    if destination.suffix.lower()!=".html":
        parser.error("--output must be an HTML file")
    destination.parent.mkdir(parents=True,exist_ok=True)
    # Place default frame last so CSS can hide it for any preceding :target.
    pages=[make_frame(scene,page) for scene in SCENES if scene!="locked" for page in range(7)]
    pages.extend([make_frame(s,None) for s in ("locked","importing","unavailable","board")])
    defs=''.join(f'<path id="{ident}" d="{d}"/>' for d,ident in DEFS.items())
    html=HEADER+'<svg width="0" height="0" style="position:absolute" aria-hidden="true"><defs>'+defs+'</defs></svg>\n'
    html+="\n".join(pages)+"\n</body></html>\n"
    ids=re.findall(r' id="([^"]+)"',html)
    links=re.findall(r' href="([^"]+)"',html)
    assert len(ids)==len(set(ids))
    assert all(link.startswith('data:image/png;base64,') or
               (link.startswith('#') and link[1:] in ids) for link in links)
    destination.write_text(html,encoding="utf-8")
    count=html.count('class="hot"')
    print(f"{destination.name} contains {len(pages)} frames and {count} hotspots ({destination.stat().st_size:,} bytes)")

if __name__=="__main__":main()
