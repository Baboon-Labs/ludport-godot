class_name LudportRoom
extends RefCounted
## A room this device has joined, from [method LudportClient.join]. The connection is kept by its client: it comes back
## by itself after a dropout, and nothing here waits for the network.
## [codeblock]
## room.message_received.connect(func(from, type, data): print(type, data))
## room.set_mine({"x": snappedf(position.x, 0.1), "y": snappedf(position.y, 0.1)})
## for player in room.others:
##     var state := room.smoothed(player)
## [/codeblock]

const Wire := preload("ludport_wire.gd")
const Track := preload("ludport_track.gd")
const Ahead := preload("ludport_ahead.gd")
const Clock := preload("ludport_clock.gd")
const Budget := preload("ludport_budget.gd")

## Anything changed: players, their state, shared state or the host.
signal state_changed
## Someone joined.
signal player_joined(player: LudportPlayer)
## Someone left.
signal player_left(player: LudportPlayer)
## A one-off event from another player ([method send]); from is their id.
signal message_received(from: String, type: String, data: Variant)
## The room has a new host ("" while nobody can be one).
signal host_changed(player_id: String)
## A player's connection dropped and their seat is held: player_back or player_left follows.
signal player_away(player: LudportPlayer)
signal player_back(player: LudportPlayer)
## Something went wrong. The room stays open unless [signal closed] follows.
signal error_received(error: LudportError)
## The connection is lost and the room is joining again; attempt counts from 1. Show "Reconnecting…".
signal reconnecting(attempt: int)
## Connected again; [member missed] says what this player missed.
signal reconnected
## The player was alone for the game's widenAfterSeconds and is now in another room with somebody in it, maybe in a region
## farther away. code, region, players and shared are the new room's; the player's own state came along.
signal moved
## The room is over: [method leave], or an error that joining again can't fix.
signal closed
## The first join is over, well or not. Internal.
signal _settled

enum Connection {
	CONNECTING,
	CONNECTED,
	## Lost the connection and joining again.
	RECONNECTING,
	## Closed while the app is in the background on a phone; joins again when it comes back.
	SUSPENDED,
	CLOSED,
}

## How long the room server may take to answer.
const HELLO_TIMEOUT := 15.0
## After this long without a message the server is asked for a sign of life, and after SILENT more the room reconnects:
## a network that goes away without a word (Wi-Fi out of range) isn't reported by the system for minutes.
const QUIET := 10.0
const SILENT := 10.0
## How long a connection must stay up before the wait between attempts starts again from the first step.
const STABLE := 10.0
## When asking for a room farther away got no answer, how long until the next try.
const WIDER_RETRY := 30.0
## With send_times: values that stay the same this many milliseconds mean the player stands still.
const REST_AFTER := 60.0
## The server took a message but refused what it said: everything has to be sent again.
const REFUSED: Array[String] = [
	"RATE_LIMITED", "DATA_RATE_LIMITED", "STATE_TOO_LARGE", "MESSAGE_TOO_LARGE", "FRAME_TOO_LARGE",
]

## Your player id.
var my_id := ""
## The room code. Friends join the same room with it: client.join({"room": code}).
var code := ""
## Player id of the host: the player who has been here longest. "" while nobody can be one.
var host := ""
## State shared by the whole room (round, timer, seed). Change it with [method set_shared].
var shared: Dictionary = {}
## The room's limits, from the server: maxPlayers, maxMessagesPerSecond and so on.
var limits: Dictionary = {}
## The big world players build together, in games with the setting map; null in others. See [LudportMap].
var map: LudportMap
## Where the room runs: {"id": "eu", "name": "Europe"}.
var region: Dictionary = {}
var connection := Connection.CONNECTING
## What this player missed in the last dropout, to read when [signal reconnected] comes:
## [br]- seat_kept: they kept their seat, so nobody saw them leave. False when the others got player_left and
## player_joined: the game holds no seats (its setting holdSeatSeconds), or they were gone for longer.
## [br]- away_ms: how long the others saw them away; 0 when the server hadn't noticed the dropout yet.
## [br]- missed_events: how many events ([method send]) went by while they were away. Events are never sent again. players
## and shared are up to date, so keep anything a returning player must know there.
var missed := {"seat_kept": false, "away_ms": 0, "missed_events": 0}

