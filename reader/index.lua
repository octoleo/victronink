local I,B,P,L,S=require("lib.ink"),require("lib.board"),require("lib.prefs"),require("lib.link"),require("lib.screens")
local a={}
local function read(ctx)
    a.age=a.link:age(ctx)
    if not a.link.connected and a.p.binding~="" then
        a.p=P.load(ctx,a.link)
    end
    a.d=a.link.snapshot
    P.bind(ctx,a.p,a.link)
    a.err=a.link.err
end
local function home() return a.d and "board" or "connect" end
-- Preserve the selected card by ID when a refresh changes the layout.
local function syncCards()
    if a.page=="board" and a.focus then
        local layout=B.layout(a.d,false)
        if not layout.boxes[a.focus] then a.focus=layout.ids[1] or 5 end
    elseif a.page=="details" then
        local layout=B.layout(a.d,false)
        if a.detail~=0 and not layout.boxes[a.detail] then a.detail=0 end
        if #layout.ids==0 and a.focus then a.focus=1 end
    end
end
local changed,schedule
local function page(ctx,name,focus)
    local wasBoard=a.page=="board"
    a.page=name
    a.focus=not ctx.input.pointer and (focus or 1) or nil
    a.note=nil
    syncCards()
    if a.timer and wasBoard~=(name=="board") then schedule(ctx) end
    ctx:invalidate()
end
local function awake(ctx)
    ctx.device:keep_awake(a.p.awake and 150000 or 0)
end
local transport={
    ["Reader offline"]=true,["Request timed out"]=true,["Cannot reach VRM"]=true,
    ["Network unavailable"]=true,["Network busy"]=true
}
local function radioChanged(ctx)
    local online=ctx.device:radios().wifi_connected
    local switched=a.wifi~=nil and a.wifi~=online
    if switched and online then a.joinedAt=ctx.clock:millis() end
    a.wifi=online
    return switched
end
local function step(ctx,opening)
    a.timer=nil
    if a.link.pair then ctx.device:keep_awake(150000)
    elseif a.p.awake then awake(ctx) end
    local switched=radioChanged(ctx)
    if switched and a.link.busy then a.checkAfterRequest=true end
    -- A request wakes saved Wi-Fi. Even a recent snapshot may come from a
    -- sleep wake that ran out of time before getting the daily readings.
    local recover=switched or a.retry or
        (opening and (not a.wifi or transport[a.link.err] or a.link.err=="Saved data"))
    a.retry=nil
    if a.link.connected and not a.link.busy and (recover or a.link:due(ctx)<=0) then
        if a.note=="VRM refreshed" then a.note=nil end
        if a.link:refresh(ctx,changed,recover) then
            -- Pending requests have their own next deadline. A synchronous
            -- failure already scheduled its next attempt through changed().
            if a.link.busy then changed(ctx) end
            return
        end
    end
    if opening or switched or a.page=="board" then changed(ctx) else schedule(ctx) end
end
schedule=function(ctx)
    if a.timer then a.timer:cancel() end
    local seconds=60
    if a.link.connected then
        local delay=a.link:due(ctx)
        if delay>0 then seconds=math.min(seconds,delay)
        elseif not a.link.busy and not a.link.sites then
            seconds=1 -- a long request completed after the next deadline
        end
        -- Each tick redraws the E Ink panel. Count in five-second steps and
        -- show the final seconds individually. Only the dashboard needs ticks.
        if a.page=="board" and delay>0 then
            seconds=delay<=5 and 1 or (delay-1)%5+1
        end
        -- Watch for a Wi-Fi change in menus too, without redrawing them.
        seconds=math.min(seconds,a.retry and 1 or 5)
    end
    a.timer=ctx:after(math.max(1000,math.ceil(seconds*1000)),step)
end
changed=function(ctx)
    local lostAccess=a.d and not a.link.connected
    if not a.link.busy then
        local switched=radioChanged(ctx)
        -- A join can finish between two timer ticks or during a slow POST.
        -- Only retry a failed cycle, never race a healthy in-flight request.
        a.retry=a.wifi and (switched or a.checkAfterRequest) and transport[a.link.err]
        a.checkAfterRequest=nil
    end
    read(ctx)
    if a.page=="connect" and a.d then page(ctx,"board")
    elseif (a.page=="board" or a.page=="details") and not a.d then page(ctx,"connect")
    elseif lostAccess and a.page~="connect" then page(ctx,"connect")
    else syncCards(); ctx:invalidate() end
    schedule(ctx)
