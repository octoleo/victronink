-- One connection per reader. Only the pairing phase goes through the Worker.
local O,S,P=require("lib.oauth"),require("lib.session"),require("lib.prefs")
local M,E=require("lib.mcp"),require("lib.energy")
local L={}
L.__index=L
local INTERVAL=60
local STORAGE="Check reader storage"
function L:binding()
    if self.connected then return self.user.."/"..self.site end
end
local function persist(ctx,l,site)
    return S.save(ctx,S.auth,{user=l.user,site=site,grant=l.grant})
end
local function save(ctx,l)
    if not S.save(ctx,S.cache,{binding=l:binding(),snapshot=l.snapshot,last=l.last,
        retryAt=l.retryAt,err=l.err,failedPart=l.failedPart}) then l.err="Cannot save readings" end
end
function L.open(ctx)
    local l=setmetatable({connected=false,busy=false,remember=true},L)
    if not O.ready() then l.err="Pairing setup pending"; return l end
    local t,problem=S.load(ctx,S.auth)
    if not t and not problem then return l end
    if not t or not O.valid(t.grant) or type(t.user)~="string" or #t.user~=43 or
        type(t.site)~="table" or not E.id(t.site.id) or type(t.site.name)~="string" then
        l.err="Sign in again"; return l
    end
    l.user,l.grant,l.choice,l.site,l.connected=t.user,t.grant,t.site,t.site.id,true
    local cache=S.load(ctx,S.cache)
    if cache and cache.binding==l:binding() then
        if E.valid(cache.snapshot,l.site) and cache.snapshot.binding_revision==cache.binding then
            l.snapshot=cache.snapshot
            l:age(ctx)
        end
        l.retryAt=E.id(cache.retryAt)
        -- Ignore exponential delays saved by older builds. Only Victron's
        -- explicit retry deadline may delay a poll beyond the next minute.
        l.last=E.id(cache.last)
        if type(cache.err)=="string" then
            -- A previous test build stored this label when a wake ran out of time.
            l.err=cache.err=="Saved data" and "Refresh incomplete" or cache.err
        end
        if cache.failedPart=="live" or cache.failedPart=="today" then l.failedPart=cache.failedPart end
    end
    return l
end
function L:age(ctx) return E.age(self.snapshot,O.epoch(ctx)) end
local function cooldown(ctx,l)
    local now=O.epoch(ctx)
    return l.retryAt and now and math.max(0,l.retryAt-now) or 0
end
function L:due(ctx)
    local now=O.epoch(ctx)
    local elapsed
    if self.last and now and now>=self.last then
        elapsed=now-self.last
    elseif self.startedMs then
        -- The reader can lose wall time while offline. Keep counting in
        -- this session without persisting ticks across a reboot or wake.
        elapsed=((ctx.clock:millis()-self.startedMs)&0x7fffffff)//1000
    end
    return math.max(cooldown(ctx,self),elapsed and INTERVAL-elapsed or 0)
end
function L:cancel(ctx)
    local p=self.pending
    self.busy,self.pending,self.sites,self.mcp=false,nil,nil,nil
    if p and p.job then p.job:cancel() end
    O.cancel(ctx,self)
    if not self.connected then self.grant,self.user=nil,nil end
end
local function forget(ctx,l,reason)
    if not S.remove(ctx,S.auth) then l.err=STORAGE; return false end
    l:cancel()
    l.user,l.grant,l.site,l.choice,l.snapshot,l.connected=nil,nil,nil,nil,nil,false
    l.last,l.startedMs,l.retryAt,l.err,l.dirty,l.failedPart=nil,nil,nil,reason,nil,nil
    local cleared=S.remove(ctx,S.cache)
    if not P.clear(ctx) or not cleared then l.err=STORAGE end
    return true
end
function L:disconnect(ctx)
    local grant=self.grant
    if not forget(ctx,self) then return false end
    if grant then
        O.revoke(ctx,self,grant,function(c,ok)
            if not ok and not self.err then self.err="Check access in VRM" end
            c:invalidate()
        end)
    end
    return true
end