## Everyone in the room, including you, in the order they joined.
var players: Array[LudportPlayer]:
	get:
		var list: Array[LudportPlayer] = []
		list.assign(_players.values())
		return list
## Everyone except you.
var others: Array[LudportPlayer]:
	get:
		return players.filter(func(p: LudportPlayer) -> bool: return p.id != my_id)
## Your own player; null before the room is joined.
var me: LudportPlayer:
	get:
		return _players.get(my_id)
## True when you are the host.
var is_host: bool:
	get:
		return my_id != "" and host == my_id
## Seats in this room.
var max_players: int:
	get:
		return int(limits.get("maxPlayers", 0))
## True when every seat is taken.
var is_full: bool:
	get:
		return max_players > 0 and _players.size() >= max_players
## A link that opens this room, for a game that runs in the browser: its play.ludport.com link with ?room= and the code.
## Read the code back with [method LudportClient.room_from_link]. "" elsewhere.
var invite_link: String:
	get:
		return LudportClient._with_query(_share_url, "room", code) if _share_url != "" and code != "" else ""
## The room's time: milliseconds since the room opened, the same on every device within a few hundredths of a second. For
## lap times and anything that happens everywhere at once. 0 until it is measured, a moment after the first use.
var time: float:
	get:
		_room_clock.want()
		return _room_clock.at(_now_ms())
## How long a message takes to the game server and back, in milliseconds: the middle one of the last few measurements. 0
## until it is measured, a moment after the first use. Others don't see it; to show everyone's, let each player share
## their own now and then: set_mine({"ping": room.ping}).
var ping: int:
	get:
		return _room_clock.ping()
## Milliseconds until the start that [method start_in] set: count down while it is above 0, race once it is not (it goes on
## below 0, so -5000 is five seconds into the race). INF when no start is set.
var until_start: float:
	get:
		return _room_clock.until_start(_now_ms())

## Asks the client for a ticket: called with this room.
var _ask_ticket: Callable
## Asks the client for a room farther away.
var _ask_wider: Callable
var _interval := 0.0
var _players := {}
var _tracks := {}
## The same for players who send times, for smoothed() with "now".
var _aheads := {}
var _room_clock := Clock.new()
var _send_times := false
## With send_times: when your newest values were set, and when the ones that went out last were (_now_ms()).
var _mine_set_at := 0.0
var _stamped_at := 0.0
## The others know that you stand still: your newest values went out twice, with two times.
var _at_rest := true
## start_in() before the room's time is known: how long, and when it was asked.
var _start_wait := -1.0
var _start_asked := 0.0
## Player ids by the number that stands for them in this connection's messages.
var _numbers := {}
var _share_url := ""

var _socket: WebSocketPeer
var _token := ""
var _hello_sent := false
var _welcomed := false
## The current connection attempt: an answer to an older one is ignored.
var _attempt := 0
var _attempts := 0
var _first_error: LudportError
## Counts only the time the game was running: a phone that slept or a level that loaded for 20 seconds is no timeout.
var _clock := 0.0
var _hello_at := 0.0
var _heard_at := 0.0
var _pinged_at := -1.0
var _welcome_at := 0.0
var _retry_at := -1.0
var _retry_now := false
## How long to be alone before looking for a room farther away; 0 for never.
var _widen_after := 0.0
## When to look; INF while an answer is on its way, -1 when there is nothing to look for.
var _look_at := -1.0
## On the way to a room farther away.
var _moving := false

var _staged := {}
var _last_sent := {}
## Keys the server may not have as we last sent them.
var _uncertain := {}
var _uncertain_deletions := false
var _last_mine_at := -INF
var _restore := {}
var _outbox: Array[PackedByteArray] = []
var _budget := Budget.new({}, 16384, 0.0)
var _counts := {
	"sent_messages": 0, "sent_bytes": 0, "events_to_everyone": 0, "events_to_everyone_bytes": 0,
	"received_messages": 0, "received_bytes": 0, "reconnects": 0,
}


## One player by id, or null when they aren't in the room.
func player(id: String) -> LudportPlayer:
	return _players.get(id)


