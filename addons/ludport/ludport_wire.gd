extends RefCounted
## Room messages in bytes: protocol version 2 (https://docs.ludport.com/sdk/message-format/). Internal.
##
## Every frame is one message. Its first byte says which kind, and the values follow in a compact form. Numbers are
## stored as decimal digits, so 120.1 stays 120.1 for every player in the room, whatever their game is made with.

const PROTOCOL_VERSION := 2

const OP_NUMBERS := 0x01
const OP_STATE := 0x02
const OP_SHARED := 0x03
const OP_EVENT := 0x04
const OP_STATES := 0x05
const OP_MESSAGE := 0x06
const OP_WELCOME := 0x07
const OP_AREA := 0x08
const OP_CHANGED := 0x09
const OP_REQUEST := 0x10
const OP_SET_ME := 0x11
const OP_SET_SHARED := 0x12
const OP_SEND := 0x13
const OP_SEND_TO := 0x14
const OP_WATCH := 0x15
const OP_CELLS := 0x16

## State may nest 24 levels, and a welcome puts it a few levels down.
const MAX_DEPTH := 32
## Numbers up to here are whole and exact in a float.
const MAX_EXACT := 9007199254740991.0


## Turns what a game passes in into what every player will read: whole numbers become floats, StringNames become
## Strings, and lists and dictionaries are copied. Returns "" and the value, or what is wrong with it.
static func plain(value: Variant, depth := 0) -> Array:
	if depth > MAX_DEPTH:
		return ["is nested too deep", null]
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_STRING:
			return ["", value]
		TYPE_INT:
			return ["", float(value)]
		TYPE_FLOAT:
			return ["", value] if is_finite(value) else ["holds NaN or infinity", null]
		TYPE_STRING_NAME, TYPE_NODE_PATH:
			return ["", String(value)]
		TYPE_PACKED_BYTE_ARRAY:
			return ["", (value as PackedByteArray).duplicate()]
		TYPE_ARRAY, TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY, TYPE_PACKED_FLOAT32_ARRAY, \
		TYPE_PACKED_FLOAT64_ARRAY, TYPE_PACKED_STRING_ARRAY:
			var list := []
			for item: Variant in value:
				var r := plain(item, depth + 1)
				if r[0] != "":
					return r
				list.append(r[1])
			return ["", list]
		TYPE_DICTIONARY:
			var out := {}
			for key: Variant in value:
				if typeof(key) != TYPE_STRING and typeof(key) != TYPE_STRING_NAME:
					return ["has a key that isn't text (%s)" % str(key), null]
				var r := plain(value[key], depth + 1)
				if r[0] != "":
					return r
				out[String(key)] = r[1]
			return ["", out]
	return ["holds a %s, which only Godot knows" % type_string(typeof(value)), null]


## True when two plain values are the same.
static func same(a: Variant, b: Variant) -> bool:
	if typeof(a) != typeof(b):
		return false
	match typeof(a):
		TYPE_DICTIONARY:
			if a.size() != b.size():
				return false
			for key: Variant in a:
				if not b.has(key) or not same(a[key], b[key]):
					return false
			return true
		TYPE_ARRAY:
			if a.size() != b.size():
				return false
			for i: int in a.size():
				if not same(a[i], b[i]):
					return false
			return true
	return a == b


# --- This library's messages. An empty answer means the message can't be sent (a text or list that is too long). ---

static func request(message: Dictionary) -> PackedByteArray:
	var w := Writer.new(OP_REQUEST)
	w.value(message)
	return w.done()


static func patch(shared: bool, values: Dictionary) -> PackedByteArray:
	var w := Writer.new(OP_SET_SHARED if shared else OP_SET_ME)
	w.value(values)
	return w.done()


## number: the player who gets it, 0 for the room's host, -1 for everyone else.
static func event(type: String, data: Variant, number := -1) -> PackedByteArray:
	var w := Writer.new(OP_SEND if number < 0 else OP_SEND_TO)
	if number >= 0:
		w.bytes.append(number)
	w.text(type)
	w.value(data)
	return w.done()


## The part of the map around you: area x, area z and distance.
static func watch(view: Vector3i) -> PackedByteArray:
	var w := Writer.new(OP_WATCH)
	w._u16(view.x)
	w._u16(view.y)
	w.bytes.append(view.z)
	return w.done()


## Changes to one area of the map, three bytes for each cell: its number in the area (two) and its value.
static func cells(area: Vector2i, changes: PackedByteArray) -> PackedByteArray:
	var w := Writer.new(OP_CELLS)
	w._u16(area.x)
	w._u16(area.y)
	w.bytes.append_array(changes)
	return w.done()


## How many bytes one key adds to a patch, or -1 when its value can't be sent at all.
static func pair_size(key: String, value: Variant) -> int:
	var w := Writer.new(0)
	w.text(key)
	w.value(value)
	return -1 if w.failed else w.bytes.size() - 1


