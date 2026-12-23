class_name LudportPlayer
extends RefCounted
## A player in the room.

## The player's id: the same every time they play on this device.
var id: String
## The name the game gave them. Written by a player: show it as plain text.
var name: String
## Their own state, as they last sent it. Whole numbers arrive as floats: write int(state.score) for a whole number.
var state: Dictionary = {}
## True while their connection is lost and their seat is held (the game's setting holdSeatSeconds).
var away := false


func _init(p_id := "", p_name := "", p_state := {}) -> void:
	id = p_id
	name = p_name
	state = p_state
