--[=[
	Optional BetterIris panel for init.lua. init.lua already runs the headless session:
	it reads the saved config and token, refreshes and connects, and sends presence.
	This file only draws a window over that session.

	```lua
	local RPC = loadstring(game:HttpGet("https://raw.githubusercontent.com/Night5449791/Luau-DiscordRPC/main/init.lua"))()
	local UI = loadstring(game:HttpGet("https://raw.githubusercontent.com/Night5449791/Luau-DiscordRPC/main/ui.lua"))(RPC)
	UI:open()
	```

	Pass Iris as the second argument if it is already loaded; otherwise the BetterIris
	loader is fetched once and reused. Loading this file again only unloads the previous
	window, the headless connection keeps running. Use `RPC.stop()` to stop presence.
]=]

local RPC, irisOverride = ...

assert(type(RPC) == "table" and type(RPC.session) == "function", "ui.lua needs the RPC table from init.lua")

local session = RPC.session()

local irisLoader = "https://raw.githubusercontent.com/Night5449791/BetterIris/main/loader.lua"

-- Executor APIs (clipboard, browser opener) live in getgenv(), not _G.
local function env()
	local ok, genv = pcall(getgenv)

	if ok and type(genv) == "table" then
		return genv
	end

	local fallbackOk, fallback = pcall(getfenv, 0)

	return fallbackOk and type(fallback) == "table" and fallback or {}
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

-- One panel per process: loading this file again unloads the previous window first.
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

local config = session.config

-- A unique push id per load keeps a reloaded panel from reusing the old load's states and widgets.
local instanceId = "inhalerRpc-" .. tostring(math.random(1, 1e9))

Iris.PushId(instanceId)

local appIdState = Iris.State(config.appId or "")
local redirectState = Iris.State(config.redirectUri or "http://127.0.0.1/callback")
local authorizeState = Iris.State("")
local callbackState = Iris.State("")

local nameState = Iris.State(config.name or "{game.name}")
local detailsState = Iris.State(config.details or "{game.name}")
local stateTextState = Iris.State(config.state or "by {game.creatorName}")
local typeState = Iris.State(config.type or "listening")
local statusState = Iris.State(config.status or "online")
local largeKeyState = Iris.State(config.largeKey or "")
local largeTextState = Iris.State(config.largeText or "")
local button1Label = Iris.State(config.button1Label or "See game page")
local button1Url = Iris.State(config.button1Url or "https://www.roblox.com/games/{game.placeId}")
local button2Label = Iris.State(config.button2Label or "")
local button2Url = Iris.State(config.button2Url or "")
local useStart = Iris.State(config.useStart ~= false)

local opened = Iris.State(true)
local size = Iris.State(Vector2.new(460, 560))
local tabIndex = Iris.State(1)
local cooldown = Iris.State(0)

Iris.PopId()

local function syncConfig()
	config.appId = appIdState.value
	config.redirectUri = redirectState.value
	config.name = nameState.value
	config.details = detailsState.value
	config.state = stateTextState.value
	config.type = typeState.value
	config.status = statusState.value
	config.largeKey = largeKeyState.value
	config.largeText = largeTextState.value
	config.button1Label = button1Label.value
	config.button1Url = button1Url.value
	config.button2Label = button2Label.value
	config.button2Url = button2Url.value
	config.useStart = useStart.value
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

local function stateColor(client)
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

