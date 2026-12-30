-- A single HTTPS origin, one request at a time, no token in URLs or cache.
local V,P=require("lib.vrm"),require("lib.prefs")
local L={}
L.__index=L
local ROOT="https://vrmapi.victronenergy.com/v2"
local AUTH,CACHE="vrm-auth.json","vrm-readings.json"
local BAD,STORAGE="Invalid VRM response","Check reader storage"
local DENIED="VRM access denied"
-- Studio replaces the marker in the running copy only. Unconfigured builds
-- keep the reader's masked keyboard and its separate local credentials.
local configured=("__APP_CONFIG_VRM_TOKEN__"):match("^%s*(.-)%s*$")
if configured=="" or configured=="__APP_CONFIG_".."VRM_TOKEN__" then configured=nil end
local function epoch(ctx)
    local t=ctx.clock:now()
    if t.valid then return t.epoch_sec end
end
local function token(s)
    return type(s)=="string" and #s>0 and #s<=256 and s:match("^[!-~]+$") and not s:find("://",1,true)
end
local function object(ctx,v) return type(v)=="table" and v~=ctx.json.null end
local function write(ctx,key,t)
    local raw=ctx.json:encode(t)
    return raw and ctx.storage:write(key,raw)
end
local function valid(ctx,d,binding)
    if not object(ctx,d) or d.binding_revision~=binding or not object(ctx,d.source)
       or d.source.kind~="vrm" or not object(ctx,d.site) or not object(ctx,d.states)
       or not object(ctx,d.metrics) or not object(ctx,d.today) then return false end
    if d.source.timestamp and not V.id(d.source.timestamp) then return false end
    if d.site.solar_kw and type(d.site.solar_kw)~="number" then return false end
    for _,v in pairs(d.metrics) do
        if not object(ctx,v) or type(v.value)~="number" then return false end
    end
    for _,k in ipairs({"day","offset","fetched","solar_kwh","consumed_kwh","from_grid_kwh","to_grid_kwh"}) do
        if d.today[k]~=nil and type(d.today[k])~="number" then return false end
    end
    return true
end

function L.open(ctx)
    local l=setmetatable({connected=false,busy=false},L)
    -- Upgrades retain private files. Only resume the site and its readings
    -- when they belong to the current credential, including on the lock screen.
    if configured then
        l.configId=ctx.hex:encode(ctx.hash:sha256(configured))
    end
    local raw,reason=ctx.storage:read(AUTH)
    if not raw then
        if reason~="not_found" then l.err=STORAGE end
        return l
    end
    local auth=ctx.json:decode(raw)
    if object(ctx,auth) then
        if auth.configId~=l.configId then return l end
        if configured and auth.paused then l.paused=true; return l end
    end
    if not object(ctx,auth) or not token(configured or auth.key) or not V.id(auth.user) or not V.id(auth.site) then
        l.err="Reconnect Victron"
        return l
    end
    l.user,l.site,l.key,l.connected=V.id(auth.user),V.id(auth.site),configured or auth.key,true
    local data=ctx.storage:read(CACHE)
    local cache=data and ctx.json:decode(data)
    local binding=l.user.."/"..l.site
    if object(ctx,cache) and cache.binding==binding then
        if valid(ctx,cache.snapshot,binding) and cache.snapshot.site.id==l.site then
            l.snapshot=cache.snapshot
            l:age(ctx)
        end
        l.retryAt=V.id(cache.retryAt)
        local last,delay=V.id(cache.last),V.id(cache.delay)
        if last and delay and delay<=86400 then
            l.last,l.delay=last,delay
            if type(cache.err)=="string" then l.err=cache.err end
        end
    end
    return l
end

function L:age(ctx)
    local d,now=self.snapshot,epoch(ctx)
    if not d then return end
    local t=d.today
    if t.day and (not now or not t.fetched or now<t.fetched or
            V.midnight(now,t.offset,t)~=t.day) then d.today={} end
    local stamp=V.id(d.source.timestamp)
    if stamp and now and now>=stamp then return now-stamp end