## Merges a patch into your own state; null removes a key. Only what changed is sent, at most update_hz times a second
## (see [method LudportClient.join]), so you can call it every physics frame. Values are numbers, text, true and false,
## lists, dictionaries and PackedByteArray. Round numbers: snappedf(position.x, 0.1) takes a third of the space.
## What you change while the room is reconnecting goes out when it is back.
func set_mine(patch: Dictionary) -> void:
	var clean := _clean("set_mine", patch)
	if clean.is_empty():
		return
	_mine_set_at = _now_ms()
	if me:
		_merge(me.state, clean)
	for key: String in clean:
		var value: Variant = clean[key]
		var known := _last_sent.has(key)
		var send_it: bool
		if value == null:
			send_it = known or _uncertain_deletions
		else:
			send_it = not known or _uncertain.has(key) or not Wire.same(_last_sent[key], value)
		if send_it:
			_staged[key] = value
		else:
			_staged.erase(key)
	if _staged.is_empty() and _mine_set_at - _stamped_at >= maxf(REST_AFTER, 1500.0 * _interval):
		_send_rest()
	_flush_when_due()


## Merges a patch into the state shared by the whole room; null removes a key. Who may do this is the game's setting
## sharedWrite: everyone, or only the host. At most 128 KB in all. Not sent while the room is reconnecting.
func set_shared(patch: Dictionary) -> void:
	var clean := _clean("set_shared", patch)
	if clean.is_empty():
		return
	_flush()
	_merge(shared, clean)
	_send_patch(true, clean)


## Sends a one-off event to everyone else, or to one player by id ("host" for the host). Use it for shots, hits and chat, not for positions.
## Not sent while the room is reconnecting.
func send(type: String, data: Variant = null, to := "") -> void:
	var what := "send(\"%s\")" % type
	var clean := Wire.plain(data)
	if clean[0] != "":
		_report_value(what, clean[0])
		return
	_flush()
	var number := -1
	if to == "host" and host != "":
		# By name: "host" itself is understood only by games with plaintextFullPlayers.
		to = host
	if to != "":
		var found: Variant = _numbers.find_key(to)
		number = found if found != null else -1
	var frame: PackedByteArray
	if to != "" and number < 0:
		frame = Wire.request({"t": "send", "to": to, "type": type, "data": clean[1]})
	else:
		frame = Wire.event(type, clean[1], number)
	if _put(what, frame) and to == "" and _players.size() > 2:
		_counts.events_to_everyone += 1
		_counts.events_to_everyone_bytes += frame.size() * (_players.size() - 1)


## Another player's state for drawing this frame: its numbers move smoothly between updates instead of jumping. Call it
## every frame. Options: extrapolate_ms (50 suits racing and shooters), angles (keys in radians that turn the short way
## round), snap (a jump bigger than this is a teleport), delay_ms (default: learned from the connection).
## [br]now: true draws the player where they are now instead of a little in the past, for cars, ships and other things with
## momentum whose game joins with send_times. Others are drawn as without it. Someone who stops at once, like a player on
## foot or a car that hits a wall, overshoots for a moment: leave it off for players on foot.
func smoothed(who: LudportPlayer, options := {}) -> Dictionary:
	if who == null:
		return {}
	if options.get("now", false) and _aheads.has(who.id):
		_room_clock.want()
		if _room_clock.known:
			return _aheads[who.id].read(who.state, _room_clock.at(_now_ms()), options)
	var track: Track = _tracks.get(who.id)
	return track.read(who.state, _now_ms(), options) if track else who.state.duplicate()


## Everyone in the room starts at the same moment, this many milliseconds from now (10 minutes at most); show it with
## [member until_start]. One player calls it, normally the host. Players who join later see it too.
func start_in(ms: float) -> void:
	_room_clock.want()
	_start_wait = clampf(ms, 0.0, Clock.LONGEST_START)
	_start_asked = _now_ms()
	_set_start_when_known()


## Takes the start away again: [member until_start] is INF.
func cancel_start() -> void:
	_start_wait = -1.0
	set_shared({Clock.START_KEY: null})
	_room_clock.shared_changed({Clock.START_KEY: null}, _now_ms())


