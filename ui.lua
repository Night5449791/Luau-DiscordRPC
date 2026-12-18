--[=[
	BetterIris panel for init.lua: login once, keep the token, dial the presence.

	```lua
	local RPC = loadstring(readfile("DiscordRPC/init.lua"))()
	local UI = loadstring(readfile("DiscordRPC/ui.lua"))(RPC)
	UI:open()
	```

	Pass Iris as the second argument if you already loaded it; otherwise the loader is
	fetched from the BetterIris repo once and reused. Loading this file again unloads the
	previous panel (disconnects its render callback) before building the new one. Everything
	is written under `InhalerRPC/` in the executor workspace: config in
	`InhalerRPC/discordRpc.json`, token in `InhalerRPC/discord.json`.
]=]

-- Luau2RPC, the app that owns the presence scope; anything in config.appId wins.
local defaultAppId = "1582736695781236858"

-- Same defaults Fishstrap ships: game name as details, "by <creator>" as state, a game page button.
local defaultDetails = "{game.name}"
local defaultState = "by {game.creatorName}"
local defaultButtonLabel = "See game page"
local defaultButtonUrl = "https://www.roblox.com/games/{game.placeId}"

local irisLoader = "https://raw.githubusercontent.com/Night5449791/BetterIris/main/loader.lua"

local RPC, irisOverride = ...

local HttpService = game:GetService("HttpService")

-- Executor APIs (identifyexecutor, clipboard, request...) live in getgenv(), not _G.
local function env()
	local ok, genv = pcall(getgenv)

	if ok and type(genv) == "table" then
		return genv
	end

	local fallbackOk, fallback = pcall(getfenv, 0)

	return fallbackOk and type(fallback) == "table" and fallback or {}
end

local function nowMs()
	return RPC.now() * 1000
end

-- elapsedTime() is a monotonic executor global in seconds; os.clock is the fallback.
local function elapsedNow()
	local fn = env().elapsedTime

	if type(fn) == "function" then
		local ok, value = pcall(fn)

		if ok and type(value) == "number" then
			return value
		end
	end

	local clock = os.clock
	return type(clock) == "function" and clock() or RPC.now()
end

local folder = "InhalerRPC"
local tokenFile = folder .. "/discord.json"
local configFile = folder .. "/discordRpc.json"

local function ensureFolder()
	pcall(makefolder, folder)
end


local function readJson(path, fallback)
	local ok, text = pcall(readfile, path)

	if not ok or type(text) ~= "string" or text == "" then
		return fallback
	end

	local decoded
	ok, decoded = pcall(function()
		return HttpService:JSONDecode(text)
	end)

	if ok and type(decoded) == "table" then
		return decoded
	end

	return fallback
end

local function writeJson(path, value)
	ensureFolder()
	pcall(writefile, path, HttpService:JSONEncode(value))
end

-- Pull pre-InhalerRPC files in once so an existing token is not lost.
local function adoptLegacy(path, legacyPath)
	if readJson(path, nil) ~= nil then
		return
	end

	local ok, text = pcall(readfile, legacyPath)

	if ok and type(text) == "string" and text ~= "" then
		pcall(writefile, path, text)
	end
end

local function copy(text)
	local scope = env()

	for _, name in ipairs({ "setclipboard", "toClipboard", "writeclipboard" }) do
		local fn = scope[name]

		if type(fn) == "function" then
			local ok, result = pcall(fn, text)
			return ok and result ~= false
		end
	end

	return false
end

local function paste()
	local scope = env()

	for _, name in ipairs({ "getclipboard", "fromClipboard", "readclipboard" }) do
		local fn = scope[name]

		if type(fn) == "function" then
			local ok, text = pcall(fn)

			if ok and type(text) == "string" then
				return text
			end
		end
	end

	return nil
end

local function openUrl(url)
	local scope = env()
	local syn = scope.syn

	if type(syn) == "table" and type(syn.openURL) == "function" then
		local ok = pcall(syn.openURL, url)
		if ok then
			return true
		end
	end

	for _, name in ipairs({ "openURL", "openurl", "openbrowser", "openBrowser", "open_link", "openLink" }) do
		local fn = scope[name]

		if type(fn) == "function" then
			local ok = pcall(fn, url)
			if ok then
				return true
			end
		end
	end

	return false