local disconnect = Iris:Connect(function()
	Iris.PushId(instanceId)

	local client = session.client
	local connected = client ~= nil
	local tokens = session.tokens
	local ready = 1

	if connected and client.lastPresence then
		local interval = (client.interval or RPC.interval) * 1000
		ready = math.clamp((RPC.now() * 1000 - client.lastPresence) / interval, 0, 1)
	end

	cooldown:set(ready)

	Iris.Window({ "Luau2RPC" }, { size = size, isOpened = opened })
		Iris.SeparatorText({ "Status" })
		Iris.Text({
			"Client: " .. (connected and client.state or "idle")
				.. "    User: " .. (connected and client.user and tostring(client.user.username) or "-"),
		}, false, stateColor(client))
		Iris.Text({
			"Token: " .. (tokens.accessToken and "saved" or "none")
				.. "    Presence: " .. session:presenceLabel(),
		}, false, palette.muted)

		Iris.TabBar({}, { index = tabIndex })

		Iris.Tab({ "Account" })
		if tabIndex:get() == 1 then
			Iris.SeparatorText({ "App" })
			Iris.InputText({ "App ID", "1582736695781236858" }, { text = appIdState })
			Iris.InputText({ "Redirect", "http://127.0.0.1/callback" }, { text = redirectState })

			if Iris.Button({ "Build authorize link" }).clicked() then
				syncConfig()
				local url = session:buildAuthorizeUrl()

				if url then
					authorizeState:set(url)
				end
			end

			if authorizeState.value ~= "" then
				Iris.InputText({ "Authorize URL", nil, true }, { text = authorizeState })
				Iris.SameLine()
					if Iris.Button({ "Copy" }).clicked() then
						session.note = copy(authorizeState.value) and "link copied" or "no clipboard in this executor"
					end
					if Iris.Button({ "Open" }).clicked() then
						if openUrl(authorizeState.value) then
							session.note = "opened in browser"
						elseif copy(authorizeState.value) then
							session.note = "no browser opener here - link copied"
						else
							session.note = "no way to open a browser here"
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
						session.note = "no clipboard in this executor"
					end
				end
				if Iris.Button({ "Exchange" }).clicked() then
					syncConfig()
					local callback = callbackState.value
					task.spawn(function()
						session:exchange(callback)
					end)
				end
			Iris.End()

			Iris.SeparatorText({ "Session" })
			renderTable("session", { "Field", "Value" }, {
				{ "Token", tokens.accessToken and "saved" or "none" },
				{ "Client", { connected and client.state or "idle", stateColor(client) } },
				{ "User", connected and client.user and tostring(client.user.username) or "-" },
				{ "Error", { connected and tostring(client.lastError) or "-", connected and client.lastError and palette.bad or palette.muted } },
				{ "Presence", session:presenceLabel() },
			})

			if Iris.Button({ "Connect" }).clicked() then
				syncConfig()
				session:connect()
			end

			Iris.SameLine()
				if Iris.Button({ "Disconnect" }).clicked() then
					task.spawn(function()
						session:disconnect()
					end)
				end
				if Iris.Button({ "Refresh token" }).clicked() then
					syncConfig()
					task.spawn(function()
						session:refresh()
					end)
				end
				if Iris.Button({ "Forget token" }).clicked() then
					session:forgetToken()
					authorizeState:set("")
					callbackState:set("")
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
				{ "Name", { session:resolve(nameState.value), palette.good } },
				{ "Details", { session:resolve(detailsState.value), palette.good } },
				{ "State", { session:resolve(stateTextState.value), palette.muted } },
				{ "Button", { session:resolve(button1Label.value) .. " -> " .. session:resolve(button1Url.value), palette.muted } },
			})

			Iris.Checkbox({ "Running timer" }, { isChecked = useStart })
			Iris.ProgressBar({ "Cooldown", ready >= 1 and "ready" or string.format("%d%%", math.floor(ready * 100)) }, { progress = cooldown })

			if Iris.Button({ "Apply" }).clicked() then
				syncConfig()
				task.spawn(function()
					session:apply()
				end)
			end

			Iris.SameLine()
				if Iris.Button({ "Clear" }).clicked() then
					task.spawn(function()
						session:clear()
					end)
				end
				if Iris.Button({ "Reset timer" }).clicked() then
					session:resetTimer()
					session.note = "timer restarted, apply to send it"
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
				rows[#rows + 1] = { token, session:resolve(token) }
			end

			renderTable("placeholders", { "Token", "Value" }, rows)
		end
		Iris.End()
	Iris.End()

		Iris.SeparatorText({ "Log" })
		Iris.TextWrapped({ session.note or "" })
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

		if shared.InhalerRPCUI == handle then
			shared.InhalerRPCUI = nil
		end

		if shared.InhalerUI == handle then
			shared.InhalerUI = nil
		end
	end,
	client = function()
		return session.client
	end,
	session = function()
		return session
	end,
	resolve = function(text)
		return session:resolve(text)
	end,
}

shared.InhalerRPCUI = handle
shared.InhalerUI = handle

return handle
