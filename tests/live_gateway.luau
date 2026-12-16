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

local RPC = loadstring(fs.readFile("init.lua"))()

local sent = {}
local probe = RPC.connectSocket
RPC.connectSocket = function(url)
	local socket = probe(url)
	if not socket then return nil, "no socket" end
	local send = socket.send
	socket.send = function(text)
		sent[#sent + 1] = text
		return send(text)
	end
	return socket
end

local client = RPC.new({ clientId = "1582736695781236858", token = "mfa.bogus.invalid", maxReconnects = 0 })
local started = os.clock()
local ok, why = client:connect()
print("connect ->", ok, why, string.format("%.2fs", os.clock() - started))
print("frames sent:", #sent, "user:", client.user and client.user.username)
assert(not ok, "bogus token must not reach READY")
local identify = sent[1] and serde.decode("json", sent[1])
assert(identify and identify.op == 2, "identify was not sent")
print("identify d:", serde.encode("json", identify.d))
assert(identify.d.token == "Bearer mfa.bogus.invalid")
assert(identify.d.intents == 0 and identify.d.compress == false)
client.state = "closed"
print("LIVE GATEWAY OK")