end

local shared = env()

-- One panel per process: loading this file again unloads the previous one first.
local previous = shared.InhalerRPCUI or shared.InhalerUI

if type(previous) == "table" then
	if type(previous.unload) == "function" then
		pcall(previous.unload)
	elseif type(previous.close) == "function" then
		pcall(previous.close)
	end
end

local Iris = irisOverride or shared.InhalerRPCIris

if not Iris then
	if type(shared.Iris) == "table" then
		Iris = shared.Iris
	else
		local loader = assert(loadstring(game:HttpGet(irisLoader)), "BetterIris loader did not compile")
		Iris = loader()
	end

	shared.InhalerRPCIris = Iris
end

pcall(Iris.Init, nil, nil, true)

ensureFolder()
adoptLegacy(configFile, "discordRpc.json")
adoptLegacy(tokenFile, "discord.json")

local config = readJson(configFile, {}) or {}
local tokens = readJson(tokenFile, {}) or {}

if type(tokens.accessToken) ~= "string" or tokens.accessToken == "" then
	tokens = {}
end

-- A unique push id per load keeps a reloaded panel from reusing the old load's states and widgets.
local instanceId = "inhalerRpc-" .. tostring(math.random(1, 1e9))

Iris.PushId(instanceId)

local appIdState = Iris.State(config.appId or defaultAppId)
local redirectState = Iris.State(config.redirectUri or "http://127.0.0.1/callback")
local authorizeState = Iris.State("")
local callbackState = Iris.State("")

local nameState = Iris.State(config.name or "{game.name}")
local detailsState = Iris.State(config.details or defaultDetails)
local stateTextState = Iris.State(config.state or defaultState)
local typeState = Iris.State(config.type or "listening")
local statusState = Iris.State(config.status or "online")
local largeKeyState = Iris.State(config.largeKey or "")
local largeTextState = Iris.State(config.largeText or "")
local button1Label = Iris.State(config.button1Label or defaultButtonLabel)
local button1Url = Iris.State(config.button1Url or defaultButtonUrl)
local button2Label = Iris.State(config.button2Label or "")
local button2Url = Iris.State(config.button2Url or "")
local useStart = Iris.State(config.useStart ~= false)

local note = Iris.State("")
local opened = Iris.State(true)
local size = Iris.State(Vector2.new(460, 560))
local tabIndex = Iris.State(1)
local cooldown = Iris.State(0)

Iris.PopId()

-- The verifier has to outlive the browser round trip, so it goes on disk too.
local pending = config.pending
local client
local startedAt
local uptimeBase

local Players = game:GetService("Players")

-- Creator name needs a yield, which the render loop cannot do, so it is fetched once in the background.
local creatorCache = { id = nil, name = nil, pending = false }

local function creatorName()
	local id = game.CreatorId

	if creatorCache.id ~= id then
		creatorCache = { id = id, name = nil, pending = true }

		local isGroup = tostring(game.CreatorType):find("Group") ~= nil

		task.spawn(function()
			local ok, name = pcall(function()
				if isGroup then
					return game:GetService("GroupService"):GetGroupInfoAsync(id).Name
				end

				return Players:GetNameFromUserIdAsync(id)
			end)

			creatorCache.name = ok and name and tostring(name) or ("#" .. tostring(id))
			creatorCache.pending = false
		end)
	end

	return creatorCache.name or ("#" .. tostring(id))
end

