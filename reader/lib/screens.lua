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
        {l.connected and "Change installation" or "Connect VRM",T(l.connected and "Choose" or "Open"),257},
        {l.connected and "Disconnect reader" or "VRM access token",T(l.connected and "Review" or l.configId and "Studio" or "Set up"),257}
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
function S.sites(ctx,g,a)
    local T,l=tr(ctx),a.link
    local sites,first,list=l.sites or {},a.start or 1,{}
    title(g,T("Choose installation"))
    text(g,25,97,290,T("Installation"),17,true,"left")
    text(g,452,97,124,T("VRM ID"),17,true,"right")
    line(g,18,119,462,119,1)
    for i=first,math.min(first+6,#sites) do
        local site=sites[i]
        list[#list+1]={site.name,tostring(site.id),290}
    end
    -- Names come from the account. Even a site named "Grid" must stay literal.
    rows(g,function(name) return name end,list,120,68,a.focus)
    local note=a.note or (l.busy and "Connecting..." or l.err)
    if not note and #sites==0 then note="No installations found" end
    if note then text(g,240,624,448,T(note),17,true) end
    if #sites>7 then
        text(g,240,659,448,string.format("%d / %d",(first-1)//7+1,(#sites+6)//7),19,true)
        I.button(g,12,690,222,60,T("Previous"),a.focus==#list+1)
        I.button(g,246,690,222,60,T("Next"),a.focus==#list+2)
    end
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
    if l.connected or l.configId then
        local heading=l.connected and "Waiting for readings" or "Connect your installation"
        text(g,240,218,444,T(heading),26,true)
        local note=a.note or (not l.busy and l.err)
        if note then text(g,240,293,440,T(note),19) end
        if l.configId and (note=="Token rejected by VRM" or note=="Enter a valid VRM token" or note=="VRM access denied") then
            text(g,240,357,440,T("Change the token in Studio."),19)
        end
    else
        text(g,24,144,433,T("Connect your installation"),26,true,"left")
        local steps={"Create a personal token in VRM","Enter the token on this reader","Choose your VRM installation"}
        for i,k in ipairs(steps) do
            local y=168+i*73
            g:circle(46,y,18,{line_width=2})
            text(g,46,y,27,tostring(i),19,true)
            text(g,85,y,370,T(k),21,false,"left")
        end
        text(g,240,450,448,T(a.note or l.err or "Never enter your VRM password."),17,true)
    end
    local action=l.configId and "Connect VRM" or "Enter VRM token"
    if l.busy then action="Connecting..."
    elseif l.connected or l.retryKey or (l.configId and l.err) then action="Try again" end
    I.button(g,14,489,452,62,T(action),a.focus==1)
    I.button(g,14,577,452,62,T("Settings"),a.focus==2,true)
    line(g,16,683,464,683)
    text(g,240,717,445,T("Read-only Victron dashboard"),19,true)
    text(g,240,758,442,T(l.configId and "Token supplied by Studio" or "Your token is saved on this reader."),17)
end
function S.disconnect(ctx,g,a)
    local T=tr(ctx)
    title(g,T("Disconnect reader"))
    text(g,240,258,445,T("Disconnect from Victron?"),23,true)
    text(g,240,319,448,T(a.link.configId and "Clears readings. The app keeps the token."
        or "This removes the saved token and readings."),19)
    text(g,240,364,448,T("Revoke the token separately in VRM."),19)
    local note=a.note or a.link.err
    if note then text(g,240,430,445,T(note),17,true) end
    I.button(g,12,665,222,62,T("Cancel"),a.focus==1)
    I.button(g,246,665,222,62,T("Disconnect"),a.focus==2)
end
return S
