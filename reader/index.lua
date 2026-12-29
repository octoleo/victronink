local I,B,P,L,S=require("lib.ink"),require("lib.board"),require("lib.prefs"),require("lib.link"),require("lib.screens")
local a={}
local function read(ctx)
    a.age=a.link:age(ctx)
    a.d=a.link.snapshot
    P.bind(ctx,a.p,a.d)
    a.err=a.link.err
end
local function home() return a.d and "board" or "connect" end
local function page(ctx,name,focus)
    a.page=name
    a.focus=not ctx.input.pointer and (focus or 1) or nil
    a.note=nil
    ctx:invalidate()
end
local function awake(ctx)
    ctx.device:keep_awake(a.p.awake and 150000 or 0)
end
local changed,schedule
local function step(ctx)
    a.timer=nil
    if a.p.awake then awake(ctx) end
    local link=a.link
    if a.page~="pair" and link.connected and link:refresh(ctx,changed) then return end
    changed(ctx)
end
schedule=function(ctx)
    if a.timer then a.timer:cancel() end
    local seconds=60
    if a.page=="pair" then seconds=15
    elseif a.link.connected then
        local delay=a.link:due(ctx)
        if delay>0 then seconds=math.min(seconds,delay) end
    end
    a.timer=ctx:after(math.max(1000,math.ceil(seconds*1000)),step)
end
changed=function(ctx)
    read(ctx)
    if a.page=="pair" and not a.manage and a.link.connected then page(ctx,home())
    elseif a.page=="connect" and a.d then page(ctx,"board")
    elseif (a.page=="board" or a.page=="details") and not a.d then page(ctx,"connect")
    else ctx:invalidate() end
    schedule(ctx)
end
function on_load(ctx)
    I.init(ctx)
    a.p=P.load(ctx)
    a.link=L.open(ctx,a.p.url)
    read(ctx)
    page(ctx,home())
    if a.p.awake then awake(ctx) end
    if not a.link:refresh(ctx,changed) then schedule(ctx) end
end
function on_draw(ctx,g)
    if a.page=="board" then B.draw(ctx,g,a,false)
    else g:clear(); S[a.page](ctx,g,a) end
end
local function edit(ctx,key,name,done)
    local initial=tostring(a.p[key])
    ctx.input:text({title=ctx.i18n:t(name),text=initial,max_bytes=key=="url" and 160 or 48},function(c,s)
        if not s then return end
        s=s:match("^%s*(.-)%s*$")
        if key=="url" then
            s=s:gsub("/+$","")
            if s~="" and not (s:match("^https://[%w%.%-]+$") or s:match("^https://[%w%.%-]+:%d+$")) then
                a.note="Enter an HTTPS origin without a path"
                c:invalidate(); return
            end
            if s~=a.p.url then
                a.p.alias,a.p.binding="",""
                a.p.solar,a.p.grid,a.p.load=0,5,5
            end
        elseif key~="alias" then
            s=tonumber(s)
            if not s or not ((s>=0.1 and s<=9999) or (key=="solar" and s==0)) then
                a.note="Enter 0.1 to 9999 kW"; c:invalidate(); return
            end
        end
        a.p[key]=s
        if not P.save(c,a.p) then a.p=P.load(c); a.note="Check reader storage"
        else
            a.note=nil
            if key=="url" then a.link=L.open(c,s); read(c) end
            if done and s~="" then done(c) end
        end
        c:invalidate()
    end)
end
local function pair(ctx)
    local link=a.link
    if link.busy then a.note="Connecting..."; ctx:invalidate(); return end
    if link.base=="" then edit(ctx,"url","Service HTTPS origin",pair); return end
    a.fromSettings=a.page=="settings"
    a.manage=link.connected
    page(ctx,"pair",2)
    schedule(ctx)
    if a.manage then link:manage(ctx,changed) else link:begin(ctx,changed) end
end
local function back(ctx)
    if a.page=="pair" then
        if a.fromSettings then page(ctx,"settings",7) else page(ctx,home()) end
        a.link:cancel(ctx,changed)
    elseif a.page=="disconnect" then page(ctx,"settings",8)
    elseif a.page=="settings" then page(ctx,home(),a.d and 6 or 2)
    elseif a.page=="details" then page(ctx,home(),a.detail>0 and a.detail or 5)
    else return false end
    return true
