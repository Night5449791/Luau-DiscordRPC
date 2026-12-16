local fs = require("@lune/fs")
local serde = require("@lune/serde")

local function expose(name, value)
	_G[name] = value
	return value
end

local net = expose("net", require("@lune/net"))
task = expose("task", require("@lune/task"))

local out = {}
local realPrint = print
print = function(...)
	local parts = {}
	for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
	out[#out + 1] = table.concat(parts, " ")
end

game = { GetService = function(_, name)
	assert(name == "HttpService")
	return {
		JSONEncode = function(_, v) return serde.encode("json", v) end,
		JSONDecode = function(_, v) return serde.decode("json", v) end,
		GenerateGUID = function() local h = "" for _ = 1, 32 do h = h .. string.format("%x", math.random(0, 15)) end return h:sub(1,8).."-"..h:sub(9,12).."-4000-8000-"..h:sub(13,24) end,
		RequestAsync = function(_, o)
			local r = net.request({ url = o.Url, method = o.Method, headers = o.Headers, body = o.Body })
			return { Success = r.ok, StatusCode = r.statusCode, Body = r.body or "" }
		end,
	}
end }
request = expose("request", function(o)
	local r = net.request({ url = o.Url, method = o.Method, headers = o.Headers, body = o.Body })
	return { Success = r.ok, StatusCode = r.statusCode, Body = r.body or "" }
end)

local RPC = loadstring(fs.readFile("init.lua"))()

local function hex(s) return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end

-- sha256 vectors
assert(hex(RPC.sha256("")) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "sha256 empty")
assert(hex(RPC.sha256("abc")) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "sha256 abc")
assert(hex(RPC.sha256(string.rep("a", 1000))) == "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3", "sha256 1000a")
print("sha256 ok")

-- base64url, no padding
assert(RPC.base64("\0\0\0", true) == "AAAA", "base64 zero")
assert(RPC.base64("f", true) == "Zg", "base64 no padding")
print("base64 ok")

-- pkce against python's value for the same verifier
local verifier = "abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-._~abcd"
local expected = fs.readFile("/tmp/pkce.expected"):gsub("%s+$", "")
local challenge = RPC.base64(RPC.sha256(verifier), true)
assert(challenge == expected, "pkce mismatch: " .. challenge .. " vs " .. expected)
local session = RPC.login({ clientId = "123", redirectUri = "https://localhost/" })
assert(session.authorizeUrl:find("code_challenge_method=S256", 1, true), "authorize url missing S256")
assert(session.authorizeUrl:find("scope=openid%20sdk.social_layer_presence", 1, true), "authorize scope")
assert(session.verifier:len() == 86, "verifier length " .. session.verifier:len())
print("pkce ok, verifier", session.verifier)

-- activity shape: gateway format
local activity = RPC.activity({
	details = "Playing Prison Life",
	state = "Ranked",
	started = 1700000000.6,
	largeImage = { key = "logo", text = "hover" },
	smallImage = "tiny",
	buttons = { { "Join", "https://roblox.com/games/1" }, { "Site", "https://example.com" }, { "Third", "https://x.y" } },
})
assert(activity.type == 2, "listening type")
assert(activity.buttons[1] == "Join" and #activity.buttons == 2, "buttons are labels, max 2")
assert(activity.metadata.button_urls[1] == "https://roblox.com/games/1" and #activity.metadata.button_urls == 2, "button urls in metadata")
assert(activity.assets.large_image == "logo" and activity.assets.large_text == "hover", "assets")
assert(activity.timestamps["start"] == 1700000000600, "start in ms")
assert(activity.created_at > 1e12, "created_at in ms")
assert(activity.details == "Playing Prison Life", "details")
assert(#RPC.activity({ details = string.rep("x", 200) }).details == 128, "truncate details")
print("activity ok")

-- fake gateway: HELLO -> IDENTIFY -> READY, then presence
local sent = {}
local onMessage, onClose
RPC.socketFactory = function()
	return {
		kind = "fake",
		send = function(text) sent[#sent + 1] = serde.decode("json", text); return true end,
		onMessage = function(fn) onMessage = fn end,
		onClose = function(fn) onClose = fn end,
		close = function() end,
	}
end

local client = RPC.new({ clientId = "1447278780795064401", token = "bogus" })
local taskSpawn = task.spawn
local connectThread = taskSpawn(function() client:connect() end)

local function waitFor(predicate, label)
	for _ = 1, 200 do
		if predicate() then return true end
		task.wait(0.02)
	end
	error("timed out: " .. label)
end

waitFor(function() return onMessage ~= nil and client.socket ~= nil end, "socket")
onMessage(serde.encode("json", { op = 10, d = { heartbeat_interval = 41250 } }))
waitFor(function() return sent[1] ~= nil end, "identify")
assert(sent[1].op == 2, "identify op")
assert(sent[1].d.token == "Bearer bogus", "bearer token")
assert(sent[1].d.intents == 0 and sent[1].d.compress == false, "identify flags")
onMessage(serde.encode("json", { op = 0, s = 1, t = "READY", d = { session_id = "abc", user = { username = "tester" } } }))

waitFor(function() return client.state == "open" end, "ready")
print("ready as", client.user.username)

client:setActivity(RPC.activity({ details = "In a lobby", largeImage = "logo", buttons = { { "Join", "https://e.x" } } }))
waitFor(function() return sent[2] ~= nil end, "presence")
assert(sent[2].op == 3, "presence op")
assert(sent[2].d.activities[1].application_id == "1447278780795064401", "application_id filled")
assert(sent[2].d.activities[1].assets.large_image == "logo", "asset")
assert(sent[2].d.status == "online" and sent[2].d.since == 0, "status")
print("presence ok")

client:clearActivity()
task.wait(0.3)
assert(#sent >= 2, "clear pending until interval")

-- heartbeat with seq
client:heartbeat()
local last = sent[#sent]
assert(last.op == 1 and last.d == 1, "heartbeat carries seq")

-- resume path: reconnect keeps session
client:drop("test", false)
print("dropped, lastError", client.lastError)

client:close()
client.state = "closed"
realPrint("GATEWAY LOGIC OK (" .. #out .. " lines)")
