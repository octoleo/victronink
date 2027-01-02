-- Synthetic Victron replies. The integration tests exercise the real JSON codec.
package.path="reader/?.lua;"..package.path
local M,E=require("lib.mcp"),require("lib.energy")
local null={}
local sec,ms=1709210096,0
local sent,job,reply,docs,seq
local ctx={
    device={radios=function() return {wifi_connected=true} end},
    json={null=null,encode=function(_,v) sent=v; return "encoded" end,
        decode=function(_,s) return docs[s] end},
    clock={now=function() return {valid=true,epoch_sec=sec} end,
        millis=function() return ms end},
    net={request=function(_,req,cb)
        assert(not job,"overlapping HTTP requests")
        assert(req.url=="https://mcp.victronenergy.com/mcp" and req.method=="POST")
        assert(req.headers.authorization=="Bearer simulated")
        assert(req.headers.accept=="application/json, text/event-stream")
        assert(req.headers["content-type"]=="application/json")
        assert(not req.body:find("simulated",1,true))
        job={req=req,cb=cb}
        return job
    end}
}
local site={id=42,name="Test house"}
local live={id_site=42,data_time={time_utc="2024-02-29T12:34:56Z"},grid_power_w=-3200,
    battery_soc_percent=0,battery_power_w=-150,battery_current_a=-3,pv_power_w=4200,
    battery_voltage_v=50,ac_loads_w=1150,system_state="  Inverting\n ",battery_state="discharging",
    dc_system_w=null,attributes={{secret="omit"}},pv_ac_w=15,has_alarm=false}
local daily={id_site=42,kind="energy",interval="days",timezone="Africa/Johannesburg",
    start={time_utc="2024-02-28T22:00:00Z",time_local="2024-02-29T00:00:00+02:00"},
    ["end"]={time_utc="2024-02-29T12:34:56Z",time_local="2024-02-29T14:34:56+02:00"},
    summary_kwh={solar_production=15.5,consumption=9,grid_import=0,grid_export=6.5},
    totals={{code="Pb",kwh=500}}}
local function copy(t,values)
    local a={}
    for k,v in pairs(t) do a[k]=v end
    for k,v in pairs(values) do a[k]=v end
    return a
end

local snapshot=assert(E.live(ctx,live,"grant",site))
assert(snapshot.site.id==42 and snapshot.binding_revision=="grant/42")
assert(snapshot.source.timestamp==1709210096 and snapshot.source.latest_value_at==live.data_time.time_utc)
assert(snapshot.metrics.battery_soc_percent.value==0 and snapshot.metrics.grid_power_w.value==-3200)
assert(snapshot.metrics.ac_loads_w.value==1150 and snapshot.metrics.battery_power_w.value==-150)
assert(snapshot.states.system_state=="Inverting" and snapshot.states.battery_state=="discharging")
assert(not snapshot.metrics.dc_system_w and not snapshot.metrics.pv_ac_w and not snapshot.states.has_alarm)
assert(not snapshot.attributes and not snapshot.site.portal_id)
-- The overview contains formatted phase readings. Never add per-device
-- values again, or replace a missing channel with an inferred zero.
local function attr(code,value,device)
    return {device=device or "System overview",code=code,value=value}
end
local function measured(items,more)
    return assert(E.live(ctx,copy(live,{attributes=items,next_offset=more}),"grant",site)).metrics
end
local channels=measured({attr("Pi","1600 W"),attr("Pi2","1.2 kW"),attr("P","400 W"),
    attr("Pdc","1000 W"),attr("PVP","1000 W","Solar Charger"),attr("P","1600 W","PV Inverter"),
    attr("i1","0 W"),attr("o1","1 kW"),attr("o2","150 W")},null)
