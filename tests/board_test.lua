-- The test runner estimates glyph widths. For the offline walkthrough Lupa
-- supplies font advances and a callback for each recorded drawing operation.
local base = (arg[0]:match("^(.*[/\\])") or "./").."../reader/"
package.path = base.."?.lua;"..package.path
local ink,board,demo = require("lib.ink"),require("lib.board"),dofile(base.."../tests/illustration.lua")
local widths = arg[1] or {}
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
    clock={now=function() return {valid=true,hour=14,minute=32,epoch_sec=demo.source.timestamp,offset_minutes=120} end},
    i18n={t=function(_,k,params) return (k:gsub("{(%w+)}",params or {})) end,locale="en"},fonts={},input={pointer=true}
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
    if recordFrame then recordFrame(frame.name,kind,...) end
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
    if x==11 and w==458 then frame.totalsBottom=y+h-1 end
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
    if s==169 then
        frame.gauge=frame.gauge or {}
        table.insert(frame.gauge,{x=x,y=y,r=r,finish=e,width=o.line_width})
    end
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
    frame.labels[s]={y=y,left=left,edge=left+w}
    if o.align=="right" then
        frame.values=frame.values or {}
        frame.values[y]={left=left,value=s}
    end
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
local function checkLoads(f,output,input)
    local top=f.labels.Essential or f.labels["Ess."]
    local bottom=f.labels["Non-Essential"] or f.labels["Non-E."]
    assert(top and bottom and top.y<bottom.y,"Expected Essential above Non-Essential in "..f.name)
    for label,s in pairs({[top]=output,[bottom]=input}) do
        local value=f.values[label.y]
        assert(value and value.value==s and value.left>label.edge,"Load label and reading must fit on one line in "..f.name)
    end