local placeholders = {
	["game.name"] = function()
		return RPC.gameName()
	end,
	["game.placeid"] = function()
		return game.PlaceId
	end,
	["game.jobid"] = function()
		return game.JobId ~= "" and game.JobId or "-"
	end,
	["game.creatorid"] = function()
		return game.CreatorId
	end,
	["game.creatortype"] = function()
		return tostring(game.CreatorType):match("([%w]+)$")
	end,
	["player.name"] = function()
		return Players.LocalPlayer.Name
	end,
	["player.displayname"] = function()
		return Players.LocalPlayer.DisplayName
	end,
	["player.userid"] = function()
		return Players.LocalPlayer.UserId
	end,
	["player.accountage"] = function()
		return math.floor(Players.LocalPlayer.AccountAge)
	end,
	["server.players"] = function()
		return #Players:GetPlayers()
	end,
	["server.maxplayers"] = function()
		return Players.MaxPlayers
	end,
	["game.creatorname"] = creatorName,
	["time"] = function()
		local ok, value = pcall(function()
			return DateTime.now():FormatLocalTime("HH:mm", "en-us")
		end)

		return ok and value or os.date("%H:%M")
	end,
	["date"] = function()
		local ok, value = pcall(function()
			return DateTime.now():FormatLocalTime("YYYY-MM-DD", "en-us")
		end)

		return ok and value or os.date("%Y-%m-%d")
	end,
	["uptime"] = function()
		local seconds = math.max(0, math.floor(elapsedNow() - (uptimeBase or elapsedNow())))
		local hours = math.floor(seconds / 3600)

		if hours > 0 then
			return string.format("%d:%02d:%02d", hours, math.floor(seconds % 3600 / 60), seconds % 60)
		end

		return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
	end,
	["executor"] = function()
		local scope = env()

		for _, key in ipairs({ "identifyexecutor", "getexecutorname" }) do
			local fn = scope[key]

			if type(fn) == "function" then
				local ok, name = pcall(fn)
				if ok and name and tostring(name) ~= "" then
					return tostring(name)
				end
			end
		end

		return "-"
	end,
}

placeholders["game.creator"] = creatorName
placeholders["user.name"] = placeholders["player.name"]
placeholders["user.id"] = placeholders["player.userid"]
placeholders["game.userid"] = placeholders["player.userid"]

-- Unknown {keys} stay literal so a typo shows up in the presence instead of vanishing.
local function resolve(text)
	return (string.gsub(text or "", "{([%w_%.%-]+)}", function(key)
		local fn = placeholders[string.lower(key)]

		if not fn then
			return nil
		end

		local ok, value = pcall(fn)

		return ok and value ~= nil and tostring(value) or nil
	end))
end

local function saveConfig()
	writeJson(configFile, {
		appId = appIdState.value,
		redirectUri = redirectState.value,
		name = nameState.value,
		details = detailsState.value,
		state = stateTextState.value,
		type = typeState.value,
		status = statusState.value,
		largeKey = largeKeyState.value,
		largeText = largeTextState.value,
		button1Label = button1Label.value,
		button1Url = button1Url.value,
		button2Label = button2Label.value,
		button2Url = button2Url.value,
		useStart = useStart.value,
		pending = pending,
	})
end

