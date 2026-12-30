-- The distribution build pins the service origin. A development reader
-- can set the origin once during setup. Both start unpaired.
local P={origin=""}
function P.load(ctx)
    local raw=ctx.storage:read("display.json")
    local s=raw and ctx.json:decode(raw)
    if type(s)~="table" or s==ctx.json.null then s={} end
    local function scale(k,default)
        local v=s[k]
        if type(v)=="number" and (v>=0.1 or (k=="solar" and v==0)) and v<=9999 then return v end
        return default
    end
    local url=P.origin~="" and P.origin or type(s.url)=="string" and s.url or ""
    if url~=s.url then s={} end
    return {url=url,binding=type(s.binding)=="string" and s.binding or "",alias=type(s.alias)=="string" and s.alias or "",
        solar=scale("solar",0),grid=scale("grid",5),
        load=scale("load",5),awake=s.awake==true}
end
function P.save(ctx,p)
    local s=ctx.json:encode(p)
    return s and ctx.storage:write("display.json",s)
end
-- A phone can switch sites while the reader is locked. Never carry the old
-- installation name or capacity over to the new site.
function P.bind(ctx,p,data)
    if not data or type(data.binding_revision)~="string" or p.binding==data.binding_revision then return end
    if p.binding~="" then
        p.alias,p.solar,p.grid,p.load="",0,5,5
    end
    p.binding=data.binding_revision
    P.save(ctx,p)
end
return P
