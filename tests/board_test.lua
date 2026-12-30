-- Run with "texlua tests/board_test.lua" from the project root.
-- This is a recording canvas, not a firmware or radio emulator. By default
-- advances are estimated; an optional TSV of codepoint/em advances can refine
-- the measurements and a second argument selects a frame to output as TSV.
local base = (arg[0]:match("^(.*[/\\])") or "./").."../reader/"
package.path = base.."?.lua;"..package.path
local ink,board,demo = require("lib.ink"),require("lib.board"),dofile(base.."../tests/illustration.lua")
local widths,selected = {},arg[2]
if arg[1] then
    for row in io.lines(arg[1]) do
        local cp,em = row:match("^(%d+)\t(.+)$")
        widths[tonumber(cp)] = assert(tonumber(em))
    end
end
local function integer(value,lo,hi)
    assert(math.type(value)=="integer" and value>=lo and value<=hi,
           string.format("Expected integer within %d..%d, got %s",lo,hi,tostring(value)))
    return value
end
local function advance(cp,px)
    local em=widths[cp] or (cp>=0x3000 and 1 or cp==32 and .28 or .58)
    return math.floor(px*em+.5)
end
local wide,offline=false,false
local ctx = {
    package={image=function(_,key)
        assert(key=="brand_header")
        return {key=key,width=304,height=36}
    end},
    device={radios=function() return {wifi_connected=not offline} end},
    clock={now=function() return {valid=true,hour=14,minute=32,epoch_sec=45120,offset_minutes=120} end},
    i18n={t=function(_,k) return k end,locale="en"},fonts={},input={pointer=true}
}
function ctx.fonts:size(px,sample)
    integer(px,8,96)
    assert(not sample or (#sample<=256 and utf8.len(sample)))
    if wide then px=math.max(px,20) end
    local f={px=px,line_height=px,ascent=math.floor(px*.87+.5)}
    local digit=0
    for cp=48,57 do digit=math.max(digit,advance(cp,px)) end
    function f:measure(s,opts)
        assert(#s<=8192 and utf8.len(s))
        local w=0
        for _,cp in utf8.codes(s) do
            if wide and self.px==20 then w=w+(cp==32 and 6 or 14)
            else w=w+((opts.tabular and cp>=48 and cp<=57) and digit or advance(cp,self.px)) end
        end
        return w+(opts.bold and w>0 and 1 or 0)
    end
    return f
end
ctx.fonts.medium=ctx.fonts:size(21)
ink.init(ctx)
local g,frame,frames={},nil,0
local function record(kind,...)
    frame.count=frame.count+1
    assert(frame.count<=1024,"Too many drawing commands")
    if selected==frame.name then
        io.write(kind)
        for _,v in ipairs({...}) do io.write("\t",tostring(v)) end
        io.write("\n")
    end
end
local function check(x,y)
    integer(x,0,479); integer(y,0,799)
end
local function style(kind,o,...)
    local color=integer(o.color or 15,0,15)
    local n=integer(o.line_width or 1,1,255)
    record(kind,color,n,o.fill and 1 or 0,...)
end
function g:clear(c) record("clear",c or 0) end
function g:image(image,x,y)
    check(x,y); check(x+image.width-1,y+image.height-1)
    if image.key=="qr" then
        assert(y>=155 and y+image.height<=490)
        return
    end
    assert(image.key=="brand_header" and not frame.header)
    frame.header={x=x,y=y,right=x+image.width,bottom=y+image.height}
    record("image",image.key,x,y,image.width,image.height)
end
function g:line(x,y,r,b,o)
    check(x,y); check(r,b); style("line",o,x,y,r,b)
    if x>400 and y<60 and r>x and b>y then frame.disconnected=true end
end
function g:rect(x,y,w,h,o)
    check(x,y); check(x+w-1,y+h-1); assert(w>0 and h>0)
    if x==11 and y==598 then frame.totalsBottom=y+h-1 end
    style("rect",o,x,y,w,h,integer(o.radius or 0,0,255))
end
function g:circle(x,y,r,o)
    integer(r,0,32767); check(x-r,y-r); check(x+r,y+r); style("circle",o,x,y,r)
    assert(x<375 or y<87 or y>121,"Unexpected countdown circle or busy dots")
end
function g:arc(x,y,r,s,e,o)
    integer(r,0,32767); check(x-r,y-r); check(x+r,y+r)
    assert(math.type(s)=="integer" and math.type(e)=="integer")
    style("arc",o,x,y,r,s,e)
    if x>400 and y<60 then frame.wifi=true end
end
local function points(kind,pts,o)
    assert(#pts%2==0 and #pts<257 and #pts>=(kind=="polygon" and 6 or 4))
    for i=1,#pts,2 do check(pts[i],pts[i+1]) end
    style(kind,o,table.unpack(pts))
end
function g:polyline(p,o) points("polyline",p,o) end
function g:polygon(p,o) points("polygon",p,o) end
function g:text(x,y,s,o)
    local f=o.font
    frame.bytes=frame.bytes+#s
    assert(frame.bytes<=65536)
    assert(o.valign=="middle" and o.tabular)
    local w=f:measure(s,o)
    local left=x-(o.align=="center" and w//2 or o.align=="right" and w or 0)
    local top=y-f.line_height//2
    check(left,top); check(left+w-1,top+f.line_height-1)
    frame.labels[s]=true
    if y==104 then
        if left<100 then frame.status=s else frame.countdown=s end
    end
    record("text",o.color or 15,left,y,w,f.px,o.bold and 1 or 0,s)
end
function g:text_box(x,y,w,h,s,o)
    check(x,y); check(x+w-1,y+h-1)
    assert(o.wrap=="none" and o.overflow=="ellipsis")
    if o.font:measure(s,o)>w then
        while #s>0 and o.font:measure(s.."…",o)>w do s=s:sub(1,utf8.offset(s,-1)-1) end
        s=s.."…"
    end
    local offset=o.align=="center" and w//2 or o.align=="right" and w or 0
    self:text(x+offset,y+h//2,s,o)
end
local exported=false
local function draw(name,data,focus,locked,age,link,err)
    frame={name=name,count=0,labels={},bytes=0}
    board.draw(ctx,g,{p={solar=10,grid=5,load=5},d=data,age=age,focus=focus,link=link,err=err},locked)
    assert(not (frame.labels["No alarms"] or frame.labels["Alarm"] or frame.labels["Alarms --"]))
    assert(frame.header and frame.header.x==16 and frame.header.y>=16)
    assert(frame.header.right<=340 and frame.header.bottom<=56,"Header overlaps status or site name")
    assert(frame.wifi and not frame.labels["72%"])
    frames=frames+1
    if selected==name then exported=true end
    for _,label in ipairs({"SOLAR","BATTERY",wide and "AC LOADS" or "CONSUMPTION","GRID","TODAY","14:32"}) do
        assert(frame.labels[label],"Missing dashboard label "..label)
    end
    if locked then
        assert(not frame.labels.Settings and not frame.labels.Details)
    else
        assert(frame.labels.Settings and frame.labels.Details)
    end
    if data==demo then
        for _,label in ipairs({"8.40","86%","4.80","2.40","EXPORTING","42.6 kWh","17.8 kWh","1.2 kWh","18.4 kWh"}) do
            assert(frame.labels[label],"Missing demo value "..label)
        end
    end
    return frame
end
local initial=draw("board",demo)
assert(initial.status=="ESS · Charging" and initial.labels["AC input"] and initial.labels["AC output"])
draw("locked",demo,1,true)
for i=1,6 do draw("focus"..i,demo,i) end
local live={source={kind="victron_mcp"},site={name=string.rep("Long site ",12)},states={},metrics={},today={}}
local missing=draw("missing",live)
assert(missing.labels["--"] and not missing.labels["No alarms"] and not missing.labels["0.00 kW"])
local countdown={qrLogin=true,due=function(self) return self.seconds end}
for _,left in ipairs({60,59,30,5,0,300}) do
    countdown.seconds=left
    local f=draw("countdown"..left,live,5,false,0,countdown)
    assert(f.countdown==string.format("%02d:%02d",left//60,left%60))
end
countdown.busy,countdown.seconds=true,58
live.states={system_state="Discharging",battery_state="discharging"}
live.today={fetched=44940,updated_at="1970-01-01T12:29:00Z"}
local busy=draw("refreshing",live,nil,false,61,countdown)
assert(busy.countdown=="00:58" and busy.status=="Discharging" and busy.labels["Totals · 14:29"])
offline=true
local stale=draw("offline",live,nil,false,5,countdown,"Reader offline")
assert(stale.disconnected and stale.countdown=="00:58" and stale.labels["Reader offline · 3 min ago"])
offline=false
local sleep=draw("sleep",live,nil,true,61,countdown)
assert(sleep.labels["Time unknown"] and not sleep.labels["00:58"])
assert(not sleep.labels["Unlock to view details"] and sleep.totalsBottom==788)
-- Simulate wide glyphs when Classic falls back to its smallest system font.
wide=true
ink.init(ctx)
live.metrics.ac_input_w={quality="available",value=123456}
live.metrics.ac_output_w={quality="available",value=17780}
local classic=draw("wide-classic",live,4,false,10,countdown)
assert(classic.labels.Input and classic.labels["123.5kW"])
assert(classic.labels.Output and classic.labels["17.78 kW"] and classic.countdown=="00:58")
wide=false
ink.init(ctx)
for name,value in pairs({battery_soc_percent=100,grid_power_w=415,pv_power_w=0,ac_loads_w=6400}) do
    live.metrics[name]={quality="available",value=value}
end
assert(draw("import",live,nil,false,225).labels.IMPORTING)
live.metrics.grid_power_w.value=0
assert(draw("zero",live,nil,false,0).labels.BALANCED)
-- Representative states for each detail page and the settings list.
local screens=require("lib.screens")
local imported={source={kind="demo"},site=demo.site,today=demo.today,
    states={battery_state="Discharging",system_state="ESS",has_alarm=false},metrics={}}
for key,m in pairs(demo.metrics) do imported.metrics[key]=m end
for key,value in pairs({pv_power_w=0,pv_ac_w=0,pv_dc_w=0,grid_power_w=1480,grid_current_a=6.4,
                        battery_soc_percent=63,battery_power_w=-920,battery_voltage_v=51.7,battery_current_a=-17.8}) do
    imported.metrics[key]={value=value,quality="available"}
end
local absent={source={kind="victron_mcp"},site=demo.site,states={},metrics={},today={}}
assert(draw("importing",imported).labels.IMPORTING)
assert(draw("unavailable",absent).labels["--"])
for _,pair in ipairs({{"board",demo},{"importing",imported},{"unavailable",absent}}) do
    for i=0,6 do
        local name=pair[1].."-"..i
        frame={name=name,count=0,labels={},bytes=0}
        local state={p={solar=10,grid=5,load=5,awake=i==6,url="",alias=""},d=pair[2],detail=i,link={}}
        g:clear()
        if i<5 then
            screens.details(ctx,g,state)
            assert(frame.labels["Dashboard"] and frame.labels[i==0 and "Details" or board.names[i]])
        else
            screens.settings(ctx,g,state)
            assert(frame.labels["Back"] and frame.labels["Use as sleep screen"])
            if state.p.awake then assert(frame.labels["On"]) end
        end
        frames=frames+1
        if selected==name then exported=true end
    end
end
-- Check QR setup independently of the installed public registration.
local deployment=require("lib.deployment")
deployment.origin,deployment.client_id="https://victronink.example.test","reader-test"
ctx.clock.millis=function() return 1000 end
ctx.device.display=function() return {dark=false} end
for _,case in ipairs({
    {"connect","Show QR code",{remember=true}},
    {"connect","Creating QR code...",{pair={}}},
    {"connect","001 234",{pair={code="001234",qr={key="qr",width=304,height=304},started=0,ttl=600}}},
    {"connect","New code",{err="QR code expired"}},
    {"setup","Pairing setup pending",{}},
    {"settings","Stay signed in",{remember=true}},
    {"settings","Refresh VRM",{qrLogin=true,connected=true,choice={name="Home"}},10},
    {"disconnect","Sign out on this reader?",{qrLogin=true,connected=true},2},
    {"disconnect","Disconnect",{connected=true}},
}) do
    frame={name="signin-"..frames,count=0,labels={},bytes=0}
    screens[case[1]](ctx,g,{link=case[3],focus=case[4] or 1,p={solar=0,grid=5,load=5,alias=""}})
    assert(frame.labels[case[2]],"Missing pairing label "..case[2])
    if case[3].qrLogin then assert(frame.labels["Sign out"]) end
    frames=frames+1
    if selected==frame.name then exported=true end
end
package.loaded["lib.signin"]=dofile(base.."../legacy/lib/signin.lua")
screens=dofile(base.."lib/screens.lua")
-- Setup, account changes and the lock fallback use the same recording canvas.
local sites={}
for i=1,8 do sites[i]={id=100000000+i,name=string.rep("Long installation ",3)} end
for _,case in ipairs({
    {"connect","Enter VRM token",{}},
    {"connect","Try again",{connected=true,err="VRM unavailable"}},
    {"connect","Connecting...",{busy=true}},
    {"connect","Unlock to connect",{},true},
    {"disconnect","Disconnect",{connected=true}},
    {"sites","Next",{sites=sites}},
    {"sites","100000008",{sites=sites},false,8},
    {"settings","Change installation",{connected=true}},
    {"connect","Token supplied by Studio",{busy=true,configId="configured"}},
    {"connect","Change the token in Studio.",{configId="configured",err="Token rejected by VRM"}},
    {"connect","Connect VRM",{configId="configured",paused=true}},
    {"settings","Studio",{configId="configured"}},
    {"disconnect","Clears readings. The app keeps the token.",{connected=true,configId="configured"}}
}) do
    frame={name="setup-"..frames,count=0,labels={},bytes=0}
    ctx.lock=case[4] and {net=false} or nil
    local state={link=case[3],start=case[5] or 1,focus=1,p={solar=0,grid=5,load=5,alias=""}}
    screens[case[1]](ctx,g,state)
    assert(frame.labels[case[2]],"Missing setup label "..case[2])
    frames=frames+1
    if selected==frame.name then exported=true end
end
if selected then assert(exported,"Unknown frame")
else print(("Dashboard passed %d frames, %d demo commands, %d demo text bytes"):format(frames,initial.count,initial.bytes)) end
