-- One outstanding POST, only to Victron. Sessions and OAuth headers stay in RAM.
local E=require("lib.energy")
local client=require("lib.client")
local M={}
local URL="https://mcp.victronenergy.com/mcp"
local BAD="Invalid VRM response"
local SESSION_VERSIONS={["2025-11-25"]=true,["2025-06-18"]=true,["2025-03-26"]=true}
local MODERN="2026-07-28"
-- XTApp encodes an empty table as []; MCP requires an object for capabilities.
local CLIENT='{"name":"Victronink","version":"'..client.version..'"}'
local INIT='{"jsonrpc":"2.0","id":1,"method":"initialize","params":'..
    '{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":'..CLIENT..'}}'
local READY='{"jsonrpc":"2.0","method":"notifications/initialized"}'
local function now(c)
    local t=c.clock:now()
    if t.valid then return t.epoch_sec end
end
local function object(c,v) return type(v)=="table" and v~=c.json.null end

-- The host receives a complete HTTP body. A finite SSE reply may start with
-- keepalives and notifications. Only consume this request's JSON-RPC response.
local function message(c,res,id)
    local function decode(s)
        local v=c.json:decode(s)
        if object(c,v) and v.jsonrpc=="2.0" and v.id==id and v.method==nil then return v end
    end
    local media=(res.headers and res.headers["content-type"] or ""):lower():match("^[^; ]+")
    if not media or media=="application/json" then return decode(res.body) end
    if media~="text/event-stream" then return end
    local lines,event={},nil
    local body=res.body:gsub("\r\n","\n"):gsub("\r","\n")
    for line in (body.."\n\n"):gmatch("([^\n]*)\n") do
        if line=="" then
            if #lines>0 and (not event or event=="message") then
                local v=decode(table.concat(lines,"\n"))
                if v then return v end
            end
            lines,event={},nil
        elseif line:sub(1,5)=="data:" then
            lines[#lines+1]=line:match("^data: ?(.*)$")
        elseif line:sub(1,6)=="event:" then
            event=line:match("^event: ?(.*)$")
        end
    end
end

local function unpackTool(c,r)
    if not object(c,r) or (r.isError~=nil and r.isError~=false) then return end
    local data=r.structuredContent
    if (data==nil or data==c.json.null) and object(c,r.content) and #r.content==1 then
        local item=r.content[1]
        if object(c,item) and item.type=="text" and type(item.text)=="string" then
            data=c.json:decode(item.text)
        end
    end
    if object(c,data) then return data end
end

local function check(c,link,res,id)
    local status=res.status
    if status==401 then return nil,"Token rejected by VRM" end
    if status==403 then return nil,"VRM access denied" end
    if status==429 or status==503 then
        local delay=tonumber(res.headers and res.headers["retry-after"])
        if delay or status==429 then
            delay=delay and delay>0 and math.min(86400,math.ceil(delay)) or 60
            local t=now(c)
            if t then link.retryAt=t+delay end
        end
        return nil,status==429 and "VRM busy" or "VRM unavailable"
    end
    if res.err=="limit_exceeded" or res.err=="out_of_memory" then return nil,"VRM response too large" end
    if not res.ok then
        if res.err=="no_network" then return nil,"Reader offline" end
        if res.err=="timeout" then return nil,"Request timed out" end
        return nil,"Cannot reach VRM"
    end
    if id==nil and (status==202 or status==204 or (status==200 and res.bytes==0)) then return true end
    if status~=200 and status~=400 then return nil,"VRM unavailable" end
    if res.err or type(res.body)~="string" or #res.body~=res.bytes or res.bytes>131072 then return nil,BAD end
    local v=message(c,res,id)
    if not v then return nil,BAD end
    if v.error~=nil or status~=200 then
        return nil,"VRM unavailable",object(c,v.error) and v.error.code
    end
    if not object(c,v.result) then return nil,BAD end
    return v.result
end

local function connection(ctx,link,key)
    -- Retry the handshake once on the next cycle after a transport failure.
    -- Live and Today share one session throughout the current cycle.
    if link.mcp and link.mcp.stale then link.mcp=nil end
    local started=link.wakeStarted or ctx.clock:millis()
    local function post(c,session,id,body,timeout,name,cb)
        if not c.net or (c.lock and not c.lock.net) then
            session.stale=true
            return cb(c,nil,"Network unavailable")
        end
        if not now(c) then return cb(c,nil,"Set the reader clock") end
        if link.busy then return cb(c,nil,"Network busy") end
        if type(key)~="string" or #key>32768 or not key:match("^[!-~]+$") then
            return cb(c,nil,"Token rejected by VRM",401)
        end
        if c.lock then
            -- XTApp allows 28 s from wake. Count time already spent renewing
            -- the grant, leave 2 s for completion and give Today a turn.
            local left=26000-((c.clock:millis()-started)&0x7fffffff)
            if left<1000 then return cb(c,nil,"Refresh incomplete") end
            if name=="get_live_status" then left=math.max(1000,left-4000) end
            timeout=math.min(timeout,left)
        end
        local headers={accept="application/json, text/event-stream",["content-type"]="application/json",
            ["user-agent"]=client.agent,
            authorization="Bearer "..key,["mcp-session-id"]=session.sid,["mcp-protocol-version"]=session.version}
        if session.version==MODERN then
            headers["mcp-method"],headers["mcp-name"]="tools/call",name
        end
        local pending={}
        link.pending,link.busy=pending,true
        local job,why=c.net:request({url=URL,method="POST",headers=headers,body=body,timeout_ms=client.timeout(c,timeout)},
            function(active,res)
                if pending~=link.pending then return end
                link.pending,link.busy=nil,false
                session.stale=session.stale or not res.ok
                local data,err,code=check(active,link,res,id)
                cb(active,data,err,res.status,res.headers,code)
            end)
        pending.job=job
        if not job then
            link.pending,link.busy=nil,false
            session.stale=true
            cb(c,nil,why=="busy" and "Network busy" or "Network unavailable")
        end
    end
    local function connect(c,cb)
        if link.mcp then return cb(c,link.mcp) end
        post(c,{},1,INIT,14000,nil,function(active,info,err,status,headers,code)
            -- 2026 servers may reject initialize and require per-request metadata.
            if not info and (code==-32601 or code==-32022 or (status==400 and not code)) then
                link.mcp={version=MODERN,seq=1}
                return cb(active,link.mcp)
            end
            if not info then return cb(active,nil,err,status) end
            local sid=headers and headers["mcp-session-id"]
            if not SESSION_VERSIONS[info.protocolVersion] or
                (sid~=nil and (type(sid)~="string" or #sid>4096 or not sid:match("^[!-~]+$"))) then
                return cb(active,nil,BAD)
            end
            local s={version=info.protocolVersion,sid=sid,seq=1}
            post(active,s,nil,READY,5000,nil,function(current,ok,problem,rc)
                if not ok then return cb(current,nil,problem,rc) end
                link.mcp=s
                cb(current,s)
            end)
        end)
    end
    local function call(c,name,args,cb,retried)
        connect(c,function(active,s,err,status)
            if not s then return cb(active,nil,err,status) end
            s.seq=s.seq+1
            local id=s.seq
            local body
            if s.version==MODERN then
                local encoded=active.json:encode(args)
                if not encoded then return cb(active,nil,BAD) end
                body='{"jsonrpc":"2.0","id":'..id..',"method":"tools/call","params":{"name":"'..name..
                    '","arguments":'..encoded..',"_meta":{"io.modelcontextprotocol/protocolVersion":"'..MODERN..
                    '","io.modelcontextprotocol/clientInfo":'..CLIENT..',"io.modelcontextprotocol/clientCapabilities":{}}}}'
            else
                body=active.json:encode({jsonrpc="2.0",id=id,method="tools/call",
                    params={name=name,arguments=args}})
                if not body then return cb(active,nil,BAD) end
            end
            local timeout=name=="get_energy_stats" and 20000 or 16000
            post(active,s,id,body,timeout,name,function(current,r,problem,rc)
                if rc==404 and s.sid then
                    link.mcp=nil
                    if not retried then return call(current,name,args,cb,true) end
                end
                if not r then return cb(current,nil,problem,rc) end
                local data=unpackTool(current,r)
                if not data then return cb(current,nil,BAD) end
                cb(current,data)
            end)
        end)
    end
    return call
end

function M.list(ctx,link,key,done)
    local call=connection(ctx,link,key)
    local sites,seen={},{}
    local function page(c,offset,n)
        local args={limit=50,offset=offset,include_status=false}
        call(c,"list_installations",args,function(active,data,err,status)
            if not data then return done(active,nil,err,status) end
            local more=E.page(active,data,offset,args.limit,sites,seen)
            if more==false then return done(active,sites) end
            if not more or n>=100 then return done(active,nil,BAD) end
            page(active,more,n+1)
        end)
    end
    page(ctx,0,1)
end

function M.refresh(ctx,link,key,site,previous,done)
    local call=connection(ctx,link,key)
    -- The filtered reply still includes the live summary. Request system
    -- totals, not the much larger list of every individual device reading.
    call(ctx,"get_live_status",{id_site=site.id,filter="System overview"},function(c,data,err,status)
        if not link.mcp or status==401 or status==403 or status==429 or link.retryAt then
            return done(c,nil,err,status)
        end
        local snapshot=data and E.live(c,data,link.user,site)
        if not snapshot then err=err or BAD end
        -- Poll both sources independently each minute. A failed tool can
        -- reuse only its own installation's last reading and original time.
        if previous and previous.binding_revision==link.user.."/"..site.id then
            if snapshot then snapshot.today=previous.today else snapshot=previous end
        end
        local args={id_site=site.id,kind="energy",period="today",interval="days"}
        call(c,"get_energy_stats",args,function(active,stats,problem,rc)
            if rc==401 then return done(active,nil,problem,rc) end
            local fetched=now(active)
            local today=stats and E.today(active,stats,site.id,fetched)
            if not snapshot and today then snapshot=E.snapshot(link.user,site) end
            if not snapshot then return done(active,nil,err,status) end
            E.age(snapshot,fetched)
            if today then snapshot.today=today else problem=problem or BAD end
            if rc==403 then snapshot.today={} end
            -- A partial failure must not mark the successful section as stale.
            local failedPart
            if err and today then failedPart="live"
            elseif not err and problem then failedPart="today" end
            if rc==429 or rc==503 then return done(active,snapshot,problem,rc,failedPart) end
            done(active,snapshot,err or problem,nil,failedPart)
        end)
    end)
end
return M
