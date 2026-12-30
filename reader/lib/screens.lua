local I,B=require("lib.ink"),require("lib.board")
local text,rect,line=I.text,I.rect,I.line
local S=require("lib.signin")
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
function S.canRefresh(l) return l.qrLogin and l.connected end
function S.settings(ctx,g,a)
    local T,p,l=tr(ctx),a.p,a.link
    title(g,T("Settings"))
    local function toggle(v) return T(v and "On" or "Off") end
    local function cap(v) return v>0 and string.format("%g kW",v) or T("Unset") end
    local paired=S.canRefresh(l)
    local options={
        {"Use as sleep screen",toggle(ctx.lockscreen and ctx.lockscreen:is_default()),315},
        {"Keep dashboard awake",toggle(p.awake),315},
        {"Display name",p.alias~="" and p.alias or T("Automatic"),165},
        {"Solar capacity",cap(p.solar)},{"Grid scale",cap(p.grid)},{"AC load scale",cap(p.load)},
        {l.connected and "Change installation" or "Connect VRM",
            paired and l.choice and l.choice.name or T(l.connected and "Choose" or "Open"),257},
        {l.connected and (paired and "Sign out" or "Disconnect reader") or S.option,T(l.connected and "Review" or S.action(l)),257}
    }
    rows(g,T,options,88,67,a.focus)
    text(g,240,657,447,T(l.busy and "Connecting..." or a.note or l.err or "Wi-Fi wakes use extra battery."),17,true)
    text(g,240,690,446,T("Books use their own static sleep cover."),17)
    I.button(g,12,723,paired and 222 or 456,55,T("Back"),a.focus==9)
    if paired then I.button(g,246,723,222,55,T("Refresh VRM"),a.focus==10) end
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
    local list=defs[i]
    if a.link.qrLogin then
        local available={}
        for _,row in ipairs(list) do
            if row[2]~="--" then available[#available+1]=row end
        end
        list=available
        if #list==0 then text(g,240,340,445,T("Unavailable"),21) end
    else
        text(g,240,624,448,T("Dashes indicate unavailable readings."),17)
    end
    rows(g,T,list,133,i==0 and 54 or 62)
    if i==3 and V("grid_power_w") then text(g,240,593,440,T("Positive imports, negative exports"),17) end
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
        if l.qrLogin and site.id==l.site then
            g:circle(13,154+(i-first)*68,5,{fill=true})
        end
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
function S.disconnect(ctx,g,a)
    local T=tr(ctx)
    title(g,T(a.link.qrLogin and "Sign out" or "Disconnect reader"))
    text(g,240,258,445,T(a.link.qrLogin and "Sign out on this reader?" or "Disconnect from Victron?"),23,true)
    S.disconnectNote(g,T,a.link)
    local note=a.note or a.link.err
    if note then text(g,240,430,445,T(note),17,true) end
    I.button(g,12,665,222,62,T("Cancel"),a.focus==1)
    I.button(g,246,665,222,62,T(a.link.qrLogin and "Sign out" or "Disconnect"),a.focus==2)
end
return S
