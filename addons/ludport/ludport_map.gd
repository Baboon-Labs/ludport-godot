class_name LudportMap
extends RefCounted
## A big world that players build together: blocks, tiles, terrain. It is [member LudportRoom.map] in games with the setting
## map. One number from 0 to 255 per cell, 64 cells high and as wide as players build. You have the part around you, in areas
## of 16 x 16 cells, and Ludport keeps the rest, also between sessions in a kept world. All coordinates are whole cells.
## [codeblock]
## var map := room.map
## map.area_loaded.connect(func(x, z, cells): build_mesh(x, z, cells))
## map.area_gone.connect(func(x, z): remove_mesh(x, z))
## map.cell_changed.connect(func(x, y, z, value, from): rebuild_mesh_at(x, z))
## func _process(_delta):
##     map.watch(floori(player.position.x), floori(player.position.z))
## map.set_cell(x, y, z, STONE)  # for everyone; you see it at once, so draw it yourself
## [/codeblock]
## 0 means that nobody changed the cell. Make the ground from a fixed seed on every device and put only what players change
## in the map, with a number of your own for "dug away". When the map is full or only the host may build, the change is taken
## back with [signal cell_changed], and [signal LudportRoom.error_received] says why (MAP_FULL, MAP_NOT_ALLOWED).

const Wire := preload("ludport_wire.gd")

## A part of the map is here, or here again after a dropout. The cell at x + a, y, z + b is cells[y * 256 + b * 16 + a].
signal area_loaded(x: int, z: int, cells: PackedByteArray)
## You walked away from this part, or into another room: it isn't here any more.
signal area_gone(x: int, z: int)
## Someone else changed a cell, or the server took a change of yours back (from is then "server").
signal cell_changed(x: int, y: int, z: int, value: int, from: String)

const HEIGHT := 64
const AREA_CELLS := 16 * 16 * HEIGHT
## Changes made in this time go out together, in seconds.
const _TOGETHER := 0.05
## Bytes before the cells in a message, and bytes per cell.
const _HEADER := 5
const _CELL := 3

## Only the room's host may change the map.
var host_only := false
## The most areas you can see each way.
var max_distance := 0

## By area number: {"cells": PackedByteArray, "current": it came on this connection}.
var _loaded := {}
## Changes that aren't sent yet: value by cell, by area number.
var _unsent := {}
## Area x, area z and distance: what the game asked for, and what the server knows. Distance -1: nothing yet.
var _wanted := Vector3i(0, 0, -1)
var _told := Vector3i(0, 0, -1)
var _parts := PackedByteArray()
var _sent_at := -INF
var _is_host := false


## Where the player is, and how many areas to see each way. Call it as often as you like: it is sent only when the player
## comes into another area.
func watch(x: int, z: int, distance := 2) -> void:
	_wanted = Vector3i(x >> 4, z >> 4, clampi(distance, 0, max_distance))


## The number in a cell; also 0 in a part you don't have, see [method has].
func get_cell(x: int, y: int, z: int) -> int:
	var area: Variant = _loaded.get(Vector2i(x >> 4, z >> 4))
	return area.cells[_index(x, y, z)] if area != null and y >= 0 and y < HEIGHT else 0


## True when you have the part of the map with this cell.
func has(x: int, z: int) -> bool:
	return _loaded.has(Vector2i(x >> 4, z >> 4))


## All cells of the area with this cell, for building its mesh: the cell at a, y, b in the area is cells[y * 256 + b * 16 + a].
## Empty when you don't have it.
func get_area(x: int, z: int) -> PackedByteArray:
	var area: Variant = _loaded.get(Vector2i(x >> 4, z >> 4))
	return area.cells.duplicate() if area != null else PackedByteArray()


## Changes a cell to a number from 0 to 255 for everyone. When two players change one cell, the change that reaches the
## server last counts for both. False: you don't have this part of the map, only the host may build, or y or value is out of
## range.
func set_cell(x: int, y: int, z: int, value: int) -> bool:
	var key := Vector2i(x >> 4, z >> 4)
	var area: Variant = _loaded.get(key)
	if area == null or y < 0 or y >= HEIGHT or value < 0 or value > 255 or host_only and not _is_host:
		return false
	var cell := _index(x, y, z)
	if area.cells[cell] == value:
		return true
	area.cells[cell] = value
	if not _unsent.has(key):
		_unsent[key] = {}
	_unsent[key][cell] = value
	return true


