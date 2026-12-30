-- The classic token build stays separate from the QR login.
local I=require("lib.ink")
local text,line=I.text,I.line
local function tr(ctx) return function(k) return ctx.i18n:t(k) end end
local S={option="VRM access token"}
function S.action(l) return l.configId and "Studio" or "Set up" end
function S.autoConnect(l)
    return l.configId and not l.connected and not l.paused and not l.err
end
function S.optionClick(a)
    if a.link.configId then a.note="Change the token in Studio."; return true end
end
function S.start(ctx,a,discover)
    local l=a.link
    if l.connected or l.configId then discover(ctx); return end
    if l.retryKey and not a.fromSettings then discover(ctx,l.retryKey); return end
    ctx.input:text({title=ctx.i18n:t("VRM access token"),text="",max_bytes=256,secret=true},
        function(c,s)
            if s then discover(c,(s:match("^%s*(.-)%s*$"))) end
        end)
end
function S.connect(ctx,g,a)
    local T,l=tr(ctx),a.link
    I.brand(g,16,48)
    line(g,16,96,464,96)
    if ctx.lock then
        text(g,240,374,442,T(l.connected and "Waiting for readings" or "Unlock to connect"),23,true)
        return
    end
    if l.connected or l.configId then
        local heading=l.connected and "Waiting for readings" or "Connect your installation"
        text(g,240,218,444,T(heading),26,true)
        local note=a.note or (not l.busy and l.err)
        if note then text(g,240,293,440,T(note),19) end
        if l.configId and (note=="Token rejected by VRM" or note=="Enter a valid VRM token" or note=="VRM access denied") then
            text(g,240,357,440,T("Change the token in Studio."),19)
        end
    else
        text(g,24,144,433,T("Connect your installation"),26,true,"left")
        local steps={"Create a personal token in VRM","Enter the token on this reader","Choose your VRM installation"}
        for i,k in ipairs(steps) do
            local y=168+i*73
            g:circle(46,y,18,{line_width=2})
            text(g,46,y,27,tostring(i),19,true)
            text(g,85,y,370,T(k),21,false,"left")
        end
        text(g,240,450,448,T(a.note or l.err or "Never enter your VRM password."),17,true)
    end
    local action=l.configId and "Connect VRM" or "Enter VRM token"
    if l.busy then action="Connecting..."
    elseif l.connected or l.retryKey or (l.configId and l.err) then action="Try again" end
    I.button(g,14,489,452,62,T(action),a.focus==1)
    I.button(g,14,577,452,62,T("Settings"),a.focus==2,true)
    line(g,16,683,464,683)
    text(g,240,717,445,T("Read-only Victron dashboard"),19,true)
    text(g,240,758,442,T(l.configId and "Token supplied by Studio" or "Your token is saved on this reader."),17)
end
function S.disconnectNote(g,T,l)
    text(g,240,319,448,T(l.configId and "Clears readings. The app keeps the token."
        or "This removes the saved token and readings."),19)
    text(g,240,364,448,T("Revoke the token separately in VRM."),19)
end
return S
