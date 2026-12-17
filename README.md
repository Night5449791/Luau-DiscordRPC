# DiscordRPC

Presence straight from a Luau script with no local Discord client, no `discord-ipc`
socket, no bridge process. Same mechanism Metrolist uses: OAuth2 with the
`sdk.social_layer_presence` scope, a WebSocket to the gateway, IDENTIFY, then op 3
PRESENCE_UPDATE. Presence lives on the account, server side.

## What happens on the wire

```
wss://gateway.discord.gg/?v=10&encoding=json
<- op 10 HELLO   {"heartbeat_interval": 41250}
-> op 2 IDENTIFY {"token":"Bearer <oauth access token>","intents":0,"compress":false,
                  "properties":{"os":"Android","browser":"Discord Android","device":"Pixel 7"}}
<- op 0 READY    {"session_id":"...","user":{...}}
-> op 1 HEARTBEAT every 0.9 * interval, with the last seq
-> op 3 PRESENCE_UPDATE
   {"since":0,"status":"online","afk":false,"activities":[{...}]}
```

Activity shape over the gateway is not the IPC shape. Buttons are label strings plus a
parallel `metadata.button_urls` array, and images live in `assets`:

```lua
{
	name = "", type = 2, application_id = "1447...", created_at = 1770...,
	details = "Playing Prison Life", state = "Ranked",
	assets = { large_image = "logo", large_text = "hover", large_url = nil },
	timestamps = { start = 1770286000000 },          -- milliseconds
	buttons = { "Join", "Site" },
	metadata = { button_urls = { "https://roblox.com/games/1", "https://example.com" } },
}
```

## One-time login

The token belongs to the *user*, so the script cannot invent it. Per app, once:

1. Create an app at `discord.com/developers/applications` and assign it to a team.
2. OAuth2 tab: add the redirect `http://127.0.0.1/callback` and turn **Public Client** on
   (PKCE without a secret; without that toggle the exchange refuses).
3. Sidebar → **Discord Social SDK → Getting Started**, fill the form, Submit. That is what
   enables `sdk.social_layer_presence`.
4. Run:

```lua
if not isfolder("InhalerRPC") then makefolder("InhalerRPC") end

local session = RPC.login{ clientId = "1582736695781236858", redirectUri = "http://127.0.0.1/callback" }
print(session.authorizeUrl)   -- open it, approve, paste the redirect URL back
local token = RPC.exchange(session, "<the full http://127.0.0.1/callback?code=... URL>")
writefile("InhalerRPC/discord.json", HttpService:JSONEncode(token))
```

`RPC.exchange` takes the whole redirect URL or just the code, and checks `state` for you.
`token` is `{ accessToken, refreshToken, expiresIn, scope }`; refresh tokens rotate, so
write the returned value back to disk. Every file this project writes goes under
`InhalerRPC/` in the executor workspace (`makefolder("InhalerRPC")` first if needed).

## Every launch

```lua
local RPC = loadstring(game:HttpGet("https://raw.githubusercontent.com/Night5449791/Luau-DiscordRPC/main/init.lua"))()
local HttpService = game:GetService("HttpService")
local saved = HttpService:JSONDecode(readfile("InhalerRPC/discord.json"))

local client = RPC.new{
	clientId = "1582736695781236858",
	token = saved.accessToken,
	refreshToken = saved.refreshToken,
}

task.spawn(function()
	if not client:connect() then
		local tokens = RPC.refresh(client.clientId, saved.refreshToken)
		if tokens then
			client:setToken(tokens)
			writefile("InhalerRPC/discord.json", HttpService:JSONEncode(tokens))
			client:connect()
		end
	end
end)

client:setActivity(RPC.activity{
	details = "Playing " .. game.Name,
	state = "Ranked",
	started = os.time(),                 -- seconds, converted to ms for you
	largeImage = { key = "logo", text = "my place" },
	buttons = { { "Join", "https://www.roblox.com/games/1" } },
})
```

`client:connect()` yields while it waits for READY (up to 20 s), so keep it off the main
thread.

## Panel