## Leaves the room for good.
func leave() -> void:
	if connection == Connection.CLOSED:
		return
	_staged = {}
	_outbox = []
	if _welcomed:
		_transmit(Wire.request({"t": "leave"}))
	_close()


## Counts of what this room sent and received. Take one before and one after a while and pass both to
## [method traffic_window].
func traffic() -> Dictionary:
	var counts := _counts.duplicate()
	counts.at_ms = Time.get_ticks_msec()
	return counts


## Rates between two [method traffic] readings, in the form Ludport's run_multiplayer_test (mode efficiency) takes.
static func traffic_window(before: Dictionary, after: Dictionary) -> Dictionary:
	var ms := maxi(1, after.at_ms - before.at_ms)
	var rate := func(key: String) -> float: return snappedf((after[key] - before[key]) * 1000.0 / ms, 0.01)
	return {
		"windowMs": ms,
		"messagesOutPerSec": rate.call("sent_messages"),
		"bytesOutPerSec": rate.call("sent_bytes"),
		"repeatedUnchangedCount": 0, # set_mine() never sends what didn't change
		"eventsToEveryonePerSec": rate.call("events_to_everyone"),
		"eventsToEveryoneBytesPerSec": rate.call("events_to_everyone_bytes"),
		"messagesInPerSec": rate.call("received_messages"),
		"bytesInPerSec": rate.call("received_bytes"),
		"reconnects": after.reconnects - before.reconnects,
	}


# --- Everything below is called by the client. ---

func _start() -> void:
	if _send_times:
		_room_clock.want()
	connection = Connection.CONNECTING
	_connect_again()


## Called once a frame.
func _poll(delta: float) -> void:
	_clock += minf(delta, 0.5)
	if _retry_at >= 0.0 and _clock >= _retry_at:
		_retry_at = -1.0
		_connect_again()
	if _socket == null:
		return
	var socket := _socket
	socket.poll()
	var ready := socket.get_ready_state()
	if ready == WebSocketPeer.STATE_OPEN and not _hello_sent:
		_hello_sent = true
		socket.put_packet(Wire.request({"t": "hello", "v": Wire.PROTOCOL_VERSION, "token": _token}))
	# The server's reason for closing comes right before the close, so read first. A signal may have ended this connection.
	while _socket == socket and socket.get_available_packet_count() > 0:
		_receive(socket.get_packet())
	if _socket != socket:
		return
	if ready == WebSocketPeer.STATE_CLOSED:
		_lost(LudportError.new("NODE_UNAVAILABLE", "The connection to the room server closed (%d)." % socket.get_close_code(), "Retry shortly."))
		return
	if not _welcomed:
		if _clock - _hello_at > HELLO_TIMEOUT:
			_lost(LudportError.new("HELLO_TIMEOUT", "No answer from the room server within %d seconds." % HELLO_TIMEOUT, "Retry shortly."))
		return
	_room_clock.poll(_now_ms(), _ping_clock)
	_set_start_when_known()
	if _attempts > 0 and _clock - _welcome_at > STABLE:
		_attempts = 0
	if _pinged_at >= 0.0:
		if _clock - _pinged_at > SILENT:
			_lost(LudportError.new("NODE_UNAVAILABLE", "The room server went silent.", "Retry shortly."))
			return
	elif _clock - _heard_at > QUIET:
		_pinged_at = _clock
		var ping := Wire.request({"t": "ping", "n": 0})
		_budget.spend(ping.size(), _clock)
		socket.put_packet(ping)
	_drain()
	_flush_when_due()
	_send_map()
	# For a game that calls set_mine() only when something changed.
	if not _at_rest and _now_ms() - _stamped_at >= maxf(2.0 * REST_AFTER, 2500.0 * _interval):
		_send_rest()
	if _look_at >= 0.0 and _clock >= _look_at:
		_look_at = INF
		_ask_wider.call(self, _attempt)


