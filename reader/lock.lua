-- Independent, one-frame lock session. The host owns wake-ups and networking.
local I,B,P,L=require("lib.ink"),require("lib.board"),require("lib.prefs"),require("lib.link")
local a={}
function on_load(ctx)
    local started=ctx.clock:millis()
    I.init(ctx)
    a.link=L.open(ctx)
    a.p=P.load(ctx,a.link)
    if a.link.connected and ctx.lock.net then
        a.link.wakeStarted=started
        a.link:refresh(ctx,function(c) P.bind(c,a.p,a.link) end)
    end
end
function on_draw(ctx,g)
    a.d=a.link.snapshot
    a.age=a.link:age(ctx)
    if a.d then B.draw(ctx,g,a,true)
    else g:clear(); require("lib.screens").connect(ctx,g,a) end
end
