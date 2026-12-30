-- Display preferences never contain credentials.
local P={}
local FILE="vrm-display.json"
function P.load(ctx,link)
    local raw=ctx.storage:read(FILE)
    local s=raw and ctx.json:decode(raw)
    if type(s)~="table" or s==ctx.json.null then s={} end
    if s.binding and s.binding~="" and s.binding~=link:binding() then s={} end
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
function P.bind(ctx,p,link)
    -- Clear the previous site's name and scales as soon as selection changes,
    -- even when the first request for the new installation fails offline.
    local id=link:binding()
    if not id or p.binding==id then return end
    if p.binding~="" then p.alias,p.solar,p.grid,p.load="",0,5,5 end
    p.binding=id
    if link.remember then P.save(ctx,p) end
end
function P.clear(ctx)
    return ctx.storage:remove(FILE)
end
return P
