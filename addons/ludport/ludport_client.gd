class_name LudportClient
extends Node
## Ludport multiplayer for Godot: joins rooms of one game and remembers this device's player.
##
## Add one to your game that stays when scenes change, for example in an autoload, and keep it:
## [codeblock]
## var client := LudportClient.new()
##
## func _ready() -> void:
##     client.public_key = "pk_..."
##     client.player_name = "Ada"
##     add_child(client)
##     var joined := await client.join({"room": "FRIENDS"})
##     if joined.ok:
##         joined.room.set_mine({"x": 10, "y": 20})
##     else:
##         print(joined.error.player_message)
## [/codeblock]
## Documentation: https://docs.ludport.com/sdk/godot/

const VERSION := "0.3.0"
const DEFAULT_BASE_URL := "https://api.ludport.com"

const Store := preload("ludport_store.gd")

## The player is in line for a full game: their place, 1 is next. See wait_in_line in [method join].
signal waiting_in_line(place: int)
## Ludport no longer accepted the saved player, so this device joined as a new one. The old one is kept next to it.
signal player_replaced(previous_id: String, current_id: String)

## Your game's public key. It is not a secret and ships inside the game. Never put the game's secret key in a game.
@export var public_key := ""
## The name other players see.
@export var player_name := ""
## The version of your game's own messages, 1 to 65535; 0 for none. Raise it when a new version of the game sends
## something an old one can't read: players with different numbers never share a room.
@export var format := 0
## Preferred region for new rooms, such as "eu". Usually leave it empty: the closest one is used.
@export var region := ""
## Marks this device's players as test players, left out of the game's numbers. For automated tests only.
@export var test := false
## Only for a Ludport server of your own to test with.
@export var base_url := DEFAULT_BASE_URL
## When Ludport no longer accepts the saved player: true joins as a new one, false makes [method join] answer
## PLAYER_AUTH_FAILED. A game that keeps saved data never gets a new player this way.
@export var replace_player := true

## This device's player id; "" before the first join.
var player_id: String:
	get:
		return _player.get("id", "")
## Global leaderboards. No room needed.
var leaderboards := LudportLeaderboards.new(self)
## Saved data: progress that lasts, and the game's own settings. No room needed.
var saved_data := LudportSavedData.new(self)
## Moving this player to another device with a code, for games with saved data.
var identity := LudportIdentity.new(self)

const JOIN_TIMEOUT := 20.0
## In line the answer waits for news, at most 20 seconds, so it may take longer than others.
const LINE_TIMEOUT := 35.0
## A player in line keeps trying this long when Ludport can't be reached. Their place is kept for 30 seconds.
const LINE_RETRY_FOR := 60.0
## Answers that pass by themselves: the player keeps their place and asks again.
const TRY_AGAIN_IN_LINE: Array[String] = ["NODE_UNAVAILABLE", "SERVER_AT_CAPACITY", "SERVER_MAINTENANCE", "RATE_LIMITED", "NETWORK_UNAVAILABLE"]
const JOIN_OPTIONS: Array[String] = ["room", "update_hz", "send_times", "if_full", "wait_in_line"]

var _rooms: Array[LudportRoom] = []
var _calls: Array[Call] = []
var _player := {}
var _store: Store
var _store_ready := false
var _claiming := false
## The saved player can't be read: no new player is made for this device.
var _store_problem := ""
## Ludport made this player, but the device couldn't save it yet.
var _unsaved := false
## A call that may make this device's player is running; others wait for it, so there is never more than one.
var _making_player := false
## Changes when leave_line() is called.
var _line := 0
var _polled_at := 0

signal _ready_for_player


## One request on its way.
class Call extends RefCounted:
	signal done
	var answer := {}
	var left: float
	var http: HTTPRequest

	func finish(with: Dictionary) -> void:
		if answer.is_empty():
			answer = with
			done.emit()


func _init() -> void:
	# The connection has to go on while the game is paused.
	process_mode = Node.PROCESS_MODE_ALWAYS


