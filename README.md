# DiscordRPC

Discord presence straight from a Luau script: no local Discord client, no
`discord-ipc` socket, no bridge process. It uses Discord's OAuth2 user token with the
`sdk.social_layer_presence` scope, opens a WebSocket to the gateway, sends IDENTIFY,
then sends op 3 PRESENCE_UPDATE.

`init.lua` is the whole headless client and session. `ui.lua` is an optional BetterIris
window over the same session. Load `init.lua` alone and presence runs; load `ui.lua`
only when you want the window.

## Files

| file | required | purpose |
| --- | --- | --- |
| `init.lua` | yes | RPC API plus the headless session: storage, token refresh, auto connect, placeholders, activity, presence |
| `ui.lua` | no | BetterIris panel that reads and edits the active session |
| `InhalerRPC/discordRpc.json` | created at runtime | panel/session config (app id, activity fields, pending login) |
| `InhalerRPC/discord.json` | created at runtime | OAuth token table |

Old root-level `discordRpc.json` and `discord.json` are copied into `InhalerRPC/` once
when the new files do not exist yet. All storage calls are optional: if the executor has
no filesystem API, the session still works in memory.

## Quick start: headless

### One-time Discord app and login setup

1. Create an app at `discord.com/developers/applications` and assign it to a team.
2. In OAuth2, add redirect `http://127.0.0.1/callback` and enable **Public Client**
   (PKCE, no secret).
3. Open **Discord Social SDK -> Getting Started**, fill the form and submit. This enables
   `sdk.social_layer_presence` for the app.
4. Run this once in an executor to get and save a token:

```lua
local base = "https://raw.githubusercontent.com/Night5449791/Luau-DiscordRPC/main/"
local RPC = loadstring(game:HttpGet(base .. "init.lua"))()
local session = RPC.session()

local url = session:buildAuthorizeUrl()
print(url) -- open it, approve, copy the full redirect URL

-- After approving, paste the full redirect URL (or just its code):
session:exchange("http://127.0.0.1/callback?code=...&state=...")
```

`session:buildAuthorizeUrl()` uses `session.config.appId` and
`session.config.redirectUri`. The defaults are `1582736695781236858` (the `Luau2RPC`
app) and `http://127.0.0.1/callback`. Change them first with `RPC.start{ clientId = "...",
redirectUri = "..." }` or by editing `session.config`.

`session:exchange()` checks `state`, exchanges the code for a token, saves it to
`InhalerRPC/discord.json`, clears the pending login, connects and applies the stored
activity. It yields for the HTTP request, so call it inside `task.spawn()` if you do not
want to block your script.

### Every launch

```lua
local base = "https://raw.githubusercontent.com/Night5449791/Luau-DiscordRPC/main/"
loadstring(game:HttpGet(base .. "init.lua"))()
```

Loading `init.lua` starts the headless session automatically. It:

- reads `InhalerRPC/discordRpc.json` and `InhalerRPC/discord.json`;
- survives a missing token or app id without connecting;
- when both a token and an app id exist, connects in the background;
- refreshes the token once if the first connect fails, saves the rotated refresh token,
  then reconnects;
- sends the configured presence as soon as the gateway accepts the connection.

Loading `init.lua` again stops the previous session first, so there is still only one
connection per process. To stop or replace it manually:

```lua
RPC.stop()       -- offline presence, close socket, clear the active session
RPC.start()      -- reload config/token from disk and start a new headless session
RPC.session()    -- current headless session
```

### Headless configuration

The session exposes its saved config as a normal table. Edit it, save it, and apply:

```lua
local session = RPC.session()

session.config.details = "Playing {game.name}"
session.config.state = "with {server.players} players"
session.config.status = "online"
session.config.useStart = true

session:saveConfig()
session:apply() -- sends now when connected and not throttled
```

Or start with overrides for this session:

```lua
local session = RPC.start{
	clientId = "your-app-id",
	details = "Playing " .. game.Name,
	state = "Ranked",
	useStart = true,
}
```

