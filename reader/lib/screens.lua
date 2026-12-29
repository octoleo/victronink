local I,B=require("lib.ink"),require("lib.board")
local text,rect,line=I.text,I.rect,I.line
local S={}
local function tr(ctx) return function(k) return ctx.i18n:t(k) end end
local function scalar(s) return type(s)=="string" and s or "--" end
local function fmt(v,s) return v and string.format(s,v) or "--" end
local function date(s) return (scalar(s):gsub("T"," "):gsub("Z"," UTC")) end
local function title(g,s)
    I.rect(g,13,14,46,43,9,2)
    I.icon(g,"back",36,35)
    text(g,77,36,389,s,29,true,"left")
    line(g,14,73,466,73)
end
local function rows(g,T,list,y,h,focus)
    for i,r in ipairs(list) do
        local cy=y+(i-1)*h+h//2
        local ink=15
        if focus==i then rect(g,12,cy-h//2+2,456,h-4,7,1,true); ink=0 end
        local w=r[3] or 208
        text(g,25,cy,w,T(r[1]),19,false,"left",ink)
        text(g,452,cy,414-w,r[2],21,true,"right",ink)
        line(g,18,cy+h//2,462,cy+h//2,1)
    end
end
function S.settings(ctx,g,a)
    local T,p,l=tr(ctx),a.p,a.link
    title(g,T("Settings"))
    local function toggle(v) return T(v and "On" or "Off") end
    local function cap(v) return v>0 and string.format("%g kW",v) or T("Unset") end
    local options={
        {"Use as sleep screen",toggle(ctx.lockscreen and ctx.lockscreen:is_default()),315},
        {"Keep dashboard awake",toggle(p.awake),315},
        {"Display name",p.alias~="" and p.alias or T("Automatic"),165},
        {"Solar capacity",cap(p.solar)},{"Grid scale",cap(p.grid)},{"AC load scale",cap(p.load)},
        {l.connected and "Manage on phone" or "Connect VRM",T("Open"),257},
        {l.connected and "Disconnect reader" or "Service address",
            l.connected and T("Review") or p.url~="" and p.url:sub(9) or T("Set up"),206}
    }
    rows(g,T,options,88,67,a.focus)
    text(g,240,657,447,T(a.note or (l.busy and "Connecting..." or l.err or "Wi-Fi wakes use extra battery.")),17,true)
    text(g,240,690,446,T("Books use their own static sleep cover."),17)
    I.button(g,12,723,456,55,T("Back"),a.focus==9)
end
function S.details(ctx,g,a)
    local T,d=tr(ctx),a.d
    local function V(k) return B.val(d,k) end
    local function W(k,s) return B.power(V(k),s) end
    local i=a.detail
    title(g,i==0 and T("Details") or T(B.names[i]))
    text(g,24,105,430,B.site(d,a.p),23,true,"left")
    local t=d.today or {}
    local defs={
        [0]={{"Solar",W("pv_power_w")},{"Battery",fmt(V("battery_soc_percent"),"%.0f%%")},
            {"Grid",W("grid_power_w",true)},{"AC loads",W("ac_loads_w")},{"System",scalar(d.states.system_state)},
            {"Inverter",scalar(d.states.inverter_charger_state)},{"Latest report",date(d.source.latest_value_at),132},
            {"Totals",date(t.updated_at),123}},
        {{"Total PV power",W("pv_power_w")},{"DC solar",W("pv_dc_w")},{"AC solar",W("pv_ac_w")},
            {"Solar capacity",a.p.solar>0 and fmt(a.p.solar,"%g kW") or "--"},{"Today",fmt(t.solar_kwh,"%.1f kWh")}},
        {{"State of charge",fmt(V("battery_soc_percent"),"%.0f%%")},{"State",T(scalar(d.states.battery_state))},
            {"Power",W("battery_power_w",true)},{"Voltage",fmt(V("battery_voltage_v"),"%.1f V")},
            {"Current",fmt(V("battery_current_a"),"%+.1f A")}},
        {{"Grid",W("grid_power_w",true)},{"Voltage",fmt(V("grid_voltage_v"),"%.0f V")},
            {"Current",fmt(V("grid_current_a"),"%.1f A")},{"Frequency",fmt(V("grid_frequency_hz"),"%.1f Hz")},
            {"Generator",W("generator_power_w")},{"From grid",fmt(t.from_grid_kwh,"%.1f kWh")},
            {"To grid",fmt(t.to_grid_kwh,"%.1f kWh")}},
        {{"AC loads",W("ac_loads_w")},{"AC input",W("ac_input_w")},{"AC output",W("ac_output_w")},
            {"DC system",W("dc_system_w",true)},{"Consumed",fmt(t.consumed_kwh,"%.1f kWh")}}
    }
    rows(g,T,defs[i],133,i==0 and 54 or 62)
    if i==3 then text(g,240,593,440,T("Positive imports, negative exports"),17) end
    text(g,240,624,448,T("Dashes indicate unavailable readings."),17)
    text(g,240,662,448,B.stamp(ctx,a),17,true)
    I.button(g,12,717,222,56,T("Dashboard"),a.focus==1)
    I.button(g,246,717,222,56,T(i==4 and "Summary" or B.names[i+1]),a.focus==2)
end
function S.pair(ctx,g,a)
    local T,l=tr(ctx),a.link
    title(g,T(a.manage and "Manage on phone" or "Connect VRM"))
    local p=l.pair
    text(g,240,122,439,l.base,19,true)
    if p then
        text(g,240,175,434,T("Scan with your phone"),23,true)
        local q=p.qr
        g:image(q,240-q.width//2,346-q.width//2,{invert=ctx.device:display().dark})
        local remain=math.max(0,p.expires-(((ctx.clock:millis()-p.start_ms)&0x7fffffff)//1000))
        text(g,240,524,431,p.manage and T("Manage this reader") or p.code,34,true)
        text(g,240,579,442,T(p.manage and "Open the link once, then return here." or "Confirm the matching code on your phone."),17)
        text(g,240,629,432,T("Expires in").." "..string.format("%d:%02d",remain//60,remain%60),19)
        if l.err then text(g,240,673,449,T(l.err),17) end
    else
        text(g,240,329,449,T(l.busy and "Connecting..." or l.err or "Link expired"),23,true)
        if not l.busy then I.button(g,14,511,452,57,T("Try again"),a.focus==1) end
    end
    I.button(g,14,718,452,57,T(a.manage and "Back" or "Cancel"),a.focus==2)
end
function S.connect(ctx,g,a)
    local T,l=tr(ctx),a.link
    I.icon(g,"sun",48,48)
    text(g,82,48,383,"victronink",44,true,"left")
    line(g,16,96,464,96)
    if ctx.lock then
        text(g,240,374,442,T(l.connected and "Waiting for readings" or "Unlock to connect"),23,true)
        return
    end
    if l.connected then
        text(g,240,218,444,T("Waiting for readings"),26,true)
        text(g,240,293,440,T(l.err or "Connecting..."),19)
    else
        text(g,24,144,433,T("Connect your installation"),26,true,"left")
        local steps={"Scan the QR code with your phone","Sign in with Victron","Choose your VRM installation"}
        for i,k in ipairs(steps) do
            local y=168+i*73
            g:circle(46,y,18,{line_width=2})
            text(g,46,y,27,tostring(i),19,true)
            text(g,85,y,370,T(k),21,false,"left")
        end
        if a.note or l.err then text(g,240,450,448,T(a.note or l.err),17,true) end
    end
    I.button(g,14,489,452,62,T(l.connected and "Manage on phone" or "Connect VRM"),a.focus==1)
    I.button(g,14,577,452,62,T("Settings"),a.focus==2,true)
    line(g,16,683,464,683)
    text(g,240,717,445,T("Read-only Victron dashboard"),19,true)
    text(g,240,758,442,l.base~="" and l.base or T("Set the pairing service address to begin."),17)
end
function S.disconnect(ctx,g,a)
    local T=tr(ctx)
    title(g,T("Disconnect reader"))
    text(g,240,280,445,T("Remove this reader's access?"),23,true)
    text(g,240,333,448,T("This clears the saved readings."),19)
    if a.link.err then text(g,240,418,445,T(a.link.err),17) end
    I.button(g,12,665,222,62,T("Cancel"),a.focus==1)
    I.button(g,246,665,222,62,T("Disconnect"),a.focus==2)
end
return S
