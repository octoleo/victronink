-- The reader stores one service-scoped credential. It never sees a Victron token.
-- All networking stays outside on_draw. Only the foreground pairing flow uses timers.
local L = {}
L.__index = L
local STORE = "connection-v1.json"
local BAD = "Invalid service response"
local RECONNECT = "Reconnect Victron"

local function epoch(ctx)
    local t = ctx.clock:now()
    if t.valid then return t.epoch_sec end
end

local function elapsed(ctx, start)
    return ((ctx.clock:millis() - start) & 0x7fffffff) // 1000
end

local function text(v)
    return type(v) == "string" and v ~= ""
end

local function token(v)
    return text(v) and #v <= 256 and v:match("^[%w_%-]+$") ~= nil
end

local function finite(v)
    return type(v) == "number" and v > -math.huge and v < math.huge
end

local function object(ctx, v)
    return type(v) == "table" and v ~= ctx.json.null
end

local function valid(ctx, s)
    if not object(ctx,s) or s.schema_version ~= 1
        or not text(s.binding_revision) or not text(s.data_revision)
        or not object(ctx,s.site) or not text(s.site.id) or not text(s.site.name)
        or not object(ctx,s.source) or not text(s.source.kind) or not object(ctx,s.metrics)
        or not object(ctx,s.states) or not object(ctx,s.today)
        or not finite(s.refresh_after_seconds) or s.refresh_after_seconds < 1 then
        return false
    end
    for _,metric in pairs(s.metrics) do
        if not object(ctx,metric) or not text(metric.unit) or not text(metric.quality)
            or (metric.value ~= ctx.json.null and not finite(metric.value)) then return false end
    end
    for _,k in ipairs({"solar_kwh","consumed_kwh","from_grid_kwh","to_grid_kwh"}) do
        local v = s.today[k]
        if v ~= nil and v ~= ctx.json.null and not finite(v) then return false end
    end
    return true
end

-- Atomic private-file replacement keeps the previous frame and binding together
-- on power loss. Do not put a reader credential in the host's automatic state.
local function save(ctx, link)
    local raw = ctx.json:encode({
        base=link.base, token=link.token, snapshot=link.snapshot, seen=link.seen,
        last=link.last, delay=link.delay, err=link.err
    })
    return raw and ctx.storage:write(STORE,raw)
end

function L.open(ctx, base)
    base = type(base) == "string" and base:gsub("/+$","") or ""
    local link = setmetatable({base=base, connected=false, busy=false}, L)
    if base == "" then return link end
    if #base > 512 or not (base:match("^https://[%w%.%-]+$") or base:match("^https://[%w%.%-]+:%d+$")) then
        link.base,link.err = "", "Invalid HTTPS service"
        return link
    end
    local raw, reason = ctx.storage:read(STORE)
    if not raw then
        if reason ~= "not_found" then link.err = "Cannot read storage" end
        return link
    end
    local state = ctx.json:decode(raw)
    if not object(ctx,state) or state.base ~= base or not token(state.token) then
        link.err = "Pair this reader again"
        return link
    end
    link.connected, link.token = true, state.token
    if text(state.err) then link.err = state.err end
    if finite(state.last) and finite(state.delay) then
        link.last, link.delay = state.last, math.min(86400, state.delay)
    end
    if valid(ctx, state.snapshot) then
        link.snapshot = state.snapshot
        if finite(state.seen) then link.seen = state.seen end
        link:age(ctx)
    end
    return link
end

function L:age(ctx)
    local s, now = self.snapshot, epoch(ctx)
    if not s then return nil end
    -- Midnight is determined by the installation, even if the reader travels.
    if finite(s.today.expires_epoch) and (not now or now >= s.today.expires_epoch) then
        s.today = {}
    end
    local age = s.source.age_seconds
    if not text(s.source.latest_value_at) or not finite(age) or age < 0 then return nil end
    local dt
    if self.seen and now and now >= self.seen then dt = now - self.seen
    elseif self.seen_ms then dt = elapsed(ctx,self.seen_ms) end
    if dt then return math.min(age, 2147483647 - dt) + dt end
end

function L:due(ctx)
    if not self.delay then return 0 end
    local now = epoch(ctx)
    local dt
    if self.last and now and now >= self.last then dt = now - self.last
    elseif self.last_ms then dt = elapsed(ctx,self.last_ms) end
    return math.max(0, self.delay - (dt or self.delay))
end