## The client's answer to _ask_ticket.
func _ticket(attempt: int, answer: LudportResult) -> void:
	if attempt != _attempt or connection == Connection.CLOSED or connection == Connection.SUSPENDED:
		return
	if not answer.ok:
		_lost(answer.error)
		return
	var ticket: Dictionary = answer.value
	if ticket.get("region") is Dictionary:
		region = ticket.region
	if ticket.get("shareUrl") is String:
		_share_url = ticket.shareUrl
	# Only the first join says so: later ones name the room.
	if ticket.has("widenAfterSeconds"):
		_widen_after = ticket.widenAfterSeconds
	_token = ticket.token
	_hello_sent = false
	_hello_at = _clock
	_numbers = {}
	_socket = WebSocketPeer.new()
	# A welcome is at most 64 KB, plus what follows it before the next frame.
	_socket.inbound_buffer_size = 1 << 20
	_socket.outbound_buffer_size = 1 << 18
	_socket.max_queued_packets = 4096
	var url := LudportClient._with_query(ticket.wsUrl, "r", str(ticket.get("room", "")))
	if _socket.connect_to_url(url) != OK:
		_socket = null
		_lost(LudportError.new("NODE_UNAVAILABLE", "Could not open a connection to the room server.", "Retry shortly."))


func _suspend() -> void:
	if connection == Connection.CLOSED or connection == Connection.SUSPENDED or my_id == "":
		return
	_flush()
	_remember_state()
	_end_attempt()
	_retry_at = -1.0
	connection = Connection.SUSPENDED
	state_changed.emit()


func _resume() -> void:
	if connection != Connection.SUSPENDED:
		return
	connection = Connection.RECONNECTING
	_retry_at = _clock
	state_changed.emit()


func _connect_again() -> void:
	_end_attempt()
	_ask_ticket.call(self, _attempt)


## Ends the current connection. Whatever still belongs to it is ignored from now on.
func _end_attempt() -> void:
	_attempt += 1
	_welcomed = false
	_look_at = -1.0
	_room_clock.lost()
	_pinged_at = -1.0
	_outbox = []
	if _socket:
		var socket := _socket
		_socket = null
		if socket.get_ready_state() != WebSocketPeer.STATE_CLOSED:
			socket.close()
			socket.poll()


func _close() -> void:
	_end_attempt()
	_retry_at = -1.0
	connection = Connection.CLOSED
	if my_id == "":
		_settled.emit()
	closed.emit()


func _remember_state() -> void:
	if _restore.is_empty():
		_restore = {"mine": me.state.duplicate(true) if me else {}, "shared": shared.duplicate(true)}


## This connection is over, or the next one couldn't be made.
func _lost(error: LudportError) -> void:
	_end_attempt()
	if my_id == "":
		# The first join: the client decides what to do.
		_first_error = error
		connection = Connection.CLOSED
		_settled.emit()
		closed.emit()
		return
	if not error.is_retryable:
		error_received.emit(error)
		_close()
		return
	_remember_state()
	_attempts += 1
	_counts.reconnects += 1
	# 0.5 s doubling up to 10 s, each wait between half and all of its step, so players dropped together spread out.
	var step := minf(10.0, 0.25 * pow(2.0, mini(_attempts, 6)))
	_retry_at = _clock + (0.0 if _retry_now else step * randf_range(0.5, 1.0))
	_retry_now = false
	connection = Connection.RECONNECTING
	reconnecting.emit(_attempts)
	state_changed.emit()


## Starts or stops the wait for company, after every change to who is in the room.
func _watch_alone() -> void:
	if _widen_after <= 0.0 or _players.size() != 1:
		_look_at = -1.0
	elif _look_at < 0.0:
		_look_at = _clock + _widen_after


## The client's answer to _ask_wider: {"room", "askAgainSeconds"}, or {} when Ludport couldn't be asked.
func _wider(attempt: int, answer: Dictionary) -> void:
	# Somebody came meanwhile, or this connection is over.
	if attempt != _attempt or _look_at != INF:
		return
	if answer.get("room") is String:
		_move_to(answer.room)
	elif answer.is_empty():
		_look_at = _clock + WIDER_RETRY
	elif answer.get("askAgainSeconds") != null:
		_look_at = _clock + float(answer.askAgainSeconds)
	else:
		_widen_after = 0.0
		_look_at = -1.0


## Leaves this room, where nobody else is, for one with somebody in it.
func _move_to(room: String) -> void:
	_staged = {} # everything goes out again in the new room
	_transmit(Wire.request({"t": "leave"}))
	code = room
	_moving = true
	_room_clock.forget()
	connection = Connection.CONNECTING
	_connect_again()
	state_changed.emit()