## Joins a room and answers once you are in it: check ok, then use room, or show error.player_message.
##
## Options, all optional:
## [br]- room: a room code to join or create (letters, digits, - and _). Without it the player gets into any open room.
## [br]- update_hz: how many times a second set_mine() may send, 1 to 60 (default 10). 0 sends every change at once.
## [br]- send_times: true adds the room's time to your updates (about 10 bytes each), so others can draw you where you are
## now with room.smoothed(player, {"now": true}). For racing; 15 to 20 updates a second are then enough.
## [br]- if_full: "another" joins another room when that one is full, instead of answering ROOM_FULL.
## [br]- wait_in_line: true waits when the game is full; only for games with the setting waitingLine. Show the place from
## [signal waiting_in_line], with a button that calls [method leave_line].
func join(options := {}) -> LudportResult:
	for key: Variant in options:
		if not key in JOIN_OPTIONS:
			return _invalid("join() doesn't know \"%s\"." % str(key), "Use %s." % ", ".join(JOIN_OPTIONS))
	var hz: float = options.get("update_hz", 10.0)
	if hz != 0.0 and (hz < 1.0 or hz > 60.0):
		return _invalid("update_hz must be 0, or between 1 and 60.", "Use 10 for most games, 20 to 30 for fast ones.")
	if not options.get("if_full", "") in ["", "another"]:
		return _invalid("if_full can only be \"another\".", "Leave it out to get ROOM_FULL.")
	var wrong := _not_usable()
	if wrong:
		return wrong
	var waits := 0
	while true:
		var room := LudportRoom.new()
		room._interval = 1.0 / hz if hz > 0.0 else 0.0
		room._send_times = options.get("send_times", false)
		room.code = str(options.get("room", ""))
		room._ask_ticket = _give_ticket.bind(options)
		room._ask_wider = _find_wider
		_rooms.append(room)
		room.closed.connect(_forget.bind(room), CONNECT_ONE_SHOT)
		room._start()
		if room.connection == LudportRoom.Connection.CONNECTING:
			await room._settled
		if room.my_id != "":
			return LudportResult.good(room)
		var error := room._first_error if room._first_error else _stopped()
		# A kept world that can't open this moment: nothing is lost and it opens again shortly.
		if error.code != "WORLD_UNAVAILABLE" or waits == 3 or not is_inside_tree():
			return LudportResult.bad(error)
		waits += 1
		await _sleep(waits)
	return null


## Stops waiting in line for a full game; [method join] then answers TURN_MISSED.
func leave_line() -> void:
	_line += 1


## The game's open rooms, for a lobby screen. value is {"rooms": [{"code", "players", "maxPlayers", "region": {"id",
## "name"}}], "full", "maxPlayers", "maxRooms"}. Rooms with a free seat come first; a room somebody opened with a code is
## private and not in it. Ask at most every 5 seconds.
func rooms() -> LudportResult:
	var wrong := _not_usable()
	if wrong:
		return wrong
	return _read(await _http("GET", "/v1/rooms?publicKey=" + public_key.uri_encode()))


## The room code in the address of the page, when the game runs in a browser and was opened with an invite link;
## otherwise "". Pass it to [method join].
static func room_from_link() -> String:
	if not OS.has_feature("web"):
		return ""
	var code: Variant = JavaScriptBridge.eval("new URLSearchParams(window.location.search).get('room') || ''", true)
	return code if code is String else ""


# --- The connection ---

func _process(_delta: float) -> void:
	# Real time: the engine's own delta runs slower or faster with Engine.time_scale.
	var now := Time.get_ticks_usec()
	var delta := (now - _polled_at) / 1000000.0
	_polled_at = now
	Store.answer_other_copies()
	for room: LudportRoom in _rooms.duplicate():
		room._poll(delta)
	for call: Call in _calls.duplicate():
		call.left -= minf(delta, 0.5)
		if call.left <= 0.0:
			call.finish({"status": 0, "why": "no answer in time"})


func _notification(what: int) -> void:
	match what:
		# Phones stop an app that isn't on the screen, and its connections with it.
		NOTIFICATION_APPLICATION_PAUSED:
			for room: LudportRoom in _rooms.duplicate():
				room._suspend()
		NOTIFICATION_APPLICATION_RESUMED:
			for room: LudportRoom in _rooms.duplicate():
				room._resume()
		NOTIFICATION_EXIT_TREE:
			for call: Call in _calls.duplicate():
				call.finish({"status": 0, "why": "the LudportClient left the scene tree"})
			for room: LudportRoom in _rooms.duplicate():
				room.leave()


func _forget(room: LudportRoom) -> void:
	_rooms.erase(room)


func _sleep(seconds: float) -> void:
	# Not slowed down or stopped by the game's own time.
	await get_tree().create_timer(seconds, true, false, true).timeout