`RPC.start(options)` accepts `folder`, `clientId` (alias for `appId`), `redirectUri`,
`token`, `refreshToken`, `config` (table merged over stored config), or any key from
`RPC.defaults`.

Config keys and defaults:

| key | default | meaning |
| --- | --- | --- |
| `appId` | `1582736695781236858` | Discord application id |
| `redirectUri` | `http://127.0.0.1/callback` | OAuth redirect URI |
| `name` | `{game.name}` | activity name |
| `details` | `{game.name}` | activity details |
| `state` | `by {game.creatorName}` | activity state |
| `type` | `listening` | `listening`, `playing`, `watching`, `streaming`, `competing` |
| `status` | `online` | `online`, `idle`, `dnd`, `invisible` |
| `largeKey` | empty | uploaded asset key or `mp:external/...` path |
| `largeText` | empty | hover text for the large image |
| `button1Label` | `See game page` | first button label |
| `button1Url` | `https://www.roblox.com/games/{game.placeId}` | first button URL |
| `button2Label` | empty | second button label |
| `button2Url` | empty | second button URL |
| `useStart` | `true` | include the running timer timestamp |
| `pending` | internal | saved PKCE login state between authorize and exchange |

Only fields with both a label and a URL are sent. A field can contain placeholder
tokens, listed below.

## Optional panel: `ui.lua`

`ui.lua` only draws a BetterIris window over the session from `init.lua`. It does not own
the connection or the files.

```lua
local base = "https://raw.githubusercontent.com/Night5449791/Luau-DiscordRPC/main/"
local RPC = loadstring(game:HttpGet(base .. "init.lua"))()
local UI = loadstring(game:HttpGet(base .. "ui.lua"))(RPC)
UI:open()
```

From disk:

```lua
local RPC = loadstring(readfile("DiscordRPC/init.lua"))()
local UI = loadstring(readfile("DiscordRPC/ui.lua"))(RPC)
UI:open()
```

`ui.lua` fetches the BetterIris loader once unless you pass an already loaded Iris:
`loadstring(...)(RPC, Iris)`. The returned handle has:

| call | does |
| --- | --- |
| `UI:open()` / `UI:close()` | show or hide the window |
| `UI:unload()` | remove the Iris callback and shared handle; the headless session stays connected |
| `UI.client()` | current low-level client from the session |
| `UI.session()` | active headless session |
| `UI.resolve(text)` | same placeholder substitution as `session:resolve` |

Reloading `ui.lua` closes the previous window before building the new one; it does not
drop the connection. Use `RPC.stop()` when you actually want to stop presence.

The panel keeps the same fields as before: App ID, Redirect, Build authorize link,
Copy/Open, Paste redirect, Exchange, Connect/Disconnect, Refresh token, Forget token,
presence fields, preview, placeholders table, Apply/Clear/Reset timer, and a log line
showing the session note.

## Placeholders

Any text or URL field sent to Discord can contain `{...}` tokens. They are substituted
when `session:apply()` runs, so press Apply (or call `session:apply()`) again to refresh
moving values such as `{time}`, `{uptime}` and `{server.players}`. Keys are
case-insensitive. Unknown tokens such as `{nope}` stay literal so typos are visible.

| token | value |
| --- | --- |
| `{game.name}` | place name from `MarketplaceService:GetProductInfoAsync` (cached; `game.Name` until it loads or if lookup fails) |
| `{game.placeId}` | `game.PlaceId` |
| `{game.jobId}` | `game.JobId`, or `-` when empty |
| `{game.creatorId}` | `game.CreatorId` |
| `{game.creatorName}` | creator display name, fetched once in the background (`#id` until it lands or on failure) |
| `{game.creatorType}` | `User` or `Group` |
| `{player.name}` | `Players.LocalPlayer.Name` |
| `{player.displayName}` | `Players.LocalPlayer.DisplayName` |
| `{player.userId}` | `Players.LocalPlayer.UserId` |
| `{player.accountAge}` | account age in days |
| `{server.players}` | players in this server |
| `{server.maxPlayers}` | `Players.MaxPlayers` |
| `{time}` / `{date}` | local `HH:mm` / `YYYY-MM-DD` |
| `{uptime}` | time since the timer started: `m:ss` or `h:mm:ss` |
| `{executor}` | `identifyexecutor()`, or `-` if unavailable |

