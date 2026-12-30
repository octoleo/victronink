-- Only an opaque session URL enters the QR. The reader alone keeps both
-- the PKCE verifier and a separate secret for collecting the one-time code.
local D=require("lib.deployment")
local O={}
local VIC="https://mcp.victronenergy.com"
local AGENT="Victronink/0.3.1 (+https://github.com/octoleo/victronink)"
local INVALID="Invalid login response"
local function ascii(s,max)
    return type(s)=="string" and #s>=1 and #s<=max and not s:find("[^!-~]")
end
function O.ready()
    return ascii(D.client_id,256) and type(D.origin)=="string" and #D.origin<=160
        and D.origin:match("^https://[a-z0-9%-%.]+%.[a-z]+$")~=nil
end
function O.epoch(ctx)
    local t=ctx.clock:now()
    if t.valid then return t.epoch_sec end
end
local function b64(ctx,raw)
    return raw and ctx.base64:encode(raw,{url=true})
end
function O.random(ctx) return b64(ctx,ctx.random:bytes(32)) end
local function challenge(ctx,secret) return b64(ctx,ctx.hash:sha256(secret)) end
local function validId(s)
    return type(s)=="string" and #s==43 and not s:find("[^%w_%-]")
end
local function post(ctx,l,url,fields,form,cb)
    if not ctx.net or (ctx.lock and not ctx.lock.net) then cb(ctx,nil,"Network unavailable"); return end
    if not O.epoch(ctx) then cb(ctx,nil,"Set the reader clock"); return end
    local body
    if form then body=ctx.url:query(fields) else body=ctx.json:encode(fields) end
    if not body or #body>65536 then cb(ctx,nil,INVALID); return end
    local pending={}
    l.busy,l.pending=true,pending
    local job,why=ctx.net:request({
        url=url,method="POST",body=body,timeout_ms=ctx.lock and 6500 or 15000,
        headers={["user-agent"]=AGENT,accept="application/json",
            ["content-type"]=form and "application/x-www-form-urlencoded" or "application/json"}
    },function(c,res)
        if pending~=l.pending then return end
        l.pending,l.busy=nil,false
        if not res.ok then
            cb(c,nil,res.err=="no_network" and "Reader offline" or "Request timed out")
            return
        end
        if res.status==429 then
            local retry=tonumber(res.headers and res.headers["retry-after"]) or 60
            l.retryAt=(O.epoch(c) or 0)+math.max(1,math.min(86400,math.ceil(retry)))
            cb(c,nil,"VRM busy",429)
            return
        end
        if res.err or type(res.body)~="string" or res.bytes~=#res.body or res.bytes>65536 then
            cb(c,nil,INVALID,res.status); return
        end
        local t=c.json:decode(res.body)
        if type(t)~="table" or t==c.json.null then t=nil end
        cb(c,t,nil,res.status)
    end)
    pending.job=job
    if not job then
        l.pending,l.busy=nil,false
        cb(ctx,nil,why=="busy" and "Network busy" or "Network unavailable")
    end
end
function O.valid(g)
    return type(g)=="table" and ascii(g.access,16384) and ascii(g.renew,16384)
        and type(g.expires)=="number" and g.expires>0 and g.expires<1e12
end
local function exchange(ctx,l,fields,done)
    fields.client_id,fields.resource=D.client_id,VIC.."/mcp"
    local started=O.epoch(ctx)
    post(ctx,l,VIC.."/token",fields,true,function(c,t,err,status)
        if err then done(c,nil,err); return end
        if status==400 and t and t.error=="invalid_grant" then done(c,nil,"Sign in again",true); return end
        if status~=200 or not t then done(c,nil,"Victron login failed"); return end
        if t.scope~=nil and t.scope~="vrm:read" then done(c,nil,"Unexpected access permissions",true); return end
        if type(t.token_type)~="string" or t.token_type:lower()~="bearer" or
           type(t.expires_in)~="number" or t.expires_in<=0 or t.expires_in>31536000 then
            done(c,nil,INVALID); return
        end
        local g={access=t.access_token,renew=t.refresh_token,expires=started+t.expires_in}
        if g.renew==nil then g.renew=fields.refresh_token end
        if not O.valid(g) then done(c,nil,INVALID); return end
        done(c,g)
    end)