static func _with_query(url: String, key: String, value: String) -> String:
	if value == "":
		return url
	return url + ("&" if "?" in url else "?") + key + "=" + value.uri_encode()


func _invalid(message: String, fix: String) -> LudportResult:
	return LudportResult.bad(LudportError.new("INVALID_REQUEST", message, fix))


func _stopped() -> LudportError:
	return LudportError.new("NODE_UNAVAILABLE", "Connection closed by caller.", "Join again.")


## Why this client can't call Ludport, or null.
func _not_usable() -> LudportResult:
	if not is_inside_tree():
		return _invalid("This LudportClient isn't in the scene tree, so it can't connect.", "Call add_child(client) first, on a node that stays when scenes change, such as an autoload.")
	if public_key == "":
		return _invalid("The LudportClient has no public key.", "Set public_key to the game's public key (pk_...).")
	var host := base_url.trim_prefix("http://").get_slice("/", 0).get_slice(":", 0)
	if not base_url.begins_with("https://") and not host in ["localhost", "127.0.0.1"]:
		return LudportResult.bad(LudportError.new("INSECURE_CONNECTION", "Player codes and credentials are only sent over an encrypted connection.", "Use Ludport's https:// address (the default in production). Plain http:// works only for a local test stack on localhost."))
	return null


## One request. Answers {"status", "headers", "body"}; status 0 when nothing came back, with the reason in "why".
func _http(method: String, path: String, body: Variant = null, headers: Array[String] = [], timeout := JOIN_TIMEOUT) -> Dictionary:
	if not is_inside_tree():
		return {"status": 0, "why": "the LudportClient left the scene tree"}
	var call := Call.new()
	call.left = timeout
	var http := HTTPRequest.new()
	# Browsers unpack answers themselves, and Godot would try to do it again.
	http.accept_gzip = false
	add_child(http)
	http.request_completed.connect(func(result: int, status: int, got: PackedStringArray, data: PackedByteArray) -> void:
		var json := JSON.new()
		var parsed: Variant = json.data if result == HTTPRequest.RESULT_SUCCESS and json.parse(data.get_string_from_utf8()) == OK else null
		call.finish({
			"status": status if result == HTTPRequest.RESULT_SUCCESS else 0,
			"why": "HTTPRequest result %d" % result, "headers": got, "body": parsed if parsed is Dictionary else {},
		}))
	var all := PackedStringArray(headers)
	if body != null:
		all.append("content-type: application/json")
	var methods := {"GET": HTTPClient.METHOD_GET, "POST": HTTPClient.METHOD_POST, "PUT": HTTPClient.METHOD_PUT, "DELETE": HTTPClient.METHOD_DELETE}
	_calls.append(call)
	var started := http.request(base_url.trim_suffix("/") + path, all, methods[method], "" if body == null else JSON.stringify(body, "", false, true))
	if started != OK:
		call.finish({"status": 0, "why": error_string(started)})
	if call.answer.is_empty():
		await call.done
	_calls.erase(call)
	http.queue_free()
	return call.answer


## What an answer says went wrong, or null.
func _error_in(answer: Dictionary) -> LudportError:
	if answer.status == 0:
		var fix := "Check the device's internet connection. A room that was already joined keeps trying by itself."
		if OS.has_feature("android"):
			fix += " On Android the export preset also needs the permission Internet."
		return LudportError.new("NETWORK_UNAVAILABLE", "The device couldn't reach Ludport over the network.", fix, {"cause": answer.get("why", "")})
	var e: Variant = answer.body.get("error")
	if e is Dictionary:
		var details: Variant = e.get("details")
		return LudportError.new(str(e.get("code", "UNKNOWN")), str(e.get("message", "")), str(e.get("fix", "")), details if details is Dictionary else {})
	if answer.status >= 400 or answer.body.is_empty():
		return LudportError.new("NODE_UNAVAILABLE", "Ludport did not answer (HTTP %d)." % answer.status, "Retry shortly.")
	return null


func _read(answer: Dictionary) -> LudportResult:
	var error := _error_in(answer)
	return LudportResult.bad(error) if error else LudportResult.good(answer.body)


# --- This device's player ---

