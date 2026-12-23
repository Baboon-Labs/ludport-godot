extends Node2D
## A small arena: walk with the arrow keys or by holding the mouse or a finger where you want to go; Space waves.
## Put your game's public key in, then run it twice (Debug > Customize Run Instances… > 2) and press Play in both.

const PUBLIC_KEY := "pk_YOUR_PUBLIC_KEY"
const SIZE := Vector2(960, 600)
const SPEED := 260.0
const RADIUS := 18.0

var client := LudportClient.new()
var room: LudportRoom
var position_now := Vector2(randf_range(80, SIZE.x - 80), randf_range(120, SIZE.y - 80))
## Seconds left of each player's wave, by player id.
var waves := {}

@onready var menu: Control = $Menu
@onready var message: Label = $Menu/Message
@onready var play: Button = $Menu/Play
@onready var status: Label = $Status


func _ready() -> void:
	# The environment is only for Ludport's own tests.
	var key := OS.get_environment("LUDPORT_PUBLIC_KEY")
	client.public_key = key if key != "" else PUBLIC_KEY
	if OS.has_environment("LUDPORT_BASE_URL"):
		client.base_url = OS.get_environment("LUDPORT_BASE_URL")
	add_child(client)
	$Menu/Code.text = LudportClient.room_from_link()
	play.pressed.connect(join)
	$Menu/Code.text_submitted.connect(func(_text: String) -> void: join())


func join() -> void:
	if play.disabled:
		return
	play.disabled = true
	message.text = "Joining…"
	client.player_name = $Menu/PlayerName.text.strip_edges()
	var joined := await client.join({"room": $Menu/Code.text.strip_edges()})
	play.disabled = false
	if not joined.ok:
		message.text = joined.error.player_message
		push_warning(joined.error)
		return
	room = joined.room
	menu.hide()
	room.message_received.connect(func(from: String, type: String, _data: Variant) -> void:
		if type == "wave":
			waves[from] = 1.0)
	room.error_received.connect(func(error: LudportError) -> void: push_warning(error))
	room.closed.connect(func() -> void:
		room = null
		message.text = "You left the room."
		menu.show())


func _process(delta: float) -> void:
	queue_redraw()
	if room == null:
		status.text = ""
		return
	for id: String in waves.keys():
		waves[id] -= delta
		if waves[id] <= 0.0:
			waves.erase(id)
	var way := Input.get_vector("ui_left", "ui_right", "ui_up", "ui_down")
	if way == Vector2.ZERO and Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
		way = (get_global_mouse_position() - position_now).limit_length(20.0) / 20.0
	position_now = (position_now + way * SPEED * delta).clamp(Vector2.ONE * RADIUS, SIZE - Vector2.ONE * RADIUS)
	# Every frame is fine: only what changed is sent, ten times a second. Rounded numbers take less space.
	room.set_mine({"x": snappedf(position_now.x, 0.1), "y": snappedf(position_now.y, 0.1)})
	if Input.is_action_just_pressed("ui_select"):
		waves[room.my_id] = 1.0
		room.send("wave")
	if room.connection == LudportRoom.Connection.CONNECTED:
		status.text = "Room %s · %d of %d players" % [room.code, room.players.size(), room.max_players]
	else:
		status.text = "Reconnecting…"


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, SIZE), Color("#14181f"))
	if room == null:
		return
	for player: LudportPlayer in room.players:
		var at := position_now
		if player.id != room.my_id:
			# smoothed() fills in the frames between two updates.
			var state := room.smoothed(player)
			if not state.has("x") or not state.has("y"):
				continue
			at = Vector2(state.x, state.y)
		var color := Color.from_hsv(player.id.hash() % 360 / 360.0, 0.6, 0.95, 0.4 if player.away else 1.0)
		draw_circle(at, RADIUS, color)
		if waves.has(player.id):
			draw_arc(at, RADIUS + 30.0 * (1.0 - waves[player.id]), 0, TAU, 32, color, 3.0)
		var label := player.name if player.name != "" else "Player"
		var font := ThemeDB.fallback_font
		var width := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 16).x
		draw_string(font, at + Vector2(-width / 2.0, -RADIUS - 8.0), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, Color.WHITE)
