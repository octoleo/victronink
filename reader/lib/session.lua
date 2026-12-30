-- As in Nextink, protect private files against accidental copying across readers.
-- The app-specific ID is a device binding, not a hardware-backed secret.
local D=require("lib.deployment")
local S={auth="victron-login.bin",cache="victron-data.bin"}
local function key(ctx)
    local id=ctx.device.id_for_app
    if not ctx.crypto or type(id)~="string" or #id~=32 or id:find("[^0-9a-fA-F]") then return end
    return ctx.hash:sha256("victronink/v1\0"..id)
end
local function aad(file)
    return "victronink/v1\0"..file.."\0"..D.origin.."\0"..D.client_id
end
function S.save(ctx,file,t)
    local k=key(ctx)
    local plain=k and ctx.json:encode(t)
    local iv=plain and ctx.random:bytes(12)
    local data=iv and ctx.crypto:aes_gcm_encrypt(k,iv,plain,aad(file))
    return data and ctx.storage:write(file,iv..data)
end
function S.load(ctx,file)
    local raw,err=ctx.storage:read(file)
    if not raw then return nil,err~="not_found" end
    local k=key(ctx)
    if not k or #raw<29 or #raw>131072 then return nil,true end
    local plain=ctx.crypto:aes_gcm_decrypt(k,raw:sub(1,12),raw:sub(13),aad(file))
    local t=plain and ctx.json:decode(plain)
    if type(t)~="table" or t==ctx.json.null then return nil,true end
    return t,false
end
function S.remove(ctx,file)
    local ok,why=ctx.storage:remove(file)
    return ok or why=="not_found" or ctx.storage:write(file,"")
end
return S