-- Refresh a grant before expiry or once on a rejected bearer. Save rotated
-- credentials before any further requests, including on a lock-screen wake.
local function authorized(ctx,l,request,done)
    local renewed=false
    local send
    local function saveGrant(c)
        if l.connected and l.remember then
            l.dirty=not persist(c,l,l.choice)
            if l.dirty then done(c,nil,STORAGE); return false end
        end
        return true
    end
    local function renew(c)
        renewed=true
        l.mcp=nil
        O.renew(c,l,l.grant,function(active,g,err,invalid)
            if not g then done(active,nil,err,invalid); return end
            l.grant=g
            if saveGrant(active) then send(active) end
        end)
    end
    send=function(c)
        request(c,l.grant.access,function(active,value,err,status,failedPart)
            if status==401 and not renewed and not active.lock then renew(active); return end
            if status==401 then
                if renewed then done(active,nil,"Sign in again",true); return end
                -- Avoid a second initialization in a time-limited lock session.
                l.grant.expires=1
                if not saveGrant(active) then return end
                done(active,nil,"Renewing login"); return
            end
            done(active,value,err,status==403,failedPart)
        end)
    end
    local now=O.epoch(ctx)
    if not now then done(ctx,nil,"Set the reader clock"); return end
    if l.dirty and not saveGrant(ctx) then return end
    if now+30>=l.grant.expires then renew(ctx) else send(ctx) end
end

function L:discover(ctx,done)
    if ctx.lock or self.busy or self.pair then return end
    if cooldown(ctx,self)>0 then self.err="VRM busy"; done(ctx); return end
    self.err,self.retryAt,self.failedPart=nil,nil,nil
    local function fail(c,err,invalid)
        if invalid and self.connected then
            forget(c,self,err)
        else
            self.err=err
            if self.connected and self.remember then save(c,self) end
            if not self.connected then self.grant,self.user,self.mcp=nil,nil,nil end
        end
        done(c)
    end
    local function list(c)
        authorized(c,self,function(active,key,cb) M.list(active,self,key,cb) end,
            function(active,sites,err,invalid)
                if not sites then fail(active,err,invalid); return end
                if #sites==0 then fail(active,"No installations found",true); return end
                self.sites=sites
                done(active)
            end)
    end
    if self.connected then list(ctx); return end
    O.pair(ctx,self,function(c,grant,err)
        if not grant then fail(c,err); return end
        self.user,self.grant=O.random(c),grant
        if not self.user then fail(c,"Cannot start login"); return end
        list(c)
    end)
end
function L:select(ctx,index)
    local site=self.sites and self.sites[index]
    if ctx.lock or self.busy or not site or not self.grant then return false end
    if self.site~=site.id then
        if not S.remove(ctx,S.cache) or (self.remember and not persist(ctx,self,site)) then
            self.err=STORAGE; return false
        end
        self.last,self.startedMs,self.snapshot=nil,nil,nil
    end
    self.choice,self.site,self.connected,self.sites,self.err,self.failedPart=site,site.id,true,nil,nil,nil
    return true
end
function L:refresh(ctx,done,force)
    if self.busy or self.sites or not self.connected or (ctx.lock and not ctx.lock.net) then return false end
    if cooldown(ctx,self)>0 or (not force and self:due(ctx)>0) then return false end
    -- Anchor the next poll to the start of this attempt, including a slow
    -- response or an offline failure. The countdown runs during both calls.
    self.last,self.startedMs=O.epoch(ctx),ctx.clock:millis()
    if self.last then
        self.retryAt=nil
        -- The host wakes on minute boundaries, then joins Wi-Fi. Variable
        -- join time must not make the next scheduled wake look too early.
        if ctx.lock and ctx.lock.reason=="timer" then
            self.last=self.last-self.last%INTERVAL
        end
    end
    if force then self.mcp=nil end
    self:age(ctx)
    authorized(ctx,self,function(c,key,cb)
        M.refresh(c,self,key,self.choice,self.snapshot,cb)
    end,function(c,d,err,invalid,failedPart)
        if invalid then
            forget(c,self,err)
        else
            if d then self.snapshot=d end
            self.err,self.failedPart=err,failedPart
            if self.remember then save(c,self) end
        end
        done(c)
    end)
    return true
end
return L