Aliases: `{game.creator}` = `{game.creatorName}`, `{user.name}` = `{player.name}`,
`{user.id}` = `{player.userId}`, `{game.userId}` = `{player.userId}`.

The verified checkmark and private/reserved-server text Fishstrap shows come from its
launch log and Roblox's web API; `PrivateServerId` and `PrivateServerOwnerId` are blocked
from local scripts, so those are not reproduced.

```lua
local session = RPC.session()
print(session:resolve("Playing {game.name} with {server.players} others"))
```

## Session API

`local session = RPC.session()` returns the active headless session (starting one if
needed). `RPC.newSession(options)` creates a session without starting it;
`RPC.start(options)` stops the previous one, loads a new session and connects if a token
exists; `RPC.stop()` stops it.

| field / method | does |
| --- | --- |
| `session.config` | live config table |
| `session.tokens` | current token table |
| `session.client` | current low-level client or `nil` |
| `session.pending` | saved PKCE login or `nil` |
| `session.note` | last human-readable status message |
| `session:saveConfig()` / `session:saveTokens()` | write the runtime files |
| `session:resolve(text)` | run placeholder substitution |
| `session:activity()` | build the gateway activity from `session.config` |
| `session:presenceLabel()` | short presence status string |
| `session:connect(autoApply?)` | connect in the background; with `autoApply`, send activity on READY |
| `session:apply()` | send `session:activity()` if connected |
| `session:clear()` | clear activity (op 3 with `activities = {}`) |
| `session:disconnect()` | close the socket and send offline presence |
| `session:buildAuthorizeUrl()` | create PKCE login, save `pending`, return the authorize URL |
| `session:exchange(redirectOrCode)` | exchange the code, save token, connect and apply; yields |
| `session:refresh()` | refresh the token, save it, update the client; yields |
| `session:forgetToken()` | delete the token file and clear local token state |
| `session:resetTimer()` | restart the running timer |
| `session:start()` / `session:stop()` | manually start or stop the session |

## Raw RPC API

Use these when you want to manage the client yourself instead of using a session:

| call | does |
| --- | --- |
| `RPC.login{ clientId, redirectUri?, scopes? }` | `{ authorizeUrl, verifier, state, redirectUri, clientId }` |
| `RPC.exchange(session, redirectOrCode)` | token table, or `nil, error` |
| `RPC.refresh(clientId, refreshToken)` | token table, or `nil, error` |
| `RPC.registerAssets(clientId, token, urls)` | `url -> "mp:external/..."`, or a partial map plus error |
| `RPC.new{ clientId, token, refreshToken?, status?, interval?, maxReconnects? }` | low-level client |
| `client:setToken(token, refreshToken?)` | accept a token table or string |
| `client:connect()` | handshake, yields while waiting for READY (up to 20 s), returns `ok, transportOrReason` |
| `client:setActivity(activity)` | throttled op 3, returns `ok, status` (`sent`/`queued`) |
| `client:clearActivity()` | op 3 with `activities = {}` |
| `client:close()` | send offline presence and close the socket |
| `client.state` | `idle` / `connecting` / `open` / `closed` |
| `client.user`, `client.lastError`, `client.sessionId` | last READY data and close reason |
| `RPC.activity{...}` | build a gateway activity table |
| `RPC.pkce()`, `RPC.sha256`, `RPC.base64`, `RPC.now`, `RPC.gameName` | helpers |

