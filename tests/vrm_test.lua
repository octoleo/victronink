-- Exercise the reader's REST adapter without a network, token or device clock.
package.path="reader/?.lua;"..package.path
local vrm=require("lib.vrm")
local null={} -- ctx.json.null is a distinct, truthy value in the XTApp host.
local function row(code,value,stamp)
    return {code=code,rawValue=value,timestamp=stamp}
end
local function live(rows,fields)
    local site=fields or {}
    site.idSite,site.extended="42",rows
    return vrm.live({records={site}},7,42)
end
local function check(d,expected)
    for name,n in pairs(expected) do
        local m=d.metrics[name]
        assert(m and m.quality=="available" and math.abs(m.value-n)<0.001,
            name.." expected "..n..", got "..tostring(m and m.value))
    end
end

-- Site IDs arrive both as numbers and strings. Keep VRM account details out
-- of the picker and retain the first label when a site is repeated.
assert(vrm.id("42")==42 and vrm.id(2147483647)==2147483647)
for _,v in ipairs({0,-1,1.5,2147483648,math.huge,0/0,true,null,"","NaN","7/1","1e3","0x10","5.0"}) do
    assert(not vrm.id(v))
end
local sites=assert(vrm.sites({records={
    {idSite="42",name="  Main\nHouse  ",identifier="omit",notes="omit"},
    {idSite=42,name="Duplicate"},{idSite=17,name=null},{idSite=18,name=string.rep("家",70)}
}}))
assert(#sites==3 and sites[1].id==42 and sites[1].name=="Main House")
assert(not sites[1].identifier and not sites[1].notes)
assert(sites[2].name=="VRM 17" and utf8.len(sites[3].name)==64)
assert(#vrm.sites({records={}})==0)
assert(not vrm.sites({}) and not vrm.sites({records={{idSite=0}}}))
assert(not vrm.live({records={{idSite=41,extended={row("bs",63)}}}},7,42))
assert(not vrm.live({records={{idSite=42}}},7,42))

-- Summary values already include the phase readings. Battery charge power
-- takes precedence over a voltage/current estimate, including at zero.
local d=assert(live({
    row("solar_yield",8400),row("Pdc","5200"),row("Pi",3100),row("P",100),
    row("from_to_grid","-4800"),row("g1",50),row("consumption",2400),row("a1",900),
    row("bs","86"),row("bp",1200),row("bv","53.2"),row("bc","22.6"),
    row("generator",0),row("gs1",100),row("dc",-72),
    {code="bst",rawValue=null,textValue="charging"},
    {code="st",formattedValue="ESS"},{code="ss",rawValue=3,textValue=" Bulk "},
    {code="S",textValue=null,formattedValue="Inverting"},
    row("lt",1),row("lg",2)
},{name="Home",last_timestamp="1709210096",timezone_offset="7200",
    pvMax=10000,alarm=false,identifier="omit",notes="omit"}))
check(d,{pv_power_w=8400,pv_dc_w=5200,pv_ac_w=3200,grid_power_w=-4800,
    ac_loads_w=2400,battery_soc_percent=86,battery_voltage_v=53.2,
    battery_current_a=22.6,battery_power_w=1200,generator_power_w=0,dc_system_w=-72})
assert(d.site.id==42 and d.site.name=="Home" and d.site.offset==7200 and d.site.solar_kw==10)
assert(d.binding_revision=="7/42" and not d.site.identifier and not d.site.notes)
assert(not d.metrics.lt and not d.metrics.lg and not d.site.extended)
assert(d.source.timestamp==1709210096 and d.source.latest_value_at=="2024-02-29T12:34:56Z")
assert(d.states.battery_state=="charging" and d.states.system_state=="Bulk")
assert(d.states.inverter_charger_state=="Inverting" and d.states.has_alarm==false)

local phases=assert(live({
    row("P",100),row("P2",200),row("P3",300),row("Pi",10),row("Pi2",20),row("Pi3",30),
    row("Pj",1),row("Pj2",2),row("Pj3",3),row("Pdc",1000),
    row("g1",450),row("g2",-200),row("g3",5),
    row("a1",11),row("a2",22),row("a3",33),row("gs1",2),row("gs2",3),row("gs3",4),
    row("i1",1),row("i2",2),row("i3",3),row("o1",10),row("o2",20),row("o3",30),
    row("bv",52),row("bc","-2.5"),{code="st",formattedValue="ESS"}
},{num_alarms=2,alarm=false,timezone_offset=-12600}))
check(phases,{pv_ac_w=666,pv_dc_w=1000,pv_power_w=1666,grid_power_w=255,
    ac_input_w=6,ac_output_w=60,ac_loads_w=66,generator_power_w=9,battery_power_w=-130})
assert(phases.states.has_alarm and phases.states.system_state=="ESS")
assert(phases.site.offset==-12600 and not phases.source.latest_value_at)
assert(live({row("Pdc",20)},{num_alarms=0}).states.has_alarm==false)
assert(live({row("P",20)},{current_alarms={"Warning"},alarm=false}).states.has_alarm)
assert(live({row("bs",100)},{alarm=true,num_alarms=0}).states.has_alarm)

-- Null, false and an unsupplied device's empty zero differ from actual zero.
local blank={code="generator",rawValue="0",formattedValue="",formatWithUnit=""}
assert(not live({blank,row("bs",101),row("bp",false),row("consumption",null),
    row("bv","unknown"),row("bc",math.huge),row("dc",0/0),row("other",123)}))
local zero=assert(live({blank,row("Pdc",0),row("from_to_grid",0),row("g1",100),
    row("bc",2),row("bv",50),row("bp",0),row("bs",0),row("consumption",false)},
    {timezone_offset=50401,pvMax=0,last_timestamp=0}))
check(zero,{pv_power_w=0,grid_power_w=0,battery_power_w=0,battery_soc_percent=0})
assert(not zero.metrics.generator_power_w and not zero.metrics.ac_loads_w)
assert(zero.states.has_alarm==nil and not zero.site.offset and not zero.site.solar_kw)
assert(not zero.source.timestamp and not zero.source.latest_value_at)
local latest=assert(live({row("bs","14","130"),row("bs",32,129),
    row("P",145,121),row("P",180,122),row("bp",40,101),row("bp",null,102)}))
check(latest,{battery_soc_percent=14,pv_power_w=180})
assert(not latest.metrics.battery_power_w and not latest.metrics.pv_dc_w)

-- UTC leap day, east and west of Greenwich, year rollover and exact midnight.
local now=1709210096
local day=1709157600
assert(vrm.midnight(now,7200)==day and vrm.midnight(day,7200)==day)
assert(vrm.midnight(day-1,7200)==day-86400)
assert(vrm.midnight(now,20700)==1709144100 and vrm.midnight(now,-12600)==1709177400)
assert(vrm.midnight(1798766100,7200)==1798754400 and vrm.midnight(1798766100,0)==1798761600)
assert(not vrm.midnight(now,nil) and not vrm.midnight(nil,0))
local stats={totals={total_solar_yield="42.6",total_consumption=17.8,
    grid_history_from=0,grid_history_to=18.4,bs=9999}}
local today=assert(vrm.today(stats,day,now,7200))
assert(today.solar_kwh==42.6 and today.consumed_kwh==17.8)
assert(today.from_grid_kwh==0 and today.to_grid_kwh==18.4 and not today.bs)
assert(today.day==day and today.fetched==now and today.offset==7200)
assert(today.updated_at=="2024-02-29T12:34:56Z")
local partial=assert(vrm.today({totals={total_solar_yield=false,total_consumption=null,
    grid_history_from=-1,grid_history_to="0"}},day,now,7200))
assert(not partial.solar_kwh and not partial.consumed_kwh and not partial.from_grid_kwh)
assert(partial.to_grid_kwh==0)
assert(not vrm.today({totals={total_consumption=false,bv=800}},day,now,7200))
assert(not vrm.today({records={}},day,now,7200))

-- A known midnight stays fixed through every refresh on a 23h or 25h day,
-- even after the first response has saved the new UTC offset.
local function transition(start,change,finish,before,after)
    local prior={day=start,offset=before}
    local first=vrm.midnight(change,after,prior)
    assert(first==start)
    local refreshed=assert(vrm.today(stats,first,change,after))
    assert(vrm.midnight(change+900,after,refreshed)==start,"midnight moved on second refresh")
    assert(vrm.midnight(finish-1,after,refreshed)==start)
    assert(vrm.midnight(finish,after,refreshed)==finish)
end
transition(1774738800,1774746060,1774821600,3600,7200)
transition(1792879200,1792890060,1792969200,7200,3600)
print("VRM reader mapping tests passed")