end
local function cooldown(ctx,l)
    local now=epoch(ctx)
    return l.retryAt and now and math.max(0,l.retryAt-now) or 0
end
function L:due(ctx)
    local now=epoch(ctx)
    local remaining=cooldown(ctx,self)
    if self.last and now and now>=self.last then
        remaining=math.max(remaining,self.delay-(now-self.last))
    end
    return remaining
end

local function save(ctx,l)
    if not write(ctx,CACHE,{binding=l.user.."/"..l.site,snapshot=l.snapshot,
        last=l.last,delay=l.delay,err=l.err,retryAt=l.retryAt}) then l.err="Cannot save readings" end
end

local function decode(ctx,res)
    if res.err=="limit_exceeded" or res.err=="out_of_memory" then return nil,"VRM response too large" end
    if not res.ok then
        if res.err=="no_network" then return nil,"Reader offline" end
        if res.err=="timeout" then return nil,"Request timed out" end
        return nil,"Cannot reach VRM"
    end
    if res.status==401 then return nil,"Token rejected by VRM" end
    if res.status==403 then return nil,DENIED end
    if res.status==429 then return nil,"VRM busy" end
    if res.status~=200 then return nil,"VRM unavailable" end
    if res.err or type(res.body)~="string" or #res.body~=res.bytes or res.bytes>131072 then return nil,BAD end
    local r=ctx.json:decode(res.body)
    if not object(ctx,r) then return nil,BAD end
    if r.success~=true then
        if r.error_code=="invalid_credentials" then return nil,"Token rejected by VRM" end
        return nil,BAD
    end
    return r
end

local function get(ctx,l,path,key,timeout,cb)
    if not ctx.net or (ctx.lock and not ctx.lock.net) then cb(ctx,nil,"Network unavailable"); return end
    if not epoch(ctx) then cb(ctx,nil,"Set the reader clock"); return end
    local pending={}
    l.busy,l.pending=true,pending
    local job,why=ctx.net:request({
        url=ROOT..path,method="GET",timeout_ms=timeout,
        headers={accept="application/json",["x-authorization"]="Token "..key}
    },function(c,res)
        if pending~=l.pending then return end
        l.busy,l.pending=false,nil
        local data,err=decode(c,res)
        local retry=res.headers and tonumber(res.headers["retry-after"])
        if retry and retry>0 then retry=math.min(86400,math.ceil(retry)) else retry=nil end
        if err=="VRM busy" then retry=retry or 60 end
        if retry and epoch(c) then l.retryAt=epoch(c)+retry end
        cb(c,data,err)
    end)
    pending.job=job
    if not job then
        l.busy,l.pending=false,nil
        cb(ctx,nil,why=="busy" and "Network busy" or "Network unavailable")
    end
end

function L:cancel()
    local pending=self.pending
    self.busy,self.pending,self.candidate,self.sites=false,nil,nil,nil
    self.retryKey=nil
    if pending and pending.job then pending.job:cancel() end
end
function L:disconnect(ctx,reason)
    self:cancel()
    if configured then
        -- The installed Lua still contains the key. Require an explicit
        -- reconnect after disconnect or revocation, even after a restart.
        if not write(ctx,AUTH,{configId=self.configId,paused=true}) then self.err=STORAGE; return false end
        self.paused=true
    else
        local removed=ctx.storage:remove(AUTH)
        if not removed and not ctx.storage:write(AUTH,"{}") then self.err=STORAGE; return false end
    end
    self.key,self.user,self.site,self.snapshot,self.connected=nil,nil,nil,nil,false
    self.last,self.delay,self.err,self.retryAt=nil,nil,reason,nil
    local removedCache=ctx.storage:remove(CACHE)
    if not P.clear(ctx) or not removedCache then self.err=STORAGE end
    return true
end
local function denied(err) return err=="Token rejected by VRM" or err==DENIED end
local function installations(uid) return "/users/"..uid.."/installations" end