`RPC.activity` fields: `name`, `type` (`playing`/`streaming`/`listening`/`watching`/
`competing` or a number, default listening), `details`, `state`, `url`, `started`, `ends`,
`largeImage`, `smallImage` (string key or `{ key, text, url }`), `buttons`
(`{ label, url }` or `{ "Label", "url" }`), `applicationId`. `setActivity` fills
`application_id` and `created_at` and converts timestamps to milliseconds. Discord limits:
details/state 128, activity URL 512, image key 313, asset URL 256, button label 32, two
buttons, one presence per 5 seconds.

## Images from any URL

Discord only accepts asset keys it knows. `registerAssets` mints external asset paths:

```lua
local paths = RPC.registerAssets(client.clientId, session.tokens.accessToken, { thumbnailUrl })
client:setActivity(RPC.activity{ largeImage = paths[thumbnailUrl] })
```

It POSTs to `/api/v9/applications/{id}/external-assets` with the user token and an
`X-Super-Properties` header modeled on the official Android client (314.13, build
314013, googleRelease). Without that header Discord answers 403.

## Wire format

```
wss://gateway.discord.gg/?v=10&encoding=json
<- op 10 HELLO   {"heartbeat_interval": 41250}
-> op 2 IDENTIFY {"token":"Bearer <access token>","intents":0,"compress":false,
                  "properties":{"os":"Android","browser":"Discord Android","device":"Pixel 7"}}
<- op 0 READY    {"session_id":"...","user":{...}}
-> op 1 HEARTBEAT every 0.9 * interval, with the last seq
-> op 3 PRESENCE_UPDATE
   {"since":0,"status":"online","afk":false,"activities":[{...}]}
```

Gateway activity shape differs from IPC shape: buttons are label strings plus a parallel
`metadata.button_urls` array, and images live in `assets`:

```lua
{
	name = "", type = 2, application_id = "1582736695781236858", created_at = 1770...,
	details = "Playing Prison Life", state = "Ranked",
	assets = { large_image = "logo", large_text = "hover" },
	timestamps = { start = 1770286000000 }, -- milliseconds
	buttons = { "Join", "Site" },
	metadata = { button_urls = { "https://roblox.com/games/1", "https://example.com" } },
}
```

The token belongs to the user, so the script cannot invent it. Refresh tokens rotate:
when you use the raw API, write the returned token table back to disk yourself. The
session does this for you.

## Verification

From this folder, with Lune:

```sh
lune run tests/gateway.luau
lune run tests/live_gateway.luau   # wss://gateway.discord.gg with a deliberately bad token
lune run tests/live_auth.luau      # token endpoint and asset endpoint
```

`tests/gateway.luau` checks SHA-256, base64url, PKCE, activity shape, IDENTIFY, READY,
presence frame and heartbeat using a mock socket. The live tests check that HELLO is
read, IDENTIFY reaches Discord, the token POST is parsed by Discord (the error is about
the code, not the client), and the asset endpoint authenticates and rejects. Lune's
WebSocket client drops close codes, so a bad token shows as `1000 closed` there.
Executors pass close codes through; `4004` (bad token) and `4014` (bad intents) stop
reconnect, while other drops retry with backoff and RESUME when a session exists.

## What this cannot do

- **Needs an executor with a WebSocket.** `syn.websocket`, `WebSocket.connect` or
  `websocket.connect`; plain Roblox has no WebSocket and `HttpService` cannot reach
  discord.com. `connect()` returns `no WebSocket transport` without one.
- **Needs a Discord app with the presence scope enabled.** The default app
  `1582736695781236858` belongs to its owner; use your own `clientId` to avoid that app's
  consent and rate limits.
- **Presence appears on the user's own account.** The token is equivalent to a password:
  with `sdk.social_layer_presence` it can only set presence, but anyone holding it can
  change presence.
- **External assets need the fingerprint header.** Without it the endpoint answers 403.
- **5 updates per 20 seconds.** The client throttles to one every 5 seconds and keeps the
  latest desired activity.
