-- Run from victronink with texlua tests/link_test.lua
package.path = "service/pilot/?.lua;" .. package.path
local Link = require("lib.link")
local base = "https://energy.test"
local now, ms = 1750000000, 2147483000
local null, files, values = {}, {}, {}
local active, timer, badDisk, lastQR
local ctx = {json={null=null},storage={},clock={},qr={},net={}}

-- Stub the host's JSON codec using opaque string handles.
function ctx.json:encode(t)
    values[#values+1] = t
    return tostring(#values)
end
function ctx.json:decode(s) return values[tonumber(s)] end
function ctx.storage:write(k,s)
    if badDisk then return nil,"io_error" end
    files[k]=s
    return true
end
function ctx.storage:read(k) return files[k], "not_found" end
function ctx.storage:remove(k) files[k]=nil; return true end
function ctx.clock:now() return {valid=true,epoch_sec=now} end
function ctx.clock:millis() return ms end
function ctx.qr:encode(s,opts)
    assert(opts.size<=300)
    lastQR={url=s,width=opts.size,release=function(self) self.released=true end}
    return lastQR
end
function ctx:after(delay,fn)
    assert(not self.lock and not timer and delay>0)
    timer={delay=delay, fn=fn, cancel=function() timer=nil end}
    return timer
end
function ctx.net:request(req,cb)
    assert(not active and req.timeout_ms<28000)
    active={req=req,cb=cb,cancel=function() active=nil end}
    return active
end
local function advance(n)
    now,ms=now+n,(ms+n*1000)&0x7fffffff
end
local function tick()
    local t=assert(timer)
    timer=nil
    advance(t.delay//1000)
    t.fn(ctx)
end
local function check(method,path,secret)
    local r=assert(active).req
    assert(r.url==base.."/v1"..path and r.method==method)
    assert(r.headers.authorization==(secret and "Bearer "..secret))
end
local function reply(code,data,headers)
    local cb=assert(active).cb
    active=nil
    local body=code==204 and "" or ctx.json:encode(data or {})
    cb(ctx,{ok=true,status=code,body=body,bytes=#body,headers=headers or {}})
end
local function done(c) assert(c==ctx) end
local function begin(link)
    assert(link:begin(ctx,done))
    check("POST","/pairings")
    reply(200,{id="pairID",phone_url=base.."/pair/pairID",code="001234",
        expires_in=600,interval=5,poll_token="private"})
    assert(link.pair.code=="001234" and lastQR.url==base.."/pair/pairID")
end

local link=Link.open(ctx,base.."/")
begin(link)
tick()
check("GET","/pairings/pairID","private")
reply(200,{status="pending"})
tick()
reply(200,{status="approved"})
check("POST","/pairings/pairID/claim","private")
reply(503,{})
tick()
check("POST","/pairings/pairID/claim","private")
badDisk=true
reply(200,{reader_token="reader"})
assert(not link.connected and not next(files))
badDisk=nil
tick()
reply(200,{reader_token="reader"})
assert(link.connected and lastQR.released and not link.pair and link.busy)
assert(not link:refresh(ctx,done))  -- one in flight
check("GET","/display","reader")
local data={schema_version=1,binding_revision="r1",data_revision="d1",
    source={kind="victron_mcp",latest_value_at="2025-06-15T12:00:00Z",age_seconds=30},
    site={id="site",name="Home"},states={},
    metrics={grid_power_w={value=0,unit="W",quality="available"},
             pv_power_w={value=null,unit="W",quality="unavailable"}},
    today={solar_kwh=12.5,expires_epoch=now+90},refresh_after_seconds=60}
reply(200,data)
assert(link.snapshot.metrics.grid_power_w.value==0 and link:age(ctx)==30)
advance(50)
assert(not Link.open(ctx,"https://another.test").connected)
link=Link.open(ctx,base)
assert(link.connected and link:due(ctx)==10 and link:age(ctx)==80)
assert(not link:refresh(ctx,done))
advance(10)
ctx.lock={net=false}
assert(not link:refresh(ctx,done) and link.snapshot and not active)
ctx.lock.net=true
link:refresh(ctx,done)
reply(429,nil,{["retry-after"]="240"})
assert(link:due(ctx)==240 and link.err and link.snapshot)
advance(60)
link=Link.open(ctx,base)
assert(link:due(ctx)==180 and link:age(ctx)==150 and not link.snapshot.today.solar_kwh)
advance(180)
link:refresh(ctx,done)
reply(200,{schema_version=99})
assert(link.err and link.snapshot and not timer)
advance(link:due(ctx))
link:refresh(ctx,done)
reply(403)
assert(link.connected and not link.snapshot)
ctx.lock=nil
assert(link:manage(ctx,done))
check("POST","/reader/management-link","reader")
reply(200,{phone_url=base.."/manage/one-use",expires_in=300})
assert(link.pair.manage)
tick()
assert(not link.pair and lastQR.released)
assert(link:disconnect(ctx,done))
check("DELETE","/reader","reader")
reply(503)
assert(link.connected and link.err)
link:disconnect(ctx,done)
reply(204)
assert(not link.connected and not Link.open(ctx,base).connected)

-- Late responses from a cancelled poll must not activate the reader.
begin(link)
tick()
local saved=active.cb
link:cancel(ctx,done)
assert(not link.pair and lastQR.released)
reply(200,{status="approved"})
check("DELETE","/pairings/pairID","private")
reply(204)
saved(ctx,{ok=true,status=200,body="bad"})
assert(not active and not timer and not link.connected and not link.pair)
begin(link)
advance(600)
tick()
assert(not active and not link.pair and link.err=="Link expired")
begin(link)
tick()
reply(200,{status="denied"})
assert(not timer and not link.pair)
link:begin(ctx,done)
reply(200,{phone_url="https://energy.test.evil/pair/id",expires_in=30,
    id="pairID",code="001234",poll_token="private"})
assert(not link.pair and link.err)
assert(Link.open(ctx,"http://energy.test").base=="")
begin(link)
tick()
reply(200,{status="approved"})
reply(200,{reader_token="replacement"})
reply(401)
assert(not link.connected and not link.snapshot and link.err)
assert(not Link.open(ctx,base).connected)
assert(not active)
print("PASS reader pairing, retry, cache, lock, backoff, management and revocation")