local function clear(ctx, link, reason)
    link.snapshot, link.token, link.connected = nil, nil, false
    link.delay, link.err = nil, reason
    if not ctx.storage:remove(STORE) then link.err = "Check reader storage" end
end

local function decode(ctx, response)
    if not response.ok then
        if response.err == "no_network" then return nil, "Reader offline" end
        if response.err == "timeout" then return nil, "Request timed out" end
        if not epoch(ctx) then return nil, "Set the reader clock" end
        return nil, "Cannot reach service"
    end
    local status = response.status
    if status == 401 or status == 403 then return nil, RECONNECT end
    if status == 429 then return nil, "Service busy" end
    if status == 404 or status == 410 then return nil, "Link expired" end
    if status == 204 then return {} end
    if status < 200 or status >= 300 then return nil, "Service unavailable" end
    if response.err or response.bytes > 16384 or response.bytes ~= #response.body then
        return nil, BAD
    end
    local data = ctx.json:decode(response.body)
    if not object(ctx,data) then return nil, BAD end
    return data
end

local function request(ctx, link, method, path, key, callback)
    if link.base == "" then callback(ctx,nil,"No service configured"); return end
    if not ctx.net or (ctx.lock and not ctx.lock.net) then
        callback(ctx,nil,"Network unavailable"); return
    end
    local headers = {accept="application/json"}
    if key then headers.authorization = "Bearer " .. key end
    local pending = {}
    link.request, link.busy = pending, true
    local job, why = ctx.net:request({
        url=link.base .. "/v1" .. path, method=method, headers=headers, timeout_ms=25000
    }, function(c,res)
        if link.request ~= pending then return end
        link.request, link.busy = nil, false
        if pending.on_cancel then pending.on_cancel(c); return end
        local data, err = decode(c,res)
        local retry = res.headers and tonumber(res.headers["retry-after"])
        callback(c, data, err, res.status, retry)
    end)
    pending.job = job
    if not job then
        link.request, link.busy = nil, false
        callback(ctx,nil,why == "busy" and "Network busy" or "Network unavailable")
    end
end

function L:refresh(ctx,done)
    if self.busy or self.pair or not self.connected or self:due(ctx) > 0 then return false end
    if not ctx.net or (ctx.lock and not ctx.lock.net) then
        self.err = "Saved readings"
        done(ctx)
        return false
    end
    local start, start_ms = epoch(ctx), ctx.clock:millis()
    request(ctx,self,"GET","/display",self.token,function(c,s,err,status,retry)
        if status == 401 then
            clear(c,self,RECONNECT)
            done(c)
            return
        end
        local prior_error = self.err
        self.err, self.last, self.last_ms = err, epoch(c), c.clock:millis()
        if valid(c,s) and (not self.snapshot or s.binding_revision ~= self.snapshot.binding_revision
                or s.site.id == self.snapshot.site.id) then
            self.snapshot, self.seen, self.seen_ms = s, epoch(c), c.clock:millis()
            self.delay = math.min(86400, math.ceil(s.refresh_after_seconds))
            -- Sleep timers wake on the minute. The service deducts processing
            -- time in its wait hint, and prevents duplicate upstream requests.
            if c.lock and self.delay <= 60 then
                self.last, self.last_ms = start, start_ms
            end
            self:age(c)
        else
            self.err = err or BAD
            if status == 403 then self.snapshot = nil end
            self.delay = prior_error and math.min(900, 2 * math.max(30,self.delay or 30)) or 60
        end
        -- Explicit backoff runs from the response, even in a lock session.
        if finite(retry) and retry > 0 then
            self.last, self.last_ms = epoch(c), c.clock:millis()
            self.delay = math.min(86400,math.max(self.delay,math.ceil(retry)))
        end
        if not save(c,self) then self.err = "Cannot save readings" end
        done(c)
    end)
    return true
end

local function close_pair(link)
    if link.timer then link.timer:cancel(); link.timer = nil end
    if link.pair then link.pair.qr:release(); link.pair = nil end
end

local function finish(ctx,link,done,reason)
    close_pair(link)
    link.err = reason
    done(ctx)
end

local function expired(ctx,p)
    return elapsed(ctx,p.start_ms) >= p.expires
end

local poll
local function schedule(ctx,link,done,seconds)
    local p = link.pair
    local left = p.expires - elapsed(ctx,p.start_ms)
    if left <= 0 then finish(ctx,link,done,"Link expired"); return end
    link.timer = ctx:after(math.min(left,seconds) * 1000,function(c)
        if link.pair ~= p then return end
        link.timer = nil
        if p.manage or expired(c,p) then finish(c,link,done,"Link expired")
        else poll(c,link,done,p) end
    end)
    if not link.timer then finish(ctx,link,done,"Timer unavailable") end