local function currentActivity()
	local buttons = {}

	for _, pair in ipairs({ { button1Label.value, button1Url.value }, { button2Label.value, button2Url.value } }) do
		if pair[1] ~= "" and pair[2] ~= "" then
			buttons[#buttons + 1] = { resolve(pair[1]), resolve(pair[2]) }
		end
	end

	return RPC.activity({
		name = resolve(nameState.value),
		type = typeState.value,
		details = resolve(detailsState.value),
		state = resolve(stateTextState.value),
		started = useStart.value and (startedAt or RPC.now()) or nil,
		largeImage = largeKeyState.value ~= "" and { key = largeKeyState.value, text = resolve(largeTextState.value) } or nil,
		buttons = buttons,
	})
end

local function applyPresence()
	if not client or client.state == "closed" or client.state == "idle" then
		note:set("connect first")
		return
	end

	if useStart.value and not startedAt then
		startedAt = RPC.now()
		uptimeBase = elapsedNow()
	end

	client.status = statusState.value
	local ok, status = client:setActivity(currentActivity())

	if not ok then
		note:set(tostring(status))
	elseif status == "sent" then
		note:set("presence sent to Discord")
	else
		note:set("queued: throttled, goes out within " .. tostring(client.interval) .. "s")
	end

	saveConfig()
end

local function startConnection(autoApply)
	if appIdState.value == "" then
		note:set("app id first")
		return
	end

	local current = RPC.new({
		clientId = appIdState.value,
		token = tokens.accessToken,
		refreshToken = tokens.refreshToken,
	})
	current.status = statusState.value
	client = current
	note:set("connecting")
	saveConfig()

	task.spawn(function()
		local ok, why = current:connect()

		if not ok and tokens.refreshToken then
			local fresh, refreshError = RPC.refresh(appIdState.value, tokens.refreshToken)

			if fresh then
				tokens = fresh
				writeJson(tokenFile, tokens)
				current:setToken(fresh)
				ok, why = current:connect()
			else
				why = tostring(why) .. " / refresh: " .. tostring(refreshError)
			end
		end

		if client ~= current then
			return
		end

		if not ok then
			note:set("failed: " .. tostring(why))
		elseif autoApply then
			applyPresence()
		else
			note:set("connected via " .. tostring(why))
		end
	end)
end

local function buildAuthorizeUrl()
	if appIdState.value == "" then
		note:set("app id first")
		return
	end

	local session = RPC.login({
		clientId = appIdState.value,
		redirectUri = redirectState.value,
	})

	pending = {
		clientId = session.clientId,
		redirectUri = session.redirectUri,
		verifier = session.verifier,
		state = session.state,
	}

	authorizeState:set(session.authorizeUrl)
	saveConfig()
	note:set("open the link, approve, paste the redirect back")
end

local function exchange(callback)
	if not pending then
		note:set("build the link first")
		return
	end

	if not callback or string.match(callback, "^%s*$") then
		note:set("paste the redirect url first")
		return
	end

	local fresh, err = RPC.exchange(pending, callback)

	if not fresh then
		note:set("exchange: " .. tostring(err))
		return
	end

	tokens = fresh
	pending = nil
	writeJson(tokenFile, tokens)
	saveConfig()
	note:set("token saved, scope " .. tostring(fresh.scope))
	startConnection(true)
end

local function resetTimer()
	startedAt = RPC.now()
	uptimeBase = elapsedNow()
end

local palette = {
	good = Color3.fromRGB(106, 202, 123),
	bad = Color3.fromRGB(235, 106, 106),
	warn = Color3.fromRGB(225, 190, 92),
	muted = Color3.fromRGB(148, 148, 148),
}

local placeholderNames = {
	"game.name",
	"game.placeId",
	"game.jobId",
	"game.creatorId",
	"game.creatorName",
	"game.creatorType",
	"player.name",
	"player.displayName",
	"player.userId",
	"player.accountAge",
	"server.players",
	"server.maxPlayers",
	"time",
	"date",
	"uptime",
	"executor",
}

local function renderTable(id, headers, rows)
	Iris.PushId(id)
	Iris.Table({ #headers, true })
	Iris.SetHeaderColumnIndex(1)

	for _, header in ipairs(headers) do
		Iris.Text({ header })
		Iris.NextColumn()
	end

	for _, row in ipairs(rows) do
		for _, cell in ipairs(row) do
			local text, color = cell, nil

			if type(cell) == "table" then
				text, color = cell[1], cell[2]
			end

			Iris.Text({ text, false, color })
			Iris.NextColumn()
		end
	end

	Iris.End()
	Iris.PopId()
end

local function stateColor()
	if not client then
		return palette.muted
	end

	if client.state == "open" then
		return palette.good
	end

	if client.state == "connecting" then
		return palette.warn
	end

	return palette.bad
end

local function presenceLabel()
	if not client then
		return "not connected"
	end

	if client.dirty then
		if client.lastPresence then
			local wait = math.max(0, math.ceil(((client.interval or RPC.interval) * 1000 - (nowMs() - client.lastPresence)) / 1000))
			return "queued, sends in " .. wait .. "s"
		end

		return "queued"
	end

	if client.lastPresence then
		local ago = math.max(0, math.floor((nowMs() - client.lastPresence) / 1000))
		return "sent " .. ago .. "s ago"
	end

	return "not sent"
end

local disconnect = Iris:Connect(function()
	Iris.PushId(instanceId)
	local connected = client ~= nil
	local ready = 1

	if connected and client.lastPresence then
		local interval = (client.interval or RPC.interval) * 1000
		ready = math.clamp((nowMs() - client.lastPresence) / interval, 0, 1)
	end

	cooldown:set(ready)

	Iris.Window({ "Luau2RPC" }, { size = size, isOpened = opened })
		Iris.SeparatorText({ "Status" })
		Iris.Text({
			"Client: " .. (connected and client.state or "idle")
				.. "    User: " .. (connected and client.user and tostring(client.user.username) or "-"),
		}, false, stateColor())
		Iris.Text({
			"Token: " .. (tokens.accessToken and "saved" or "none")
				.. "    Presence: " .. presenceLabel(),
		}, false, palette.muted)

		Iris.TabBar({}, { index = tabIndex })

		Iris.Tab({ "Account" })
		if tabIndex:get() == 1 then
			Iris.SeparatorText({ "App" })
			Iris.InputText({ "App ID", "1582736695781236858" }, { text = appIdState })
			Iris.InputText({ "Redirect", "http://127.0.0.1/callback" }, { text = redirectState })

			if Iris.Button({ "Build authorize link" }).clicked() then
				buildAuthorizeUrl()
			end

			if authorizeState.value ~= "" then
				Iris.InputText({ "Authorize URL", nil, true }, { text = authorizeState })
				Iris.SameLine()
					if Iris.Button({ "Copy" }).clicked() then
						note:set(copy(authorizeState.value) and "link copied" or "no clipboard in this executor")
					end
					if Iris.Button({ "Open" }).clicked() then
						if openUrl(authorizeState.value) then
							note:set("opened in browser")
						elseif copy(authorizeState.value) then
							note:set("no browser opener here - link copied")
						else
							note:set("no way to open a browser here")
						end
					end
				Iris.End()
			end

			Iris.SeparatorText({ "Finish login" })
			Iris.InputText({ "Paste redirect", "http://127.0.0.1/callback?code=..." }, { text = callbackState })
			Iris.SameLine()
				if Iris.Button({ "Paste" }).clicked() then
					local text = paste()

					if text then
						callbackState:set(text)
					else
						note:set("no clipboard in this executor")
					end
				end
				if Iris.Button({ "Exchange" }).clicked() then
					local callback = callbackState.value
					task.spawn(function()
						exchange(callback)
					end)
				end
			Iris.End()

			Iris.SeparatorText({ "Session" })
			renderTable("session", { "Field", "Value" }, {
				{ "Token", tokens.accessToken and "saved" or "none" },
				{ "Client", { connected and client.state or "idle", stateColor() } },
				{ "User", connected and client.user and tostring(client.user.username) or "-" },
				{ "Error", { connected and tostring(client.lastError) or "-", connected and client.lastError and palette.bad or palette.muted } },
				{ "Presence", presenceLabel() },
			})

			if Iris.Button({ "Connect" }).clicked() then
				startConnection()
			end

			Iris.SameLine()
				if Iris.Button({ "Disconnect" }).clicked() then
					local current = client

					if current then
						task.spawn(function()
							current:close()
							note:set("disconnected")
						end)
					end
				end
				if Iris.Button({ "Refresh token" }).clicked() then
					local appId = appIdState.value
					local refresh = tokens.refreshToken

					task.spawn(function()
						local fresh, err = RPC.refresh(appId, refresh)

						if fresh then
							tokens = fresh
							writeJson(tokenFile, tokens)

							if client then
								client:setToken(fresh)
							end

							note:set("token refreshed")
						else
							note:set("refresh: " .. tostring(err))
						end
					end)
				end
				if Iris.Button({ "Forget token" }).clicked() then
					pcall(delfile, tokenFile)
					tokens = {}
					pending = nil
					authorizeState:set("")
					note:set("token deleted")
				end
			Iris.End()
		end
		Iris.End()

		Iris.Tab({ "Presence" })
		if tabIndex:get() == 2 then
			Iris.SeparatorText({ "Text" })
			Iris.InputText({ "Name", "{game.name}" }, { text = nameState })
			Iris.InputText({ "Details", "Playing Prison Life" }, { text = detailsState })
			Iris.InputText({ "State", "Ranked" }, { text = stateTextState })

			Iris.SeparatorText({ "Activity" })
			Iris.Combo({ "Type" }, { index = typeState })
				for _, value in ipairs({ "listening", "playing", "watching", "streaming", "competing" }) do
					Iris.Selectable({ value, value }, { index = typeState })
				end
			Iris.End()

			Iris.Combo({ "Status" }, { index = statusState })
				for _, value in ipairs({ "online", "idle", "dnd", "invisible" }) do
					Iris.Selectable({ value, value }, { index = statusState })
				end
			Iris.End()

			Iris.SeparatorText({ "Images" })
			Iris.InputText({ "Large asset key", "uploaded key or mp:external/..." }, { text = largeKeyState })
			Iris.InputText({ "Hover text", "shown on hover" }, { text = largeTextState })

			Iris.SeparatorText({ "Buttons" })
			Iris.InputText({ "Label 1", "Join" }, { text = button1Label })
			Iris.InputText({ "URL 1", "https://www.roblox.com/games/1" }, { text = button1Url })
			Iris.InputText({ "Label 2" }, { text = button2Label })
			Iris.InputText({ "URL 2" }, { text = button2Url })

			Iris.SeparatorText({ "Preview" })
			renderTable("preview", { "Field", "Resolved" }, {
				{ "Name", { resolve(nameState.value), palette.good } },
				{ "Details", { resolve(detailsState.value), palette.good } },
				{ "State", { resolve(stateTextState.value), palette.muted } },
				{ "Button", { resolve(button1Label.value) .. " -> " .. resolve(button1Url.value), palette.muted } },
			})

			Iris.Checkbox({ "Running timer" }, { isChecked = useStart })
			Iris.ProgressBar({ "Cooldown", ready >= 1 and "ready" or string.format("%d%%", math.floor(ready * 100)) }, { progress = cooldown })

			if Iris.Button({ "Apply" }).clicked() then
				task.spawn(applyPresence)
			end

			Iris.SameLine()
				if Iris.Button({ "Clear" }).clicked() then
					local current = client

					if current then
						task.spawn(function()
							local cleared, status = current:clearActivity()
							note:set(cleared and (status == "sent" and "presence cleared" or "clear queued: throttled") or tostring(status))
						end)
					else
						note:set("connect first")
					end
				end
				if Iris.Button({ "Reset timer" }).clicked() then
					resetTimer()
					note:set("timer restarted, apply to send it")
				end
			Iris.End()
		end
		Iris.End()

		Iris.Tab({ "Placeholders" })
		if tabIndex:get() == 3 then
			Iris.SeparatorText({ "Tokens" })
			Iris.TextWrapped({ "Use these in Details, State, hover text and buttons. Press Apply to refresh moving values." })

			local rows = {}

			for _, name in ipairs(placeholderNames) do
				local token = "{" .. name .. "}"
				rows[#rows + 1] = { token, resolve(token) }
			end

			renderTable("placeholders", { "Token", "Value" }, rows)
		end
		Iris.End()
	Iris.End()

		Iris.SeparatorText({ "Log" })
		Iris.TextWrapped({ note.value })
	Iris.End()
	Iris.PopId()
end)

local handle = {
	open = function()
		opened:set(true)
	end,
	close = function()
		opened:set(false)
	end,
	unload = function()
		if disconnect then
			pcall(disconnect)
			disconnect = nil
		end

		if client then
			pcall(client.close, client)
			client = nil
		end

		if shared.InhalerRPCUI == handle then
			shared.InhalerRPCUI = nil
		end

		if shared.InhalerUI == handle then
			shared.InhalerUI = nil
		end
	end,
	client = function()
		return client
	end,
	resolve = resolve,
}

shared.InhalerRPCUI = handle
shared.InhalerUI = handle

if tokens.accessToken and appIdState.value ~= "" then
	startConnection(true)
end

return handle
