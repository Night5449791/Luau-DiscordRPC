--[=[
	Discord presence over the gateway, the way Metrolist does it: a user token from
	OAuth2 with the `sdk.social_layer_presence` scope, a WebSocket to
	wss://gateway.discord.gg, IDENTIFY, then op 3 PRESENCE_UPDATE.

	No local Discord client, no discord-ipc socket, no bridge.

	Loading this file starts the headless session automatically: it reads
	InhalerRPC/discordRpc.json and InhalerRPC/discord.json, refreshes the token if needed,
	connects and applies the stored presence. `ui.lua` is optional and only draws a panel
	over the same session.

	One time, to get a token (the user does this once per app):

	```lua
	local RPC = loadstring(game:HttpGet(".../init.lua"))()
	local session = RPC.session()
	print(session:buildAuthorizeUrl())       -- open in a browser, approve
	session:exchange("http://127.0.0.1/callback?code=...&state=...")
	```

	Then, every launch:

	```lua
	loadstring(game:HttpGet(".../init.lua"))()
	```

	For direct control over the session:

	```lua
	local session = RPC.session()
	session.config.details = "Playing {game.name}"
	session:saveConfig()
	session:apply()
	```

	The raw API (`RPC.login`, `RPC.exchange`, `RPC.refresh`, `RPC.new`, `RPC.activity`,
	...) is still available below. Assets: `largeImage.key` is an asset uploaded to the
	app, or a `mp:external/...` path from `RPC.registerAssets`. Buttons go out as
	`buttons = {labels}` plus `metadata.button_urls`, not as objects.
]=]

local HttpService = game:GetService("HttpService")
local bit32 = bit32

local RPC = {}

RPC.scopes = "openid sdk.social_layer_presence"
RPC.authorizeUrl = "https://discord.com/oauth2/authorize"
RPC.tokenUrl = "https://discord.com/api/v10/oauth2/token"
RPC.assetsUrl = "https://discord.com/api/v9/applications/%s/external-assets"
RPC.gatewayUrl = "wss://gateway.discord.gg/?v=10&encoding=json"

-- Discord allows 5 presence updates per 20 seconds; Metrolist sits at 5 seconds.
RPC.interval = 5

RPC.clientVersion = "314.13 - Stable"
RPC.buildNumber = 314013

local band, bor, bxor, bnot = bit32.band, bit32.bor, bit32.bxor, bit32.bnot
local rshift, lshift = bit32.rshift, bit32.lshift

-- Executors lift their APIs into whichever global table you happen to see, and a
-- script loaded through loadstring() can sit in a table that has none of them.
local scopes

