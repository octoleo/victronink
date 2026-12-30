-- X4 portrait primitives. All arguments sent to the graphics API are integers.
local I = {}
local sizes = {15,17,19,21,23,26,29,34,38,44,50,56,62}
local fonts = {}
local brand
local round = function(x) return math.floor(x + .5) end
function I.init(ctx)
    if not ctx.lock and ctx.budget then ctx.budget:extend() end
    brand=ctx.package:image("brand_header")
    for _,px in ipairs(sizes) do
        fonts[px] = ctx.fonts:size(px, px>44 and "0123456789.%" or "A") or ctx.fonts.medium
    end
end
-- Native-size artwork keeps the cable and lettering identical across fonts.
function I.brand(g,x,y)
    if brand then g:image(brand,x,y-18)
    else I.text(g,x,y,304,"Victronink",44,true,"left") end
end
function I.font(s,px,w,b)
    local f = fonts[px] or fonts[21]
    local opts = {bold=b or false,tabular=true}
    local width = f:measure(s,opts)
    if not width then return f,0 end
    if width>w then
        for n=#sizes,1,-1 do
            if sizes[n] < px then
                f=fonts[sizes[n]]
                width=f:measure(s,opts) or 0
                if width<=w then break end
            end
        end
    end
    return f,width
end
function I.text(g,x,y,w,s,px,b,align,color)
    if type(s)~="string" or s=="" then return end
    local f,tw=I.font(s,px,w,b)
    local opts={font=f,bold=b or false,tabular=true,align=align or "center",valign="middle",color=color or 15}
    if tw<=w and tw>0 then
        g:text(x,y,s,opts)
        -- The native bold pass thickens verticals by just one pixel. Reinforce
        -- large Latin headings and digits in both axes, keeping the measured
        -- text inside its box. Dense scripts retain their native counters.
        local size=math.min(px,f.line_height)
        if b and size>=23 and not s:find("[^ -~]") then
            local extra=math.min(w-tw,size>=50 and 3 or size>=34 and 2 or 1)
            local dx=align=="left" and 0 or align=="right" and -extra or
                tw//2-(tw+extra)//2
            for i=dx,dx+extra do
                if i~=0 then g:text(x+i,y,s,opts) end
            end
            local mid=x+dx+extra//2
            g:text(mid,y+1,s,opts)
            if size>=34 then g:text(mid,y-1,s,opts) end
            if size>=50 then g:text(mid,y+2,s,opts) end
        end
    else
        opts.wrap,opts.overflow="none","ellipsis"
        local left = align=="left" and x or align=="right" and x-w or x-w//2
        g:text_box(left,y-18,w,36,tw==0 and "--" or s,opts)
    end
end
function I.line(g,x,y,xx,yy,n,c)
    g:line(x,y,xx,yy,{line_width=n or 2,color=c or 15})
end
function I.rect(g,x,y,w,h,r,n,fill,c)
    g:rect(x,y,w,h,{radius=r or 0,line_width=n or 2,fill=fill or false,color=c or 15})
end
function I.button(g,x,y,w,h,label,focus,gear)
    I.rect(g,x,y,w,h,8,focus and 4 or 2,focus)
    local col=focus and 0 or 15
    local mid=x+w//2
    if gear then I.icon(g,"gear",mid-53,y+h//2,col) end
    I.text(g,mid+(gear and 15 or 0),y+h//2,w-(gear and 90 or 22),label,21,true,"center",col)
end
function I.icon(g,key,x,y,c)
    local p={color=c or 15,line_width=2}
    local function path(t,n)
        for i=1,#t,2 do t[i]=t[i]+x; t[i+1]=t[i+1]+y end
        g:polyline(t,{color=c or 15,line_width=n or 2})
    end
    if key=="sun" then
        g:circle(x,y,10,p)
        for i=0,7 do
            local a=i*math.pi/4
            local u,v=math.cos(a),math.sin(a)
            path({round(13*u),round(13*v),round(18*u),round(18*v)},3)
        end
    elseif key=="cell" then
        I.rect(g,x-18,y-10,36,21,4,2)
        I.rect(g,x+18,y-5,4,11,1,1,true)
        for i=0,2 do I.rect(g,x-13+i*7,y-6,5,13,1,1,true) end
    elseif key=="grid" then
        path({-10,18,-4,-12,0,-18,4,-12,10,18,-7,7,7,7,-5,-5,5,-5,-7,7,-10,18})
        path({-13,-5,0,-14,13,-5,-13,-5})
        path({-15,5,0,-4,15,5,-15,5})
        path({10,18,-7,7}); path({-10,18,7,7})
    elseif key=="house" then
        path({-17,0,0,-15,17,0},3)
        path({-13,-2,-13,15,13,15,13,-2},3)
        path({-4,14,-4,4,4,4,4,14})
    elseif key=="wifi" then
        for _,r in ipairs({19,13,7}) do g:arc(x,y+8,r,225,315,{line_width=3}) end
        g:circle(x,y+9,2,{fill=true})
    elseif key=="gear" then
        local t={}
        for i=0,31 do
            local a=i*math.pi/16
            local r=i%4<2 and 13 or 10
            t[#t+1]=round(r*math.cos(a)); t[#t+1]=round(r*math.sin(a))
        end
        t[#t+1]=t[1]; t[#t+1]=t[2]
        path(t); g:circle(x,y,5,p)
    elseif key=="check" then
        g:circle(x,y,11,p); path({-5,0,-1,4,6,-4})
    elseif key=="next" then path({-3,-6,3,0,-3,6},3)
    elseif key=="back" then path({4,-7,-3,0,4,7},3)
    end
end
return I