func _store_error(code: String) -> LudportError:
	match code:
		"PLAYER_STORAGE_UNAVAILABLE":
			return LudportError.new(code, "This device's saved player could not be read right now (protected storage is unavailable).", "Try again in a moment; the device may be locked. The saved player is kept and no new player is created.")
		"PLAYER_STORAGE_UNREADABLE":
			return LudportError.new(code, "This device's saved player could not be read: the stored credentials are damaged.", "Don't delete the app's data or start over. Move the player to this device with a recovery code from another device, or restore the app's protected storage.")
		"PLAYER_CREDENTIALS_NOT_SAVED":
			return LudportError.new(code, "The player's credentials could not be saved on this device, so the change was not completed.", "Check that the device can store data (storage space, protected storage access) and try again; the same attempt resumes without using the code again.")
	return LudportError.new("PLAYER_STORAGE_BLOCKED", "This browser won't let the game keep its player (site storage is blocked, or every tab of this game already holds one), so progress can't be saved here.", "Allow site data for this game (or leave private browsing), or close another tab of this game, then reload. Progress saved before is kept; nothing new was saved.")


## Reads the saved player, once. A file that couldn't be read is tried again on the next call.
func _load_player() -> void:
	while _claiming:
		await _ready_for_player
	if not _store_ready:
		_claiming = true
		_store = Store.new()
		await _store.claim(get_tree(), public_key)
		_store_ready = true
		_claiming = false
		_store_problem = "PLAYER_STORAGE_UNAVAILABLE"
		_ready_for_player.emit()
	if _store_problem == "PLAYER_STORAGE_UNAVAILABLE" and _player.is_empty():
		var found := _store.read()
		match found[0]:
			Store.State.FOUND:
				_player = found[1]
				_store_problem = ""
			Store.State.MISSING:
				_store_problem = ""
			Store.State.UNREADABLE:
				_store_problem = "PLAYER_STORAGE_UNREADABLE"


func _keep_player(made: Dictionary) -> void:
	_player = {"id": made.id, "secret": made.secret}
	_unsaved = not _store.write(_player)


## Makes this device another player, after a code; false, with nothing changed, when it can't be saved here.
func _become(next: Dictionary) -> bool:
	if _store_problem == "PLAYER_STORAGE_UNREADABLE":
		_store.keep_damaged()
	if not _player.is_empty() and _player.id != next.id:
		_store.write(_player, ".replaced")
	if not _store.write(next):
		return false
	_player = {"id": next.id, "secret": next.secret}
	_unsaved = false
	_store_problem = ""
	return true


func _forget_player() -> void:
	_player = {}
	_unsaved = false
	_store.erase()


## Waits until no other call is making this device's player, then takes that turn if there is none yet. Returns true when
## the caller has it and must give it back with _made_player().
func _take_turn() -> bool:
	while _player.is_empty() and _making_player:
		await _ready_for_player
	if not _player.is_empty():
		return false
	_making_player = true
	return true


func _made_player() -> void:
	_making_player = false
	_ready_for_player.emit()


## This device's player for saved data and scores; makes one when there is none. value is {"id", "secret"}.
func _data_player() -> LudportResult:
	var wrong := _not_usable()
	if wrong:
		return wrong
	await _load_player()
	if not _store.lasts():
		return LudportResult.bad(_store_error("PLAYER_STORAGE_BLOCKED"))
	if _store_problem != "" and _player.is_empty():
		return LudportResult.bad(_store_error(_store_problem))
	if await _take_turn():
		var body := {"publicKey": public_key}
		if player_name != "":
			body.name = player_name
		if test:
			body.test = true
		var answer := await _http("POST", "/v1/players", body)
		var error := _error_in(answer)
		if error == null:
			_keep_player(answer.body.player)
		_made_player()
		if error:
			return LudportResult.bad(error)
	if _unsaved:
		_unsaved = not _store.write(_player)
		if _unsaved:
			return LudportResult.bad(_store_error("PLAYER_CREDENTIALS_NOT_SAVED"))
	return LudportResult.good(_player.duplicate())


## This device's player if it has one; {} otherwise. Never makes one.
func _known_player() -> Dictionary:
	if _not_usable():
		return {}
	await _load_player()
	return _player.duplicate()


# --- Joining ---

## A room asks for a ticket, at the first join and at every reconnect.
func _give_ticket(room: LudportRoom, attempt: int, options: Dictionary) -> void:
	room._ticket(attempt, await _get_ticket(room, attempt, options))


