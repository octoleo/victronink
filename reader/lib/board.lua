local ink=require("lib.ink")
local text,icon,rect,line=ink.text,ink.icon,ink.rect,ink.line
local fmt,abs,round=string.format,math.abs,function(v) return math.floor(v+.5) end
local B={}
B.names={"SOLAR","BATTERY","GRID","CONSUMPTION"}
B.icons={"sun","cell","grid","house"}
B.boxes={{10,130,225,213},{245,130,225,213},{10,350,225,202},{245,350,225,202},{11,730,224,39},{245,730,224,39}}
function B.height(a,i)
    return i>4 and a.link and a.link.qrLogin and 58 or B.boxes[i][4]
end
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
    return str(p.alias) or str(d.site.display_alias) or str(d.site.name) or "Victron VRM"
end
local function charger(d)
    local s=str(d.states.battery_state)
    if s then return s:sub(1,1):upper()..s:sub(2) end
    return "--"
end
local function bar(g,x,y,v,limit)
    if not v or not limit or limit<=0 then return end
    local len=math.min(201,math.max(0,round(201*v/limit)))
    rect(g,x,y,201,15,8,2)
    if len>0 then rect(g,x,y,len,15,7,1,true) end
end
local function big(g,c,y,v,px)
    if not v then text(g,c,y,200,"--",44,true); return end
    local watts=abs(v)<1000 and v~=0
    local u=watts and "W" or "kW"
    local s=watts and fmt("%.0f",v) or fmt("%.2f",v/1000)
    local _,uw=ink.font(u,26,44)
    local _,vw=ink.font(s,px,195-uw,true)
    local left=c-(vw+uw+7)//2
    text(g,left,y,195-uw,s,px,true,"left")
    text(g,left+vw+7,y+math.max(0,(px-26)//3),44,u,26,false,"left")
end
local function gauge(g,c,y,percent)
    -- Xteink arcs run clockwise. End caps leave room for the signed power.
    g:arc(c,y,79,169,371,{line_width=2})
    g:arc(c,y,67,169,371,{line_width=2})
    line(g,c-77,y+15,c-65,y+13,2); line(g,c+65,y+13,c+77,y+15,2)
    if percent and percent>0 and percent<=100 then
        g:arc(c,y,79,169,169+round(202*percent/100),{line_width=14})
    end
    text(g,c,y-13,122,unit(percent,"%.0f","%"),44,true)
end
local function readerTime(timestamp,clock)
    local minutes=(timestamp//60+(clock.offset_minutes or 0))%1440
    return fmt("%02d:%02d",minutes//60,minutes%60)
end
local function header(ctx,g,a,T,remaining,asleep,t)
    -- Leave room for the physical bezel even on X4s reporting zero occlusion.
    ink.brand(g,16,37)
    local d=a.d
    icon(g,"wifi",444,37)
    if (asleep and a.cached) or (not asleep and not ctx.device:radios().wifi_connected) then
        line(g,430,23,458,51,2)
    end
    text(g,19,70,348,B.site(d,a.p),21,false,"left")
    text(g,460,70,83,t.valid and fmt("%02d:%02d",t.hour,t.minute) or "--:--",21,false,"right")
    line(g,13,87,467,87); line(g,13,121,467,121)
    g:circle(30,104,7,{fill=true})
    local sys=str(d.states.system_state)
    local bs=charger(d)
    local status=sys
    if not sys or sys:lower()==bs:lower() then
        status=T(bs=="--" and "Status unavailable" or bs)
    elseif bs~="--" then status=sys.." · "..T(bs) end
    text(g,47,104,asleep and 265 or remaining and 308 or 412,status,21,true,"left")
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
function B.stamp(ctx,a)
    local d=a.d
    local T=function(k) return ctx.i18n:t(k) end
    if d.source.kind=="demo" then return T("Demo data").." · "..T("Refresh every 1 min") end
    local age=a.age
    if a.err and d.source.kind=="victron_mcp" and d.today and d.today.fetched then
        -- One of the two requests can succeed while the other stays cached.
        local clock=ctx.clock:now()
        if clock.valid and clock.epoch_sec then age=math.max(age or 0,clock.epoch_sec-d.today.fetched) end
    end
    local label=age and (age<60 and T("Just now") or fmt("%d ",age//60)..T("min ago")) or T("Time unknown")
    local state=(a.err and T(a.err)) or (age and age>=180 and T("Delayed data")) or (a.cached and T("Saved data"))
    if state then return state.." · "..label end
    return T("Latest report").." · "..label.." · "..T("1 min refresh")
end
local function measurement(g,x,y,label,value,short)
    -- The X4 system font bottoms out at 20 px. Use the space left by
    -- the measured value before switching to a shorter label.
    local s=power(value)
    local _,width=ink.font(s,17,110,true)
    if width>110 then s=fmt("%.1fkW",value/1000) end
    local available=196-math.min(width,110)
    local _,w=ink.font(label,17,available)
    if w>available then label=short end
    text(g,x,y,available,label,17,false,"left")
    text(g,x+201,y,110,s,17,true,"right")
end
local function solar(g,a,V,T)
    local v,dc,ac=V("pv_power_w"),V("pv_dc_w"),V("pv_ac_w")
    big(g,122,218,v,62)
    local cap=a.p.solar
    if cap>0 and v then
        bar(g,22,263,v,cap*1000)
        text(g,23,292,68,"0",15,false,"left")
        text(g,222,292,145,(v>cap*1000 and "> " or "")..fmt("%g kW",cap),15,false,"right")
    elseif a.link and a.link.qrLogin then
        if dc then measurement(g,22,ac and 276 or 293,T("DC solar"),dc,"DC") end
        if ac then measurement(g,22,dc and 314 or 293,T("AC solar"),ac,"AC") end
        if not dc and not ac then text(g,122,286,204,T("Total PV power"),17) end
        return
    else
        text(g,122,276,204,cap==0 and T("Capacity unset") or T("Unavailable"),17)
    end
    local info=dc and ac and fmt("DC %.2f · AC %.2f kW",dc/1000,ac/1000)
        or dc and T("DC solar").."  "..power(dc) or ac and T("AC solar").."  "..power(ac) or T("Total PV power")
    text(g,122,321,206,info,17)
end
local function battery(g,d,V,T)
    gauge(g,357,251,V("battery_soc_percent"))
    text(g,357,281,208,power(V("battery_power_w"),true),23,true)
    text(g,357,303,204,T(charger(d)),17)
    text(g,357,325,208,unit(V("battery_voltage_v"),"%.1f"," V").." · "..unit(V("battery_current_a"),"%+.1f"," A"),17)
end
local function grid(g,a,V,T)
    local v=V("grid_power_w")
    big(g,122,422,v and abs(v),50)
    local dir=not v and "Unavailable" or v<0 and "EXPORTING" or v>0 and "IMPORTING" or "BALANCED"
    if v and v~=0 then
        local left=v<0 and 49 or 74
        local right=123-left
        local u=v<0 and 7 or -7
        line(g,left,463,right,463,3); line(g,left,463,left+u,457,3); line(g,left,463,left+u,469,3)
    end
    text(g,v and v~=0 and 149 or 122,463,140,T(dir),19,true)
    if not v then return end
    rect(g,22,484,201,15,7,2)
    line(g,122,480,122,503,2)
    local w=math.min(100,round(abs(v)/(a.p.grid*1000)*100))
    if w>0 then rect(g,122+(v<0 and -w or 0),484,w,15,2,1,true) end
    text(g,23,513,84,T("Export"),15,false,"left")
    text(g,222,513,84,T("Import"),15,false,"right")
    local volts,amps,hz=V("grid_voltage_v"),V("grid_current_a"),V("grid_frequency_hz")
    local info=(volts or amps or hz) and (unit(volts,"%.0f"," V").." · "..unit(amps,"%.1f"," A").." · "..unit(hz,"%.1f"," Hz"))
        or fmt("±%g kW",a.p.grid)
    text(g,122,534,209,info,17)
end
local function loads(g,a,V,T)
    local v,limit=V("ac_loads_w"),a.p.load
    big(g,357,422,v,50)
    if v then
        bar(g,257,458,v,limit*1000)
        text(g,258,485,58,"0",15,false,"left")
        text(g,456,485,135,(v>limit*1000 and "> " or "")..fmt("%g kW",limit),15,false,"right")
    else
        text(g,357,469,199,T("Unavailable"),17)
    end
    local input,output=V("ac_input_w"),V("ac_output_w")
    if input then measurement(g,257,output and 508 or 519,T("AC input"),input,T("Input")) end
    if output then measurement(g,257,input and 530 or 519,T("AC output"),output,T("Output")) end
end
local function today(g,d,T,warning,asleep,clock)
    local t=d.today or {}
    line(g,13,564,467,564)
    text(g,18,583,150,T("TODAY"),23,true,"left")
    if warning then
        text(g,462,583,318,warning,15,true,"right")
    elseif d.source.kind=="victron_mcp" and clock.valid and t.fetched then
        text(g,462,583,265,T("Totals").." · "..readerTime(t.fetched,clock),15,false,"right")
    elseif str(t.updated_at) then
        local tm=t.updated_at:match("T(%d%d:%d%d)")
        if tm then text(g,462,583,265,T("Totals").." · "..tm.." UTC",15,false,"right") end
    end
    local h=asleep and 95 or 59
    rect(g,11,598,458,2*h+1,10,2)
    line(g,239,599,239,597+2*h,1); line(g,12,598+h,467,598+h,1)
    local titles={"Solar","Consumed","From grid","To grid"}
    for i,k in ipairs({"solar_kwh","consumed_kwh","from_grid_kwh","to_grid_kwh"}) do
        local x,y=30+229*((i-1)%2),(asleep and 622 or 613)+h*((i-1)//2)
        text(g,x,y,195,T(titles[i]),asleep and 21 or 17,false,"left")
        text(g,x,y+(asleep and 39 or 26),202,unit(number(t[k]),"%.1f"," kWh"),asleep and 34 or 26,true,"left")
    end
end
function B.draw(ctx,g,a,locked)
    local d=a.d
    local clock=ctx.clock:now()
    local function V(k) return B.val(d,k) end
    local function T(k) return ctx.i18n:t(k) end
    local focus=not locked and a.focus
    local asleep=locked and a.link and a.link.qrLogin
    local remaining,warning
    if a.link and a.link.qrLogin then
        if not locked then remaining=a.link:due(ctx) end
        if a.err or a.cached or (a.age and a.age>=180) then warning=B.stamp(ctx,a)
        elseif not a.age and not locked then warning=T("Time unknown") end
    end
    g:clear()
    header(ctx,g,a,T,remaining,asleep,clock)
    for i=1,4 do
        local b=B.boxes[i]
        local x,y=b[1],b[2]
        rect(g,x,y,b[3],b[4],10,focus==i and 4 or 2)
        if focus==i then rect(g,x+5,y+5,b[3]-10,b[4]-10,6,1) end
        icon(g,B.icons[i],x+31,y+27)
        local label=T(B.names[i])
        if i==4 then
            local _,w=ink.font(label,19,146,true)
            if w>146 then label=T("AC loads"):upper() end
            text(g,x+54,y+26,146,label,19,true,"left")
        else
            text(g,x+61,y+26,140,label,23,true,"left")
        end
        if not locked then icon(g,"next",x+208,y+26) end
    end
    solar(g,a,V,T); battery(g,d,V,T); grid(g,a,V,T); loads(g,a,V,T)
    today(g,d,T,warning,asleep,clock)
    if asleep then return end
    if locked then
        text(g,240,750,445,T("Unlock to view details"),19,true)
    else
        ink.button(g,11,730,224,B.height(a,5),T("Details"),focus==5)
        ink.button(g,245,730,224,B.height(a,6),T("Settings"),focus==6,true)
    end
    if not remaining then text(g,240,783,451,B.stamp(ctx,a),15) end
end
return B
