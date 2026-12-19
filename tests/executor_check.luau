--[=[
	Headless check for a live executor: loads init.lua and ui.lua with a stub Iris (no
	window, no render loop) and prints what the placeholders and the token endpoint answer.

	loadstring(game:HttpGet("https://raw.githubusercontent.com/Night5449791/Luau-DiscordRPC/main/tests/executor_check.luau"))()
]=]

local base = "https://raw.githubusercontent.com/Night5449791/Luau-DiscordRPC/main/"
local stamp = tostring(os.clock())

local function fetch(path)
	return game:HttpGet(base .. path .. "?t=" .. stamp)
end

local RPC = assert(loadstring(fetch("init.lua")), "init.lua did not compile")()

local irisStub = {
	State = function(value)
		return {
			value = value,
			set = function(self, next_)
				self.value = next_
			end,
			get = function(self)
				return self.value
			end,
		}
	end,
}

function irisStub:Connect() end
function irisStub:Init() end
function irisStub:PushId() end
function irisStub:PopId() end

local UI = assert(loadstring(fetch("ui.lua")), "ui.lua did not compile")(RPC, irisStub)

local function show(name, value)
	print(name .. ": " .. tostring(value))
end

show("executor", UI.resolve("{executor}"))

UI.resolve("{game.creatorName}")
task.wait(1.5)

show("presence", UI.resolve("{game.name} by {game.creatorName} | {server.players}/{server.maxPlayers} | {player.name} ({player.accountAge}d) | {time} {date} | {uptime}"))
show("game", UI.resolve("{game.placeId} {game.jobId} {game.creatorId} {game.creatorType} | {nope}"))
show("storage", "folder=" .. tostring(isfolder("InhalerRPC")) .. " cfg=" .. tostring(isfile("InhalerRPC/discordRpc.json")) .. " token=" .. tostring(isfile("InhalerRPC/discord.json")))

-- A fake code should be refused by Discord itself (invalid_grant), not by the HTTP layer.
local session = RPC.login({ clientId = "1582736695781236858", redirectUri = "http://127.0.0.1/callback" })
local callback = session.redirectUri .. "?code=bogus&state=" .. session.state
local ok, token, err = pcall(RPC.exchange, session, callback)

show("exchange", ok and (token and "unexpected token" or tostring(err)) or ("threw " .. tostring(token)))
