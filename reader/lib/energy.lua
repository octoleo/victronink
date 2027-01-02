-- Keep only measured fields and display metadata in the reader's cache.
local E={}
function E.id(v)
    if type(v)=="number" and v>0 and v<=2147483647 then return math.tointeger(v) end
end
local function number(v)
    return type(v)=="number" and v>-1e10 and v<1e10
end
local function label(s)
    if type(s)~="string" or #s>1024 or not utf8.len(s) then return end
    s=s:gsub("%c"," "):match("^%s*(.-)%s*$")
    if s~="" then return s:sub(1,(utf8.offset(s,65) or (#s+1))-1) end
end

function E.page(ctx,data,offset,limit,sites,seen)
    local rows=data.installations
    if type(rows)~="table" or rows==ctx.json.null or #rows>limit or (next(rows) and not rows[1])
        or (data.offset~=nil and data.offset~=offset)
        or (data.returned~=nil and data.returned~=#rows) then return end
    for _,v in ipairs(rows) do
        local id=type(v)=="table" and E.id(v.id_site)
        if not id then return end
        if not seen[id] then
            seen[id]=true
            sites[#sites+1]={id=id,name=label(v.name) or ("VRM "..id)}
        end
    end
    local n=data.next_offset
    if n==nil or n==ctx.json.null then
        if data.truncated~=true then return false end
    elseif E.id(n) and n>offset and #rows>0 then return n end
end

-- No OS date library on the reader. Use integer seconds throughout, including
-- the local offset Victron supplies for each timestamp (which may change).
local months={31,28,31,30,31,30,31,31,30,31,30,31}
local function days(y,m)
    if m==2 and y%4==0 then return 29 end -- 1970..2038
    return months[m]
end
local function stamp(s)
    if type(s)~="string" or #s>48 then return end
    local y,m,d,h,i,t,z=s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)(.*)$")
    if not y then return end
    y,m,d,h,i,t=tonumber(y),tonumber(m),tonumber(d),tonumber(h),tonumber(i),tonumber(t)
    if y<1970 or y>2038 or m<1 or m>12 or d<1 or d>days(y,m) or h>23 or i>59 or t>59 then return end
    z=z:gsub("^%.%d+","")
    local offset=0
    if z~="Z" then
        local sign,hh,mm=z:match("^([%+%-])(%d%d):(%d%d)$")
        if not sign or tonumber(mm)>59 then return end
        offset=(tonumber(hh)*3600+tonumber(mm)*60)*(sign=="-" and -1 or 1)
        if math.abs(offset)>50400 then return end
    end
    local day=365*(y-1970)+(y-1969)//4+d-1
    for month=1,m-1 do day=day+days(y,month) end
    local seconds=day*86400+h*3600+i*60+t-offset
    if E.id(seconds) then return seconds,offset end
end
local function utc(v)
    if type(v)~="table" then return end
    local seconds,offset=stamp(v.time_utc)
    if offset==0 then return seconds end
end
local function iso(t)
    local y,m,d=1970,1,t//86400
    while d>=337+days(y,2) do d=d-337-days(y,2); y=y+1 end
    while d>=days(y,m) do d=d-days(y,m); m=m+1 end
    return string.format("%04d-%02d-%02dT%02d:%02d:%02dZ",y,m,d+1,t//3600%24,t//60%60,t%60)
end

local channels={"pv_power_w","battery_soc_percent","battery_voltage_v","battery_current_a",
    "battery_power_w","grid_power_w","ac_loads_w","generator_power_w","dc_system_w"}
local states={"battery_state","system_state","inverter_charger_state"}
local totals={solar_kwh="solar_production",consumed_kwh="consumption",
    from_grid_kwh="grid_import",to_grid_kwh="grid_export"}

-- Victron returns formatted, per-phase readings alongside the numeric summary.
-- Never add a charger's or inverter's own readings to the system measurements.
local groups={
    pv_dc_w={"Pdc"}, pv_ac_w={"P","P2","P3","Pi","Pi2","Pi3","Pj","Pj2","Pj3"},
    ac_input_w={"i1","i2","i3"}, ac_output_w={"o1","o2","o3"}
}
local function watts(value)
    if type(value)~="string" or #value>40 then return end
    local amount,unit=value:match("^%s*([+-]?%d+%.?%d*)%s*(k?W)%s*$")
    local v=tonumber(amount)
    if v then
        if unit=="kW" then v=v*1000.0 end
        if number(v) then return v end
    end
end
local function overview(ctx,data,metrics)
    local rows=data.attributes
    if type(rows)~="table" or rows==ctx.json.null or #rows>150
        or (data.next_offset~=nil and data.next_offset~=ctx.json.null)
        or (data.offset~=nil and data.offset~=0) or data.truncated==true
        or (data.returned~=nil and data.returned~=#rows)
        or (data.total_matching~=nil and data.total_matching~=#rows) then return end
    local values={}
    for _,row in ipairs(rows) do
        if type(row)=="table" and row~=ctx.json.null and row.device=="System overview"
            and type(row.code)=="string" then
            local code=row.code
            -- A duplicate or malformed phase makes that total ambiguous.
            values[code]=values[code]==nil and watts(row.value) or false
        end
    end
    for name,codes in pairs(groups) do
        local sum
        for _,code in ipairs(codes) do
            local v=values[code]
            if v==false then sum=nil; break end
            if v then sum=(sum or 0.0)+v end
        end
        if number(sum) then metrics[name]={value=sum,quality="available"} end
    end
end

-- Both tools are tied to the selected installation. A first response may
-- contain only daily totals, with no measured live values or live timestamp.
function E.snapshot(user,site)
    return {
        binding_revision=user.."/"..site.id,
        site={id=site.id,name=label(site.name) or ("VRM "..site.id)},
        source={kind="victron_mcp"},metrics={},states={},today={}
    }
end

function E.live(ctx,data,user,site)
    if data.id_site~=site.id or data.data_time==nil then return end
    local stampUtc=utc(data.data_time)
    if data.data_time~=ctx.json.null and not stampUtc then return end
    local metrics,state={},{}
    for _,name in ipairs(channels) do
        local v=data[name]
        if v~=nil and v~=ctx.json.null then
            if not number(v) then return end
            if name~="battery_soc_percent" or (v>=0 and v<=100) then
                metrics[name]={value=v,quality="available"}
            end
        end
    end
    overview(ctx,data,metrics)
    if not next(metrics) then return end
    for _,name in ipairs(states) do state[name]=label(data[name]) end
    local snapshot=E.snapshot(user,site)
    snapshot.source.timestamp=stampUtc
    snapshot.source.latest_value_at=stampUtc and iso(stampUtc)
    snapshot.metrics,snapshot.states=metrics,state
    return snapshot
end

local function zone(ctx,point,seconds,tz)
    if point.time_local==nil or point.time_local==ctx.json.null then
        if tz=="UTC" or tz=="Etc/UTC" then return 0 end
        return
    end
    local localTime,offset=stamp(point.time_local)
    if localTime==seconds then return offset end
end
function E.today(ctx,data,site,now)
    if data.id_site~=site or data.kind~="energy" or data.interval~="days" or
        type(data.summary_kwh)~="table" or not E.id(now) then return end
    local start,finish=utc(data.start),utc(data["end"])
    if not start or not finish or start>now or finish<start then return end
    local first=zone(ctx,data.start,start,data.timezone)
    local last=zone(ctx,data["end"],finish,data.timezone)
    if not first or not last or (start+first)%86400~=0 then return end
    -- The start offset and the last known offset give a 23/24/25-hour day
    -- across DST changes. Never use the phone's or reader's local timezone.
    local expires=start+86400+(first-last)
    if now>=expires or finish>expires then return end
    local today={}
    for key,name in pairs(totals) do
        local v=data.summary_kwh[name]
        if number(v) and v>=0 then today[key]=v end
    end
    if not next(today) then return end
    today.day,today.expires_epoch,today.fetched,today.updated_at=start,expires,now,iso(now)
    return today
end

function E.valid(s,id)
    if type(s)~="table" or type(s.site)~="table" or s.site.id~=id or not E.id(id)
        or not label(s.site.name) or type(s.source)~="table" or s.source.kind~="victron_mcp"
        or type(s.states)~="table" or type(s.metrics)~="table"
        or type(s.today)~="table" then return false end
    if s.source.timestamp~=nil and not E.id(s.source.timestamp) then return false end
    for _,v in pairs(s.metrics) do
        if type(v)~="table" or not number(v.value) then return false end
    end
    local hasReadings=next(s.metrics)~=nil
    if next(s.today) then
        if not E.id(s.today.fetched) or not E.id(s.today.expires_epoch) then return false end
        for key in pairs(totals) do
            if s.today[key]~=nil then
                if not number(s.today[key]) or s.today[key]<0 then return false end
                hasReadings=true
            end
        end
    end
    return hasReadings
end

function E.age(s,now)
    if not s then return end
    local t=s.today
    if next(t) and (not now or now<t.fetched or now>=t.expires_epoch) then s.today={} end
    local timestamp=s.source.timestamp
    if timestamp and now and now>=timestamp then return now-timestamp end
end
return E
