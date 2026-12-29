"""Export a recording of the Lua board for geometry review, using Inter as a font proxy."""
from base64 import b64encode
import os
import shutil
import math
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory
from html import escape
from fontTools.ttLib import TTFont
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.boundsPen import BoundsPen

test = Path(__file__).resolve().parents[1] / "tests" / "board_test.lua"

def configure(font=None):
    """Use an explicit regular font, or resolve Inter via Fontconfig."""
    global regular, advances
    path = font or os.environ.get("VICTRONINK_FONT")
    if not path and shutil.which("fc-match"):
        family, _, filename = subprocess.check_output(
            ["fc-match","-f","%{family}\n%{file}","Inter:style=Regular"], text=True
        ).partition("\n")
        if "Inter" in family.split(","):
            path = filename
    if not path or not Path(path).is_file():
        raise SystemExit("Install Inter Regular or specify its TTF file with --font.")
    regular = TTFont(path)
    em = regular["head"].unitsPerEm
    advances = {cp: regular["hmtx"][name][0]/em for cp,name in regular.getBestCmap().items()}


def advance(cp,px):
    return math.floor(advances.get(cp,.58)*px + .5)


def record(name):
    with TemporaryDirectory() as tmp:
        metrics = Path(tmp)/"widths.tsv"
        metrics.write_text("".join(f"{cp}\t{a}\n" for cp,a in advances.items()))
        result = subprocess.run(["texlua",str(test),str(metrics),name], capture_output=True,text=True,encoding="utf-8")
        if result.returncode:
            raise RuntimeError(result.stdout+result.stderr)
        return [line.split("\t") for line in result.stdout.splitlines()]

def rgb(value):
    return "#" + f"{(15-int(value))*17:02x}" * 3

class Canvas:
    def __init__(self):
        self.svg=['<svg width="480" height="800" viewBox="0 0 480 800" xmlns="http://www.w3.org/2000/svg">']
        self.boxes=[]
        self.issues=[]
        self.last=None
    def shape(self,kind,color,width,fill,*arguments):
        n=int(width)
        a=list(map(int,arguments))
        ink=rgb(color)
        solid=bool(int(fill))
        style=(f'fill="{ink}"' if solid else
               f'fill="none" stroke="{ink}" stroke-width="{n}" stroke-linecap="round" stroke-linejoin="round"')
        if kind=="rect":
            x,y,w,h,r=a
            r=min(r,w/2,h/2)
            # Rect strokes run inside the boundary on XTApp.
            if not solid and min(w,h)>2*n:
                x+=n/2;y+=n/2;w-=n;h-=n;r=max(0,r-n/2)
            else:
                style=f'fill="{ink}"'
            el=f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" {style}/>'
        elif kind in ("line","polyline","polygon"):
            points=" ".join(f"{x+.5},{y+.5}" for x,y in zip(a[::2],a[1::2]))
            tag="polygon" if kind=="polygon" else "polyline"
            el=f'<{tag} points="{points}" fill-rule="evenodd" {style}/>'
        elif kind=="circle":
            x,y,r=a
            if not solid and r>n:r-=n/2
            else:style=f'fill="{ink}"'
            el=f'<circle cx="{x+.5}" cy="{y+.5}" r="{r}" {style}/>'
        elif kind=="arc":
            x,y,r,s,e=a
            sweep=(e-s)%360
            if not sweep:return
            radius=r-n/2
            def xy(deg):
                t=math.radians(deg)
                return f"{x+.5+radius*math.cos(t):.4f},{y+.5+radius*math.sin(t):.4f}"
            el=(f'<path d="M {xy(s)} A {radius} {radius} 0 {int(sweep>180)} 1 {xy(e)}" '
                f'fill="none" stroke="{ink}" stroke-width="{n}" stroke-linecap="butt"/>')
        else:raise ValueError(kind)
        self.svg.append(el)
    def text(self,color,x,y,w,size,bold,string):
        x,y,w,px,bold=map(int,(x,y,w,size,bold))
        # ink.lua adds tightly offset copies of the same label. Keep the
        # extra ink, while testing and announcing the label as one unit.
        same = (self.last and self.last[:3]==(string,px,bold) and
                abs(x-self.last[3])<=3 and abs(y-self.last[4])<=3)
        if not same:
            self.last=(string,px,bold,x,y)
        face=regular
        cmap=face.getBestCmap()
        glyphs=face.getGlyphSet()
        scale=px/face["head"].unitsPerEm
        digit=max(advance(cp,px) for cp in range(48,58))
        baseline=y+face["OS/2"].sCapHeight*scale/2
        # Native bold repeats a regular-weight glyph one pixel to the right.
        pos=x
        self.svg.append(f'<g fill="{rgb(color)}">')
        if not same:
            self.svg.append(f"<title>{escape(string)}</title>")
        bounds=[]
        for c in string:
            cp=ord(c)
            ch=cmap.get(cp,".notdef")
            cell=digit if 48<=cp<=57 else advance(cp,px)
            off=pos+(cell-face["hmtx"][ch][0]*scale)/2
            pen=SVGPathPen(glyphs)
            glyphs[ch].draw(pen)
            bbox=BoundsPen(glyphs)
            glyphs[ch].draw(bbox)
            if bbox.bounds:
                l,b,r,t=bbox.bounds
                bounds.append((off+scale*l,baseline-scale*t,off+scale*r+bold,baseline-scale*b))
                for dx in range(bold+1):
                    self.svg.append(f'<path transform="translate({off+dx:.5f} {baseline:.5f}) scale({scale:.7f} {-scale:.7f})" d="{pen.getCommands()}"/>')
            pos+=cell
        self.svg.append("</g>")
        assert round(pos-x+bold)==w,(string,w,pos)
        if not bounds:return
        l=min(b[0] for b in bounds);t=min(b[1] for b in bounds)
        r=max(b[2] for b in bounds);b=max(b[3] for b in bounds)
        if l<0 or t<0 or r>480 or b>800:
            self.issues.append(f"outside screen: {string}")
        if self.board and 130<=y<552 and ((l<240 and r>235) or (l>240 and l<245) or l<12 or r>468):
            self.issues.append(f"outside card: {string}")
        for prev,pl,pt,pr,pb in self.boxes:
            if same and prev==string and abs(pl-l)<=6 and abs(pt-t)<=6:
                continue
            if max(l,pl)<min(r,pr) and max(t,pt)<min(b,pb):
                self.issues.append(f"text overlap: {string!r} and {prev!r}")
        self.boxes.append((string,l,t,r,b))
    def draw(self,frame):
        self.board="-" not in frame
        ops=record(frame)
        for op,*args in ops:
            if op=="clear":self.svg.append(f'<rect width="480" height="800" fill="{rgb(args[0])}"/>')
            elif op=="image":
                key,x,y,w,h=args
                assert key=="brand_header"
                png=test.parents[1]/"reader"/"assets"/"brand_header.png"
                data=b64encode(png.read_bytes()).decode("ascii")
                self.svg.append(f'<image x="{x}" y="{y}" width="{w}" height="{h}" '
                                f'href="data:image/png;base64,{data}"><title>Victronink</title></image>')
            elif op=="text":self.text(*args)
            else:self.shape(op,*args)
        self.svg.append("</svg>")
        return len(ops)
