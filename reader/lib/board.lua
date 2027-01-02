local ink=require("lib.ink")
local text,icon,rect,line=ink.text,ink.icon,ink.rect,ink.line
local fmt,abs,round=string.format,math.abs,function(v) return math.floor(v+.5) end
local B={}
B.names={"SOLAR","BATTERY","GRID","CONSUMPTION"}
B.icons={"sun","cell","grid","house"}
local function str(s) if type(s)=="string" and s~="" then return s end end
local function number(n) if type(n)=="number" and n==n and abs(n)<1e12 then return n end end
function B.val(d,key)
    local m=d.metrics and d.metrics[key]
    if type(m)=="table" and m.quality=="available" then return number(m.value) end
end
local function unit(n,pattern,suffix)
    return n and fmt(pattern,n)..suffix or "--"
end
local function power(v,signed)
    if not v then return "--" end
    if v~=0 and abs(v)<1000 then return unit(v,signed and "%+.0f" or "%.0f"," W") end
    return unit(v/1000,signed and "%+.2f" or "%.2f"," kW")
end
B.power=power
function B.site(d,p)
    return str(p.alias) or str(d.site.name) or "Victron VRM"
end
-- VRM may send the same state in different cases. Preserve unknown names and acronyms.
local states={}
for _,key in ipairs({"Charging","Discharging","Idle","Inverting","Ext. control","External control",
    "Pass-through","Bulk","Absorption","Float","Storage","Sustain","Low power","Fault","Starting",
    "Unknown","Equalizing","On","Off"}) do
    states[key:lower()]=key
end
function B.state(T,value)
    if not str(value) then return nil end
    local key=states[value:lower()]
    return key and T(key) or value