end
function O.renew(ctx,l,g,done)
    exchange(ctx,l,{grant_type="refresh_token",refresh_token=g.renew},done)
end
function O.revoke(ctx,l,g,done)
    post(ctx,l,VIC.."/revoke",{token=g.renew,token_type_hint="refresh_token",
        client_id=D.client_id},true,function(c,_,err,status) done(c,status==200 and not err) end)
end
function O.remaining(ctx,p)
    return math.max(0,p.ttl-(((ctx.clock:millis()-p.started)&0x7fffffff)//1000))
end
local function release(l)
    local p=l.pair
    l.pair=nil
    if p then
        if p.timer then p.timer:cancel() end
        if p.qr then p.qr:release() end
    end
    return p
end
function O.cancel(ctx,l)
    local p=release(l)
    if ctx and p and p.id and not p.claimed then
        post(ctx,l,D.origin.."/cancel",{id=p.id,poll_secret=p.secret},false,
            function(c) c:invalidate() end)
    end
end
function O.pair(ctx,l,done)
    if ctx.lock or not O.ready() then done(ctx,nil,"Pairing setup pending"); return end
    local verifier,secret=O.random(ctx),O.random(ctx)
    if not validId(verifier) or not validId(secret) or verifier==secret then
        done(ctx,nil,"Cannot start login"); return
    end
    local p={started=ctx.clock:millis(),ttl=600,secret=secret}
    l.pair=p
    local function finish(c,grant,err)
        if p~=l.pair then return end
        release(l)
        done(c,grant,err)
    end
    local function expired(c) return O.remaining(c,p)<=0 end
    local poll
    local function wait(c,seconds)
        local left=O.remaining(c,p)
        if left<=0 then finish(c,nil,"QR code expired"); return end
        local minutes=math.ceil(left/60)
        if minutes~=p.minutes then p.minutes=minutes; c:invalidate() end
        p.timer=c:after(math.min(left,seconds)*1000,poll)
    end
    poll=function(c)
        if p~=l.pair then return end
        p.timer=nil
        if expired(c) then finish(c,nil,"QR code expired"); return end
        post(c,l,D.origin.."/poll",{id=p.id,poll_secret=secret},false,function(active,t,err,status)
            if expired(active) then finish(active,nil,"QR code expired"); return end
            if status==202 or not status or status>=500 then
                local warning=err or (status~=202 and "Retrying connection" or nil)
                if p.warning~=warning then p.warning=warning; active:invalidate() end
                wait(active,warning and 8 or 4)
            elseif status==403 then finish(active,nil,"Access declined")
            elseif status==410 then finish(active,nil,"QR code expired")
            elseif status==200 and t and ascii(t.code,8192) then
                p.qr:release()
                p.qr,p.claimed=nil,true
                active:invalidate()
                exchange(active,l,{grant_type="authorization_code",code=t.code,code_verifier=verifier,
                    redirect_uri=D.origin.."/oauth/callback"},finish)
            else finish(active,nil,err or INVALID) end
        end)
    end
    post(ctx,l,D.origin.."/pair",{code_challenge=challenge(ctx,verifier),
        poll_challenge=challenge(ctx,secret),client_id=D.client_id},false,function(c,t,err,status)
        if err then finish(c,nil,err); return end
        if status==503 then finish(c,nil,"Pairing setup pending"); return end
        if status~=201 or not t or not validId(t.id) or t.phone_url~=D.origin.."/p/"..t.id
            or type(t.match_code)~="string" or not t.match_code:match("^%d%d%d%d%d%d$")
            or math.type(t.expires_in)~="integer" or t.expires_in<=0 or t.expires_in>600 then
            finish(c,nil,INVALID); return
        end
        p.id,p.code,p.ttl=t.id,t.match_code,t.expires_in
        p.qr=c.qr:encode(t.phone_url,{size=304,ecc="medium"})
        if not p.qr then finish(c,nil,"Cannot create QR code"); return end
        wait(c,4)
    end)
end
return O