static func _index(x: int, y: int, z: int) -> int:
	return y * 256 + (z & 15) * 16 + (x & 15)


static func _in_view(view: Vector3i, key: Vector2i) -> bool:
	# One more than asked for is kept, so walking to and fro over a border loads nothing again.
	return maxi(absi(key.x - view.x), absi(key.y - view.y)) <= view.z + 1


# --- Everything below is called by the room. ---

## A new connection to the same room, or (fresh) to another one.
func _connected(settings: Dictionary, fresh: bool) -> void:
	host_only = settings.get("write") == "host"
	max_distance = int(settings.get("distance", 0))
	_told.z = -1
	_parts = PackedByteArray()
	var before := _loaded
	if fresh:
		_loaded = {}
		_unsent = {}
	for key: Vector2i in before:
		before[key].current = false
		if fresh:
			area_gone.emit(key.x * 16, key.y * 16)
	_wanted.z = mini(_wanted.z, max_distance)


## How large the next message is, or 0 when there is nothing to send now.
func _next_size(now: float, limit: int) -> int:
	if now - _sent_at >= _TOGETHER:
		var key: Variant = _next_changes()
		if key != null:
			return _HEADER + _CELL * mini(_unsent[key].size(), (limit - _HEADER) / _CELL)
	return _HEADER + 1 if _wanted.z >= 0 and _wanted != _told else 0


## The next message. Changes go first, because the server lets go of their area with a new view.
func _take(now: float, limit: int) -> PackedByteArray:
	var key: Variant = _next_changes()
	if key == null:
		_told = _wanted
		for k: Vector2i in _loaded.keys():
			if not _in_view(_told, k):
				_loaded.erase(k)
				_unsent.erase(k)
				area_gone.emit(k.x * 16, k.y * 16)
		return Wire.watch(_told)
	var changes: Dictionary = _unsent[key]
	var cells := PackedByteArray()
	for cell: int in changes.keys().slice(0, (limit - _HEADER) / _CELL):
		cells.append_array([cell >> 8, cell & 255, changes[cell]])
		changes.erase(cell)
	if changes.is_empty():
		_unsent.erase(key)
	# What didn't fit goes out right after this.
	if _next_changes() == null:
		_sent_at = now
	return Wire.cells(key, cells)


## An area with changes to send, or null. Areas from before a dropout wait until they are here again.
func _next_changes() -> Variant:
	for key: Vector2i in _unsent:
		if _loaded[key].current:
			return key
	return null


func _receive(m: Dictionary) -> void:
	var key: Vector2i = m.at
	if m.t == "cells":
		if not _loaded.has(key) or not _loaded[key].current:
			return
		var area: Dictionary = _loaded[key]
		var mine: Dictionary = _unsent.get(key, {})
		var bytes: PackedByteArray = m.cells
		for i: int in range(0, bytes.size() - 2, _CELL):
			var cell := bytes[i] << 8 | bytes[i + 1]
			# A newer change of your own is still on its way there and will count.
			if cell >= AREA_CELLS or area.cells[cell] == bytes[i + 2] or mine.has(cell):
				continue
			area.cells[cell] = bytes[i + 2]
			cell_changed.emit(key.x * 16 + (cell & 15), cell >> 8, key.y * 16 + (cell >> 4 & 15), bytes[i + 2], m.from)
		return
	if m.part == 0:
		_parts = PackedByteArray()
	_parts.append_array(m.data)
	if m.part + 1 < m.parts:
		return
	var packed := _parts
	_parts = PackedByteArray()
	# One that you walked away from while it was on its way: the server doesn't send its changes any more.
	if _told.z < 0 or not _in_view(_told, key):
		return
	var cells := PackedByteArray()
	if packed.is_empty():
		cells.resize(AREA_CELLS)
	else:
		cells = packed.decompress(AREA_CELLS, FileAccess.COMPRESSION_DEFLATE)
		if cells.size() != AREA_CELLS:
			return
	var mine: Dictionary = _unsent.get(key, {})
	for cell: int in mine:
		cells[cell] = mine[cell]
	_loaded[key] = {"cells": cells, "current": true}
	area_loaded.emit(key.x * 16, key.y * 16, cells.duplicate())