func _now_ms() -> float:
	return Time.get_ticks_usec() / 1000.0


# --- Sending ---

func _clean(what: String, patch: Dictionary) -> Dictionary:
	var out := {}
	for key: Variant in patch:
		var r := Wire.plain({key: patch[key]})
		if r[0] != "":
			_report_value("%s key \"%s\"" % [what, str(key)], r[0])
		else:
			out.merge(r[1])
	return out


static func _merge(target: Dictionary, patch: Dictionary) -> void:
	for key: String in patch:
		if patch[key] == null:
			target.erase(key)
		else:
			target[key] = patch[key]


func _frame_limit() -> int:
	var n := int(limits.get("maxFrameBytes", 0))
	return n if n > 0 else 16384


## Sends your changed state now if its time has come. The first change after a quiet spell goes out at once.
func _flush_when_due() -> void:
	if _staged.is_empty() or not _welcomed or not _outbox.is_empty():
		return
	# A little early is fine: waiting for one more frame would make 10 updates a second 8 or 9.
	if _clock - _last_mine_at < _interval - 0.004 or not _budget.fits(256, _clock):
		return
	_flush()


func _flush() -> void:
	if _staged.is_empty() or not _welcomed:
		return
	var patch := _staged
	_staged = {}
	_send_mine(patch)


func _send_mine(patch: Dictionary) -> void:
	var stamped := patch
	if _send_times and _room_clock.ready:
		stamped = patch.duplicate()
		stamped[Ahead.TIME_KEY] = roundf(_room_clock.at(_mine_set_at))
	var sent := _send_patch(false, stamped)
	if sent.is_empty():
		return
	if sent.erase(Ahead.TIME_KEY):
		_stamped_at = _mine_set_at
		_at_rest = false
	_last_mine_at = _clock
	for key: String in sent:
		_uncertain.erase(key)
	_merge(_last_sent, sent.duplicate(true))


## Your values didn't change for a moment: says so once, or the others would carry your last movement on.
func _send_rest() -> void:
	if _at_rest or not _staged.is_empty() or not _room_clock.ready:
		return
	_at_rest = true
	_send_patch(false, {Ahead.TIME_KEY: roundf(_room_clock.at(_now_ms()))})


func _ping_clock(n: int) -> bool:
	var ping := Wire.request({"t": "ping", "n": n})
	if not _budget.fits(ping.size(), _clock):
		return false
	_budget.spend(ping.size(), _clock)
	return _socket.put_packet(ping) == OK


func _set_start_when_known() -> void:
	if _start_wait < 0.0 or not _room_clock.known or not _welcomed:
		return
	var at := roundf(_room_clock.at(_now_ms()) + _start_asked + _start_wait - _now_ms())
	var start := {Clock.START_KEY: {"at": at, "in": roundf(_start_wait)}}
	_start_wait = -1.0
	set_shared(start)
	_room_clock.shared_changed(start, _now_ms())


## Sends a patch in as few messages as fit the server's limit, and returns the part that was sent.
func _send_patch(is_shared: bool, patch: Dictionary) -> Dictionary:
	var sent := {}
	if not _welcomed:
		return sent
	var what := "set_shared" if is_shared else "set_mine"
	var limit := _frame_limit()
	const BASE := 4 # what kind of message, and how many keys
	var chunk := {}
	var size := BASE
	for key: String in patch:
		var cost := Wire.pair_size(key, patch[key])
		if cost < 0 or BASE + cost > limit:
			_report_size("%s key \"%s\"" % [what, key])
			continue
		if not chunk.is_empty() and size + cost > limit:
			if _put(what, Wire.patch(is_shared, chunk)):
				sent.merge(chunk)
			chunk = {}
			size = BASE
		chunk[key] = patch[key]
		size += cost
	if not chunk.is_empty() and _put(what, Wire.patch(is_shared, chunk)):
		sent.merge(chunk)
	return sent


