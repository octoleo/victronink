-- Keep the MCP and OAuth client identifiers in sync with the reader package.
local version="1.0.0"
return {
    version=version,
    -- The HTTP deadline includes joining a saved network and obtaining an IP.
    -- Lock sessions have their own, shorter budget.
    timeout=function(ctx,ms)
        if not ctx.lock and not ctx.device:radios().wifi_connected then return math.max(ms,30000) end
        return ms
    end,
    agent="Victronink/"..version.." (+https://github.com/octoleo/victronink)"
}