-- Keep a proposed credential in memory until VRM confirms the account and
-- the user picks a site. Cancelling a switch leaves the old binding intact.
function L:discover(ctx,key,done)
    if ctx.lock or self.busy then return end
    if cooldown(ctx,self)>0 then self.err="VRM busy"; done(ctx); return end
    self.err,self.retryAt,self.retryKey=nil,nil,nil
    if self.connected then key=self.key elseif configured then key=configured end
    if not token(key) then self.err="Enter a valid VRM token"; done(ctx); return end
    local function fail(c,err)
        self.err=err
        -- Keep a manually entered key only in RAM after transient failures.
        if not configured and not self.connected and not denied(err) and err~="No installations found" then
            self.retryKey=key
        end
        if self.connected and self.retryAt then
            self.last,self.delay=epoch(c),60
            save(c,self)
        end
        if self.connected and denied(err) then self:disconnect(c,err) end
        done(c)
    end
    local function list(c,uid)
        get(c,self,installations(uid),key,18000,function(active,data,err)
            if not data then fail(active,err); return end
            local sites=V.sites(data)
            if not sites then fail(active,BAD); return end
            if #sites==0 then
                if self.connected then self:disconnect(active,"No installations found") end
                fail(active,"No installations found"); return
            end
            self.sites,self.candidate=sites,{user=uid,key=key}
            done(active)
        end)
    end
    if self.connected then list(ctx,self.user); return end
    get(ctx,self,"/users/me",key,18000,function(c,data,err)
        local uid=data and object(c,data.user) and V.id(data.user.id)
        if not uid then fail(c,err or BAD); return end
        list(c,uid)
    end)
end

function L:select(ctx,index)
    local choice=self.sites and self.sites[index]
    local candidate=self.candidate
    if not choice or not candidate or self.busy or ctx.lock then return false end
    if self.site~=choice.id or self.user~=candidate.user then
        local auth={user=candidate.user,site=choice.id,configId=self.configId}
        if not configured then auth.key=candidate.key end
        if not ctx.storage:remove(CACHE) or not write(ctx,AUTH,auth) then self.err=STORAGE; return false end
        self.snapshot,self.last,self.delay=nil,nil,nil
    end
    self.key,self.user,self.site=candidate.key,candidate.user,choice.id
    self.paused=nil
    self.connected,self.sites,self.candidate,self.err=true,nil,nil,nil
    return true
end

function L:refresh(ctx,done,manual)
    if self.busy or self.sites or not self.connected or (ctx.lock and not ctx.lock.net) then return false end
    if cooldown(ctx,self)>0 or (not manual and self:due(ctx)>0) then return false end
    self.retryAt=nil
    local start=epoch(ctx)
    local function finish(c,err)
        if denied(err) then
            self:disconnect(c,err)
        else
            local previous=self.err
            self.err=err
            self.last=(err and epoch(c)) or start
            self.delay=err and previous and math.min(900,2*(self.delay or 60)) or 60
            save(c,self)
        end
        done(c)
    end
    local path=installations(self.user).."?extended=1&idSite="..self.site
    get(ctx,self,path,self.key,15000,function(c,data,err)
        if not data then finish(c,err); return end
        if object(c,data.records) and not next(data.records) then finish(c,DENIED); return end
        local d=V.live(data,self.user,self.site)
        if not d then finish(c,BAD); return end
        self:age(c)
        local prior=self.snapshot and self.snapshot.today
        self.snapshot=d
        local now=epoch(c)
        local day=V.midnight(now,d.site.offset,prior)
        if not day or day>=now then finish(c); return end
        if prior and prior.day==day then
            d.today=prior
            if now-prior.fetched<900 then finish(c); return end
        end
        -- One optional stats request fits after live data even in a 28s lock session.
        local stats="/installations/"..self.site.."/stats?type=live_feed&interval=days&start="..day.."&end="..now
        get(c,self,stats,self.key,10000,function(active,body,problem)
            if problem=="Token rejected by VRM" or problem=="VRM busy" then finish(active,problem); return end
            local totals=body and V.today(body,day,now,d.site.offset)
            if totals then d.today=totals
            elseif problem==DENIED then
                -- Permission for statistics can differ from live read access.
                d.today={day=day,offset=d.site.offset,fetched=now}
            end
            finish(active)
        end)
    end)
    return true
end
return L
