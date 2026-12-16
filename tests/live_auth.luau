local fs = require("@lune/fs")
local serde = require("@lune/serde")
local function expose(name, value)
	_G[name] = value
	return value
end

task = expose("task", require("@lune/task"))
net = expose("net", require("@lune/net"))
game = { GetService = function() return {
	JSONEncode = function(_, v) return serde.encode("json", v) end,
	JSONDecode = function(_, v) return serde.decode("json", v) end,
	GenerateGUID = function() return "aaaaaaaa-bbbb-4000-8000-cccccccccccc" end,
} end }
request = expose("request", function(o)
	local r = net.request({ url = o.Url, method = o.Method, headers = o.Headers, body = o.Body })
	return { Success = r.ok, StatusCode = r.statusCode, Body = r.body or "" }
end)

local RPC = loadstring(fs.readFile("init.lua"))()
local session = RPC.login({ clientId = "1447278780795064401", redirectUri = "https://localhost/" })

local tokens, err = RPC.exchange(session, "https://localhost/?code=bogus&state=" .. session.state)
print("exchange ->", tokens, err)
assert(tokens == nil, "bogus code must fail")
assert(err and err ~= "", "should carry an error")

local stateErr = select(2, RPC.exchange(session, "https://localhost/?code=bogus&state=wrong"))
print("state check ->", stateErr)
assert(stateErr == "state mismatch")

local assets, assetErr = RPC.registerAssets("1447278780795064401", "bogus", { "https://example.com/a.png" })
print("assets ->", next(assets) and "resolved" or "none", assetErr)
assert(assetErr ~= nil, "unauthorized assets must report")
print("AUTH LIVE OK")