end
local function settings(ctx,n)
    a.note=nil
    if n==1 then
        if not ctx.lockscreen then a.note="Unavailable"
        elseif ctx.lockscreen:is_default() then ctx.lockscreen:clear_default()
        else ctx.lockscreen:set_default() end
    elseif n==2 then
        a.p.awake=not a.p.awake
        if not P.save(ctx,a.p) then a.p.awake=not a.p.awake; a.note="Check reader storage" end
        awake(ctx)
    elseif n==3 then edit(ctx,"alias","Display name")
    elseif n==4 then edit(ctx,"solar","Solar capacity (kW)")
    elseif n==5 then edit(ctx,"grid","Grid scale (kW)")
    elseif n==6 then edit(ctx,"load","AC load scale (kW)")
    elseif n==7 then pair(ctx)
    elseif n==8 then
        if a.link.connected then page(ctx,"disconnect")
        elseif P.origin=="" then edit(ctx,"url","Service HTTPS origin")
        else a.note=P.origin end
    elseif n==9 then back(ctx) end
    ctx:invalidate()
end
local function activate(ctx,n)
    if a.page=="board" then
        if n==6 then page(ctx,"settings")
        else a.detail=n%5; page(ctx,"details") end
    elseif a.page=="settings" then settings(ctx,n)
    elseif a.page=="connect" then
        a.note=nil
        if n==1 then pair(ctx) else page(ctx,"settings") end
    elseif a.page=="details" then
        if n==1 then back(ctx) else a.detail=(a.detail+1)%5; ctx:invalidate() end
    elseif a.page=="pair" then
        if n==2 then back(ctx) elseif not a.link.pair and not a.link.busy then pair(ctx) end
    elseif a.page=="disconnect" then
        if n==1 then back(ctx)
        elseif not a.link.busy then
            a.link:disconnect(ctx,function(c)
                if not a.link.connected then
                    a.p.alias,a.p.binding,a.p.solar="","",0; P.save(c,a.p)
                    if c.lockscreen and c.lockscreen:is_default() then c.lockscreen:clear_default() end
                    page(c,"connect")
                end
                changed(c)
            end)
        end
    end
end
local function tap(ctx,x,y)
    if a.page=="board" then
        for i,b in ipairs(B.boxes) do
            if x>=b[1] and y>=b[2] and x<b[1]+b[3] and y<b[2]+b[4] then return i end
        end
    elseif a.page=="connect" then
        if y>=489 and y<551 then return 1 elseif y>=577 and y<639 then return 2 end
    elseif x<=67 and y<=69 then back(ctx)
    elseif a.page=="settings" then
        if y>=88 and y<624 then return 1+(y-88)//67 elseif y>=723 and y<778 then return 9 end
    elseif a.page=="details" and y>=717 and y<773 then return x<240 and 1 or 2
    elseif a.page=="disconnect" and y>=665 and y<727 then return x<240 and 1 or 2
    elseif a.page=="pair" then
        if y>=718 and y<775 then return 2 elseif y>=511 and y<568 then return 1 end
    end
end
function on_input(ctx,ev)
    if ev.type=="pointer" and ev.gesture=="tap" and ev.phase=="up" then
        local n=tap(ctx,ev.x,ev.y)
        if n then activate(ctx,n) end
        return true
    end
    if ev.type~="key" then return false end
    local k=ev.key
    if k=="back" then
        if ev.phase=="up" then return back(ctx) end
        return true
    end
    if ev.phase~="down" then return false end
    local n=a.focus or 1
    if k=="ok" then activate(ctx,n); return true end
    local plus=k=="down" or k=="right"
    local count=a.page=="board" and 6 or a.page=="settings" and 9 or 2
    if a.page=="board" and (k=="left" or k=="right") then n=n%2==0 and n-1 or n+1
    else
        local stepSize=a.page=="board" and ctx.input.keys.ok and 2 or 1
        n=(n-1+(plus and stepSize or -stepSize))%count+1
    end
    a.focus=a.page=="pair" and (a.link.busy or a.link.pair) and 2 or n
    ctx:invalidate()
    return true
end
function on_resume(ctx) changed(ctx) end
function on_leave(ctx)
    if a.timer then a.timer:cancel() end
    if a.link.pair then a.link:cancel(ctx,function() end) end
end
