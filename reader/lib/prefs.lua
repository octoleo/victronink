-- Display preferences never contain credentials. Scope aliases and scales to
-- the chosen account and installation, including when changing from the pilot.
local P={}
local FILE="vrm-display.json"
function P.load(ctx,link)
    local raw=ctx.storage:read(FILE)
    local s=raw and ctx.json:decode(raw)
    if type(s)~="table" or s==ctx.json.null then s={} end
    -- A new Studio configuration can reuse this app's private directory.
    -- Hide the last installation's alias and scales until its identity matches.
    if s.binding and s.binding~="" and
       (not link.connected or s.binding~=link.user.."/"..link.site) then s={} end
    local function scale(k,default)
        local v=s[k]
        if type(v)=="number" and (v>=0.1 or (k=="solar" and v==0)) and v<=9999 then return v end
        return default
    end
    return {binding=type(s.binding)=="string" and s.binding or "",
        alias=type(s.alias)=="string" and s.alias or "",solar=scale("solar",0),
        grid=scale("grid",5),load=scale("load",5),awake=s.awake==true}
end
function P.save(ctx,p)
    local s=ctx.json:encode(p)
    return s and ctx.storage:write(FILE,s)
end
function P.bind(ctx,p,data,remember)
    if not data or p.binding==data.binding_revision then return end
    if p.binding~="" then p.alias,p.solar,p.grid,p.load="",0,5,5 end
    if p.solar==0 and data.site.solar_kw then p.solar=data.site.solar_kw end
    p.binding=data.binding_revision
    if remember~=false then P.save(ctx,p) end
end
function P.clear(ctx)
    return ctx.storage:remove(FILE)
end
return P