assert(channels.pv_ac_w.value==3200 and channels.pv_dc_w.value==1000)
assert(channels.pv_power_w.value==4200 and channels.ac_input_w.value==0 and channels.ac_output_w.value==1150)
local partial=measured({attr("Pi","500 W"),attr("Pi2","n/a"),attr("Pdc","0 W")})
assert(not partial.pv_ac_w and partial.pv_dc_w.value==0)
assert(not measured({attr("Pi","1 W"),attr("Pi","1 W")}).pv_ac_w)
assert(not measured({attr("Pdc","1 kWh")}).pv_dc_w)
assert(not measured({attr("Pi","300 W")},150).pv_ac_w)
local short=copy(live,{attributes={attr("Pi","300 W")},returned=2})
local incomplete=assert(E.live(ctx,short,"grant",site)).metrics
assert(not incomplete.pv_ac_w and incomplete.pv_power_w.value==4200)
assert(not measured({attr("Pdc","1200 W","Solar Charger")}).pv_dc_w)
assert(E.age(snapshot,sec+60)==60 and E.age(snapshot,sec-1)==nil)
assert(E.valid(snapshot,42) and not E.valid(snapshot,78) and not E.valid({},42))
assert(not E.live(ctx,copy(live,{id_site=41}),"grant",site))
assert(not E.live(ctx,copy(live,{id_site="42"}),"grant",site))
for _,v in ipairs({false,"100",0/0,math.huge}) do
    assert(not E.live(ctx,copy(live,{grid_power_w=v}),"grant",site))
end
for _,v in ipairs({"2023-02-29T12:00:00Z","2024-03-01T24:00:00Z","2024-04-31T01:01:01Z",
        "2024-02-29 14:00:00","2024-02-29T14:00:00+02:00","2024-02-29T00:00:00Zextra",false}) do
    assert(not E.live(ctx,copy(live,{data_time={time_utc=v}}),"grant",site))
end
local unknown=assert(E.live(ctx,copy(live,{data_time=null,battery_soc_percent=101}),"grant",site))
assert(not unknown.metrics.battery_soc_percent and not E.age(unknown,sec))
local msTime={time_utc="2024-02-29T12:34:56.123+00:00"}
assert(E.live(ctx,copy(live,{data_time=msTime}),"grant",site).source.timestamp==sec)
assert(E.id(1)==1 and E.id(2147483647)==2147483647)
for _,v in ipairs({null,true,0,-5,1.1,0/0,math.huge,2147483648,"12"}) do assert(not E.id(v)) end

snapshot.today=assert(E.today(ctx,daily,42,sec))
local t=snapshot.today
assert(t.to_grid_kwh==6.5 and t.from_grid_kwh==0 and t.consumed_kwh==9 and t.solar_kwh==15.5)
assert(t.day==1709157600 and t.expires_epoch==1709244000 and t.updated_at==live.data_time.time_utc)
assert(E.valid(snapshot,42))
assert(not E.today(ctx,daily,42,t.expires_epoch))
for _,change in ipairs({{id_site=41},{interval="hours"},{kind="solar"},{summary_kwh={}},
    {start={time_utc="2024-02-28T21:00:00Z",time_local=daily.start.time_local}},
    {["end"]={time_utc="2024-03-01T15:00:00Z",time_local="2024-03-01T17:00:00+02:00"}},
    {summary_kwh={consumption=-1,grid_import=math.huge,grid_export=null}}}) do
    assert(not E.today(ctx,copy(daily,change),42,sec))
end
local only=E.today(ctx,copy(daily,{summary_kwh={grid_import=0.1}}),42,sec)
assert(only.from_grid_kwh==0.1 and not only.to_grid_kwh and not only.solar_kwh)
E.age(snapshot,t.expires_epoch-1)
assert(snapshot.today.solar_kwh)
E.age(snapshot,t.expires_epoch)
assert(not next(snapshot.today))
-- On clock-change days, the UTC offset at local midnight can differ from now.
local function transition(start,startLocal,finish,finishLocal,now,expiry)
    local day=E.today(ctx,copy(daily,{timezone="Europe/Berlin",
        start={time_utc=start,time_local=startLocal},["end"]={time_utc=finish,time_local=finishLocal}}),42,now)
    assert(day and day.expires_epoch==expiry)