## Sends one message, or queues it behind others that wait for the server's limits.
func _put(what: String, frame: PackedByteArray) -> bool:
	if not _welcomed:
		return false
	if frame.is_empty() or frame.size() > _frame_limit():
		_report_size(what)
		return false
	if _outbox.is_empty() and _budget.fits(frame.size(), _clock):
		_transmit(frame)
		return true
	var per_second := int(limits.get("maxMessagesPerSecond", 30))
	if _outbox.size() >= maxi(64, 4 * per_second):
		error_received.emit(LudportError.new(
			"RATE_LIMITED",
			"%s was not sent: the game sends more than the server takes (%d messages a second) and a few seconds' worth are already waiting." % [what, per_second],
			"Send positions with set_mine(), which sends only the newest, and keep send() for one-off actions such as shots or pickups."
		))
		return false
	_outbox.append(frame)
	return true


func _drain() -> void:
	while not _outbox.is_empty() and _welcomed and _budget.fits(_outbox[0].size(), _clock):
		_transmit(_outbox.pop_front())


func _send_map() -> void:
	while map and _welcomed and _outbox.is_empty():
		var size := map._next_size(_clock, _frame_limit())
		if size == 0 or not _budget.fits(size, _clock):
			return
		_transmit(map._take(_clock, _frame_limit()))


func _transmit(frame: PackedByteArray) -> void:
	_budget.spend(frame.size(), _clock)
	_counts.sent_messages += 1
	_counts.sent_bytes += frame.size()
	_socket.put_packet(frame)


func _report_value(what: String, problem: String) -> void:
	error_received.emit(LudportError.new(
		"BAD_MESSAGE",
		"%s was not sent: it %s." % [what, problem],
		"Send numbers, text, true or false, lists, dictionaries with text keys, or a PackedByteArray. For a Vector2 send x and y."
	))


func _report_size(what: String) -> void:
	error_received.emit(LudportError.new(
		"FRAME_TOO_LARGE",
		"%s was not sent: on its own it is larger than one message may be (%d bytes)." % [what, _frame_limit()],
		"Keep each value well under that; send only what changed, and split big data over several keys."
	))


# --- Receiving ---

func _receive(frame: PackedByteArray) -> void:
	_heard_at = _clock
	_pinged_at = -1.0
	var m: Dictionary
	if frame.size() > 0 and frame[0] == 0x7B:
		# A server that doesn't speak this version answers in JSON, so that every version can read it.
		var parsed: Variant = JSON.parse_string(frame.get_string_from_utf8())
		m = parsed if parsed is Dictionary else {}
	else:
		m = Wire.read(frame, _numbers)
	var t: Variant = m.get("t")
	if t is String and t == "pong":
		_room_clock.pong(int(m.get("n", 0)), m.get("time"), _now_ms())
		return
	if not t is String:
		return
	_counts.received_messages += 1
	_counts.received_bytes += frame.size()
	match t:
		"welcome":
			_on_welcome(m)
		"joined":
			var info: Dictionary = m.player
			var p := LudportPlayer.new(info.id, info.get("name", ""))
			if m.has("at"):
				# This player was here before you, and only didn't fit in a very full room's welcome.
				var order := _players
				_players = {}
				for id: String in order:
					if _players.size() == int(m.at):
						_players[p.id] = p
					_players[id] = order[id]
			_players[p.id] = p
			_watch_alone()
			player_joined.emit(p)
			_set_host(m.get("host"))
			state_changed.emit()
		"left":
			var gone: LudportPlayer = _players.get(m.player)
			_players.erase(m.player)
			_tracks.erase(m.player)
			_watch_alone()
			_aheads.erase(m.player)
			if gone:
				player_left.emit(gone)
			_set_host(m.get("host"))
			state_changed.emit()
		"host":
			_set_host(m.host)
			state_changed.emit()
		"away", "back":
			var p: LudportPlayer = _players.get(m.player)
			if p:
				p.away = t == "away"
				if p.away:
					player_away.emit(p)
				else:
					player_back.emit(p)
				state_changed.emit()
		"state":
			var changed: Dictionary = m.get("players", {})
			for id: String in changed:
				var p: LudportPlayer = _players.get(id)
				if p:
					_merge(p.state, changed[id])
					_track(p, changed[id])
			var changed_shared: Dictionary = m.get("shared", {})
			_merge(shared, changed_shared)
			_room_clock.shared_changed(changed_shared, _now_ms())
			state_changed.emit()
		"msg":
			message_received.emit(m.from, m.type, m.data)
		"area", "cells":
			if map:
				map._receive(m)
		"error":
			_on_error(m)


