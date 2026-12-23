class_name LudportSavedData
extends RefCounted
## Saved data, as client.saved_data: this player's own progress, kept by Ludport across rooms, servers and regions, and the
## game's settings that you change in the dashboard. Switch saved data on in the game's settings first.
##
## Load at the title screen and save at milestones (level done, item bought), never every frame. At most 16 KB a key and
## 64 KB a player. Show "Saved" only after the answer. Private to the player, but not cheat-proof.

const Calls := preload("ludport_calls.gd")
const Wire := preload("ludport_wire.gd")
const ROUNDS := 5

var _client: WeakRef


func _init(client: LudportClient) -> void:
	_client = weakref(client)


func _path(scope: String, key := "", rest := "") -> String:
	var c: LudportClient = _client.get_ref()
	return "/v1/data/" + c.public_key.uri_encode() + "/" + scope + ("/" + key.uri_encode() if key != "" else "") + rest


static func _unreachable() -> LudportError:
	return LudportError.new("SAVED_DATA_UNREACHABLE", "Ludport could not be reached, so it is not known whether this was saved.", "Keep the data in the game and save again later with update(), which reads what is stored first. Show 'Saved' only after a save resolves.")


func _call(method: String, path: String, who: Dictionary, body: Variant = null, op := "") -> LudportResult:
	return await Calls.run(_client.get_ref(), method, path, _unreachable(), who, body, op)


func _player() -> LudportResult:
	var c: LudportClient = _client.get_ref()
	return await c._data_player()


static func _missing_is_null(r: LudportResult) -> LudportResult:
	return LudportResult.good(null) if not r.ok and r.error.code == "SAVED_DATA_NOT_FOUND" else r


## What is saved under key. value is null for a new player, else {"value", "version", "canUndo"}.
func load_key(key: String) -> LudportResult:
	var who := await _player()
	return _missing_is_null(await _call("GET", _path("player", key), who.value)) if who.ok else who


## Everything saved for this player. value is a list of {"key", "value", "version"}.
func load_all() -> LudportResult:
	var who := await _player()
	if not who.ok:
		return who
	var r := await _call("GET", _path("player"), who.value)
	return LudportResult.good(r.value.entries) if r.ok else r


## Reads key, passes what is stored to change (null for a new player) and saves what it returns. If another device saved
## first, it reads again and calls change again, so newer progress is never lost. Use this for every save:
## [codeblock]
## await client.saved_data.update("progress", func(old): return {"level": maxi(level, old.level if old else 1)})
## [/codeblock]
## value is {"value", "version", "canUndo"}.
func update(key: String, change: Callable) -> LudportResult:
	var who := await _player()
	if not who.ok:
		return who
	var result: LudportResult
	for attempt: int in ROUNDS:
		var stored := _missing_is_null(await _call("GET", _path("player", key), who.value))
		if not stored.ok:
			return stored
		var next: Variant = change.call(stored.value.value if stored.value else null)
		result = await _save(who.value, key, next, int(stored.value.version) if stored.value else 0)
		if result.ok:
			result.value.value = next
			result.value.canUndo = stored.value != null and result.value.get("undoKept", true)
			return result
		if result.error.code != "SAVED_DATA_VERSION_CONFLICT":
			return result
	return result


## Saves value in place of a version you know (0 for a new key). SAVED_DATA_VERSION_CONFLICT when something newer is
## stored; [method update] handles that for you.
func save_key(key: String, value: Variant, version: int) -> LudportResult:
	var who := await _player()
	return await _save(who.value, key, value, version) if who.ok else who


func _save(who: Dictionary, key: String, value: Variant, version: int) -> LudportResult:
	var clean := Wire.plain(value)
	if clean[0] != "":
		return LudportResult.bad(LudportError.new("INVALID_REQUEST", "\"%s\" was not saved: it %s." % [key, clean[0]], "Save numbers, text, true or false, lists and dictionaries with text keys. For a Vector2 save x and y."))
	return await _call("PUT", _path("player", key), who, {"value": value, "version": version}, Calls.op_id())


## Back to the previous save of key, one step.
func undo(key: String, version: int) -> LudportResult:
	var who := await _player()
	return await _call("POST", _path("player", key, "/undo"), who.value, {"version": version}, Calls.op_id()) if who.ok else who


func delete_key(key: String, version: int) -> LudportResult:
	var who := await _player()
	return await _call("DELETE", _path("player", key, "?version=%d" % version), who.value, null, Calls.op_id()) if who.ok else who


## Deletes everything saved for this player in this game, for a "delete my data" button.
func delete_all() -> LudportResult:
	var who := await _player()
	return await _call("DELETE", _path("player"), who.value, null, Calls.op_id()) if who.ok else who


## One of the game's own settings, the same for every player. value is null when there is none, else {"value", "version"}.
func game_setting(key: String) -> LudportResult:
	return _missing_is_null(await _call("GET", _path("game", key), {}))


## All of the game's own settings. value is a list of {"key", "value", "version"}.
func game_settings() -> LudportResult:
	var r := await _call("GET", _path("game"), {})
	return LudportResult.good(r.value.entries) if r.ok else r