end
function on_draw(ctx,g)
    if a.page=="board" then B.draw(ctx,g,a,false)
    else g:clear(); S[a.page](ctx,g,a) end
end
local function edit(ctx,key,name)
    local initial=tostring(a.p[key])
    ctx.input:text({title=ctx.i18n:t(name),text=initial,max_bytes=48},function(c,s)
        if not s then return end
        s=s:match("^%s*(.-)%s*$")
        if key~="alias" then
            s=tonumber((s:gsub(",", ".")))
            if not s or not ((s>=0.1 and s<=9999) or (key=="solar" and s==0)) then
                a.note="Enter 0.1 to 9999 kW"; c:invalidate(); return
            end
        end
        a.p[key]=s
        if a.link.remember and not P.save(c,a.p) then a.p=P.load(c,a.link); a.note="Check reader storage"
        else
            a.note=nil
        end
        c:invalidate()
    end)
end
local function choose(ctx,n)
    if not a.link:select(ctx,n) then ctx:invalidate(); return end
    read(ctx)
    page(ctx,home())
    if not a.link:refresh(ctx,changed) then changed(ctx) end
end
local function refreshVRM(ctx)
    if a.link.busy then return end
    local function complete(c)
        if a.page=="settings" and not a.link.err then a.note="VRM refreshed" end
        changed(c)
    end
    if not a.link:refresh(ctx,complete,true) then
        a.note=a.link.err or "VRM busy"
    elseif a.link.busy then
        schedule(ctx)
    end
