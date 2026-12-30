-- Only these fields cross the boundary from VRM into the reader's cache.
-- API v2 returns numbers and numeric strings. Missing measurements may be
-- null, false or a zero with both its format and display value blank.
local V={}
local function number(v)
    if type(v)=="string" then v=tonumber(v) end
    if type(v)=="number" and v>-1e10 and v<1e10 then return v end
end
function V.id(v)
    if type(v)=="string" and not v:match("^%d+$") then return end
    local n=number(v)
    if n and n>0 and n<=2147483647 then return math.tointeger(n) end
end
local function label(s)
    if type(s)~="string" or #s>1024 then return end
    s=s:gsub("%c"," "):match("^%s*(.-)%s*$")
    if s~="" then return s:sub(1,(utf8.offset(s,65) or (#s+1))-1) end
end
function V.sites(response)
    local list,seen={},{}
    if type(response.records)~="table" or (next(response.records) and not response.records[1]) then return end
    for _,r in ipairs(response.records) do
        local id=type(r)=="table" and V.id(r.idSite)
        if not id then return end
        if not seen[id] then
            seen[id]=true
            list[#list+1]={id=id,name=label(r.name) or ("VRM "..id)}
        end
    end
    return list
end

-- The XTApp sandbox has no os.date. Keep epoch calculations in integer
-- seconds (device floats cannot represent current Unix times precisely).
local months={31,28,31,30,31,30,31,31,30,31,30,31}
local function utc(t)
    if not t then return end
    local y,m,d=1970,1,t//86400
    local function leap() return y%4==0 and (y%100~=0 or y%400==0) end
    while d>=(leap() and 366 or 365) do
        d=d-(leap() and 366 or 365)
        y=y+1
    end
    for i,n in ipairs(months) do
        if i==2 and leap() then n=29 end
        if d<n then m=i; break end
        d=d-n
    end
    return string.format("%04d-%02d-%02dT%02d:%02d:%02dZ",y,m,d+1,t//3600%24,t//60%60,t%60)
end
local function sum(values,...)
    local total
    for _,code in ipairs({...}) do
        local v=values[code]
        if v then total=(total or 0)+v end
    end
    return total
end
local function attributeValues(rows)
    local v,states,stamps={},{},{}
    for _,r in ipairs(rows) do
        if type(r)=="table" and type(r.code)=="string" then
            local k=r.code
            local stamp=V.id(r.timestamp) or 0
            if stamp>=(stamps[k] or 0) then
                stamps[k]=stamp
                local n=number(r.rawValue)
                if n==0 and r.formatWithUnit=="" and r.formattedValue=="" then n=nil end
                v[k]=n
                if k=="bst" or k=="ss" or k=="st" or k=="S" then
                    states[k]=label(r.textValue) or label(r.formattedValue)
                end
            end
        end
    end
    return v,states
end
local function measurements(v)
    local m={}
    local function set(k,n)
        if number(n) then m[k]={value=n,quality="available"} end
    end
    -- The summary includes all phases. Never add individual phases to it.
    local ac=sum(v,"P","P2","P3","Pi","Pi2","Pi3","Pj","Pj2","Pj3")
    set("pv_ac_w",ac)
    set("pv_dc_w",v.Pdc)
    set("pv_power_w",v.solar_yield or (ac and ac+(v.Pdc or 0)) or v.Pdc)
    set("grid_power_w",v.from_to_grid or sum(v,"g1","g2","g3"))
    set("ac_loads_w",v.consumption or sum(v,"a1","a2","a3"))
    set("ac_input_w",sum(v,"i1","i2","i3"))
    set("ac_output_w",sum(v,"o1","o2","o3"))
    set("generator_power_w",v.generator or sum(v,"gs1","gs2","gs3"))
    set("dc_system_w",v.dc)
    if v.bs and v.bs>=0 and v.bs<=100 then set("battery_soc_percent",v.bs) end
    set("battery_voltage_v",v.bv)
    set("battery_current_a",v.bc)
    set("battery_power_w",v.bp or (v.bv and v.bc and v.bv*v.bc))
    return m
end

function V.live(response,uid,site)
    local r=type(response.records)=="table" and response.records[1]
    if type(r)~="table" or V.id(r.idSite)~=site or type(r.extended)~="table" then return end
    local values,text=attributeValues(r.extended)
    local m=measurements(values)
    if not next(m) then return end
    local alarm
    if type(r.alarm)=="boolean" then alarm=r.alarm end
    local count=number(r.num_alarms)
    if count and count>=0 and (count>0 or alarm==nil) then alarm=count>0 end
    if type(r.current_alarms)=="table" and #r.current_alarms>0 then alarm=true end
    local offset=number(r.timezone_offset)
    if offset and math.abs(offset)<=50400 then offset=math.tointeger(offset) else offset=nil end
    local reported=V.id(r.last_timestamp)
    local peak=number(r.pvMax)
    return {
        binding_revision=uid.."/"..site,
        site={id=site,name=label(r.name) or ("VRM "..site),offset=offset,
            solar_kw=peak and peak>0 and peak<=9999000 and peak/1000 or nil},
        source={kind="vrm",timestamp=reported,latest_value_at=utc(reported)},
        metrics=m, states={battery_state=text.bst,system_state=text.ss or text.st,
            inverter_charger_state=text.S,has_alarm=alarm},
        today={}
    }
end

-- Use an explicit local-midnight interval. A rolling 24-hour total would
-- include energy from yesterday. Preserve the known start on offset changes.
function V.midnight(now,offset,prior)
    if not now or offset==nil then return end
    local second=(now%86400+offset)%86400
    local start=now-second
    if prior and prior.day and prior.day<=now and
        math.abs(start-prior.day)<=7200 then return prior.day end
    return start
end
function V.today(response,start,now,offset)
    local t=response.totals
    if type(t)~="table" then return end
    local function energy(v)
        local n=number(v)
        if n and n>=0 then return n end
    end
    local today={
        solar_kwh=energy(t.total_solar_yield),consumed_kwh=energy(t.total_consumption),
        from_grid_kwh=energy(t.grid_history_from),to_grid_kwh=energy(t.grid_history_to)
    }
    if not next(today) then return end
    today.day,today.offset,today.fetched,today.updated_at=start,offset,now,utc(now)
    return today
end
return V