func _get_ticket(room: LudportRoom, attempt: int, options: Dictionary) -> LudportResult:
	await _load_player()
	if _store_problem != "" and _player.is_empty():
		return LudportResult.bad(_store_error(_store_problem))
	var makes_player := await _take_turn()
	var asked_as := _player
	var answer := await _ask_to_join(room, attempt, options, asked_as)
	# The saved player isn't accepted any more. Only this exact answer counts: a network or server error never replaces
	# the player. Join once as a new one and keep the old one, unless the game or the server says not to.
	var refused: Variant = answer.body.get("error") if answer.has("body") else null
	var previous := {}
	if refused is Dictionary and refused.get("code") == "PLAYER_AUTH_FAILED" and not asked_as.is_empty() \
			and _player == asked_as and replace_player and refused.get("newPlayerAllowed") != false:
		previous = _player
		answer = await _ask_to_join(room, attempt, options, {})
	var error := _error_in(answer)
	if error == null and not (answer.body.get("token") is String and answer.body.get("wsUrl") is String):
		error = _stopped() if room._attempt != attempt else LudportError.new("NODE_UNAVAILABLE", "Could not join.", "Retry shortly.")
	# Not when a code made this device another player in the meantime.
	if error == null and answer.body.get("player") is Dictionary and _player == asked_as:
		if not previous.is_empty():
			_store.write(previous, ".replaced")
		_keep_player(answer.body.player)
		if _unsaved:
			push_warning("Ludport: this device couldn't save its player; it is kept in memory for now.")
	if makes_player:
		_made_player()
	if error:
		return LudportResult.bad(error)
	if not previous.is_empty() and previous.id != _player.id:
		player_replaced.emit(previous.id, _player.id)
	return LudportResult.good(answer.body)


## A player who is alone in a room asks for one farther away with somebody in it.
func _find_wider(room: LudportRoom, attempt: int) -> void:
	var body := {"publicKey": public_key, "player": _player, "room": room.code}
	if format > 0:
		body.format = format
	var answer := await _http("POST", "/v1/join/wider", body)
	room._wider(attempt, answer.body if answer.status == 200 else {})


func _ask_to_join(room: LudportRoom, attempt: int, options: Dictionary, as_player: Dictionary) -> Dictionary:
	var body := {"publicKey": public_key}
	if not as_player.is_empty():
		body.player = as_player
	if player_name != "":
		body.name = player_name
	if room.code != "":
		body.room = room.code
		# Only the first join may end in another room: a reconnect goes back to the room the player was in.
		if room.my_id == "" and options.get("if_full", "") != "":
			body.ifFull = options.if_full
		elif room._moving:
			body.ifFull = "another"
	if format > 0:
		body.format = format
	if region != "":
		body.region = region
	if test:
		body.test = true
	if not options.get("wait_in_line", false):
		return await _http("POST", "/v1/join", body)
	return await _wait_in_line(room, attempt, body)


## Asks until the player is in: each answer brings their place in line, or the seat when it is their turn.
func _wait_in_line(room: LudportRoom, attempt: int, body: Dictionary) -> Dictionary:
	var line := _line
	var ticket := ""
	var place := 0
	body.wait = true
	var answer := await _http("POST", "/v1/join", body)
	while answer.get("body", {}).get("waiting") is Dictionary:
		var waiting: Dictionary = answer.body.waiting
		ticket = waiting.ticket
		if int(waiting.place) != place:
			place = int(waiting.place)
			waiting_in_line.emit(place)
		body.wait = ticket
		body.place = place
		var since := Time.get_ticks_msec()
		var pause := 0.5
		while true:
			if line != _line or room._attempt != attempt or not is_inside_tree():
				break
			answer = await _http("POST", "/v1/join", body, [], LINE_TIMEOUT)
			var error := _error_in(answer)
			if error == null or not error.code in TRY_AGAIN_IN_LINE or Time.get_ticks_msec() - since > LINE_RETRY_FOR * 1000.0:
				break
			if is_inside_tree():
				await _sleep(pause * randf_range(0.5, 1.0))
			pause = minf(pause * 2.0, 5.0)
		if line != _line or room._attempt != attempt or not is_inside_tree():
			# Given up: the place goes to the others now instead of when it runs out.
			if is_inside_tree():
				_http("POST", "/v1/join/leave", {"ticket": ticket})
			return {"status": 409, "body": {"error": {
				"code": "TURN_MISSED", "message": "The player left the line.",
				"fix": "Call join() again to wait in line from the back.",
			}}}
	return answer