end
local function connect(ctx)
    local l=a.link
    if l.busy then return end
    if S.needsSetup() then page(ctx,"setup"); return end
    a.note=nil
    a.fromSettings=a.page=="settings"
    if not l.connected then
        if a.fromSettings then page(ctx,"connect") end
        ctx.device:keep_awake(150000)
    end
    l:discover(ctx,function(active)
        awake(active)
        if not l.sites then changed(active); return end
        local current=1
        if l.connected then
            for i,site in ipairs(l.sites) do
                if site.id==l.site then current=i; break end
            end
        end
        a.start=1+7*((current-1)//7)
        page(active,"sites",current-a.start+1)
        if #l.sites==1 and not l.connected then choose(active,1) end
    end)
    ctx:invalidate()
end
local function foreground(ctx)
    if ctx.net then ctx.net:keep_wifi(-1) end
    if a.timer then a.timer:cancel() end
    step(ctx,true)
end
function on_load(ctx)
    I.init(ctx)
    a.link=L.open(ctx)
    a.p=P.load(ctx,a.link)
    read(ctx)
    page(ctx,home())
    foreground(ctx)
end
local function back(ctx)
    if a.page=="setup" then
        page(ctx,"connect")
    elseif a.link.pair then
        a.link:cancel(ctx)
        awake(ctx)
        page(ctx,"connect")
        schedule(ctx)
    elseif a.page=="sites" then
        a.link:cancel(ctx)
        if a.fromSettings then page(ctx,"settings",7) else page(ctx,home()) end
        schedule(ctx)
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
        if a.link.remember and not P.save(ctx,a.p) then a.p.awake=not a.p.awake; a.note="Check reader storage" end
        awake(ctx)
    elseif n==3 then edit(ctx,"alias","Display name")
    elseif n==4 then edit(ctx,"solar","Solar capacity (kW)")
    elseif n==5 then edit(ctx,"grid","Grid scale (kW)")
    elseif n==6 then edit(ctx,"load","AC load scale (kW)")
    elseif n==7 then connect(ctx)
    elseif n==8 then
        if a.link.connected then page(ctx,"disconnect")
        else a.link.remember=not a.link.remember end
    elseif n==9 then back(ctx)
    elseif n==10 and a.link.connected then refreshVRM(ctx) end
    ctx:invalidate()
end
local function visible()
    return math.min(7,#a.link.sites-a.start+1)
end
local function activate(ctx,n)
    if a.link.pair or a.page=="setup" then back(ctx)
    elseif a.page=="board" then
        if n==6 then page(ctx,"settings")
        else a.detail=n%5; page(ctx,"details") end
    elseif a.page=="settings" then settings(ctx,n)
    elseif a.page=="connect" then
        a.note=nil
        if n~=1 then page(ctx,"settings")
        elseif a.link.connected then
            if not a.link:refresh(ctx,changed,true) then changed(ctx) end
            ctx:invalidate()
        else connect(ctx) end
    elseif a.page=="details" then
        local nextId=S.nextDetail(a)
        if n==1 or not nextId then back(ctx)
        else a.detail=nextId; ctx:invalidate() end
    elseif a.page=="sites" then
        local shown=visible()
        if n<=shown then choose(ctx,a.start+n-1)
        elseif #a.link.sites>7 then
            local count=(#a.link.sites+6)//7
            a.start=1+7*(((a.start-1)//7+(n==shown+1 and -1 or 1))%count)
            page(ctx,"sites")
        end
    elseif a.page=="disconnect" then
        if n==1 then back(ctx)
        elseif a.link:disconnect(ctx) then
            a.p=P.load(ctx,a.link)
            awake(ctx)
            if ctx.lockscreen and ctx.lockscreen:is_default() then ctx.lockscreen:clear_default() end
            page(ctx,"connect")
            changed(ctx)
        else ctx:invalidate() end
    end
end
local function tap(ctx,x,y)
    if a.link.pair or a.page=="setup" then
        if y>=709 and y<780 then return 1 end
    elseif a.page=="board" then
        for i,b in pairs(B.layout(a.d,false).boxes) do
            if x>=b[1] and y>=b[2] and x<b[1]+b[3] and y<b[2]+b[4] then return i end
        end
    elseif a.page=="connect" then
        if y>=489 and y<551 then return 1 elseif y>=577 and y<639 then return 2 end
    elseif x<=67 and y<=69 then back(ctx)
    elseif a.page=="settings" then
        if y>=88 and y<624 then return 1+(y-88)//67 end
        if y>=723 and y<778 then return a.link.connected and x>=240 and 10 or 9 end
    elseif a.page=="details" and y>=717 and y<773 then return x<240 and 1 or 2
    elseif a.page=="disconnect" and y>=665 and y<727 then return x<240 and 1 or 2
    elseif a.page=="sites" then
        local shown=visible()
        if y>=120 and y<120+68*shown then return 1+(y-120)//68 end
        if #a.link.sites>7 and y>=690 and y<750 then return shown+(x<240 and 1 or 2) end
    end
end
local function moveCard(ctx,layout,id,key,delta)
    -- Use the drawn rows for both full-width cards and the two-column grid.
    local rows,order={},{}
    local row,col,pos
    for i=1,6 do
        local b=layout.boxes[i]
        if b then
            if #rows==0 or rows[#rows].y~=b[2] then rows[#rows+1]={y=b[2]} end
            local current=rows[#rows]
            current[#current+1]=i
            order[#order+1]=i
            if i==id then row,col,pos=#rows,#current,#order end
        end
    end
    if not ctx.input.keys.ok then return order[(pos-1+delta)%#order+1] end
    if key=="left" or key=="right" then return rows[row][3-col] or id end
    local destination=rows[(row-1+delta)%#rows+1]
    return destination[col] or destination[1]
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
    local board=a.page=="board" and B.layout(a.d,false)
    local n=a.focus or (board and (board.ids[1] or 5)) or 1
    if k=="ok" then activate(ctx,n); return true end
    local delta=(k=="down" or k=="right") and 1 or -1
    if board then
        n=moveCard(ctx,board,n,k,delta)
    else
        local count=2
        if a.link.pair or a.page=="setup" then count=1
        elseif a.page=="settings" then count=a.link.connected and 10 or 9
        elseif a.page=="details" and not S.nextDetail(a) then count=1
        elseif a.page=="sites" then count=visible()+(#a.link.sites>7 and 2 or 0) end
        n=(n-1+delta)%count+1
    end
    a.focus=n
    ctx:invalidate()
    return true
end
function on_resume(ctx)
    foreground(ctx)
end
function on_leave(ctx)
    if a.timer then a.timer:cancel() end
    a.link:cancel()
end
