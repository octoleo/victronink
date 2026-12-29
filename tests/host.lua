-- Small fakes for input, time and storage. The test controls all HTTP replies.
package.path=reader.."/?.lua;"..package.path
local tasks, ms = {},0
ctx={
    package={image=function(_,key)
        if has_asset(key) then return {key=key} end
        return nil,"not_found"
    end},
    hash={sha256=function(_,s) return sha256(s) end},
    hex={encode=function(_,s)
        return (s:gsub(".",function(c) return string.format("%02x",string.byte(c)) end))
    end},
    json={null=null, encode=function(_,t) return encode(t) end, decode=function(_,s) return decode(s) end},
    storage={read=function(_,k) return read(k),"not_found" end,
             write=function(_,k,v) write(k,v); return true end,
             remove=function(_,k) remove(k); return true end},
    device={battery=function() return {percent=72} end,radios=function() return {wifi_connected=true} end,
            keep_awake=function(_,t) awake=t end,display=function() return {dark=false} end},
    fonts={size=function(_,px) return {line_height=px,measure=function(_,s)
        return math.floor(utf8.len(s)*px*.55)
    end} end},
    clock={now=function() return {epoch_sec=(epoch or os.time())+ms//1000,valid=true,hour=14,minute=32} end,
           millis=function() return ms end},
    lock=lock and {net=network} or nil,lockscreen={is_default=function() return sleeping end,
        set_default=function() sleeping=true end, clear_default=function() sleeping=false end},
    input={pointer=touch,keys={ok=not touch},text=function(_,opts,cb) prompt=opts; cb(ctx,answer) end},
    i18n={t=function(_,s) return translations[s] or s end}, invalidate=function() end,
    qr={encode=function(_,s) qr=s; return {width=260,release=function() qr=nil end} end},
    net=network and {request=function(_,req,cb)
        assert(not job,"overlapping requests")
        job={req=req,cb=cb,cancel=function() job=nil end}
        return job
    end} or nil
}
function ctx:after(wait,cb)
    assert(wait>0 and math.type(wait)=="integer" and not lock)
    local t={due=ms+wait,cb=cb,cancel=function(self) tasks[self]=nil end}
    tasks[t]=true
    return t
end
function advance(seconds)
    local endms=ms+seconds*1000
    for _=1,100 do
        local first
        for t in pairs(tasks) do
            if t.due<=endms and (not first or first.due>t.due) then first=t end
        end
        if not first then ms=endms; return end
        ms=first.due; tasks[first]=nil; first.cb(ctx)
    end
    error("Timer loop")
end
local canvas=setmetatable({image=function(_,img,x,y)
        if img.key then images[img.key]={x=x,y=y} end
    end,
    text=function(_,x,y,s) table.insert(labels,s) end,
    text_box=function(_,x,y,w,h,s) table.insert(labels,s) end},
    {__index=function(_,k)
        assert(({rect=1,line=1,polyline=1,circle=1,arc=1,clear=1,image=1})[k],k)
        return function() end
    end})
function frame() labels={}; images={}; on_draw(ctx,canvas) end
function tap(x,y) return on_input(ctx,{type="pointer",gesture="tap",phase="up",x=x,y=y}) end
function key(k)
    local a=on_input(ctx,{type="key",key=k,phase="down"})
    local b=on_input(ctx,{type="key",key=k,phase="up"})
    if k=="back" then return b end
    return a
end
function reply(res) local cb=assert(job).cb; job=nil; cb(ctx,res) end