`ui.lua` wraps all of the above in a BetterIris window: app id, authorize link with copy
and paste buttons, token refresh and forget, and the presence fields. Nothing to type
twice between launches; config sits in `InhalerRPC/discordRpc.json`, the token in `InhalerRPC/discord.json`. The App ID field comes
pre-filled with `1582736695781236858` (the `Luau2RPC` app this repo was built against);
type another id to use your own. On a fresh config the presence fields start from the same
defaults Fishstrap uses: Details `{game.name}`, State `by {game.creatorName}`, and a first
button `See game page` pointing at `https://www.roblox.com/games/{game.placeId}`. From the
repo, in an executor:

```lua
local base = "https://raw.githubusercontent.com/Night5449791/Luau-DiscordRPC/main/"
local RPC = loadstring(game:HttpGet(base .. "init.lua"))()
local UI = loadstring(game:HttpGet(base .. "ui.lua"))(RPC)
UI:open()
```

Or from disk: `loadstring(readfile("DiscordRPC/init.lua"))()` and
`loadstring(readfile("DiscordRPC/ui.lua"))(RPC)`.

It fetches the BetterIris loader itself unless you pass an already loaded `Iris` as the
second argument: `loadstring(...)(RPC, Iris)`. The returned handle has `open()`, `close()`
and `client()`.

Saving a token, or loading the panel while `InhalerRPC/discord.json` already holds one,
connects on its own and sends the presence as soon as the gateway accepts it (refreshing
the token first if needed). Reloading the panel closes the previous client before the new
one connects, so there is still one connection per process.

## Placeholders

Any field in the panel can hold `{...}` tokens; they are filled in when Apply is pressed,
so press Apply again for values that move (`{uptime}`, `{server.players}`, `{time}`). Keys
are case-insensitive, and fields take them everywhere text or a URL is sent: Details,
State, hover text, button labels and button URLs.

| token | value |
| --- | --- |
| `{game.name}` | game name from `MarketplaceService:GetProductInfo`, cached (`game.Name` until it loads or if the lookup fails) |
| `{game.placeId}` | `game.PlaceId` |
| `{game.jobId}` | `game.JobId` (`-` when empty) |
| `{game.creatorId}` | `game.CreatorId` |
| `{game.creatorName}` | creator display name, fetched once in the background (`#id` until it lands or if lookup fails) |
| `{game.creatorType}` | `User` or `Group` |
| `{player.name}` | `Players.LocalPlayer.Name` |
| `{player.displayName}` | `Players.LocalPlayer.DisplayName` |
| `{player.userId}` | `Players.LocalPlayer.UserId` |
| `{player.accountAge}` | account age in days |
| `{server.players}` | players currently in this server |
| `{server.maxPlayers}` | `Players.MaxPlayers` |
| `{time}` / `{date}` | local `HH:mm` / `YYYY-MM-DD` |
| `{uptime}` | time since the timer started, `m:ss` or `h:mm:ss` |
| `{executor}` | `identifyexecutor()`, `-` if the name is unavailable |

`{game.creator}` is the same as `{game.creatorName}`. `{user.id}` and `{user.name}` alias
the player fields, `{game.userId}` aliases `{player.userId}`. Unknown tokens such as
`{nope}` are left as written so typos show up instead of disappearing. The verified
checkmark and the private/reserved-server state text Fishstrap shows come from its own
launch log and Roblox's web API; the client blocks `PrivateServerId` and
`PrivateServerOwnerId` from local scripts, so neither is reproduced. The panel shows the resolved Details and State under Preview,
and `UI.resolve(text)` runs the same substitution from outside:

```lua
UI.resolve("Playing {game.name} with {server.players} others")   -- "Playing Prison Life with 3 others"
```

## API

