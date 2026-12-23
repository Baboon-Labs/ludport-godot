# Ludport for Godot

Online multiplayer for games made with Godot 4: rooms, players, shared state, events, saved data and leaderboards, without
a server of your own. Players in a Godot game share rooms with players of the same game in a browser, on iPhone, Android
or PSP. Written in GDScript, with nothing to compile. Documentation: [docs.ludport.com](https://docs.ludport.com/sdk/godot/).

**Status: experimental, 0.4.0.** See [Testing](#testing) for what ran where.

| | |
| --- | --- |
| Godot | 4.3 or newer |
| Exports to | Windows, macOS, Linux, web, Android, iOS |
| Dependencies | none |

## Install

1. Download [0.4.0](https://github.com/Baboon-Labs/ludport-godot/archive/refs/tags/0.4.0.zip) and copy its folder
   `addons/ludport` to `addons/ludport` in your project.
2. Open the project in the Godot editor once, so that it learns the new classes. Without the editor:
   `godot --headless --path . --import`.

There is no plugin to switch on. To update, replace the folder.

You also need a game on Ludport for its public key (`pk_...`). Your AI coding agent can create one: see
[ludport.com](https://ludport.com).

## Quick start

Keep one `LudportClient` for the whole game. An autoload is the easiest: save this as `online.gd` and add it under
*Project > Project Settings > Globals > Autoload* with the name `Online`.

```gdscript
extends Node

var client := LudportClient.new()
var room: LudportRoom

func _ready() -> void:
	client.public_key = "pk_YOUR_PUBLIC_KEY"   # not a secret
	client.player_name = "Ada"
	add_child(client)

## Joins a room; "" when it worked, otherwise a sentence to show to the player.
func play(code := "") -> String:
	var joined := await client.join({"room": code})   # no code: any open room
	if not joined.ok:
		push_warning(joined.error)                    # for you: code, message and how to fix it
		return joined.error.player_message
	room = joined.room
	room.message_received.connect(func(from: String, type: String, data: Variant) -> void:
		if type == "hit":
			print(from, " hit for ", data.damage))
	return ""
```

And in the game:

```gdscript
func _process(_delta: float) -> void:
	var room := Online.room
	if room == null:
		return
	# Every frame is fine: only what changed is sent, ten times a second.
	room.set_mine({"x": snappedf(position.x, 0.1), "y": snappedf(position.y, 0.1)})
	for player in room.others:
		var state := room.smoothed(player)            # moves smoothly between two updates
		if state.has("x") and state.has("y"):
			puppet_of(player).position = Vector2(state.x, state.y)
```

`puppet_of` is yours: the node that shows that player. Make it for everyone in `room.others` right after joining and when
`player_joined` fires, and free it on `player_left`.

`demo/` in the [repository](https://github.com/Baboon-Labs/ludport-godot) is a small game to try; the zip holds only the
add-on. Put your key in `demo/demo.gd`, choose two instances in *Debug > Customize Run Instances…*, and run. Copies that run
at the same time on one computer are different players.

If one of the two windows stays grey the very first time, close both and run again: Godot 4.8 can trip over its own shader
cache when two copies of a new project start at the same moment.

## Rooms

| | |
| --- | --- |
| `client.join({"room", "update_hz", "send_times", "if_full", "wait_in_line"})` | Answers with `ok`, `room` and `error`. Every option can be left out. `room`: a code to join or create. `update_hz`: how often `set_mine` may send (default 10, up to 60). `send_times`: others can draw you where you are now, see "Cars" below. `"if_full": "another"`: take another room when that one is full. |
| `room.my_id`, `room.me`, `room.others`, `room.players`, `room.player(id)` | Players have `id`, `name`, `state` and `away` |
| `room.set_mine(patch)` | Your own state, merged key by key; `null` removes a key |
| `room.shared`, `room.set_shared(patch)` | State of the whole room, up to 128 KB: round, timer, seed |
| `room.send(type, data, to)` | A one-off event to everyone else, or to one player by id; `"host"` is the host |
| `room.smoothed(player, options)` | That player's state for this frame. Options: `extrapolate_ms`, `angles` (keys in radians), `snap`, `delay_ms`, `now` (see "Cars" below) |
| `room.ping` | The round trip to the game server in milliseconds, 0 until measured. To show everyone's, let each player share their own with `set_mine` every few seconds |
| `room.start_in(ms)`, `room.until_start`, `room.cancel_start()` | Everyone starts at the same moment. `until_start`: milliseconds to go, below 0 after the start, `INF` when there is none |
| `room.time` | The room's clock in milliseconds, the same on every device; 0 until it is measured, a moment after the first use |
| `room.host`, `room.is_host` | The player who decides what must be decided once, such as spawning enemies |
| `room.code`, `room.max_players`, `room.is_full`, `room.region`, `room.invite_link` | For a lobby screen. `invite_link` only in games hosted on play.ludport.com; read the code back with `LudportClient.room_from_link()` |
| `client.rooms()` | The open rooms; ask at most every 5 seconds |
| `room.connection` | `CONNECTING`, `CONNECTED`, `RECONNECTING`, `SUSPENDED`, `CLOSED` in `LudportRoom.Connection` |
| `room.leave()` | Leaves for good |

Signals: `state_changed`, `player_joined`, `player_left`, `message_received(from, type, data)`, `host_changed`,
`reconnecting(attempt)`, `reconnected`, `error_received(error)`, `closed`, `player_away` and `player_back` in games that hold
seats, and `moved` in games that look farther away for a player who is alone.

**Cars.** Every update is a little old when it arrives, and a fast car has moved on. In a racing game everyone joins with
`"send_times": true` (15 updates a second are enough) and draws the others with `room.smoothed(player, {"now": true})`: where
they are now. A car that hits a wall overshoots for a moment, so leave it off for players on foot.

**Big worlds that players build.** For blocks, tiles or terrain, switch the game's setting `map` on (`"anyone"`, or `"host"`
when only the host may build). Then `room.map` holds one number from 0 to 255 per cell, 64 cells high, as wide as players
build, up to 4 MB packed. A player has only the areas around them, 16 x 16 cells each:

```gdscript
var map := room.map
map.area_loaded.connect(build_mesh)        # (x, z, cells): the cell at x + a, y, z + b is cells[y * 256 + b * 16 + a]
map.area_gone.connect(remove_mesh)         # (x, z)
map.cell_changed.connect(change_mesh)      # (x, y, z, value, from): someone else changed a cell

func _process(_delta):
	map.watch(floori(player.position.x), floori(player.position.z), 2)   # areas to see each way

map.set_cell(x, y, z, STONE)               # for everyone; you see it at once, so draw it yourself
```

`map.get_cell(x, y, z)`, `map.has(x, z)` and `map.get_area(x, z)` read. 0 means "nobody changed this": make the ground from a
fixed seed on every device and store only what players change, with a number of your own for "dug away". A change that the
server refuses (`MAP_FULL`, `MAP_NOT_ALLOWED`) is taken back with `cell_changed`. In a kept world (setting `worlds`) the map
is there again next time.

**Values** are numbers, text, `true`, `false`, `null`, lists, dictionaries with text keys, and `PackedByteArray` for raw
bytes. Numbers arrive as `float`, as with Godot's own JSON: use `int(state.score)` where you need a whole one. A `Vector2`
can't be sent as it is; send its x and y. **Round** what you send: `snappedf(x, 0.1)` takes a third of the space of a full
number.

**Limits:** 30 messages and 16 KB a second for each player (60 and 32 KB with the setting `fastUpdates`, on Basic and Pro), 16 KB
in one message, 16 KB of state for each player and 128 KB of shared state. The
library spreads out what is a little too much and reports `RATE_LIMITED` in `error_received` when it is far too much.

**Dropouts:** the room comes back by itself, as the same player, and sends your state again. Show a "Reconnecting…" label
while `room.connection` isn't `CONNECTED`. The connection goes on while the game is paused. On a phone the room closes when
the app goes to the background and comes back with it.

When `reconnected` comes, `room.players` and `room.shared` are up to date, and `room.missed` says what happened meanwhile:
`seat_kept` (the others saw the player away, not leaving; only in games with the setting `holdSeatSeconds`), `away_ms` and
`missed_events`. Events are never sent again, so keep what a returning player must know in the state.

**Alone:** in games with the setting `widenAfterSeconds`, a player who stays alone moves to a room in another region with
somebody in it. The `room` object stays the same, their own state goes along, and the signal `moved` tells the game.

**Waiting line:** for games with the setting `waitingLine`, `join({"wait_in_line": true})` waits for a seat in a full game.
Show the place from the signal `client.waiting_in_line(place)`, with a button that calls `client.leave_line()`.

## Saved data

Progress that Ludport keeps for the player. Switch saved data on in the game's settings first. No room is needed.

```gdscript
# At the title screen. value is null for a new player.
var loaded := await Online.client.saved_data.load_key("progress")
if loaded.ok and loaded.value:
	level = int(loaded.value.value.level)

# At milestones. The function gets what is stored now and returns what to store.
var saved := await Online.client.saved_data.update("progress", func(old: Variant) -> Dictionary:
	return {"level": maxi(level, int(old.level) if old else 1)})
$Status.text = "Saved" if saved.ok else "Couldn't save"
```

Also `load_all()`, `save_key(key, value, version)`, `undo(key, version)`, `delete_key(key, version)`, `delete_all()`, and
the game's own settings with `game_setting(key)` and `game_settings()`. At most 16 KB a key and 64 KB a player.

### Another device

Progress belongs to this device's player. A code makes another device the same player; put this in a settings screen.

```gdscript
# On the old device: a code for the next 15 minutes, good for one use.
var made := await Online.client.identity.move_code()
$Code.text = made.value.code if made.ok else made.error.player_message

# On the new device, before joining a room.
var moved := await Online.client.identity.redeem($Entry.text)
$Status.text = "Welcome back" if moved.ok else moved.error.player_message
```

For a lost device, `recovery_code()` gives a long code once. Ask the player to keep it outside the device, then call
`confirm_recovery_code(code)`. `redeem()` takes that code too and answers with the next one in `value.recoveryCode`: show it
the same way. Call `resume()` when the game starts; it finishes a recovery that stopped halfway and answers with the code to
show, or `""`. `devices()` and `revoke_device(id)` let the player remove a lost device.

## Leaderboards

```gdscript
var sent := await Online.client.leaderboards.submit("high-scores", 1200)
if sent.ok:
	print("Place ", int(sent.value.you.rank))
var best := await Online.client.leaderboards.top("high-scores", 10)
if best.ok:
	for row in best.value.top:
		print(int(row.rank), " ", row.name, " ", int(row.score))
```

Also `me(board)`, `list()` and `remove_mine()`. Create a leaderboard first, in the dashboard or through your agent.

The game's own code sends scores and saved data, so neither is cheat-proof.

## Errors

Nothing here stops your game: calls answer with `ok`, and later problems come through `error_received`. An error has a
`code`, a `message` and a `fix` for you, and a `player_message` to show.

## Exporting

- **Android:** switch on the permission **Internet** in the export preset.
- **Web:** the standard export works, without thread support. Where a browser blocks site storage the game can be played,
  but the player is a new one at every visit.
- **macOS:** a sandboxed app needs the entitlement **Network Client** in the export preset.

This device's player is kept in `user://ludport`, readable by whoever can read the game's files. Uninstalling the game on
a phone, or clearing the browser's data, removes it; with saved data, a recovery code brings the player back.

## Not in this version

Classes for C#.

## Testing

Version 0.1.0, 22 and 23 December 2026, against a local Ludport:

- **Godot 4.8 on a Mac:** all automatic tests; two windows of the demo that saw each other move; and one room shared with a
  browser game and a PSP program.
- **Godot 4.8 and 4.3 on Linux, without a window:** all automatic tests, among them cut and silent connections.
- **Web export with Godot 4.8 in Chrome:** two tabs in one room, and the same player after a reload.

Version 0.2.0, 23 December 2026: all automatic tests on Linux with Godot 4.8 and 4.3. Version 0.3.0 changes only the
license. Version 0.4.0 (`room.map`): all automatic tests with Godot 4.5 on Linux, and one map shared with a browser and PSP programs.

Not run yet: a Windows, Android or iOS app, and a Mac app from the export.

## License

Your game can use this library free of charge, whether you sell the game or give it away, as long as the library connects
it to Ludport. You may change the library for your game. Using it with another service, building a competing service from it
or publishing it as your own library is not allowed.

Games released under the GPL can use it too: take it under the GPL (version 2 or later) instead.

[LICENSE](LICENSE) has the full text of the Ludport Library License 1.0, and [LICENSE-GPL](LICENSE-GPL) that of the GPL.
Samples and code examples are yours to copy, without conditions.