## Reads a server's frame. ids (player id by number) is kept up to date from the server's list. Returns the message as a
## dictionary with its type as "t", {"t": "numbers"} for that list, or {} for a frame it can't read.
static func read(frame: PackedByteArray, ids: Dictionary) -> Dictionary:
	var r := Reader.new(frame)
	var m := {}
	var op := r.byte()
	match op:
		OP_NUMBERS:
			while r.left() > 0 and not r.damaged:
				var number := r.byte()
				var id := r.id()
				if not r.damaged:
					ids[number] = id
			m = {"t": "numbers"}
		OP_MESSAGE:
			m = r.object()
		OP_WELCOME:
			m = r.object()
			m["t"] = "welcome"
			var players := {}
			while r.left() > 0 and not r.damaged:
				var id := r.player(ids)
				var name := r.text()
				players[id] = {"name": name, "state": r.object()}
			m["players"] = players
		OP_STATE:
			var id := r.player(ids)
			m = {"t": "state", "from": id, "players": {id: r.object()}}
		OP_SHARED:
			m = {"t": "state", "from": r.player(ids), "shared": r.object()}
		OP_EVENT:
			m = {"t": "msg", "from": r.player(ids), "type": r.text(), "data": r.value()}
		OP_STATES:
			var players := {}
			m = {"t": "state", "from": r.player(ids), "players": players}
			while r.left() > 0 and not r.damaged:
				var id := r.player(ids)
				players[id] = r.object()
		OP_AREA:
			m = {"t": "area", "at": r.area(), "part": r.byte(), "parts": r.byte(), "data": r._take(r.left())}
		OP_CHANGED:
			m = {"t": "cells", "from": r.player(ids), "at": r.area(), "cells": r._take(r.left())}
		_:
			return {}
	return {} if r.damaged or r.left() > 0 else m


class Writer:
	var bytes := PackedByteArray()
	## A text of more than 65,535 bytes, more than 65,535 items in one list, or nested too deep.
	var failed := false

	func _init(op: int) -> void:
		bytes.append(op)

	func done() -> PackedByteArray:
		return PackedByteArray() if failed else bytes

	func _u16(n: int) -> void:
		bytes.append(n >> 8 & 0xFF)
		bytes.append(n & 0xFF)

	func text(s: String) -> void:
		var b := s.to_utf8_buffer()
		var n := b.size()
		if n < 32:
			bytes.append(0x80 | n)
		elif n < 256:
			bytes.append(0xD5)
			bytes.append(n)
		elif n < 65536:
			bytes.append(0xD6)
			_u16(n)
		else:
			failed = true
			return
		bytes.append_array(b)

	func _count(n: int, small: int, large: int) -> void:
		if n < 16:
			bytes.append(small | n)
		elif n < 65536:
			bytes.append(large)
			_u16(n)
		else:
			failed = true

	func value(v: Variant, depth := 0) -> void:
		if depth > MAX_DEPTH:
			failed = true
		if failed:
			return
		match typeof(v):
			TYPE_NIL:
				bytes.append(0xD0)
			TYPE_BOOL:
				bytes.append(0xD2 if v else 0xD1)
			TYPE_INT, TYPE_FLOAT:
				number(float(v))
			TYPE_STRING:
				text(v)
			TYPE_PACKED_BYTE_ARRAY:
				var n: int = v.size()
				if n < 256:
					bytes.append(0xD7)
					bytes.append(n)
				elif n < 65536:
					bytes.append(0xD8)
					_u16(n)
				else:
					failed = true
					return
				bytes.append_array(v)
			TYPE_ARRAY:
				_count(v.size(), 0xF0, 0xD4)
				for item: Variant in v:
					value(item, depth + 1)
			TYPE_DICTIONARY:
				_count(v.size(), 0xE0, 0xD3)
				for key: String in v:
					text(key)
					value(v[key], depth + 1)
			_:
				failed = true

	func number(n: float) -> void:
		if not is_finite(n):
			failed = true
			return
		var negative := n < 0.0
		var size := absf(n)
		if not negative and size < 128.0 and size == floorf(size):
			bytes.append(int(size))
			return
		# Up to three decimals and a value that fits 32 bits without the point: 2 to 5 bytes. snappedf(120.12, 0.1) gives
		# 120.10000000000001: a difference in the 16th digit is that rounding, not something the game meant to say.
		var power := 1.0
		for scale: int in 4:
			var digits := roundf(size * power)
			if digits > 4294967295.0:
				break
			if digits > 0.0 and absf(digits / power - size) <= size * 1e-15:
				_digits(int(digits), 0xA0 | (0x10 if negative else 0) | scale << 2)
				return
			power *= 10.0
		# Longer numbers: whole digits and the place of the point, when that says the same number in less space.
		var tag := 0xC0 | (0x08 if negative else 0)
		if size <= MAX_EXACT and size == floorf(size):
			var whole := int(size)
			var zeros := 0
			while whole % 10 == 0:
				whole /= 10
				zeros += 1
			_digits(whole, tag, 256 - zeros if zeros else 0)
			return
		if size < 1e15 and size > 1e-9:
			for scale: int in range(1, 16):
				power = pow(10.0, scale)
				var digits := roundf(size * power)
				if digits > 281474976710655.0: # six bytes; from here on a double is as short
					break
				if digits / power == size:
					_digits(int(digits), tag, scale)
					return
		# Any other number, as it is in memory.
		var raw := PackedByteArray()
		raw.resize(8)
		raw.encode_double(0, n)
		raw.reverse()
		bytes.append(0xD9)
		bytes.append_array(raw)

	func _digits(n: int, tag: int, scale := -1) -> void:
		var size := 1
		while size < 8 and n >> (8 * size) != 0:
			size += 1
		bytes.append(tag | (size - 1))
		if scale >= 0:
			bytes.append(scale)
		for i: int in range(size - 1, -1, -1):
			bytes.append(n >> (8 * i) & 0xFF)


