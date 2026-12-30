-- One connection per reader. Only the pairing phase goes through the Worker.
local O,S,P=require("lib.oauth"),require("lib.session"),require("lib.prefs")
local M,E=require("lib.mcp"),require("lib.energy")
local L={qrLogin=true}
L.__index=L
local STORAGE="Check reader storage"
local function binding(l) return l.user.."/"..l.site end
local function persist(ctx,l,site)
    return S.save(ctx,S.auth,{user=l.user,site=site,grant=l.grant})
end
local function save(ctx,l)
    if not S.save(ctx,S.cache,{binding=binding(l),snapshot=l.snapshot,last=l.last,delay=l.delay,
        retryAt=l.retryAt,err=l.err}) then l.err="Cannot save readings" end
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
    if cache and cache.binding==binding(l) then
        if E.valid(cache.snapshot,l.site) and cache.snapshot.binding_revision==binding(l) then
            l.snapshot=cache.snapshot
            l:age(ctx)
        end
        l.retryAt=E.id(cache.retryAt)
        if E.id(cache.last) and E.id(cache.delay) and cache.delay<=900 then
            l.last,l.delay=cache.last,cache.delay
            if type(cache.err)=="string" then l.err=cache.err end
        end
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
    local delay=cooldown(ctx,self)
    if self.last and now and now>=self.last then delay=math.max(delay,self.delay-(now-self.last)) end
    return delay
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
    l.last,l.delay,l.retryAt,l.err,l.dirty=nil,nil,nil,reason,nil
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
        request(c,l.grant.access,function(active,value,err,status)
            if status==401 and not renewed and not active.lock then renew(active); return end
            if status==401 then
                if renewed then done(active,nil,"Sign in again",true); return end
                -- Avoid a second initialization in a time-limited lock session.
                l.grant.expires=1
                if not saveGrant(active) then return end
                done(active,nil,"Renewing login"); return
            end
            done(active,value,err,status==403)
        end)
    end
    local now=O.epoch(ctx)
    if not now then done(ctx,nil,"Set the reader clock"); return end
    if l.dirty and not saveGrant(ctx) then return end
    if now+30>=l.grant.expires then renew(ctx) else send(ctx) end
end

function L:discover(ctx,_,done)
    if ctx.lock or self.busy or self.pair then return end
    if cooldown(ctx,self)>0 then self.err="VRM busy"; done(ctx); return end
    self.err,self.retryAt=nil,nil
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
        self.last,self.delay,self.snapshot=nil,nil,nil
    end
    self.choice,self.site,self.connected,self.sites,self.err=site,site.id,true,nil,nil
    return true
end
function L:refresh(ctx,done,manual)
    if self.busy or self.sites or not self.connected or (ctx.lock and not ctx.lock.net) then return false end
    if cooldown(ctx,self)>0 or (not manual and self:due(ctx)>0) then return false end
    self.retryAt=nil
    local started=O.epoch(ctx)
    self:age(ctx)
    authorized(ctx,self,function(c,key,cb)
        M.refresh(c,self,key,self.choice,self.snapshot,cb)
    end,function(c,d,err,invalid)
        if invalid then
            forget(c,self,err)
        else
            if d then self.snapshot=d end
            self.last=err and O.epoch(c) or started
            self.delay=err and self.err and math.min(900,2*(self.delay or 60)) or 60
            self.err=err
            if self.remember then save(c,self) end
        end
        done(c)
    end)
    return true
end
return L