end
local countdown={seconds=45,due=function(self) return self.seconds end}
local function draw(name,data,focus,locked,age,err,capacity)
    frame={name=name,count=0,labels={},bytes=0}
    board.draw(ctx,g,{p={solar=capacity or 10,grid=5,load=5},d=data,age=age or 0,focus=focus,link=countdown,err=err},locked)
    assert(not (frame.labels["No alarms"] or frame.labels["Alarm"] or frame.labels["Alarms --"]))
    assert(frame.header and frame.header.x==16 and frame.header.y>=16)
    assert(frame.header.right<=340 and frame.header.bottom<=56,"Header overlaps status or site name")
    assert(frame.wifi and not frame.labels["72%"])
    frames=frames+1
    assert(frame.labels["14:32"])
    for label in pairs(frame.labels) do
        assert(not label:find("--",1,true),name.." has a missing value: "..label)
    end
    local layout=board.layout(data,locked)
    if recordLayout then recordLayout(name,layout.boxes) end
    frame.layout=layout
    for id,title in ipairs(board.names) do
        local box=layout.boxes[id]
        local label=frame.labels[title]
        if id==4 and not label then label=frame.labels["AC LOADS"] end
        assert((box~=nil)==(label~=nil),name.." visibility for "..title)
        if box then
            assert(label.left>=box[1] and label.edge<=box[1]+box[3]
                and label.y>=box[2] and label.y<box[2]+box[4],name.." misplaced "..title)
        end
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
assert(initial.status=="ESS · Charging" and initial.countdown=="00:45")
checkLoads(initial,"2.40 kW","0.00 kW")
local locked=draw("locked",demo,1,true)
checkLoads(locked,"2.40 kW","0.00 kW")
assert(locked.labels["As of 14:32"] and locked.totalsBottom==788)
for i=1,6 do draw("focus"..i,demo,i) end
local live={source={kind="victron_mcp"},site={name=string.rep("Long site ",12)},states={},metrics={},today={}}
local missing=draw("missing",live)
assert(not missing.labels.TODAY and not missing.labels["0.00 kW"] and #missing.layout.ids==0)
assert(not missing.labels.Essential and not missing.labels["Non-Essential"])
for key,label in pairs({ac_output_w="Essential",ac_input_w="Non-Essential"}) do
    live.metrics[key]={quality="available",value=0}
    local f=draw(key,live)
    local row=assert(f.labels[label])
    local other=label=="Essential" and "Non-Essential" or "Essential"
    assert(not f.labels[other] and f.values[row.y].value=="0.00 kW" and row.edge<f.values[row.y].left)
    live.metrics[key]=nil
end
for _,left in ipairs({60,59,30,5,0,300}) do
    countdown.seconds=left
    local f=draw("countdown"..left,live,5,false,0)
    assert(f.countdown==string.format("%02d:%02d",left//60,left%60))
end
countdown.busy,countdown.seconds=true,58
live.states={system_state="Discharging",battery_state="discharging"}
live.today={fetched=demo.source.timestamp-180,updated_at="2026-12-30T12:29:00Z",consumed_kwh=0}
local busy=draw("refreshing",live,nil,false,61)
assert(busy.countdown=="00:58" and busy.status=="Discharging" and busy.labels["Totals · 14:29"])
offline=true
local stale=draw("offline",live,nil,false,5,"Reader offline")
assert(stale.disconnected and stale.countdown=="00:58" and stale.status=="Discharging")
assert(stale.labels["Totals · 14:29"] and not stale.labels["Connecting..."])
for _,locked in ipairs({true,false}) do
    for _,issue in ipairs({"Reader offline","Request timed out","Network unavailable","Refresh incomplete"}) do
        local f=draw("status-"..issue..tostring(locked),demo,nil,locked,86400,issue)
        assert(f.status=="ESS · Charging" and f.labels["Totals · 14:32"] and not f.labels[issue])
        assert(f.disconnected)
    end
end
countdown.busy=false
offline=false
local sleep=draw("sleep",live,nil,true,61)
assert(sleep.labels["Time unknown"] and not sleep.labels["00:58"])
assert(not sleep.labels["Unlock to view details"] and sleep.totalsBottom==788)
local noTotals={source=demo.source,site=demo.site,states=demo.states,metrics=demo.metrics,today={}}
local warning=draw("offline-no-totals",noTotals,nil,false,125,"Reader offline")
local staleSleep=draw("long-warning",noTotals,nil,true,86400,"VRM response too large")
assert(staleSleep.status=="ESS · Charging" and staleSleep.labels["As of 14:32"])
assert(not warning.labels.TODAY and warning.status=="ESS · Charging")
-- Simulate wide glyphs when Classic falls back to its smallest system font.
wide=true
ink.init(ctx)
for k,v in pairs(demo.metrics) do live.metrics[k]=v end
live.metrics.ac_input_w={quality="available",value=123456}
live.metrics.ac_output_w={quality="available",value=17780}
local classic=draw("wide-classic",live,4,false,10)
checkLoads(classic,"17.78 kW","123.5kW")
assert(classic.countdown=="00:58")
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
local imported={source=demo.source,site=demo.site,today=demo.today,
    states={battery_state="Discharging",system_state="ESS"},metrics={}}
for key,m in pairs(demo.metrics) do imported.metrics[key]=m end
for key,value in pairs({pv_power_w=0,pv_ac_w=0,pv_dc_w=0,grid_power_w=1480,
                        ac_output_w=1640,ac_input_w=760,battery_soc_percent=63,battery_power_w=-920,
                        battery_voltage_v=51.7,battery_current_a=-17.8}) do
    imported.metrics[key]={value=value,quality="available"}
end
-- Keep all four walkthrough links active but show only the readings supplied.
local partial={source=demo.source,site=demo.site,states={system_state="ESS"},metrics={},
               today={solar_kwh=42.6,consumed_kwh=17.8,fetched=demo.today.fetched}}
for _,key in ipairs({"pv_power_w","pv_dc_w","battery_soc_percent","grid_power_w","ac_loads_w","ac_output_w"}) do
    partial.metrics[key]=demo.metrics[key]
end
local importing=draw("importing",imported)
assert(importing.labels.IMPORTING)
checkLoads(importing,"1.64 kW","760 W")
local reduced=draw("unavailable",partial)
assert(reduced.labels.Essential and not reduced.labels["Non-Essential"])
assert(not reduced.labels["AC solar"] and not reduced.labels["From grid"] and not reduced.labels["To grid"])
for _,pair in ipairs({{"board",demo},{"importing",imported},{"unavailable",partial}}) do
    for i=0,6 do
        local name=pair[1].."-"..i
        frame={name=name,count=0,labels={},bytes=0}
        local state={p={solar=10,grid=5,load=5,awake=i==6,alias=""},d=pair[2],detail=i,age=0,
                     link={connected=true,choice=demo.site}}
        g:clear()
        if i<5 then
            screens.details(ctx,g,state)
            assert(frame.labels["Dashboard"] and frame.labels[i==0 and "Details" or board.names[i]])
            if i==4 then
                if pair[2]==demo then checkLoads(frame,"2.40 kW","0.00 kW")
                elseif pair[2]==imported then checkLoads(frame,"1.64 kW","760 W")
                else assert(frame.labels.Essential and not frame.labels["Non-Essential"]) end
            end
        else
            screens.settings(ctx,g,state)
            assert(frame.labels["Back"] and frame.labels["Use as sleep screen"])
            assert(frame.labels["Refresh VRM"] and frame.labels["Change installation"] and frame.labels["Sign out"])
            if state.p.awake then assert(frame.labels["On"]) end
        end
        frames=frames+1
    end
end
-- Exercise every subset of live cards and daily totals in both modes.
-- The bit order is Solar, Battery, Grid, Consumption for the cards and
-- Solar, Consumed, From grid, To grid for the independently reported totals.
local groups={
    {"pv_power_w","pv_dc_w","pv_ac_w"},
    {"battery_soc_percent","battery_power_w","battery_voltage_v","battery_current_a"},
    {"grid_power_w","grid_voltage_v","grid_current_a","grid_frequency_hz"},
    {"ac_loads_w","ac_input_w","ac_output_w"}
}
local totals={"solar_kwh","consumed_kwh","from_grid_kwh","to_grid_kwh"}
local titles={"Solar","Consumed","From grid","To grid"}
for cards=0,15 do
    local d={source=demo.source,site=demo.site,states={system_state="ESS"},metrics={}}
    local expected={}
    for i,keys in ipairs(groups) do
        if cards & (1<<(i-1)) ~= 0 then
            expected[#expected+1]=i
            for _,key in ipairs(keys) do d.metrics[key]=demo.metrics[key] end
            if i==2 then d.states.battery_state="Charging" end
        end
    end
    for mask=0,15 do
        d.today={fetched=demo.today.fetched}
        for i,key in ipairs(totals) do
            if mask & (1<<(i-1)) ~= 0 then
                d.today[key]=(i==3 and 0 or demo.today[key])
            end
        end
        for mode=0,1 do
            local name=("sparse-%d-%d-%d"):format(cards,mask,mode)
            local f=draw(name,d,nil,mode==1,nil,nil,0)
            local layout=f.layout
            assert(table.concat(layout.ids)==table.concat(expected),name.." wrong visible cards")
            for i,id in ipairs(expected) do
                local box=layout.boxes[id]
                local full=#expected<=2 or (#expected==3 and i==3)
                assert((box[3]>400)==full,name.." should fill each row")
                for j=1,i-1 do
                    local other=layout.boxes[expected[j]]
                    assert(other[1]+other[3]<=box[1] or other[2]+other[4]<=box[2],name.." cards overlap")
                end
            end
            assert((mask~=0)==(f.labels.TODAY~=nil),name.." unexpected Today heading")
            if mask~=0 then
                assert(f.totalsBottom==(mode==1 and 788 or 716),name.." unused space below totals")
                assert(not f.labels["Waiting for readings"],name.." has totals already")
            end
            for i,key in ipairs(totals) do
                assert((d.today[key]~=nil)==(f.labels[titles[i]]~=nil),name.." total "..key)
                if d.today[key] then
                    assert(f.labels[string.format("%.1f kWh",d.today[key])],name.." missing total "..key)
                end
            end
            if cards & 8 ~= 0 then checkLoads(f,"2.40 kW","0.00 kW") end
        end
    end
end
-- A real zero in any individual field keeps that card visible, while an
-- unavailable measurement with a numeric payload must not create a card.
for i,keys in ipairs(groups) do
    for _,key in ipairs(keys) do
        local d={source=demo.source,site=demo.site,states={},today={},
                 metrics={grid_power_w={quality="missing",value=0}}}
        d.metrics[key]={quality="available",value=0}
        local f=draw("only-"..key,d,nil,false,nil,nil,0)
        assert(#f.layout.ids==1 and f.layout.ids[1]==i,"Lost card "..key)
        local measured=false
        for label in pairs(f.labels) do
            if label:match("^%+?0[. %%]") then measured=true end
        end
        assert(measured,"Lost zero "..key)
    end
end
-- The filled band must stay between both outlines at every card size.
for _,mode in ipairs({"compact","wide","solo"}) do
    local metrics={}
    for key,reading in pairs(demo.metrics) do
        if mode=="compact" or key:match("^battery_") or (mode=="wide" and key=="grid_power_w") then
            metrics[key]=reading
        end
    end
    local sample={site=demo.site,states=demo.states,source=demo.source,today=demo.today,metrics=metrics}
    for _,pct in ipairs({0,41,100,false}) do
        metrics.battery_soc_percent=pct and {value=pct,quality="available"} or nil
        for locked=0,1 do
            local name=("gauge-%s-%s-%d"):format(mode,tostring(pct),locked)
            local f=draw(name,sample,nil,locked==1)
            if pct then
                local outer,inner,fill=table.unpack(f.gauge)
                assert(f.labels[pct.."%"] and outer.x==inner.x and outer.y==inner.y,name)
                if mode=="compact" then
                    assert(outer.r==79 and inner.r==67 and outer.y==251,name.." compact geometry")
                end
                if pct==0 then assert(not fill,name.." should be empty")
                else
                    assert(fill.x==outer.x and fill.y==outer.y and fill.r==outer.r,name.." outer gap")
                    assert(fill.r-fill.width==inner.r-inner.width,name.." extends into label area")
                    assert(fill.finish==169+math.floor(202*pct/100+.5),name.." wrong charge angle")
                end
            else assert(not f.gauge,name.." gauge without a reading") end
        end
    end
end

-- Check QR setup independently of the installed public registration.
local deployment=require("lib.deployment")
deployment.origin,deployment.client_id="https://victronink.example.test","reader-test"
ctx.clock.millis=function() return 1000 end
ctx.device.display=function() return {dark=false} end
local sites={}
for i=1,8 do sites[i]={id=100000000+i,name=string.rep("Long installation ",3)} end
for _,case in ipairs({
    {"connect","Show QR code",{remember=true}},
    {"connect","Creating QR code...",{pair={}}},
    {"connect","001 234",{pair={code="001234",qr={key="qr",width=304,height=304},started=0,ttl=600}}},
    {"connect","New code",{err="QR code expired"}},
    {"setup","Pairing setup pending",{}},
    {"settings","Stay signed in",{remember=true}},
    {"settings","Refresh VRM",{connected=true,choice={name="Home"}},10},
    {"disconnect","Sign out on this reader?",{connected=true},2},
    {"connect","Try again",{connected=true,err="VRM unavailable"}},
    {"connect","Connecting...",{connected=true,busy=true}},
    {"connect","Unlock to connect",{},1,nil,true},
    {"connect","Waiting for readings",{connected=true},1,nil,true},
    {"sites","Next",{sites=sites,site=sites[1].id}},
    {"sites","100000008",{sites=sites,site=sites[8].id},1,8},
}) do
    frame={name="signin-"..frames,count=0,labels={},bytes=0}
    ctx.lock=case[6] and {net=false} or nil
    local state={link=case[3],start=case[5] or 1,focus=case[4] or 1,p={solar=0,grid=5,load=5,alias=""}}
    screens[case[1]](ctx,g,state)
    assert(frame.labels[case[2]],"Missing pairing label "..case[2])
    frames=frames+1
end
if not recordFrame then
    print(("Dashboard passed %d frames, %d sample commands, %d sample text bytes"):format(frames,initial.count,initial.bytes))
end
