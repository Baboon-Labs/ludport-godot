extends RefCounted
## The room's time: milliseconds since the room opened, the same on every device. Measured with a few pings right after
## joining and one every ten seconds, but only once the game uses it. Internal; the same way of measuring as Ludport's
## other libraries, and the same shared key for a common start. Every `now` is this device's own clock in milliseconds.

## Shared key of the common start: {"at": room time, "in": milliseconds from when it was set}.
const START_KEY := "_go"
const LONGEST_START := 600000.0

const SAMPLES := 6
## Answers to use the clock, and to go over to one ping every ten seconds: fewer when they come evenly.
const READY := 3
const READY_UNEVEN := 5
const FIRST := 5
const FIRST_UNEVEN := 8
## Between the quickest and the slowest answer; above it a connection counts as uneven.
const UNEVEN := 100.0
const BETWEEN_FIRST := 20.0
const BETWEEN := 10000.0
## The same in a game that shows the ping, so that it follows the connection.
const BETWEEN_SHOWN := 3000.0
const NO_ANSWER := 3000.0
const NOT_SENT := 100.0
## This much less than expected after a reconnect: the room was opened anew, and its time with it.
const OTHER_ROOM := 2000.0
## No frame for this long: the device slept, and what was measured before may be off.
const SLEPT := 5000.0

## True once the room's time was measured on this connection.
var ready := false
## True once it was measured at all. After a dropout the time goes on from there.
var known := false

var _wanted := false
var _ping_shown := false
var _connected := false
var _offset := 0.0
var _target := 0.0
## Newest last: {"offset": room time minus this device's, "trip", "at"}.
var _answers: Array[Dictionary] = []
var _answered := 0
var _number := 0
var _asked_at := 0.0
var _next_at := 0.0
var _polled_at := -1.0
var _last_read := 0.0
var _last_time := -INF
## The common start: {"at": room time or null, "in", "here": this device's time or null}. Empty when there is none.
var _start := {}


## Starts measuring. A game that never asks for the time doesn't send a single ping for it.
func want() -> void:
	if not _wanted:
		_wanted = true
		_measure()


func welcome(shared: Dictionary, now: float) -> void:
	_connected = true
	if shared.has(START_KEY):
		shared_changed(shared, now, true)
	else:
		_start = {}
	_measure()


func lost() -> void:
	_connected = false
	ready = false


## The last few round trips on this connection in milliseconds, oldest first. Empty until [method want] was called and
## one came back.
func trips() -> Array[float]:
	var list: Array[float] = []
	for a: Dictionary in _answers:
		list.append(a.trip)
	return list


## The usual round trip in milliseconds: the middle one of the last few, so a single hiccup doesn't show. 0 until measured.
func ping() -> int:
	_ping_shown = true
	want()
	var list := trips()
	if list.is_empty():
		return 0
	list.sort()
	return maxi(1, roundi((list[(list.size() - 1) / 2] + list[list.size() / 2]) / 2.0))


## The player is on the way to another room, which has its own time and start.
func forget() -> void:
	known = false
	_start = {}


func _measure() -> void:
	ready = false
	_answers = []
	_answered = 0
	_next_at = -INF


## Once a frame. `ping` sends one with a number and says whether it could.
func poll(now: float, ping: Callable) -> void:
	if _polled_at >= 0.0 and now - _polled_at > SLEPT:
		_measure()
	_polled_at = now
	if not _wanted or not _connected or now < _next_at:
		return
	_number += 1
	_asked_at = now
	_next_at = now + (NO_ANSWER if ping.call(_number) else NOT_SENT)


func pong(n: int, room_time: Variant, now: float) -> void:
	if n != _number or not _connected or not (room_time is float or room_time is int):
		return
	_number += 1 # an answer counts once
	var trip := now - _asked_at
	_answers.append({"offset": room_time + trip / 2.0 - now, "trip": trip, "at": now})
	if _answers.size() > SAMPLES:
		_answers.pop_front()
	_answered += 1
	var even: bool = trips().max() - trips().min() <= UNEVEN
	_next_at = now + (BETWEEN_FIRST if _answered < (FIRST if even else FIRST_UNEVEN) else (BETWEEN_SHOWN if _ping_shown else BETWEEN))
	if not ready and _answered < (READY if even else READY_UNEVEN):
		return
	_use_all(now)
	if ready:
		return
	ready = true
	if known and _target - _offset < -OTHER_ROOM:
		known = false
	if known:
		return
	known = true
	_offset = _target
	_last_read = now
	_last_time = -INF


## The room's time lies between what the server said when the ping left and when the answer came. Every answer is right
## at once, so what they have in common is much narrower than the quickest one alone.
func _use_all(now: float) -> void:
	var low := -INF
	var high := INF
	var best := _answers[0]
	for a: Dictionary in _answers:
		# Clocks drift apart by up to 100 ms in 1,000 seconds, and the server's time is in whole milliseconds.
		var around: float = a.trip / 2.0 + (now - a.at) / 10000.0 + 1.0
		low = maxf(low, a.offset - around)
		high = minf(high, a.offset + around)
		if a.trip <= best.trip:
			best = a
	_target = (low + high) / 2.0 if low <= high else best.offset


## Room time at a moment of this device's clock close to now; 0 until [member known]. It never goes back while the room
## lives.
func at(now: float) -> float:
	if not known:
		return 0.0
	var passed := maxf(0.0, now - _last_read)
	if passed > 0.0:
		# Little by little to the measured time, 5% faster or slower, so nothing jumps. Far off: sooner.
		var off := _target - _offset
		var most := passed / 20.0
		if off > 250.0:
			most = off
		elif off < -250.0:
			most = passed / 2.0
		_offset += clampf(off, -most, most)
		_last_read = now
		_last_time = maxf(_last_time, now + _offset)
	return maxf(now + _offset, _last_time if now >= _last_read else -INF)


## Shared state arrived, or this player changed it. `old`: it may have been set a while ago.
func shared_changed(patch: Dictionary, now: float, old := false) -> void:
	if not patch.has(START_KEY):
		return
	var go: Variant = patch[START_KEY]
	if not go is Dictionary or not (go.get("in") is float or go.get("in") is int) or go["in"] < 0 or go["in"] > LONGEST_START:
		_start = {}
		return
	var when: Variant = go.get("at")
	if not (when is float or when is int):
		when = null
	# The same one again, after a reconnect or as a correction: no news.
	if not _start.is_empty() and when != null and _start.at != null and is_equal_approx(_start.at, when):
		return
	want()
	_start = {"at": when, "in": float(go["in"]), "here": null if old else now + go["in"]}


## Milliseconds until the common start, negative after it, INF when none is set (or not known yet).
func until_start(now: float) -> float:
	if _start.is_empty():
		return INF
	if _start.at != null and known:
		var left: float = _start.at - at(now)
		if left <= _start["in"] + 5000.0:
			return left
		# Further away than when it was set: a kept world opened again and its time began anew. That start is over.
		_start = {}
		return INF
	return INF if _start.here == null else _start.here - now
