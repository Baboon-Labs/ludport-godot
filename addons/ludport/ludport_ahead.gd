extends RefCounted
## Where one other player is now. Their updates say when they were where; this carries the movement on from there to the
## present at the same speed, and fades every correction in so that nothing jumps. Internal; the same way as Ludport's
## other libraries. Times are the room's, in milliseconds.

## A player's own state key with the room time at which their values were true.
const TIME_KEY := "_rt"
## How long a movement goes on without news before it stands still.
const MAX_AHEAD := 250.0
## How fast a correction fades: after this long, a third of it is left.
const FADE := 100.0
## Updates further apart than this say nothing about the speed now: the player stood still, or came back.
const STILL_GAP := 400.0

## The last two updates, newest last: when, and the numbers.
var _times: Array[float] = []
var _values: Array[Dictionary] = []
var _off := {}
var _off_at := 0.0
var _angles: Array = []
var _snap := INF


## New values that were true at room time `t`, seen at room time `now`.
func push(state: Dictionary, t: float, now: float) -> void:
	if not _times.is_empty() and t <= _times[-1]:
		if t == _times[-1]:
			return
		_times = [] # the room was opened anew
		_values = []
	var values := {}
	for key: String in state:
		if typeof(state[key]) == TYPE_FLOAT and key != TIME_KEY:
			values[key] = state[key]
	var before := {} if _times.is_empty() else _shown(now)
	_times.append(t)
	_values.append(values)
	if _times.size() > 2:
		_times.pop_front()
		_values.pop_front()
	_off = {}
	_off_at = now
	for key: String in values:
		if before.has(key):
			var d: float = before[key] - _moved(key, now)
			if key in _angles:
				d = angle_difference(0.0, d)
			if absf(d) <= _snap:
				_off[key] = d


## The state to draw at room time `now`.
func read(state: Dictionary, now: float, options: Dictionary) -> Dictionary:
	_angles = options.get("angles", [])
	_snap = options.get("snap", INF)
	var out := state.duplicate()
	out.erase(TIME_KEY)
	var drawn := _shown(now)
	for key: String in drawn:
		if typeof(state.get(key)) == TYPE_FLOAT:
			out[key] = drawn[key]
	return out


## At the speed between the last two updates. A steady turn or braking isn't guessed any further: rounded positions and
## crashes would throw it off by many metres.
func _moved(key: String, now: float) -> float:
	var x: float = _values[-1][key]
	if _times.size() < 2 or not _values[0].has(key):
		return x
	var gap := _times[1] - _times[0]
	if gap > STILL_GAP:
		return x
	var from: float = _values[0][key]
	var d := angle_difference(from, x) if key in _angles else x - from
	if absf(d) > _snap:
		return x
	return x + d / gap * clampf(now - _times[1], 0.0, MAX_AHEAD)


func _shown(now: float) -> Dictionary:
	var left := exp(-maxf(0.0, now - _off_at) / FADE)
	var out := {}
	for key: String in _values[-1]:
		out[key] = _moved(key, now) + _off.get(key, 0.0) * left
	return out