end
local function readerTime(timestamp,clock)
    local minutes=(timestamp//60+(clock.offset_minutes or 0))%1440
    return fmt("%02d:%02d",minutes//60,minutes%60)
end
local function header(ctx,g,a,T,remaining,asleep,t,warning)
    -- Leave room for the physical bezel even on X4s reporting zero occlusion.
    ink.brand(g,16,37)
    local d=a.d
    icon(g,"wifi",444,37)
    local offline=not ctx.device:radios().wifi_connected
    if (asleep and a.cached) or offline then line(g,430,23,458,51,2) end
    if not asleep and offline then
        warning=T(a.link.busy and "Connecting..." or "Reader offline")
    elseif not asleep and a.joinedAt and ((ctx.clock:millis()-a.joinedAt)&0x7fffffff)<5000 then
        warning=T("Wi-Fi connected")
    end
    text(g,19,70,348,B.site(d,a.p),21,false,"left")
    if t.valid then text(g,460,70,83,fmt("%02d:%02d",t.hour,t.minute),21,false,"right") end
    line(g,13,87,467,87); line(g,13,121,467,121)
    g:circle(30,104,7,{fill=true})
    local status=B.state(T,d.states.system_state)
    local bs=B.state(T,d.states.battery_state)
    if bs then
        status=status and status:lower()~=bs:lower() and status.." · "..bs or bs
    end
    status=status or B.state(T,d.states.inverter_charger_state)
    if not status and not asleep and d.source.timestamp and a.age then
        status=T("As of").." "..readerTime(d.source.timestamp,t)
    end
    text(g,47,104,asleep and 265 or 308,warning or status or T("Dashboard"),warning and 17 or 21,true,"left")
    if asleep then
        local label=T("Time unknown")
        if d.source.timestamp and a.age then
            label=T("As of").." "..readerTime(d.source.timestamp,t)
        end
        text(g,459,104,139,label,17,true,"right")
    elseif remaining then
        local seconds=math.max(0,math.ceil(remaining))
        text(g,459,104,96,fmt("%02d:%02d",seconds//60,seconds%60),21,true,"right")
    end
end
function B.stamp(ctx,a,width)
    local T=function(k) return ctx.i18n:t(k) end
    local age=a.age
    local err=a.err and T(a.link.busy and "Retrying connection" or a.err)
    if err and a.link.failedPart=="today" then
        local full=T("Totals").." · "..err
        if width then
            local _,measured=ink.font(full,15,width,true)
            if measured>width then return T("Totals").." · "..T("Unavailable") end
        end
        return full
    end
    local label=age and (age<60 and T("Just now") or ctx.i18n:t("{minutes} min ago",{minutes=age//60})) or T("Time unknown")
    local state=err or (age and age>=180 and T("Delayed data")) or (a.cached and T("Saved data"))
    if state then
        local full=state.." · "..label
        if width then
            local _,measured=ink.font(full,15,width,true)
            if measured>width then return state end
        end
        return full
    end
    return T("Latest report").." · "..label.." · "..T("1 min refresh")
end
local channels={
    {"pv_power_w","pv_dc_w","pv_ac_w"},
    {"battery_soc_percent","battery_power_w","battery_voltage_v","battery_current_a"},
    {"grid_power_w","grid_voltage_v","grid_current_a","grid_frequency_hz"},
    {"ac_loads_w","ac_output_w","ac_input_w"}
}
local daily={{"solar_kwh","Solar"},{"consumed_kwh","Consumed"},{"from_grid_kwh","From grid"},{"to_grid_kwh","To grid"}}

-- The same geometry drives drawing, touch targets and keyboard focus.
-- Only a missing measurement removes a slot. A measured zero is still data.
function B.layout(d,locked)
    local ids,boxes,totals={},{},{}
    for id,keys in ipairs(channels) do
        for _,key in ipairs(keys) do
            if B.val(d,key)~=nil then ids[#ids+1]=id; break end
        end
    end
    for _,item in ipairs(daily) do
        if number((d.today or {})[item[1]])~=nil then totals[#totals+1]=item end
    end
    local bottom=locked and 788 or 716
    local h=#totals>2 and (locked and 95 or 59) or (locked and 120 or 84)
    local rows=(#totals+1)//2
    local onlyTotals=#ids==0 and #totals>0 and not B.val(d,"generator_power_w") and not B.val(d,"dc_system_w")
    if onlyTotals then h=(bottom-166)//rows end
    local top=bottom-h*rows
    local finish=#totals==0 and bottom or top-46
    local n=#ids
    local split=130+(finish-130-7+(n>=3 and 11 or 0))//2
    for i,id in ipairs(ids) do
        local pair=n==4 or (n==3 and i<3)
        local first=i<=(n>=3 and 2 or 1)
        local y=first and 130 or split+7
        boxes[id]={pair and i%2==0 and 245 or 10,y,pair and 225 or 460,
            (first and n>1 and split or finish)-y}
    end
    if not locked then boxes[5],boxes[6]={11,730,224,58},{245,730,224,58} end
    return {ids=ids,boxes=boxes,totals=totals,top=top,height=h,finish=finish,onlyTotals=onlyTotals}
end

-- Distribute the spare height between the readings that are actually present.
local function stack(y,h,...)
    local heights={...}
    local n,free=0,h
    for _,v in ipairs(heights) do
        if v>0 then free=free-v; n=n+1 end
    end
    local index=0
    for i,v in ipairs(heights) do
        if v>0 then
            index=index+1
            heights[i]=y+v//2+free*index//(n+1)
            y=y+v
        end
    end
    return table.unpack(heights)
end

local function big(g,c,y,w,v,px)
    local watts=abs(v)<1000 and v~=0
    local u=watts and "W" or "kW"
    local s=watts and fmt("%.0f",v) or fmt("%.2f",v/1000)
    local _,uw=ink.font(u,26,44)
    local _,vw=ink.font(s,px,w-uw-7,true)
    local left=c-(vw+uw+7)//2
    text(g,left,y,w-uw-7,s,px,true,"left")
    text(g,left+vw+7,y+(px-26)//3,44,u,26,false,"left")
end

local function meter(g,x,y,w,v,kw,T,grid)
    local limit=kw*1000
    local len=math.min(w,round(abs(v)*w/limit))
    rect(g,x,y-17,w,15,7,2)
    if grid then
        local mid=x+w//2
        len=len//2
        line(g,mid,y-21,mid,y+2)
        if len>0 then rect(g,mid+(v<0 and -len or 0),y-17,len,15,2,1,true) end
    elseif len>0 and v>0 then rect(g,x,y-17,len,15,7,1,true) end
    text(g,x+1,y+12,85,grid and T("Export") or "0",15,false,"left")
    local label=grid and T("Import") or (v>limit and "> " or "")..fmt("%g kW",kw)
    text(g,x+w-1,y+12,grid and 85 or 140,label,15,false,"right")
end

local function measurement(g,x,y,w,label,value,short,px)
    local s=power(value)
    local max=w//2+10
    local _,width=ink.font(s,px,max,true)
    if width>max then s=fmt("%.1fkW",value/1000) end
    local available=w-5-math.min(width,max)
    local _,lw=ink.font(label,px,available)
    text(g,x,y,available,lw>available and short or label,px,false,"left")
    text(g,x+w,y,max,s,px,true,"right")
end

-- Wide cards can put the main reading and the breakdown side by side.
local function panel(g,b,divide)
    local x,y,w,h=b[1]+12,b[2]+46,b[3]-24,b[4]-56
    if divide and w>300 and h<350 then
        line(g,240,y+10,240,y+h-10,1)
        return x,y,201,h,257
    end
    return x,y,w,h
end
local function powerCard(g,b,id,a,V,T)
    local keys=channels[id]
    local v,u,l=V(keys[1]),V(keys[2]),V(keys[3])
    local solar=id==1
    local limit=solar and a.p.solar or a.p.load
    local scale=v and limit>0
    local x,y,w,h,other=panel(g,b,v and (u or l))
    local px=w>300 and 26 or 17
    local size=(scale and u and l and not other and h<160) and 50 or 62
    local main,bar,first,second=stack(y,h,v and size+2 or 0,scale and 42 or 0,
        not other and u and px+5 or 0,not other and l and px+5 or 0)
    if v then big(g,x+w//2,main,w,v,size) end
    if scale then meter(g,x,bar,w,v,limit,T) end
    if other then
        x=other
        first,second=stack(y,h,u and 22 or 0,l and 22 or 0)
    end
    if u then measurement(g,x,first,w,T(solar and "DC solar" or "Essential"),u,solar and "DC" or T("Ess."),px) end
    if l then measurement(g,x,second,w,T(solar and "AC solar" or "Non-Essential"),l,solar and "AC" or T("Non-E."),px) end
end
local function gauge(g,c,y,r,percent)
    -- XTApp draws each stroke inward from the specified outer radius.
    local width=round(.15*r)+2
    local inner=r-width+2
    g:arc(c,y,r,169,371,{line_width=2})
    g:arc(c,y,inner,169,371,{line_width=2})
    for side=-1,1,2 do
        line(g,c+side*round(.982*(r-1)),y+round(.191*(r-1)),
            c+side*round(.982*(inner-1)),y+round(.191*(inner-1)))
    end
    local sweep=round(202*percent/100)
    if sweep>0 then g:arc(c,y,r,169,169+sweep,{line_width=width}) end
    text(g,c,y-r//6,2*inner-12,unit(percent,"%.0f","%"),r>=110 and 62 or 44,true)
end
local function add(parts,v,pattern,suffix)
    if v then parts[#parts+1]=unit(v,pattern,suffix) end
end
local function battery(g,b,d,V,T)
    local soc,p=V("battery_soc_percent"),V("battery_power_w")
    local state=B.state(T,d.states.battery_state)
    local parts={}
    add(parts,V("battery_voltage_v"),"%.1f"," V")
    add(parts,V("battery_current_a"),"%+.1f"," A")
    local x,y,w,h,other=panel(g,b,soc and (p or state or #parts>0))
    local large=not soc or other or w>300
    local px=w>300 and 44 or large and 34 or 23
    local powerH=p and px+3 or 0
    local stateH=state and (large and 24 or 19) or 0
    local infoH=#parts>0 and 24 or 0
    -- Leave the original 79 px gauge and text spacing on the four-card view.
    -- The arc spans one radius above its centre and about a fifth below.
    if soc and not other then y,h=y-4,h+8 end
    local room=other and h or h-powerH-stateH-infoH
    local r=math.min(w//2-8,(room-1)*5//6)
    local gaugeH=soc and not other and (r*6+4)//5+1 or 0
    local arc,watts,status,info=stack(y,h,gaugeH,powerH,stateH,infoH)
    if soc then
        local cy=other and y+h//2 or arc
        gauge(g,x+w//2,cy+r*2//5,r,soc)
    end
    local c=(other or x)+w//2
    if p then text(g,c,watts,w,power(p,true),px,true) end
    if state then text(g,c,status,w,state,large and 21 or 17) end
    if #parts>0 then text(g,c,info,w,table.concat(parts," · "),large and 21 or 17) end
end
local function grid(g,b,a,V,T)
    local v=V("grid_power_w")
    local parts={}
    add(parts,V("grid_voltage_v"),"%.0f"," V")
    add(parts,V("grid_current_a"),"%.1f"," A")
    add(parts,V("grid_frequency_hz"),"%.1f"," Hz")
    local x,y,w,h,other=panel(g,b,v)
    if not v then
        text(g,x+w//2,y+h//2,w,table.concat(parts," · "),23,true)
        return
    end
    local c=x+w//2
    local size=(h>180 or other) and 62 or 50
    local main,dir,bar,info=stack(y,h,size+2,24,other and 0 or 42,other and 0 or 21)
    big(g,c,main,w,abs(v),size)
    if v~=0 then
        local left=c+(v<0 and -73 or -48)
        local right=2*c-left-121
        local u=v<0 and 7 or -7
        line(g,left,dir,right,dir,3); line(g,left,dir,left+u,dir-6,3); line(g,left,dir,left+u,dir+6,3)
    end
    text(g,v~=0 and c+27 or c,dir,140,T(v<0 and "EXPORTING" or v>0 and "IMPORTING" or "BALANCED"),19,true)
    if other then x=other; bar,info=stack(y,h,42,21) end
    meter(g,x,bar,w,v,a.p.grid,T,true)
    local s=#parts>0 and table.concat(parts," · ") or fmt("±%g kW",a.p.grid)
    text(g,x+w//2,info,w,s,17)
end

local function today(g,d,T,saved,asleep,clock,layout)
    local items,y,h=layout.totals,layout.top,layout.height
    if #items==0 then return end
    local t=d.today
    line(g,13,y-34,467,y-34)
    text(g,18,y-15,150,T("TODAY"),23,true,"left")
    if clock.valid and t.fetched then
        local label=T(saved and "Saved data" or "Totals")
        text(g,462,y-15,292,label.." · "..readerTime(t.fetched,clock),15,saved,"right")
    end
    rect(g,11,y,458,h*((#items+1)//2)+1,10,2)
    if #items>=2 then line(g,239,y+1,239,y+(#items==4 and 2 or 1)*h-1,1) end
    if #items>2 then line(g,12,y+h,467,y+h,1) end
    for i,item in ipairs(items) do
        local top=y+h*((i-1)//2)
        local value=unit(d.today[item[1]],"%.1f"," kWh")
        if layout.onlyTotals and i==#items and i%2==1 then
            text(g,240,top+h//2-35,410,T(item[2]),26)
            text(g,240,top+h//2+22,410,value,44,true)
        elseif i==#items and i%2==1 then
            text(g,30,top+h//2,176,T(item[2]),asleep and 23 or 19,false,"left")
            text(g,449,top+h//2,239,value,asleep and 34 or 29,true,"right")
        else
            local x=30+229*((i-1)%2)
            local offset=math.min(28,h*5//24)
            local center=top+h//2
            text(g,x,center-offset-2,194,T(item[2]),layout.onlyTotals and 26 or asleep and 21 or 17,false,"left")
            text(g,x,center+offset,202,value,(asleep or layout.onlyTotals) and 34 or 26,true,"left")
        end
    end
end

function B.draw(ctx,g,a,locked)
    local d=a.d
    local clock=ctx.clock:now()
    local function V(k) return B.val(d,k) end
    local function T(k) return ctx.i18n:t(k) end
    local layout=B.layout(d,locked)
    local focus=not locked and a.focus
    local remaining,warning
    if not locked then remaining=a.link:due(ctx) end
    -- Live status and daily energy have independent timestamps. Keep a
    -- failed live read away from a successful Today refresh, and vice versa.
    local dailyOnly=a.err and a.link.failedPart=="today"
    local saved=a.cached or (a.err and a.link.failedPart~="live")
    if dailyOnly and #layout.totals>0 then
        if a.age and a.age>=180 then warning=T("Delayed data") end
    elseif a.err or a.cached or (a.age and a.age>=180) then
        warning=B.stamp(ctx,a,locked and 265 or 308)
    elseif not a.age and not locked then warning=T("Time unknown") end
    g:clear()
    header(ctx,g,a,T,remaining,locked,clock,warning)
    for _,i in ipairs(layout.ids) do
        local b=layout.boxes[i]
        local x,y,w,h=table.unpack(b)
        rect(g,x,y,w,h,10,focus==i and 4 or 2)
        if focus==i then rect(g,x+5,y+5,w-10,h-10,6,1) end
        icon(g,B.icons[i],x+31,y+27)
        local label=T(B.names[i])
        if i==4 and w==225 then
            local _,width=ink.font(label,19,146,true)
            if width>146 then label=T("AC loads"):upper() end
            text(g,x+54,y+26,146,label,19,true,"left")
        else
            text(g,x+61,y+26,w-85,label,23,true,"left")
        end
        if not locked then icon(g,"next",x+w-17,y+26) end
        if i==2 then battery(g,b,d,V,T)
        elseif i==3 then grid(g,b,a,V,T)
        else powerCard(g,b,i,a,V,T) end
    end
    if #layout.ids==0 and not layout.onlyTotals then
        local gen,dc=V("generator_power_w"),V("dc_system_w")
        local mid=(130+layout.finish)//2
        if gen then measurement(g,30,mid-(dc and 45 or 0),420,T("Generator"),gen,T("Generator"),26) end
        if dc then measurement(g,30,mid+(gen and 45 or 0),420,T("DC system"),dc,T("DC system"),26) end
        if not gen and not dc then text(g,240,mid,430,T("Waiting for readings"),26,true) end
    end
    today(g,d,T,saved,locked,clock,layout)
    if locked then return end
    for i=5,6 do
        local b=layout.boxes[i]
        ink.button(g,b[1],b[2],b[3],b[4],T(i==5 and "Details" or "Settings"),focus==i,i==6)
    end
end
return B