local function environments()
	if scopes then
		return scopes
	end

	scopes = {}

	local seen = {}

	local function add(candidate)
		if type(candidate) == "table" and not seen[candidate] then
			seen[candidate] = true
			scopes[#scopes + 1] = candidate
		end
	end

	add(_G)

	for level = 0, 3 do
		local ok, scope = pcall(getfenv, level)

		if ok then
			add(scope)
		end
	end

	-- Executors keep their API in getgenv(), which getfenv can miss.
	local baseCount = #scopes

	for index = 1, baseCount do
		local fn = scopes[index].getgenv

		if type(fn) == "function" then
			local ok, scope = pcall(fn)

			if ok then
				add(scope)
			end
		end
	end

	return scopes
end

local taskLibrary

local function global(name)
	for _, scope in ipairs(environments()) do
		local value = scope[name]

		if value ~= nil then
			return value
		end
	end

	return nil
end

-- Roblox always has task; a loadstring() sandbox might hide it, so resolve it once.
taskLibrary = global("task")

function RPC.now()
	local ok, value = pcall(function()
		return DateTime.now().UnixTimestamp
	end)

	if ok and type(value) == "number" then
		return value
	end

	local os = global("os")
	return os and os.time and os.time() or 0
end

local function nowMs()
	return RPC.now() * 1000
end

--[=[
	SHA-256, needed because PKCE wants S256. Luau has no digest and no string.pack.
]=]
local K = {
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local function rotateRight(value, count)
	return bor(rshift(value, count), lshift(value, 32 - count))
end

local function toBytes(text)
	local bytes = {}

	for index = 1, #text do
		bytes[index] = string.byte(text, index)
	end

	return bytes
end

local function sha256(message)
	local bytes = toBytes(message)
	local bitLength = #message * 8

	bytes[#bytes + 1] = 0x80

	while #bytes % 64 ~= 56 do
		bytes[#bytes + 1] = 0
	end

	local high = math.floor(bitLength / 4294967296)
	local low = bitLength % 4294967296

	for index = 24, 0, -8 do
		bytes[#bytes + 1] = math.floor(high / 2 ^ index) % 256
	end

	for index = 24, 0, -8 do
		bytes[#bytes + 1] = math.floor(low / 2 ^ index) % 256
	end

	local state = {
		0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
		0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
	}

	for block = 0, #bytes / 64 - 1 do
		local offset = block * 64
		local w = {}

		for index = 0, 15 do
			local position = offset + index * 4 + 1
			w[index + 1] = bytes[position] * 16777216
				+ bytes[position + 1] * 65536
				+ bytes[position + 2] * 256
				+ bytes[position + 3]
		end

		for index = 17, 64 do
			local a, b = w[index - 15], w[index - 2]
			local s0 = bxor(bxor(rotateRight(a, 7), rotateRight(a, 18)), rshift(a, 3))
			local s1 = bxor(bxor(rotateRight(b, 17), rotateRight(b, 19)), rshift(b, 10))
			w[index] = (w[index - 16] + s0 + w[index - 7] + s1) % 4294967296
		end

		local a, b, c, d = state[1], state[2], state[3], state[4]
		local e, f, g, h = state[5], state[6], state[7], state[8]

		for index = 1, 64 do
			local s1 = bxor(bxor(rotateRight(e, 6), rotateRight(e, 11)), rotateRight(e, 25))
			local ch = bxor(band(e, f), band(bnot(e), g))
			local temp1 = (h + s1 + ch + K[index] + w[index]) % 4294967296
			local s0 = bxor(bxor(rotateRight(a, 2), rotateRight(a, 13)), rotateRight(a, 22))
			local maj = bxor(bxor(band(a, b), band(a, c)), band(b, c))
			local temp2 = (s0 + maj) % 4294967296

			h, g, f, e = g, f, e, (d + temp1) % 4294967296
			d, c, b, a = c, b, a, (temp1 + temp2) % 4294967296
		end

		state[1] = (state[1] + a) % 4294967296
		state[2] = (state[2] + b) % 4294967296
		state[3] = (state[3] + c) % 4294967296
		state[4] = (state[4] + d) % 4294967296
		state[5] = (state[5] + e) % 4294967296
		state[6] = (state[6] + f) % 4294967296
		state[7] = (state[7] + g) % 4294967296
		state[8] = (state[8] + h) % 4294967296
	end

	local digest = {}

	for index = 1, 8 do
		local value = state[index]

		for shift = 24, 0, -8 do
			digest[#digest + 1] = string.char(math.floor(value / 2 ^ shift) % 256)
		end
	end

	return table.concat(digest)
end

local base64Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function base64Encode(bytes, urlSafe)
	local chunks = {}

	for index = 1, #bytes, 3 do
		local a, b, c = string.byte(bytes, index, index + 2)
		local triple = a * 65536 + (b or 0) * 256 + (c or 0)

		chunks[#chunks + 1] = string.sub(base64Alphabet, math.floor(triple / 262144) % 64 + 1, math.floor(triple / 262144) % 64 + 1)
		chunks[#chunks + 1] = string.sub(base64Alphabet, math.floor(triple / 4096) % 64 + 1, math.floor(triple / 4096) % 64 + 1)
		chunks[#chunks + 1] = b and string.sub(base64Alphabet, math.floor(triple / 64) % 64 + 1, math.floor(triple / 64) % 64 + 1) or "="
		chunks[#chunks + 1] = c and string.sub(base64Alphabet, triple % 64 + 1, triple % 64 + 1) or "="
	end

	local encoded = table.concat(chunks)

	if not urlSafe then
		return encoded
	end

	encoded = string.gsub(encoded, "=+$", "")
	encoded = string.gsub(encoded, "%+", "-")
	return (string.gsub(encoded, "/", "_"))
end

local function hexBytes(hex)
	local bytes = {}

	for index = 1, #hex, 2 do
		bytes[#bytes + 1] = string.char(tonumber(string.sub(hex, index, index + 1), 16))
	end

	return table.concat(bytes)
end

local function randomHex()
	return (string.gsub(HttpService:GenerateGUID(false), "%-", ""))
end

--[=[
	PKCE: 64 random bytes, base64url encoded, and its S256 challenge.
]=]
function RPC.pkce()
	local verifier = base64Encode(hexBytes(randomHex() .. randomHex() .. randomHex() .. randomHex()), true)
	return verifier, base64Encode(sha256(verifier), true)
end

local function urlEncode(value)
	return (string.gsub(tostring(value), "[^%w%-%._~]", function(char)
		return string.format("%%%02X", string.byte(char))
	end))
end

local function queryEncode(params)
	local parts = {}

	for key, value in pairs(params) do
		if value ~= nil then
			parts[#parts + 1] = urlEncode(key) .. "=" .. urlEncode(value)
		end
	end

	return table.concat(parts, "&")
end

local function httpSend(spec)
	local syn = global("syn")
	local http = global("http")
	local candidates = {
		global("request"),
		global("http_request"),
		syn and syn.request,
		http and http.request,
	}

	for _, request in ipairs(candidates) do
		if type(request) == "function" then
			local ok, response = pcall(request, spec)

			if ok and type(response) == "table" then
				return {
					status = response.StatusCode or response.status or response.Status,
					body = response.Body or response.body or "",
				}
			end
		end
	end

	local ok, response = pcall(function()
		return HttpService:RequestAsync(spec)
	end)

	if ok and type(response) == "table" then
		return { status = response.StatusCode, body = response.Body or "" }
	end

	return nil, "no HTTP transport: this executor has no request/http_request"
end

local function formPost(url, params)
	return httpSend({
		Url = url,
		Method = "POST",
		Headers = { ["Content-Type"] = "application/x-www-form-urlencoded" },
		Body = queryEncode(params),
	})
end

local function jsonPost(url, headers, value)
	headers = headers or {}
	headers["Content-Type"] = "application/json"

	return httpSend({
		Url = url,
		Method = "POST",
		Headers = headers,
		Body = HttpService:JSONEncode(value),
	})
end

local function jsonBody(response)
	if not response then
		return nil, "no response"
	end

	if not response.body or response.body == "" then
		return nil, "empty response (" .. tostring(response.status) .. ")"
	end

	local ok, decoded = pcall(function()
		return HttpService:JSONDecode(response.body)
	end)

	if not ok then
		return nil, "invalid JSON: " .. string.sub(response.body, 1, 120)
	end

	return decoded
end

--[=[
	Start a login. `authorizeUrl` goes in a browser; keep the rest, it is the PKCE secret.
]=]
function RPC.login(options)
	options = options or {}
	local clientId = assert(options.clientId, "login needs a clientId")
	local redirectUri = options.redirectUri or "http://127.0.0.1/callback"
	local verifier, challenge = RPC.pkce()
	local state = randomHex()

	local url = RPC.authorizeUrl
		.. "?"
		.. queryEncode({
			client_id = clientId,
			response_type = "code",
			redirect_uri = redirectUri,
			scope = options.scopes or RPC.scopes,
			state = state,
			code_challenge_method = "S256",
			code_challenge = challenge,
		})

	return {
		clientId = clientId,
		redirectUri = redirectUri,
		verifier = verifier,
		state = state,
		authorizeUrl = url,
	}
end

local function parseCallback(text)
	text = string.match(text or "", "^%s*(.-)%s*$")
	text = string.gsub(text, '^["\'](.*)["\']$', "%1")

	local code = string.match(text, "[?&]code=([^&]+)")
	local state = string.match(text or "", "[?&]state=([^&]+)")

	if code then
		return (string.gsub(code, "%%%x%x", function(escape)
			return string.char(tonumber(string.sub(escape, 2), 16))
		end)), state
	end

	return text, nil
end

local function tokensFrom(response)
	local body, err = jsonBody(response)

	if not body then
		return nil, err
	end

	if not body.access_token or body.access_token == "" then
		return nil, tostring(body.error or "token exchange failed") .. ": " .. tostring(body.error_description or response.status)
	end

	return {
		accessToken = body.access_token,
		refreshToken = body.refresh_token,
		expiresIn = body.expires_in,
		scope = body.scope,
	}
end

--[=[
	Finish the login with whatever the browser gave back: the whole redirect URL or just
	the code.
]=]
function RPC.exchange(session, callback)
	local code, state = parseCallback(callback)

	if type(code) ~= "string" or code == "" then
		return nil, "nothing to exchange: paste the redirect URL or its code"
	end

	if state and state ~= session.state then
		return nil, "state mismatch"
	end

	local response, err = formPost(RPC.tokenUrl, {
		client_id = session.clientId,
		grant_type = "authorization_code",
		code = code,
		redirect_uri = session.redirectUri,
		code_verifier = session.verifier,
	})

	if not response then
		return nil, err
	end

	return tokensFrom(response)
end

function RPC.refresh(clientId, refreshToken)
	if not refreshToken then
		return nil, "no refresh token"
	end

	local response, err = formPost(RPC.tokenUrl, {
		client_id = clientId,
		grant_type = "refresh_token",
		refresh_token = refreshToken,
	})

	if not response then
		return nil, err
	end

	return tokensFrom(response)
end

--[=[
	Discord wants the same fingerprint the official Android app sends, or the
	applications endpoints answer 403. Kept identical to Metrolist's.
]=]
local superProperties

local function superPropertiesBase64()
	if superProperties then
		return superProperties
	end

	superProperties = base64Encode(HttpService:JSONEncode({
		os = "Android",
		browser = "Discord Android",
		device = "Pixel 7",
		system_locale = "en-US",
		client_version = RPC.clientVersion,
		release_channel = "googleRelease",
		device_vendor_id = randomHex(),
		client_uuid = randomHex(),
		client_launch_id = randomHex(),
		os_version = "34",
		os_sdk_version = "34",
		client_build_number = RPC.buildNumber,
	}))

	return superProperties
end

local assetCache = {}

--[=[
	Any https image can become an activity asset, but Discord has to mint it first:
	POST /applications/{id}/external-assets answers with `mp:external/...` paths.
	Returns url -> path.
]=]
function RPC.registerAssets(clientId, token, urls)
	local resolved = {}
	local missing = {}

	for _, url in ipairs(urls) do
		local cached = assetCache[url]

		if cached then
			resolved[url] = cached
		else
			missing[#missing + 1] = url
		end
	end

	if #missing == 0 then
		return resolved
	end

	local response, err = jsonPost(string.format(RPC.assetsUrl, clientId), {
		Authorization = "Bearer " .. tostring(token),
		["X-Super-Properties"] = superPropertiesBase64(),
		["X-User-Agent"] = "Discord-Android/" .. RPC.clientVersion,
	}, { urls = missing })

	if not response then
		return resolved, err
	end

	local body, decodeError = jsonBody(response)

	if not body then
		return resolved, decodeError
	end

	if type(body) ~= "table" or (response.status and response.status >= 400) then
		return resolved, tostring(body.message or decodeError or response.status)
	end

	for _, item in ipairs(body) do
		if item.external_asset_path and item.url then
			assetCache[item.url] = item.external_asset_path
			resolved[item.url] = item.external_asset_path
		end
	end

	return resolved
end

--[=[
	Field limits, straight from Metrolist's DiscordPresence.
]=]
local LIMIT = {
	text = 128,
	url = 512,
	image = 313,
	assetUrl = 256,
	label = 32,
}

local function shorten(value, limit)
	if value == nil then
		return nil
	end

	value = tostring(value)

	if #value <= limit then
		return value
	end

	-- Code units, not graphemes: cut back to something the encoder already saw.
	for cut = limit, 127, -1 do
		local candidate = string.sub(value, 1, cut)

		if utf8.len(candidate) then
			return candidate
		end
	end

	return string.sub(value, 1, limit)
end

-- The gateway reads timestamps in milliseconds; os.time() gives seconds.
local function toMs(value)
	if type(value) == "number" and value > 0 and value < 1e11 then
		return math.floor(value * 1000)
	end

	return value
end

local activityTypes = {
	playing = 0,
	streaming = 1,
	listening = 2,
	watching = 3,
	competing = 5,
}

local function imageField(value)
	if value == nil then
		return nil
	end

	if type(value) == "table" then
		return {
			shorten(value.key or value.image, LIMIT.image),
			shorten(value.text or value.hoverText, LIMIT.text),
			shorten(value.url, LIMIT.assetUrl),
		}
	end

	return { shorten(value, LIMIT.image) }
end

--[=[
	Game name from MarketplaceService (not the place name game.Name), cached per place.
]=]
local gameNameCache = { id = nil, name = nil }

function RPC.gameName()
	local placeId = game and game.PlaceId
	local fallback = game and game.Name or "Luau2RPC"

	if placeId == nil then
		return fallback
	end

	if gameNameCache.id ~= placeId then
		gameNameCache = { id = placeId, name = nil }

		if taskLibrary then
			taskLibrary.spawn(function()
				local ok, info = pcall(function()
					return game:GetService("MarketplaceService"):GetProductInfoAsync(placeId, Enum.InfoType.Asset)
				end)

				if ok and type(info) == "table" and type(info.Name) == "string" and info.Name ~= "" then
					gameNameCache.name = info.Name
				else
					gameNameCache.name = fallback
				end
			end)
		end
	end

	return gameNameCache.name or fallback
end

--[=[
	Turn a flat table into the gateway activity object.
]=]
function RPC.activity(spec)
	local buttons = {}
	local urls = {}

	for _, button in ipairs(spec.buttons or {}) do
		if #buttons == 2 then
			break
		end

		local label = shorten(button.label or button[1], LIMIT.label)
		local url = shorten(button.url or button[2], LIMIT.url)

		if label and url then
			buttons[#buttons + 1] = label
			urls[#urls + 1] = url
		end
	end

	local large = imageField(spec.largeImage)
	local small = imageField(spec.smallImage)
	local assets = {}

	if large then
		assets.large_image = large[1]
		assets.large_text = large[2]
		assets.large_url = large[3]
	end

	if small then
		assets.small_image = small[1]
		assets.small_text = small[2]
		assets.small_url = small[3]
	end

	local startTime = spec.started or spec.startTimestamp
	local endTime = spec.ends or spec.endTimestamp
	local timestamps

	if startTime or endTime then
		timestamps = { ["start"] = toMs(startTime), ["end"] = toMs(endTime) }
	end

	local activityName = spec.name

	if activityName == nil or activityName == "" then
		activityName = RPC.gameName()
	end

	local activity = {
		name = shorten(activityName, LIMIT.text),
		type = type(spec.type) == "number" and spec.type or activityTypes[spec.type] or activityTypes.listening,
		application_id = spec.applicationId,
		created_at = nowMs(),
		details = shorten(spec.details, LIMIT.text),
		state = shorten(spec.state, LIMIT.text),
		url = shorten(spec.url, LIMIT.url),
		assets = next(assets) and assets or nil,
		timestamps = timestamps,
		buttons = #buttons > 0 and buttons or nil,
		metadata = #urls > 0 and { button_urls = urls } or nil,
	}

	return activity
end

--[=[
	Sockets. Executors disagree on the API, so probe a few and normalise.
]=]
local function parameterCount(fn)
	local ok, count = pcall(debug.info, fn, "a")

	if ok and type(count) == "number" and count > 0 then
		return count
	end

	return nil
end

-- `ws:Send(data)` and `ws.Send(data)` both exist in the wild; arity tells them apart.
local function invoke(object, name, ...)
	local method = object[name]

	if type(method) ~= "function" then
		return nil
	end

	if parameterCount(method) == 1 then
		local ok, result = pcall(method, ...)

		if ok then
			return result or true
		end
	end

	local ok, result = pcall(method, object, ...)

	if ok then
		return result or true
	end

	local retried = pcall(method, ...)

	return retried and true or nil
end

-- Executors expose OnMessage/OnClose either as methods or as signals (Delta):
-- `ws:OnMessage(fn)` on one, `ws.OnMessage:Connect(fn)` on the other.
local function listen(socket, name, handler)
	local member = socket[name]

	if type(member) == "function" then
		if pcall(member, socket, handler) then
			return true
		end

		return (pcall(member, handler))
	end

	if member ~= nil then
		local connected = pcall(function()
			return member:Connect(handler)
		end)

		if connected then
			return true
		end

		local ok, connect = pcall(function()
			return member.Connect
		end)

		if ok and type(connect) == "function" then
			return (pcall(connect, member, handler))
		end
	end

	return false
end

local function wrapExecutorSocket(socket)
	return {
		kind = "websocket",
		send = function(text)
			return invoke(socket, "Send", text) ~= nil
		end,
		onMessage = function(handler)
			listen(socket, "OnMessage", function(message)
				handler(message)
			end)
		end,
		onClose = function(handler)
			listen(socket, "OnClose", function(code, reason)
				handler(code, reason)
			end)
		end,
		close = function()
			invoke(socket, "Close")
		end,
	}
end

local function wrapLuneSocket(socket)
	local onMessage
	local onClose
	local closed = false
	local queue = {}

	-- The reader can deliver a frame before the caller attaches a handler, so hold them.
	taskLibrary.spawn(function()
		while true do
			local ok, message = pcall(function()
				return socket:next()
			end)

			if not ok or message == nil then
				break
			end

			if onMessage then
				onMessage(message)
			else
				queue[#queue + 1] = message
			end
		end

		closed = true

		if onClose then
			onClose(1000, "closed")
		end
	end)

	return {
		kind = "lune",
		send = function(text)
			return (pcall(function()
				socket:send(text)
			end))
		end,
		onMessage = function(handler)
			onMessage = handler

			while #queue > 0 do
				handler(table.remove(queue, 1))
			end
		end,
		onClose = function(handler)
			if closed then
				taskLibrary.defer(handler, 1000, "closed")
			else
				onClose = handler
			end
		end,
		close = function()
			pcall(function()
				socket:close()
			end)
		end,
	}
end

function RPC.connectSocket(url)
	if RPC.socketFactory then
		local ok, socket = pcall(RPC.socketFactory, url)

		if ok and socket then
			return socket
		end
	end

	local syn = global("syn")

	if syn and syn.websocket and type(syn.websocket.connect) == "function" then
		local ok, socket = pcall(syn.websocket.connect, url)

		if ok and socket then
			return wrapExecutorSocket(socket)
		end
	end

	local WebSocket = global("WebSocket")

	if type(WebSocket) == "table" and type(WebSocket.connect) == "function" then
		local ok, socket = pcall(WebSocket.connect, url)

		if ok and socket then
			return wrapExecutorSocket(socket)
		end
	end

	local websocket = global("websocket")

	if type(websocket) == "table" and type(websocket.connect) == "function" then
		local ok, socket = pcall(websocket.connect, url)

		if ok and socket then
			return wrapExecutorSocket(socket)
		end
	end

	local net = global("net")

	if type(net) == "table" and type(net.ws) == "table" and type(net.ws.connect) == "function" then
		local ok, socket = pcall(net.ws.connect, url)

		if ok and socket then
			return wrapLuneSocket(socket)
		end
	end

	return nil, "no WebSocket transport: this executor exposes none of syn.websocket, WebSocket, websocket"
end

local Client = {}
Client.__index = Client

function RPC.new(options)
	options = options or {}

	return setmetatable({
		clientId = assert(options.clientId, "new() needs a clientId"),
		redirectUri = options.redirectUri,
		interval = options.interval or RPC.interval,
		status = options.status or "online",
		accessToken = options.token,
		refreshToken = options.refreshToken,
		state = "idle",
		seq = 0,
		reconnects = 0,
		maxReconnects = options.maxReconnects or 5,
	}, Client)
end

function Client:setToken(token, refreshToken)
	if type(token) == "table" then
		self.refreshToken = token.refreshToken or self.refreshToken
		token = token.accessToken
	end

	self.accessToken = token

	if refreshToken then
		self.refreshToken = refreshToken
	end

	return true
end

function Client:sendFrame(payload)
	if not self.socket then
		return false
	end

	return self.socket.send(HttpService:JSONEncode(payload))
end

local function truncateReason(reason)
	return reason and tostring(reason):sub(1, 120) or "closed"
end

function Client:identify()
	self:sendFrame({
		op = 2,
		d = {
			token = "Bearer " .. tostring(self.accessToken),
			intents = 0,
			properties = {
				os = "Android",
				browser = "Discord Android",
				device = "Pixel 7",
			},
			compress = false,
		},
	})
end

function Client:resume()
	self:sendFrame({
		op = 6,
		d = {
			token = "Bearer " .. tostring(self.accessToken),
			session_id = self.sessionId,
			seq = self.seq,
		},
	})
end

function Client:heartbeat()
	if not self.socket then
		return
	end

	local payload = self.seq > 0 and HttpService:JSONEncode({ op = 1, d = self.seq }) or '{"op":1,"d":null}'
	self.socket.send(payload)
end

--[=[
	HELLO gives the heartbeat interval; Metrolist runs it at 90% of that and gives up
	when the ACK is `interval + 15s` late.
]=]
function Client:startHeartbeat(intervalMs)
	if not taskLibrary or self.heartbeatJob or not intervalMs or intervalMs <= 0 then
		return
	end

	local step = math.max(1000, math.floor(intervalMs * 0.9))
	self.lastAck = nowMs()
	self.heartbeatJob = true

	taskLibrary.spawn(function()
		while self.state == "open" or self.state == "connecting" do
			taskLibrary.wait(step / 1000)

			if self.state == "closed" then
				break
			end

			if not self.lastAck or nowMs() - self.lastAck > intervalMs + 15000 then
				self:drop("heartbeat timeout")
				break
			end

			self:heartbeat()
		end

		self.heartbeatJob = false
	end)
end

function Client:presenceFrame()
	local activities = {}

	if self.desired and self.desired ~= "clear" then
		activities[1] = self.desired
	end

	return {
		op = 3,
		d = {
			since = 0,
			status = self.status,
			afk = false,
			activities = activities,
		},
	}
end

function Client:push()
	local frame = self:presenceFrame()
	self.lastPresence = nowMs()
	self.dirty = false

	return self:sendFrame(frame)
end

function Client:startFlush()
	if self.flushJob then
		return
	end

	self.flushJob = true

	taskLibrary.spawn(function()
		while self.state == "open" or self.state == "connecting" do
			taskLibrary.wait(0.25)

			if self.dirty and self.state == "open" then
				if nowMs() - (self.lastPresence or 0) >= self.interval * 1000 then
					self:push()
				end
			end
		end

		self.flushJob = false
	end)
end

function Client:handle(text)
	local ok, frame = pcall(function()
		return HttpService:JSONDecode(text)
	end)

	if not ok or type(frame) ~= "table" then
		return
	end

	local op = frame.op

	if frame.s ~= nil then
		self.seq = frame.s
	end

	if op == 10 then
		self:startHeartbeat(frame.d and frame.d.heartbeat_interval)

		if self.sessionId and self.seq > 0 then
			self:resume()
		else
			self:identify()
		end
	elseif op == 11 then
		self.lastAck = nowMs()
	elseif op == 1 then
		self:heartbeat()
	elseif op == 7 then
		self:drop("gateway asked to reconnect", true)
	elseif op == 9 then
		self.sessionId = nil
		self.seq = 0

		taskLibrary.delay(math.random(1, 5), function()
			if self.state == "connecting" or self.state == "open" then
				self:identify()
			end
		end)
	elseif op == 0 then
		if frame.t == "READY" then
			self.user = frame.d and frame.d.user
			self.sessionId = frame.d and frame.d.session_id
			self.lastError = nil
			self.reconnects = 0
			self.state = "open"
			self:startFlush()

			if self.desired then
				self.lastPresence = 0
				self.dirty = true
			end
		elseif frame.t == "RESUMED" then
			self.state = "open"
			self.lastError = nil
		end
	end
end

function Client:drop(reason, reconnect)
	self.lastError = reason

	if self.socket then
		self.socket.close()
		self.socket = nil
	end

	self.state = "closed"

	if reconnect and self.reconnects < self.maxReconnects then
		self:reconnect()
	end
end

function Client:reconnect()
	self.reconnects += 1
	local delay = math.min(30, 2 ^ (self.reconnects - 1))
	self.state = "connecting"

	taskLibrary.delay(delay, function()
		if self.state ~= "connecting" then
			return
		end

		-- A rejected token is worth one refresh before giving up.
		if self.closeCode == 4004 and self.refreshToken then
			local tokens = RPC.refresh(self.clientId, self.refreshToken)

			if tokens then
				self:setToken(tokens)
			end
		end

		self:open()
	end)
end

function Client:open()
	if self.state == "open" then
		return true
	end

	if not taskLibrary then
		self.lastError = "no task library: load this from a Roblox script, not a sandbox"
		return false
	end

	if not self.accessToken then
		self.lastError = "no token: RPC.login/exchange first, or pass options.token"
		return false
	end

	local socket, err = RPC.connectSocket(RPC.gatewayUrl)

	if not socket then
		self.state = "closed"
		self.lastError = err
		return false
	end

	self.socket = socket
	self.state = "connecting"
	self.lastError = nil
	socket.onMessage(function(text)
		self:handle(text)
	end)
	socket.onClose(function(code, reason)
		if type(code) == "table" then
			reason = code.reason or code.message
			code = code.code or code.status
		end

		self.closeCode = code
		self.lastError = tostring(code or "closed") .. (reason and " " .. truncateReason(reason) or "")

		if self.state ~= "closed" then
			self.socket = nil
			self.state = "closed"

			if code ~= 4004 and code ~= 4014 and self.reconnects < self.maxReconnects then
				self:reconnect()
			end
		end
	end)

	return true
end

--[=[
	Connect and wait for READY (or for Discord to hang up).
]=]
function Client:connect()
	self.reconnects = 0
	local opened, err = self:open()

	if not opened then
		return false, err or self.lastError
	end

	local deadline = nowMs() + 20000

	while self.state == "connecting" do
		if nowMs() > deadline then
			self:drop("timed out waiting for READY")
			return false, "timed out waiting for READY"
		end

		taskLibrary.wait(0.05)
	end

	if self.state == "open" then
		return true, "gateway/" .. (self.socket and self.socket.kind or "?")
	end

	return false, self.lastError or "not connected"
end

--[=[
	Set the presence. `activity` is usually `RPC.activity{...}`.
]=]
function Client:setActivity(activity)
	if type(activity) ~= "table" then
		return false, "activity must be a table"
	end

	if not activity.metadata and not activity.assets and not activity.created_at then
		activity = RPC.activity(activity)
	end

	activity.application_id = activity.application_id or self.clientId
	self.desired = activity
	self.dirty = true

	if self.state == "open" and nowMs() - (self.lastPresence or 0) >= self.interval * 1000 then
		return true, self:push() and "sent" or "queued"
	end

	return true, "queued"
end

function Client:clearActivity()
	self.desired = "clear"
	self.dirty = true

	if self.state == "open" and nowMs() - (self.lastPresence or 0) >= self.interval * 1000 then
		return true, self:push() and "sent" or "queued"
	end

	return true, "queued"
end

function Client:close()
	self.state = "closed"

	if self.socket then
		self:sendFrame({ op = 3, d = { since = 0, status = "offline", afk = false, activities = {} } })
		self.socket.close()
		self.socket = nil
	end

	return true
end

--[=[
	Headless session: reads the saved config and token, refreshes and connects on its own,
	and sends the stored presence. ui.lua only draws a panel over this.
]=]
RPC.defaults = {
	appId = "1582736695781236858",
	redirectUri = "http://127.0.0.1/callback",
	name = "{game.name}",
	details = "{game.name}",
	state = "by {game.creatorName}",
	type = "listening",
	status = "online",
	largeKey = "",
	largeText = "",
	button1Label = "See game page",
	button1Url = "https://www.roblox.com/games/{game.placeId}",
	button2Label = "",
	button2Url = "",
	useStart = true,
}

local SESSION_KEY = "InhalerRPCSession"

local function sharedRoot()
	local getgenv = global("getgenv")

	if type(getgenv) == "function" then
		local ok, scope = pcall(getgenv)

		if ok and type(scope) == "table" then
			return scope
		end
	end

	if type(_G) == "table" then
		return _G
	end

	return environments()[1] or {}
end

local function fileCall(name, ...)
	local fn = global(name)

	if type(fn) ~= "function" then
		return false, nil
	end

	local ok, result = pcall(fn, ...)
	return ok, result
end

local function readText(path)
	local ok, result = fileCall("readfile", path)
	return ok and type(result) == "string" and result or nil
end

local function writeText(path, text)
	local ok = fileCall("writefile", path, text)
	return ok
end

local function folderExists(path)
	local ok, result = fileCall("isfolder", path)
	return ok and result == true
end

local function makeFolder(path)
	if type(global("makefolder")) ~= "function" or folderExists(path) then
		return
	end

	fileCall("makefolder", path)
end

local function deleteFile(path)
	if type(global("delfile")) ~= "function" then
		return false
	end

	local ok = fileCall("delfile", path)
	return ok
end

local function readJson(path)
	local text = readText(path)

	if not text or text == "" then
		return nil
	end

	local ok, decoded = pcall(function()
		return HttpService:JSONDecode(text)
	end)

	if ok and type(decoded) == "table" then
		return decoded
	end

	return nil
end

local function writeJson(path, value)
	local ok, encoded = pcall(function()
		return HttpService:JSONEncode(value)
	end)

	if not ok then
		return false
	end

	return writeText(path, encoded)
end

local function elapsedNow()
	local fn = global("elapsedTime")

	if type(fn) == "function" then
		local ok, value = pcall(fn)

		if ok and type(value) == "number" then
			return value
		end
	end

	local osLib = global("os")
	local clock = osLib and osLib.clock

	return type(clock) == "function" and clock() or RPC.now()
end

local function spawnTask(fn)
	if taskLibrary and taskLibrary.spawn then
		return taskLibrary.spawn(fn)
	end

	local ok, thread = pcall(coroutine.create, fn)

	if ok then
		coroutine.resume(thread)
	end
end

local Players
local creatorCache = { id = nil, name = nil, pending = false }

local function creatorName()
	local creatorId = game and game.CreatorId

	if creatorId == nil then
		return "-"
	end

	if creatorCache.id ~= creatorId then
		creatorCache = { id = creatorId, name = nil, pending = true }

		local isGroup = tostring(game.CreatorType):find("Group") ~= nil

		spawnTask(function()
			local ok, name = pcall(function()
				if isGroup then
					return game:GetService("GroupService"):GetGroupInfoAsync(creatorId).Name
				end

				if not Players then
					Players = game:GetService("Players")
				end

				return Players:GetNameFromUserIdAsync(creatorId)
			end)

			creatorCache.name = ok and name and tostring(name) or ("#" .. tostring(creatorId))
			creatorCache.pending = false
		end)
	end

	return creatorCache.name or ("#" .. tostring(creatorId))
end

local function localPlayer()
	if not Players then
		Players = game:GetService("Players")
	end

	return Players and Players.LocalPlayer
end

local placeholders = {
	["game.name"] = function()
		return RPC.gameName()
	end,
	["game.placeid"] = function()
		return game and game.PlaceId or "-"
	end,
	["game.jobid"] = function()
		local jobId = game and game.JobId
		return jobId ~= nil and jobId ~= "" and tostring(jobId) or "-"
	end,
	["game.creatorid"] = function()
		return game and game.CreatorId or "-"
	end,
	["game.creatortype"] = function()
		return game and tostring(game.CreatorType):match("([%w]+)$") or "-"
	end,
	["game.creatorname"] = creatorName,
	["player.name"] = function()
		local player = localPlayer()
		return player and player.Name or "-"
	end,
	["player.displayname"] = function()
		local player = localPlayer()
		return player and player.DisplayName or "-"
	end,
	["player.userid"] = function()
		local player = localPlayer()
		return player and player.UserId or "-"
	end,
	["player.accountage"] = function()
		local player = localPlayer()
		return player and math.floor(player.AccountAge) or "-"
	end,
	["server.players"] = function()
		if not Players then
			Players = game:GetService("Players")
		end

		return Players and #Players:GetPlayers() or 0
	end,
	["server.maxplayers"] = function()
		if not Players then
			Players = game:GetService("Players")
		end

		return Players and Players.MaxPlayers or 0
	end,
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
	["executor"] = function()
		for _, key in ipairs({ "identifyexecutor", "getexecutorname" }) do
			local fn = global(key)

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

local Session = {}
Session.__index = Session

function RPC.newSession(options)
	options = options or {}

	local folder = options.folder or "InhalerRPC"
	local configFile = folder .. "/discordRpc.json"
	local tokenFile = folder .. "/discord.json"

	makeFolder(folder)

	-- Pull pre-InhalerRPC files in once so an existing token is not lost.
	local function adoptLegacy(path, legacyPath)
		if readJson(path) ~= nil then
			return
		end

		local text = readText(legacyPath)

		if text and text ~= "" then
			writeText(path, text)
		end
	end

	adoptLegacy(configFile, "discordRpc.json")
	adoptLegacy(tokenFile, "discord.json")

	local savedConfig = readJson(configFile) or {}
	local config = {}

	for key, value in pairs(RPC.defaults) do
		local override = options[key]

		if override == nil then
			override = savedConfig[key]
		end

		if override ~= nil then
			config[key] = override
		else
			config[key] = value
		end
	end

	if options.config then
		for key, value in pairs(options.config) do
			config[key] = value
		end
	end

	if options.clientId ~= nil then
		config.appId = options.clientId
	end

	if options.redirectUri ~= nil then
		config.redirectUri = options.redirectUri
	end

	config.pending = savedConfig.pending

	local tokens = readJson(tokenFile) or {}

	if type(tokens.accessToken) ~= "string" or tokens.accessToken == "" then
		tokens = {}
	end

	if options.token ~= nil then
		tokens.accessToken = options.token
	end

	if options.refreshToken ~= nil then
		tokens.refreshToken = options.refreshToken
	end

	local self = setmetatable({
		folder = folder,
		configFile = configFile,
		tokenFile = tokenFile,
		config = config,
		tokens = tokens,
		pending = config.pending,
		client = nil,
		note = "",
		startedAt = nil,
		uptimeBase = nil,
	}, Session)

	return self
end

function Session:ensureFolder()
	makeFolder(self.folder)
end

function Session:saveConfig()
	self:ensureFolder()
	self.config.pending = self.pending
	writeJson(self.configFile, self.config)
end

function Session:saveTokens()
	self:ensureFolder()
	writeJson(self.tokenFile, self.tokens)
end

-- Unknown {keys} stay literal so a typo shows up in the presence instead of vanishing.
function Session:resolve(text)
	return (string.gsub(text or "", "{([%w_%.%-]+)}", function(key)
		local fn = placeholders[string.lower(key)]

		if not fn then
			return nil
		end

		local ok, value

		if string.lower(key) == "uptime" then
			ok = true
			local seconds = math.max(0, math.floor(elapsedNow() - (self.uptimeBase or elapsedNow())))
			local hours = math.floor(seconds / 3600)

			if hours > 0 then
				value = string.format("%d:%02d:%02d", hours, math.floor(seconds % 3600 / 60), seconds % 60)
			else
				value = string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
			end
		else
			ok, value = pcall(fn)
		end

		return ok and value ~= nil and tostring(value) or nil
	end))
end

function Session:activity()
	local config = self.config
	local buttons = {}

	for _, pair in ipairs({
		{ config.button1Label, config.button1Url },
		{ config.button2Label, config.button2Url },
	}) do
		if pair[1] ~= "" and pair[2] ~= "" then
			buttons[#buttons + 1] = { self:resolve(pair[1]), self:resolve(pair[2]) }
		end
	end

	return RPC.activity({
		name = self:resolve(config.name),
		type = config.type,
		details = self:resolve(config.details),
		state = self:resolve(config.state),
		started = config.useStart and (self.startedAt or RPC.now()) or nil,
		largeImage = config.largeKey ~= "" and { key = config.largeKey, text = self:resolve(config.largeText) } or nil,
		buttons = buttons,
	})
end

function Session:presenceLabel()
	local client = self.client

	if not client then
		return "not connected"
	end

	if client.dirty then
		if client.lastPresence then
			local interval = (client.interval or RPC.interval) * 1000
			local wait = math.max(0, math.ceil((interval - (nowMs() - client.lastPresence)) / 1000))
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

function Session:apply()
	local client = self.client

	if not client or client.state == "closed" or client.state == "idle" then
		self.note = "connect first"
		return false, "connect first"
	end

	local config = self.config

	if config.useStart and not self.startedAt then
		self.startedAt = RPC.now()
		self.uptimeBase = elapsedNow()
	end

	client.status = config.status
	local ok, status = client:setActivity(self:activity())

	if not ok then
		self.note = tostring(status)
	elseif status == "sent" then
		self.note = "presence sent to Discord"
	else
		self.note = "queued: throttled, goes out within " .. tostring(client.interval) .. "s"
	end

	self:saveConfig()

	return ok, status
end

function Session:clear()
	local client = self.client

	if not client then
		self.note = "connect first"
		return false, "connect first"
	end

	local cleared, status = client:clearActivity()
	self.note = cleared and (status == "sent" and "presence cleared" or "clear queued: throttled") or tostring(status)

	return cleared, status
end

function Session:connect(autoApply)
	local config = self.config

	if config.appId == "" then
		self.note = "app id first"
		return false, "app id first"
	end

	if self.client and self.client.state ~= "closed" then
		pcall(self.client.close, self.client)
	end

	local appId = config.appId
	local current = RPC.new({
		clientId = appId,
		token = self.tokens.accessToken,
		refreshToken = self.tokens.refreshToken,
	})

	current.status = config.status
	self.client = current
	self.note = "connecting"
	self:saveConfig()

	spawnTask(function()
		local ok, why = current:connect()

		if not ok and self.tokens.refreshToken then
			local refreshToken = self.tokens.refreshToken
			local fresh, refreshError = RPC.refresh(appId, refreshToken)

			if fresh then
				self.tokens = fresh
				self:saveTokens()
				current:setToken(fresh)
				ok, why = current:connect()
			else
				why = tostring(why) .. " / refresh: " .. tostring(refreshError)
			end
		end

		if self.client ~= current then
			return
		end

		if not ok then
			self.note = "failed: " .. tostring(why)
		elseif autoApply then
			self:apply()
		else
			self.note = "connected via " .. tostring(why)
		end
	end)

	return true
end

function Session:disconnect()
	local current = self.client

	if current then
		pcall(current.close, current)
	end

	self.note = "disconnected"
end

function Session:buildAuthorizeUrl()
	local config = self.config

	if config.appId == "" then
		self.note = "app id first"
		return nil
	end

	local login = RPC.login({
		clientId = config.appId,
		redirectUri = config.redirectUri,
	})

	self.pending = {
		clientId = login.clientId,
		redirectUri = login.redirectUri,
		verifier = login.verifier,
		state = login.state,
	}

	self:saveConfig()
	self.note = "open the link, approve, paste the redirect back"

	return login.authorizeUrl
end

function Session:exchange(callback)
	if not self.pending then
		self.note = "build the link first"
		return nil, "build the link first"
	end

	if not callback or string.match(callback, "^%s*$") then
		self.note = "paste the redirect url first"
		return nil, "paste the redirect url first"
	end

	local fresh, err = RPC.exchange(self.pending, callback)

	if not fresh then
		self.note = "exchange: " .. tostring(err)
		return nil, err
	end

	self.tokens = fresh
	self.pending = nil
	self:saveTokens()
	self:saveConfig()
	self.note = "token saved, scope " .. tostring(fresh.scope)
	self:connect(true)

	return fresh
end

function Session:refresh()
	local appId = self.config.appId
	local refreshToken = self.tokens.refreshToken
	local fresh, err = RPC.refresh(appId, refreshToken)

	if not fresh then
		self.note = "refresh: " .. tostring(err)
		return nil, err
	end

	self.tokens = fresh

	if self.client then
		self.client:setToken(fresh)
	end

	self:saveTokens()
	self.note = "token refreshed"
	return fresh
end

function Session:forgetToken()
	deleteFile(self.tokenFile)
	self.tokens = {}
	self.pending = nil
	self:saveConfig()
	self.note = "token deleted"
end

function Session:resetTimer()
	self.startedAt = RPC.now()
	self.uptimeBase = elapsedNow()
end

function Session:start()
	if self.tokens.accessToken and self.config.appId ~= "" then
		return self:connect(true)
	end

	return false
end

function Session:stop()
	local current = self.client
	self.client = nil

	if current then
		pcall(current.close, current)
	end

	local root = sharedRoot()

	if root[SESSION_KEY] == self then
		root[SESSION_KEY] = nil
	end
end

function RPC.session()
	local root = sharedRoot()
	local session = root[SESSION_KEY]

	if type(session) == "table" then
		return session
	end

	return RPC.start()
end

function RPC.start(options)
	local root = sharedRoot()
	local previous = root[SESSION_KEY]

	if type(previous) == "table" and type(previous.stop) == "function" then
		pcall(previous.stop, previous)
	end

	local session = RPC.newSession(options)
	root[SESSION_KEY] = session
	session:start()

	return session
end

function RPC.stop()
	local root = sharedRoot()
	local session = root[SESSION_KEY]

	if type(session) == "table" and type(session.stop) == "function" then
		pcall(session.stop, session)
	end

	root[SESSION_KEY] = nil
	return true
end

RPC.sha256 = sha256
RPC.base64 = base64Encode
RPC.Client = Client

-- Loading init.lua is enough to run headless: saved config and token are picked up.
RPC.start()

return RPC