func _on_welcome(m: Dictionary) -> void:
	var first := my_id == ""
	var arrived := _moving
	# Reaching the new room at the first try is no reconnect to the game.
	var is_reconnect := not first and connection != Connection.CONNECTING
	_moving = false
	if arrived:
		# The own state goes along, as it is now. What was shared in the old room doesn't.
		_restore = {"mine": me.state.duplicate(true) if me else {}, "shared": {}}
	var gap: Dictionary = m.get("missed", {})
	missed = {"seat_kept": m.has("missed"), "away_ms": int(gap.get("ms", 0)), "missed_events": int(gap.get("events", 0))}
	my_id = m.you
	code = m.room
	limits = m.get("limits", {})
	shared = m.get("shared", {})
	_players = {}
	_tracks = {}
	_aheads = {}
	_room_clock.welcome(shared, _now_ms())
	for id: String in m.players:
		var info: Dictionary = m.players[id]
		_players[id] = LudportPlayer.new(id, info.name, info.state)
		_track(_players[id], info.state)
	_last_sent = me.state.duplicate(true) if me else {}
	_uncertain = {}
	_uncertain_deletions = false
	_last_mine_at = -INF
	_budget = Budget.new(limits, _frame_limit(), _clock)
	_welcomed = true
	_welcome_at = _clock
	if m.get("map") is Dictionary:
		if map == null:
			map = LudportMap.new()
		map._is_host = m.get("host", "") == my_id
		map._connected(m.map, arrived)
	else:
		map = null
	connection = Connection.CONNECTED
	_send_state_again(m.get("host", ""))
	# What the game changed about its own player while the connection was away.
	var meanwhile := _staged
	_staged = {}
	set_mine(meanwhile)
	_watch_alone()
	if arrived:
		moved.emit()
	_set_host(m.get("host", ""))
	if first:
		_settled.emit()
	elif is_reconnect:
		reconnected.emit()
	state_changed.emit()


## After a dropout the room may have been opened again (its server restarted) and come back without this player's state:
## send it again, and the shared state too when this player is now the host.
func _send_state_again(now_host: String) -> void:
	var before := _restore
	_restore = {}
	if before.is_empty():
		return
	if me and me.state.is_empty() and not before.mine.is_empty():
		me.state = before.mine
		_send_mine(before.mine)
	if now_host == my_id and shared.is_empty() and not before.shared.is_empty():
		shared = before.shared
		_send_patch(true, shared)


func _on_error(m: Dictionary) -> void:
	var error := LudportError.new(str(m.get("code", "UNKNOWN")), str(m.get("message", "")), str(m.get("fix", "")))
	if error.code in REFUSED:
		for key: String in _last_sent:
			_uncertain[key] = true
		if me:
			for key: String in me.state:
				_uncertain[key] = true
		_uncertain_deletions = true
	if error.code == "SERVER_MAINTENANCE":
		_retry_now = true
	var fatal: bool = m.get("fatal", true)
	if fatal and not _welcomed:
		_lost(error)
		return
	error_received.emit(error)
	if fatal and not error.is_retryable and connection != Connection.CLOSED:
		_close()


func _set_host(id: Variant) -> void:
	if id is String and id != host:
		host = id
		if map:
			map._is_host = is_host
		host_changed.emit(host)


func _track(p: LudportPlayer, patch: Dictionary) -> void:
	if p.id == my_id:
		return
	if patch.get(Ahead.TIME_KEY) is float:
		var sent_at: float = patch[Ahead.TIME_KEY]
		if not _aheads.has(p.id):
			_aheads[p.id] = Ahead.new()
			_room_clock.want() # somebody sends times, so this game needs the clock
		_aheads[p.id].push(p.state, sent_at, _room_clock.at(_now_ms()) if _room_clock.known else sent_at)
	if not _tracks.has(p.id):
		_tracks[p.id] = Track.new()
	_tracks[p.id].push(p.state, _now_ms())
