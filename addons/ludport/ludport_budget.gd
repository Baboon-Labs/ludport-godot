extends RefCounted
## The server's limits for one connection, messages and bytes a second with a burst, so messages wait here instead of
## being refused there. Internal. Times are in seconds.

var _per_second := 30.0
var _capacity := 45.0
var _messages := 45.0
var _bytes_per_second := 0.0
var _byte_capacity := 0.0
var _bytes := 0.0
var _at := 0.0


func _init(limits: Dictionary, frame_limit: int, now: float) -> void:
	_per_second = maxf(1.0, limits.get("maxMessagesPerSecond", 30.0))
	# The server allows bursts of 4 seconds; staying under them leaves room for what the network delivers in a bunch.
	_capacity = floorf(_per_second * 1.5)
	_messages = _capacity
	_bytes_per_second = maxf(0.0, limits.get("maxBytesPerSecond", 0.0))
	_byte_capacity = maxf(_bytes_per_second * 3.0, frame_limit)
	_bytes = _byte_capacity
	_at = now


func _refill(now: float) -> void:
	var dt := maxf(0.0, now - _at)
	_at = maxf(_at, now)
	_messages = minf(_capacity, _messages + dt * _per_second)
	_bytes = minf(_byte_capacity, _bytes + dt * _bytes_per_second)


## True when a message of n bytes may go out now.
func fits(n: int, now: float) -> bool:
	_refill(now)
	return _messages >= 1.0 and (_bytes_per_second <= 0.0 or _bytes >= n)


func spend(n: int, now: float) -> void:
	_refill(now)
	_messages -= 1.0
	if _bytes_per_second > 0.0:
		_bytes -= n