end
transition("2024-03-30T23:00:00Z","2024-03-31T00:00:00+01:00",
    "2024-03-31T15:00:00Z","2024-03-31T17:00:00+02:00",1711897200,1711922400)
transition("2024-10-26T22:00:00Z","2024-10-27T00:00:00+02:00",
    "2024-10-27T12:00:00Z","2024-10-27T13:00:00+01:00",1730030400,1730070000)

local link
local function reset()
    assert(not job)
    link={user="grant"}
    docs,seq,reply,sent,ms={},0,nil,nil,0
end
local function done(c,data,err,status,failedPart)
    assert(c==ctx and not link.busy and not link.pending)
    reply={data=data,err=err,status=status,failedPart=failedPart}
end
local function respond(status,body,headers,extra)
    local cb=job.cb
    job=nil
    cb(ctx,copy({ok=true,status=status,body=body,bytes=#body,headers=headers or {}},extra or {}))
end
local function doc(data,key)
    seq=seq+1
    key=key or "msg"..seq
    docs[key]=data
    return key
end
local function rpc(id,result) return {id=id,jsonrpc="2.0",result=result} end
local function success(data)
    respond(200,doc(rpc(sent.id,{structuredContent=data})))
end
local function initialize(sid)
    assert(job.req.body:find('"method":"initialize"',1,true))
    assert(job.req.body:find('"capabilities":{}',1,true))
    assert(not job.req.headers["mcp-session-id"])
    respond(200,doc(rpc(1,{protocolVersion="2025-11-25",capabilities={tools={}}})),
        {["mcp-session-id"]=sid,["content-type"]="application/json; charset=utf-8"})
    assert(job.req.body:find("notifications/initialized",1,true))
    assert(job.req.headers["mcp-session-id"]==sid)
    assert(job.req.headers["mcp-protocol-version"]=="2025-11-25")
    respond(202,"")
    assert(job.req.headers["mcp-session-id"]==sid)
end
local function list() M.list(ctx,link,"simulated",done) end
local function refresh(previous) M.refresh(ctx,link,"simulated",site,previous,done) end
local page={installations={{id_site=42,name="Test\nhouse",portal_id="omit"}},next_offset=1}
reset()
list()
initialize("session-one")
assert(sent.method=="tools/call" and sent.id==2 and sent.params.name=="list_installations")
assert(sent.params.arguments.offset==0 and not sent.params.arguments.include_status)
success(page)
assert(sent.params.arguments.offset==1 and sent.id==3)
local second={installations={{id_site=42,name="duplicate"},{id_site=23,name="Wind"}},next_offset=null}
-- Ignore keepalives, notification events and unmatched IDs, and allow multiline data.
doc(rpc(3,{content={{type="text",text=doc(second)}}}),"split\nmessage")
local body=": hi\r\n\r\ndata: "..doc({jsonrpc="2.0",method="notifications/progress"}).."\r\n\r\n"..
    "data: "..doc(rpc(2,{})).."\n\nevent: message\ndata: split\ndata:message\n\n"
respond(200,body,{["content-type"]="text/event-stream; charset=utf-8"})
local sites=assert(reply.data)
assert(#sites==2 and sites[1].id==42 and sites[1].name=="Test house" and not sites[1].portal_id)
assert(sites[2].id==23)
refresh()
assert(sent.params.name=="get_live_status" and sent.params.arguments.id_site==42)
assert(sent.params.arguments.filter=="System overview")
success(live)
local args=sent.params.arguments
assert(sent.params.name=="get_energy_stats" and args.id_site==42 and args.period=="today")
assert(args.kind=="energy" and args.interval=="days")
success(daily)
local cached=assert(reply.data)
assert(cached.today.solar_kwh==15.5)
sec=sec+60
refresh(cached)
success(live)
assert(sent.params.name=="get_energy_stats")
success(copy(daily,{summary_kwh={solar_production=16}}))
assert(not job and reply.data.today.solar_kwh==16 and reply.data.today.fetched==sec)
sec=sec+60
refresh(cached)
success(live)
respond(429,"private error",{["retry-after"]="120"})
assert(link.retryAt==sec+120 and reply.status==429 and reply.err=="VRM busy")
assert(reply.data.metrics.pv_power_w.value==4200 and reply.data.today.solar_kwh==15.5)
link.retryAt=nil
refresh(copy(cached,{binding_revision="other/42"}))
success(live)
respond(200,"not JSON")
assert(reply.data and not next(reply.data.today))
refresh()
respond(404,"")
initialize("session-two")
success(live)
respond(401,"unauthorized")
assert(not reply.data and reply.status==401)

-- A partial response can update only the matching section, with its own
-- timestamp. Keep valid totals until the installation's midnight.
refresh(cached)
respond(200,"bad live reply")
assert(sent.params.name=="get_energy_stats")
success(copy(daily,{summary_kwh={solar_production=17}}))
assert(reply.err and reply.failedPart=="live" and reply.data.source.timestamp==1709210096)
assert(reply.data.today.solar_kwh==17 and reply.data.today.fetched==sec)
refresh(reply.data)
success(copy(live,{pv_power_w=5500}))
respond(200,"bad daily reply")
assert(reply.err and reply.failedPart=="today" and reply.data.metrics.pv_power_w.value==5500 and reply.data.today.solar_kwh==17)
local saved=sec
sec=reply.data.today.expires_epoch-1
refresh(reply.data)
success(live)
sec=sec+1
success(daily)
assert(reply.err and not next(reply.data.today))
sec=saved

-- Both requests run on the same cadence. Timeouts and offline responses
-- count from the start of the poll, even after consecutive failures.
local Link=require("lib.link")
reset()
setmetatable(link,Link)
link.connected,link.site,link.choice,link.remember=true,site.id,site,false
link.grant={access="simulated",expires=sec+3600}
local function poll(manual) return link:refresh(ctx,function() end,manual) end
assert(poll())
initialize("first")
success(live); success(daily)
assert(link:due(ctx)==60 and not poll())
sec=sec+60
assert(poll() and sent.params.name=="get_live_status")
sec=sec+6
assert(link:due(ctx)==54 and not poll(true))
local function offline() respond(0,"",{},{ok=false,err="no_network"}) end
offline()
assert(sent.params.name=="get_energy_stats")
sec=sec+5
offline()
assert(link.err=="Reader offline" and link.snapshot.today.solar_kwh==15.5 and link:due(ctx)==49)
for _=1,3 do
    sec=sec+link:due(ctx)
    assert(poll() and job.req.body:find('"method":"initialize"',1,true))
    offline()
    assert(link:due(ctx)==60 and not poll())
end
sec=sec+60
assert(poll())
initialize("recovered")
success(live); success(daily)
assert(not link.err and link:due(ctx)==60 and poll(true))
initialize("manual")
respond(429,"",{["retry-after"]="180"})
assert(link:due(ctx)==180 and not job and not poll(true))
sec=sec+180
local clock=ctx.clock.now
ctx.clock.now=function() return {valid=false} end
ms=2147483000
assert(poll() and not job and link.err=="Set the reader clock" and link:due(ctx)==60)
ms=(ms+31000)&0x7fffffff
assert(link:due(ctx)==29 and not poll())
ctx.clock.now=clock
-- A faster Wi-Fi join on the next scheduled wake leaves a 58-second gap
-- between callbacks, even though the host wakes exactly once a minute.
ctx.lock={net=true,reason="timer"}
sec=sec-sec%60+64
link.startedMs,link.mcp=nil,nil
assert(poll())
initialize("wake-one")
success(live); success(daily)
sec=sec+58
link.startedMs,link.mcp=nil,nil
assert(poll())
initialize("wake-two")
respond(503,"",{["retry-after"]="120"})
assert(link:due(ctx)==120 and not poll())
ctx.lock=nil
sec=saved

for _,bad in ipairs({{next_offset=0},{next_offset=1.5},{installations={{id_site=-1}}},
        {offset=123},{installations=null},{installations={id_site=42}},
        {truncated=true,next_offset=null}}) do
    reset(); list(); initialize()
    success(copy(page,bad))
    assert(reply.err=="Invalid VRM response" and not reply.data)
end
reset(); list(); initialize()
success(page); success(page)
assert(reply.err and not reply.data)
reset(); list(); initialize()
respond(200,doc(rpc(700,{structuredContent=page})))
assert(reply.err and not reply.data)
reset(); list(); initialize()
respond(200,doc(rpc(2,{isError=true,structuredContent=page})))
assert(reply.err and not reply.data)
reset(); list(); initialize()
respond(200,doc(rpc(2,{structuredContent=page})),{},{bytes=999})
assert(reply.err and not reply.data)
reset(); list()
respond(200,doc(rpc(1,{protocolVersion="2025-11-25"})),{["mcp-session-id"]="bad\nsession"})
assert(not reply.data and reply.err)
reset(); list()
respond(302,"",{location="https://example.invalid/"})
assert(reply.err and not job)
reset(); list()
respond(200,"",{},{ok=false,err="no_network"})
assert(reply.err=="Reader offline")
reset(); list()
respond(403,"private details")
assert(reply.status==403 and reply.err=="VRM access denied")
reset(); list()
respond(200,"",{},{err="limit_exceeded"})
assert(reply.err=="VRM response too large")
reset(); list()
link.pending,link.busy=nil,false
respond(200,doc(rpc(1,{protocolVersion="2025-11-25"})))
assert(not reply and not job)
-- On first connection, a missing live response must not discard valid totals.
reset()
refresh()
initialize()
respond(0,"",{},{ok=false,err="timeout"})
assert(sent.params.name=="get_energy_stats")
success(daily)
assert(reply.failedPart=="live" and reply.data.today.solar_kwh==15.5)
assert(E.valid(reply.data,site.id) and not E.valid(reply.data,99))
assert(not next(reply.data.metrics) and not reply.data.source.timestamp)
assert(not E.valid(E.snapshot("grant",site),site.id))
assert(not E.valid(copy(reply.data,{today={fetched=sec,expires_epoch=sec+60}}),site.id))

-- A slow handshake used to leave no time for Today after 19 s. Use the
-- remaining wake budget without borrowing time from the next minute.
reset()
ctx.lock={net=true}
refresh()
ms=11000
initialize()
assert(job.req.timeout_ms==11000)
ms=19000
success(live)
assert(sent.params.name=="get_energy_stats" and job.req.timeout_ms==7000)
success(daily)
assert(not reply.err and reply.data.today.fetched==sec)
reset()
link.wakeStarted=0
ms=6500 -- time spent renewing the grant before MCP
refresh()
initialize()
assert(job.req.timeout_ms==15500)
ms=25500
success(live)
assert(not job and reply.data and not next(reply.data.today))
assert(reply.err=="Refresh incomplete" and reply.failedPart=="today")
reset()
refresh(cached)
initialize()
ms=25500
success(live)
assert(not job and reply.data.today==cached.today and reply.err=="Refresh incomplete")
ctx.lock=nil
reset(); list()
respond(400,doc({jsonrpc="2.0",id=1,error={code=-32022}}))
assert(job.req.headers["mcp-method"]=="tools/call" and job.req.headers["mcp-name"]=="list_installations")
assert(job.req.headers["mcp-protocol-version"]=="2026-07-28")
assert(job.req.body:find('"io.modelcontextprotocol/clientCapabilities":{}',1,true))
respond(200,doc(rpc(2,{structuredContent=second})))
assert(#reply.data==2)
print("MCP protocol, daily totals and reader mapping tests passed")
