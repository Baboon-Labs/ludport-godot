extends RefCounted
## Smooth movement for one other player: keeps the last second of their numbers with arrival times, learns how often
## updates arrive and how much that varies, and reads the state at now minus that much. Internal; the same way of
## smoothing as Ludport's JavaScript library. Times are in milliseconds.

const Ahead := preload("ludport_ahead.gd")
const START_INTERVAL := 50.0
const MAX_DELAY := 250.0
## Gaps longer than this mean the player stood still.
const STILL_GAP := 250.0
const LEARN := 0.05
const GAP_WINDOW := 60
const DELAY_MARGIN := 5.0
const DELAY_QUANTILE := 0.8
const MAX_HOLDUP := 150.0

var _times: Array[float] = []
var _values: Array[Dictionary] = []
## For recent updates: arrival time minus the previous update's time, newest last.
var _leads: Array[float] = []
## Recent gaps between arrivals while the player moved, newest last.
var _gaps: Array[float] = []
var _last_arrival := -1.0
var delay := START_INTERVAL


func push(state: Dictionary, now: float) -> void:
	var values := {}
	for key: String in state:
		if typeof(state[key]) == TYPE_FLOAT and key != Ahead.TIME_KEY:
			values[key] = state[key]
	var at := now
	if not _times.is_empty():
		var newest: float = _times[-1]
		if _values[-1] == values:
			return
		var gap := now - newest
		if gap < STILL_GAP:
			_remember(_gaps, now - (_last_arrival if _last_arrival >= 0.0 else now))
			# Updates leave the other player at a steady pace, but the network delivers some late and the ones behind them in
			# a bunch. Give each the time it would have arrived at without the hold-up, so they don't play back all at once.
			at = minf(now, maxf(now - MAX_HOLDUP, newest + _quantile(_gaps, 0.5)))
			_remember(_leads, now - newest)
			# Draw far enough behind that the next update has nearly always arrived, moving there a little at a time.
			var target := minf(MAX_DELAY, _quantile(_leads, DELAY_QUANTILE) + DELAY_MARGIN)
			delay += (target - delay) * LEARN
		else:
			# The player stood still: start the next movement from where it stopped, one delay ago.
			var last: Dictionary = _values[-1]
			_times = [now - minf(gap, delay)]
			_values = [last]
	_last_arrival = now
	_times.append(at)
	_values.append(values)
	while _times.size() > 2 and _times[0] < now - 1000.0:
		_times.pop_front()
		_values.pop_front()


func read(state: Dictionary, now: float, options: Dictionary) -> Dictionary:
	var out := state.duplicate()
	var n := _times.size()
	if n == 0:
		return out
	var at := now - float(options.get("delay_ms", delay))
	var i := n - 1
	while i > 0 and _times[i - 1] > at:
		i -= 1
	var j := maxi(i - 1, 0)
	var span := _times[i] - _times[j]
	var f := clampf((at - _times[j]) / span, 0.0, 1.0) if span > 0.0 else 1.0
	# Past the newest update: carry on along the last movement for up to extrapolate_ms, then ease back to the newest
	# values over the same time.
	var ahead := maxf(0.0, options.get("extrapolate_ms", 0.0))
	var past := at - _times[i]
	if ahead > 0.0 and span > 0.0 and i == n - 1 and past > 0.0:
		f = 1.0 + (past if past <= ahead else maxf(0.0, 2.0 * ahead - past)) / span
	var angles: Array = options.get("angles", [])
	var snap: float = options.get("snap", INF)
	for key: String in state:
		if typeof(state[key]) != TYPE_FLOAT or not _values[i].has(key) or not _values[j].has(key):
			continue
		var from: float = _values[j][key]
		var to: float = _values[i][key]
		var d := angle_difference(from, to) if key in angles else to - from
		out[key] = to if absf(d) > snap else from + d * f
	return out


static func _remember(list: Array[float], value: float) -> void:
	list.append(value)
	if list.size() > GAP_WINDOW:
		list.pop_front()


static func _quantile(values: Array[float], q: float) -> float:
	if values.is_empty():
		return START_INTERVAL
	var sorted := values.duplicate()
	sorted.sort()
	return sorted[mini(sorted.size() - 1, int(sorted.size() * q))]
