class_name LudportError
extends RefCounted
## Something that went wrong: a stable code, a message and a fix for you, and a sentence for players.
## Codes are listed at https://docs.ludport.com/help/errors/.

## Stable code, such as "ROOM_FULL".
var code: String
## What happened, for the developer.
var message: String
## What to do about it, for the developer.
var fix: String
## A sentence you can show players: no codes, no jargon.
var player_message: String
## Extra facts from Ludport, such as currentVersion on SAVED_DATA_VERSION_CONFLICT.
var details: Dictionary
## True when the room, the game or the servers are full: let the player try again later.
var is_capacity: bool:
	get:
		return code in CAPACITY_CODES
## False when joining again can't help: the game is gone, or this copy of it is too old.
var is_retryable: bool:
	get:
		return not code in PERMANENT_CODES

const TRY_AGAIN := "Couldn't connect to the game. Try again in a moment."
const FULL := "This game is full right now. Try again soon."

# The same sentences in every Ludport library.
const PLAYER_MESSAGES := {
	"HELLO_REQUIRED": TRY_AGAIN,
	"HELLO_TIMEOUT": TRY_AGAIN,
	"UNSUPPORTED_VERSION": "This version of the game is out of date. Please update or reload it.",
	"TOKEN_INVALID": TRY_AGAIN,
	"TOKEN_REUSED": TRY_AGAIN,
	"TRANSPORT_NOT_ALLOWED": TRY_AGAIN,
	"ROOM_FULL": "This room is full. Try another room.",
	"GAME_AT_CAPACITY": FULL,
	"TURN_MISSED": "You weren't there when it was your turn. Join again to get back in line.",
	"PLAYER_AUTH_FAILED": TRY_AGAIN,
	"PLAYER_STORAGE_UNAVAILABLE": "Couldn't read your saved player right now. Try again in a moment.",
	"PLAYER_STORAGE_UNREADABLE": "Your saved player on this device is damaged. Don't start over: move your progress with a recovery code from another device.",
	"PLAYER_CREDENTIALS_NOT_SAVED": "Couldn't save your player on this device, so nothing changed. Try again in a moment.",
	"PLAYER_STORAGE_REQUIRED": "This game can't move your progress on this device right now. Your code was not used.",
	"PLAYER_CHANGED": "The player changed while saving. Try again.",
	"WORLD_UNAVAILABLE": TRY_AGAIN,
	"WORLD_LIMIT_REACHED": "This game has reached its limit of saved rooms. Join an existing room instead.",
	"TOO_MANY_NEW_PLAYERS": "Too many players joined from your network. Try again later.",
	"TOO_MANY_CONNECTIONS": "Too many players are connected from your network. Try again later.",
	"GAME_NOT_FOUND": "This game isn't available right now.",
	"NODE_UNAVAILABLE": TRY_AGAIN,
	"ACCOUNT_PLAYER_LIMIT": FULL,
	"QUOTA_EXCEEDED": FULL,
	"ACCOUNT_SUSPENDED": "This game isn't available right now.",
	"SERVER_AT_CAPACITY": FULL,
	"CONNECTIONS_PAUSED": "The game is under short maintenance. Try again in a few minutes.",
	"GAME_ARCHIVED": "This game isn't available right now.",
	"SERVER_MAINTENANCE": "Reconnecting to the game…",
	"REGION_UNAVAILABLE": FULL,
	"REGION_NOT_ALLOWED": TRY_AGAIN,
	"ROOM_ON_OTHER_SERVER": TRY_AGAIN,
	"NETWORK_UNAVAILABLE": "No internet connection. Check your connection and try again.",
	"NETWORK_BLOCKED": TRY_AGAIN,
	"PLAYER_IDLE": "You were away for a while, so the game disconnected you. Rejoin to keep playing.",
}
const CAPACITY_CODES: Array[String] = [
	"ROOM_FULL", "GAME_AT_CAPACITY", "ACCOUNT_PLAYER_LIMIT", "SERVER_AT_CAPACITY", "QUOTA_EXCEEDED",
	"CONNECTIONS_PAUSED", "REGION_UNAVAILABLE",
]
const PERMANENT_CODES: Array[String] = [
	"GAME_NOT_FOUND", "GAME_ARCHIVED", "ACCOUNT_SUSPENDED", "UNSUPPORTED_VERSION", "TRANSPORT_NOT_ALLOWED",
	"INVALID_REQUEST", "NETWORK_BLOCKED", "PLAYER_IDLE", "WORLD_LIMIT_REACHED",
]


func _init(p_code := "UNKNOWN", p_message := "", p_fix := "", p_details := {}) -> void:
	code = p_code
	message = p_message
	fix = p_fix
	details = p_details
	player_message = PLAYER_MESSAGES.get(p_code, TRY_AGAIN)


func _to_string() -> String:
	return "%s: %s Fix: %s" % [code, message, fix]