## Every length is checked against what is left before anything is made of it.
class Reader:
	var damaged := false
	var _b: PackedByteArray
	var _at := 0

	func _init(frame: PackedByteArray) -> void:
		_b = frame

	func left() -> int:
		return _b.size() - _at

	func byte() -> int:
		if _at >= _b.size():
			damaged = true
			return 0
		_at += 1
		return _b[_at - 1]

	func _u16() -> int:
		var high := byte()
		return high << 8 | byte()

	## x and z of an area, below zero too.
	func area() -> Vector2i:
		var x := _u16()
		var z := _u16()
		return Vector2i(x - 65536 if x > 32767 else x, z - 65536 if z > 32767 else z)

	func _take(n: int) -> PackedByteArray:
		if damaged or n > left():
			damaged = true
			return PackedByteArray()
		_at += n
		return _b.slice(_at - n, _at)

	func id() -> String:
		return "p_" + _take(12).hex_encode()

	## The player behind the next number; 0 is the server.
	func player(ids: Dictionary) -> String:
		var number := byte()
		if number == 0:
			return "server"
		if not ids.has(number):
			damaged = true
			return ""
		return ids[number]

	func text() -> String:
		var tag := byte()
		if tag >= 0x80 and tag < 0xA0 or tag == 0xD5 or tag == 0xD6:
			return _text(tag)
		damaged = true
		return ""

	func _text(tag: int) -> String:
		var n := tag & 0x1F
		if tag == 0xD5:
			n = byte()
		elif tag == 0xD6:
			n = _u16()
		return _take(n).get_string_from_utf8()

	func object() -> Dictionary:
		var tag := byte()
		if tag == 0xD3 or tag >= 0xE0 and tag < 0xF0:
			return _pairs(tag, 0)
		damaged = true
		return {}

	func _pairs(tag: int, depth: int) -> Dictionary:
		var n := _u16() if tag == 0xD3 else tag & 0x0F
		if n * 2 > left():
			damaged = true
		var out := {}
		for i: int in n:
			if damaged:
				return {}
			var key := text()
			out[key] = value(depth + 1)
		return out

	func _number(size: int, scale: int, negative: bool) -> Variant:
		if size > left():
			damaged = true
		if damaged:
			return null
		var whole := 0
		for i: int in size:
			whole = whole << 8 | _b[_at + i]
		_at += size
		var n: float
		if whole >= 0 and whole <= int(MAX_EXACT) and scale >= 0 and scale <= 22:
			# Both sides are exact, so one division gives the closest float, the same as reading the decimal text.
			n = float(whole) / _POWERS[scale]
		elif whole >= 0 and whole <= int(MAX_EXACT) and scale < 0 and scale >= -22:
			n = float(whole) * _POWERS[-scale]
		else:
			# Digits beyond 63 bits: String.num_uint64 writes them as the unsigned number they are.
			n = ("%se%d" % [String.num_uint64(whole), -scale]).to_float()
		if not is_finite(n):
			return null
		return -n if negative and n != 0.0 else n

	func value(depth := 0) -> Variant:
		if depth > MAX_DEPTH:
			damaged = true
		var tag := byte()
		if damaged:
			return null
		if tag < 0x80:
			return float(tag)
		if tag < 0xA0 or tag == 0xD5 or tag == 0xD6:
			return _text(tag)
		if tag < 0xC0:
			return _number((tag & 3) + 1, tag >> 2 & 3, tag & 0x10 != 0)
		if tag < 0xD0:
			var scale := byte()
			return _number((tag & 7) + 1, scale - 256 if scale > 127 else scale, tag & 8 != 0)
		if tag == 0xD3 or tag >= 0xE0 and tag < 0xF0:
			return _pairs(tag, depth)
		if tag == 0xD4 or tag >= 0xF0:
			var n := _u16() if tag == 0xD4 else tag & 0x0F
			if n > left():
				damaged = true
			var out := []
			for i: int in n:
				if damaged:
					return null
				out.append(value(depth + 1))
			return out
		match tag:
			0xD0:
				return null
			0xD1:
				return false
			0xD2:
				return true
			0xD7:
				return _take(byte())
			0xD8:
				return _take(_u16())
			0xD9:
				var raw := _take(8)
				if damaged:
					return null
				raw.reverse()
				var n := raw.decode_double(0)
				return n if is_finite(n) else null
		damaged = true
		return null

	## 1 to 10^22: the powers of ten a float holds exactly.
	const _POWERS: Array[float] = [
		1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19,
		1e20, 1e21, 1e22,
	]
