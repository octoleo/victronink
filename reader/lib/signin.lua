local I,O=require("lib.ink"),require("lib.oauth")
local text,line=I.text,I.line
local S={option="Stay signed in"}
function S.action(l) return l.remember and "On" or "Off" end
function S.optionClick(a) a.link.remember=not a.link.remember; return true end
function S.needsSetup() return not O.ready() end
function S.setup(ctx,g,a)
    local function T(k) return ctx.i18n:t(k) end
    I.brand(g,16,48)
    line(g,16,96,464,96)
    text(g,240,210,448,T("Pairing setup pending"),26,true)
    text(g,240,290,448,T("This build needs a registered callback."),19)
    text(g,240,334,448,T("The app owner sets this up once."),19)
    text(g,240,421,448,"github.com/octoleo/victronink",19,true)
    I.button(g,14,709,452,62,T("Back"),a.focus==1)
end
function S.start(ctx,a,discover)
    if O.ready() then ctx.device:keep_awake(150000) end
    discover(ctx)
end
local function pair(ctx,g,T,p)
    if p.qr then
        text(g,240,133,442,T("Scan with your phone"),26,true)
        local q=p.qr
        g:image(q,240-q.width//2,318-q.width//2,{invert=ctx.device:display().dark})
        text(g,240,513,436,p.code:sub(1,3).." "..p.code:sub(4),38,true)
        text(g,240,563,454,T("Check this code on your phone."),21)
        text(g,240,600,456,T("Sign in to Victron and approve access."),19)
        line(g,30,639,450,639,1)
        local remaining=math.ceil(O.remaining(ctx,p)/60)
        local note=p.warning and T(p.warning) or T("Minutes left").."  "..remaining
        text(g,240,670,442,note,19,true)
    else
        text(g,240,368,440,T(p.claimed and "Finishing sign-in..." or "Creating QR code..."),23,true)
    end
    I.button(g,14,709,452,62,T("Cancel"),not ctx.input.pointer)
end
function S.connect(ctx,g,a)
    local l=a.link
    local function T(k) return ctx.i18n:t(k) end
    I.brand(g,16,48)
    line(g,16,96,464,96)
    if ctx.lock then
        text(g,240,374,442,T(l.connected and "Waiting for readings" or "Unlock to connect"),23,true)
        return
    end
    if l.pair then return pair(ctx,g,T,l.pair) end
    if l.connected then
        text(g,240,218,444,T("Waiting for readings"),26,true)
        text(g,240,293,440,T(l.err or "Connecting..."),19)
    else
        text(g,24,148,434,T("Connect your installation"),26,true,"left")
        local steps={"Scan the QR code with your phone","Sign in to Victron","Approve read-only access"}
        for i,k in ipairs(steps) do
            local y=160+i*72
            g:circle(46,y,18,{line_width=2})
            text(g,46,y,27,tostring(i),19,true)
            text(g,85,y,371,T(k),21,false,"left")
        end
        text(g,240,447,450,T(a.note or l.err or "Have your phone ready."),19,true)
    end
    local action=l.busy and "Connecting..." or l.connected and "Try again" or
        (l.err=="QR code expired" and "New code" or "Show QR code")
    if not O.ready() then action="Setup instructions" end
    I.button(g,14,489,452,62,T(action),a.focus==1)
    I.button(g,14,577,452,62,T("Settings"),a.focus==2,true)
    line(g,16,684,464,684)
    text(g,240,716,450,T("Read-only Victron dashboard"),19,true)
    text(g,240,755,448,T(l.remember and "Stay signed in on this reader" or "Sign out when you leave"),17)
end
function S.disconnectNote(g,T,l)
    text(g,240,319,448,T("Removes your login and saved readings."),19)
    text(g,240,364,448,T("Also requests revocation from Victron."),19)
end
return S