| call | does |
| --- | --- |
| `RPC.login{ clientId, redirectUri?, scopes? }` | `{ authorizeUrl, verifier, state, redirectUri, clientId }` |
| `RPC.exchange(session, redirectOrCode)` | token table, or `nil, error` |
| `RPC.refresh(clientId, refreshToken)` | token table, or `nil, error` |
| `RPC.registerAssets(clientId, token, urls)` | `url -> "mp:external/..."`, or a partial map plus error |
| `RPC.new{ clientId, token, refreshToken?, status?, interval?, maxReconnects? }` | client |
| `client:setToken(token, refreshToken?)` | accepts a token table or a string |
| `client:connect()` | handshake, `ok, transportOrReason` |
| `client:setActivity(activity)` | throttled op 3 |
| `client:clearActivity()` | op 3 with `activities = {}` |
| `client:close()` | offline presence, close socket |
| `client.state` | `idle` / `connecting` / `open` / `closed` |
| `client.user`, `client.lastError`, `client.sessionId` | last READY, last close reason |
| `RPC.activity{...}` | sugar, see below |
| `RPC.pkce()`, `RPC.sha256`, `RPC.base64` | the crypto, for anyone curious |

`RPC.activity` fields: `name`, `type` (`playing`/`streaming`/`listening`/`watching`/
`competing` or a number, default listening), `details`, `state`, `url`, `started`, `ends`,
`largeImage`, `smallImage` (string key or `{ key, text, url }`), `buttons`
(`{ label, url }` or `{ "Label", "url" }`), `applicationId`. `setActivity` fills
`application_id` and `created_at` itself and maps timestamps to milliseconds.

Limits copied from Metrolist: details/state 128, activity url 512, image key 313, asset url
256, button label 32, two buttons, one presence every 5 s.

## Images from any URL

Discord only accepts asset keys it knows. `registerAssets` mints them:

```lua
local paths = RPC.registerAssets(client.clientId, saved.accessToken, { thumbnailUrl })
client:setActivity(RPC.activity{ largeImage = paths[thumbnailUrl] })
```

It POSTs `/api/v9/applications/{id}/external-assets` with the user token, and — this part
matters — with an `X-Super-Properties` header that mimics the official Android client
(314.13, build 314013, googleRelease). Without that header Discord answers 403. Same trick
as Metrolist.

## Verification

Run against the real endpoints from this machine (Lune, real TLS WebSocket and HTTPS):

```
$ lune run tests/gateway.luau
sha256 ok
base64 ok
pkce ok, verifier T2n... (86 chars)
activity ok
ready as tester
presence ok
GATEWAY LOGIC OK

$ lune run tests/live_gateway.luau      # wss://gateway.discord.gg, deliberately bad token
connect -> false 1000 closed 2.53s
frames sent: 1 user: nil
identify d: {"compress":false,"intents":0,"properties":{...},"token":"Bearer mfa.bogus.invalid"}
LIVE GATEWAY OK

$ lune run tests/live_auth.luau
exchange -> nil invalid_grant: Invalid "code" in request.
state check -> state mismatch
assets -> none 401: Unauthorized
AUTH LIVE OK
```

Run them from this folder. So: HELLO is read, IDENTIFY reaches Discord, Discord hangs up; the token form POST is
parsed by Discord (it complains about the code, not the client); the asset endpoint
authenticates and rejects.

Lune's WebSocket client drops the close code, so a bad token shows as `1000 closed` there.
Executors do hand over the code, and `4004` (bad token) / `4014` (bad intents) stop the
reconnect loop; everything else retries with backoff and RESUMEs when it has a session.

## What this still cannot do

- **Needs an executor with a WebSocket.** `syn.websocket`, `WebSocket.connect` or
  `websocket.connect`; plain Roblox has no WebSocket and `HttpService` cannot reach
  discord.com. Connect returns `no WebSocket transport` otherwise.
- **Needs a Discord app with the presence scope enabled.** Examples use `1582736695781236858`
  (`Luau2RPC`), set up by its owner; pass your own `clientId` if you do not want to ride on
  that app's consent and rate limits.
- **Shows on the user's own account.** That is the point, and it is also why the token must
  be treated like a password: with `sdk.social_layer_presence` it can only set presence, but
  anyone holding it can set it.
- **Assets need the fingerprint header.** Without it: 403.
- **5 updates per 20 seconds.** The client throttles to one every 5 s and keeps the latest.
