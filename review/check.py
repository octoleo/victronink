"""Verify links, hit areas, accessibility labels and offline asset references."""
from base64 import b64encode
from lxml import html
from pathlib import Path
import re,itertools,argparse
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument("file",nargs="?",type=Path,default=Path("victronink-review.html"))
source=parser.parse_args().file.read_text(encoding="utf-8")
if not __debug__:
    raise SystemExit("Run without -O so assertions are enabled.")
document=html.fromstring(source)
frames={node.get("id"):node for node in document.xpath("//section")}
assert len(frames)==25 and list(frames)[-1]=="board"
assert not document.xpath("//script|//form|//input|//img|//link|//iframe|//object")
assert "http:" not in source and "https:" not in source and "url(" not in source
ids=document.xpath("//*[@id]/@id")
assert len(ids)==len(set(ids))
for use in document.xpath("//use/@href"):
    assert use.startswith("#glyph-") and use[1:] in ids
n=0
brand=Path(__file__).resolve().parents[1]/"reader"/"assets"/"brand_header.png"
header="data:image/png;base64,"+b64encode(brand.read_bytes()).decode("ascii")
for name,frame in frames.items():
    assert frame.xpath("./aside/h1/text()")==["Victronink"]
    assert frame.xpath(".//image/@href")==([header] if "-" not in name else [])
    assert len(frame.xpath('.//div[@class="display"]/svg'))==1
    nav=[item[1:] for item in frame.xpath('.//nav/a/@href')]
    assert nav==["board","importing","unavailable","locked"]
    assert len(frame.xpath('.//nav/a[@aria-current="page"]'))==1
    rects=[]
    for a in frame.xpath('.//a[@class="hot"]'):
        n+=1
        x,y,w,h=map(float,re.findall(r'([\d.]+)%',a.get("style")))
        assert x>=0 and y>=0 and w>0 and h>0 and x+w<=100.001 and y+h<=100.001
        rects.append((x,y,x+w,y+h))
        assert a.get('href')[1:] in frames and a.get('aria-label')
    for (x,y,r,b),(x2,y2,r2,b2) in itertools.combinations(rects,2):
        assert max(x,x2)>=min(r,r2)-0.001 or max(y,y2)>=min(b,b2)-0.001
assert not frames['locked'].xpath('.//a[@class="hot"]')
def go(key,label):
    a=frames[key].xpath('.//a[@aria-label=$label]',label=label)
    assert len(a)==1,(key,label)
    return a[0].get('href')[1:]
for s in ['board','importing','unavailable']:
    for i,label in enumerate(['Details','Solar','Battery','Grid','Consumption']):
        key=go(s,label)
        assert key==f"{s}-{i}" and go(key,'Dashboard')==s and go(key,'Back to dashboard')==s
    key=go(s,'Details')
    for i,label in enumerate(['Solar','Battery','Grid','Consumption','Summary']):
        key=go(key,label)
        assert key==f"{s}-{(i+1)%5}"
    key=go(s,'Settings')
    assert go(go(key,'Preview awake mode on'),'Preview awake mode off')==key
    assert go(key,'Back')==s and go(key,'View sleep screen')=='locked'
print(f"Verified {len(frames)} offline frames, {n} on-screen links, 100 scene links, and all embedded glyphs.")