end

poll = function(ctx,link,done,p)
    local path = "/pairings/" .. p.id
    request(ctx,link,p.claim and "POST" or "GET",path .. (p.claim and "/claim" or ""),
        p.key,function(c,result,err,status,retry)
        if link.pair ~= p then return end
        if expired(c,p) then finish(c,link,done,"Link expired"); return end
        if err then
            if status and status < 500 and status ~= 429 then
                finish(c,link,done,err); return
            end
            link.err = err
            schedule(c,link,done,math.max(p.interval, math.ceil(retry or 10)))
            done(c)
            return
        end
        link.err = nil
        if p.claim then
            if not token(result.reader_token) then finish(c,link,done,BAD); return end
            -- A lost claim response or failed write retries the same claim.
            link.token = result.reader_token
            if not save(c,link) then
                link.token, link.err = nil, "Check reader storage"
                schedule(c,link,done,p.interval)
                done(c)
                return
            end
            close_pair(link)
            link.connected = true
            link:refresh(c,done)
            done(c)
        elseif result.status == "approved" then
            p.claim = true
            poll(c,link,done,p)
        elseif result.status == "pending" then
            schedule(c,link,done,p.interval)
            done(c)
        else
            finish(c,link,done,result.status == "denied" and "Connection denied"
                or result.status == "expired" and "Link expired" or BAD)
        end
    end)
end

local function start_pair(ctx,link,done,manage)
    if ctx.lock or link.busy or link.pair or link.connected ~= manage then return false end
    link.err = nil
    local path = manage and "/reader/management-link" or "/pairings"
    request(ctx,link,"POST",path,link.token,function(c,r,err,status)
        if err then
            if manage and status == 401 then clear(c,link,RECONNECT) end
            finish(c,link,done,err); return
        end
        if not text(r.phone_url) or #r.phone_url > 1024
           or r.phone_url:sub(1,#link.base) ~= link.base
           or not finite(r.expires_in) or r.expires_in < 1 or r.expires_in > 3600
           or (manage and not r.phone_url:sub(#link.base+1):match("^/manage/[%w_%-]+$"))
           or (not manage and (not token(r.id) or not token(r.poll_token) or not text(r.code)
                or r.phone_url ~= link.base .. "/pair/" .. r.id or not r.code:match("^%d%d%d%d%d%d$"))) then
            finish(c,link,done,BAD); return
        end
        local qr = c.qr:encode(r.phone_url,{size=280})
        if not qr then finish(c,link,done,"Cannot create QR code"); return end
        local lifetime = math.floor(r.expires_in)
        local interval = finite(r.interval) and math.max(2,math.ceil(r.interval)) or 5
        link.pair = {code=manage and "" or r.code, qr=qr, manage=manage,
                     expires=lifetime, start_ms=c.clock:millis(), interval=interval,
                     id=r.id, key=r.poll_token}
        schedule(c,link,done,manage and lifetime or interval)
        done(c)
    end)
    return true
end

function L:begin(ctx,done)
    return start_pair(ctx,self,done,false)
end

function L:manage(ctx,done)
    return start_pair(ctx,self,done,true)
end

function L:cancel(ctx,done)
    local p = self.pair
    close_pair(self)
    self.err = nil
    if p and not p.manage then
        local function revoke(c)
            request(c,self,"DELETE","/pairings/" .. p.id,p.key,function(active,_,err,status)
                if err and status ~= 410 and status ~= 404 then self.err = "Pairing will expire" end
                done(active)
            end)
        end
        -- A cancelled job holds the host's only slot for up to its deadline.
        -- Discard an in-flight poll/claim result and use its free slot to revoke.
        if self.request then self.request.on_cancel = revoke else revoke(ctx) end
    elseif self.request then
        if self.request.job then self.request.job:cancel() end
        self.request, self.busy = nil, false
    end
    done(ctx)
end

function L:disconnect(ctx,done)
    if ctx.lock or self.busy or self.pair or not self.connected then return false end
    request(ctx,self,"DELETE","/reader",self.token,function(c,_,err,status)
        if err and status ~= 401 then self.err = "Disconnect failed"
        else clear(c,self,nil) end
        done(c)
    end)
    return true
end

return L
