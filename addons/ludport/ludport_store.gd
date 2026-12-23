extends RefCounted
## Where this device keeps its player: one small file per game in user://ludport. Internal. The same rules as every
## Ludport library: only "nothing saved" may lead to a new player. A file that can't be read or is damaged never does,
## and what is stored stays as it is.
##
## Two copies of the game that run at the same time on one computer (Godot's "Run Multiple Instances", two browser tabs)
## are two players: the first copy uses the first file, the second copy the second, and so on.

enum State { FOUND, MISSING, UNREADABLE, UNAVAILABLE }

const DIR := "user://ludport"
const MAX_SLOTS := 16

## What holds a slot for this copy of the game, by slot name. Kept until the game ends.
static var _locks := {}
static var _in_use := {}

var _name: String
var _slot := -1


## The file for this copy of the game. Waits for the browser in a web build.
func claim(tree: SceneTree, public_key: String) -> void:
	# First the slots this copy already holds: a later client stays the same player, also when another copy has quit.
	for held: bool in [true, false]:
		for slot: int in MAX_SLOTS:
			var name := public_key.validate_filename() + ("" if slot == 0 else ".%d" % slot)
			if _in_use.has(name) or (held and not _locks.has(name)):
				continue
			_in_use[name] = true
			if _locks.has(name) or await _lock(tree, name):
				_name = name
				_slot = slot
				return
			_in_use.erase(name)


func release() -> void:
	_in_use.erase(_name)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_in_use.erase(_name)


static func _lock(tree: SceneTree, name: String) -> bool:
	if OS.has_feature("web"):
		return await _lock_in_browser(tree, name)
	if OS.has_feature("mobile"):
		return true
	# An open port on this computer, reachable only from it, tells copies apart and is free again however the game ends.
	var port := 23000 + ("ludport " + name).hash() % 9000
	var server := TCPServer.new()
	if server.listen(port, "127.0.0.1") == OK:
		_locks[name] = server
		return true
	# Refused although nobody has it (a sandboxed app, a reserved port): then there are no copies to tell apart.
	var probe := StreamPeerTCP.new()
	if probe.connect_to_host("127.0.0.1", port) != OK:
		return true
	var until := Time.get_ticks_msec() + 3000
	while Time.get_ticks_msec() < until:
		# Before poll(): the other copy hangs up as soon as it has answered.
		if probe.get_status() == StreamPeerTCP.STATUS_CONNECTED:
			return false
		probe.poll()
		if probe.get_status() == StreamPeerTCP.STATUS_CONNECTED:
			return false
		if probe.get_status() != StreamPeerTCP.STATUS_CONNECTING:
			# Or the copy that had it has just quit.
			if server.listen(port, "127.0.0.1") == OK:
				_locks[name] = server
			return true
		await tree.process_frame
	return true


## Takes the calls of copies that ask whether this one is still here. Only a few can wait, and when no more fit, the next
## copy would think that nobody is here and become the same player.
static func answer_other_copies() -> void:
	for lock: Variant in _locks.values():
		if lock is TCPServer:
			while lock.is_connection_available():
				lock.take_connection()


static func _lock_in_browser(tree: SceneTree, name: String) -> bool:
	var key := JSON.stringify("ludport." + name)
	JavaScriptBridge.eval("""(() => {
		const held = (window.__ludportGodot ??= {});
		if (!navigator.locks) { held[%s] = 1; return; }
		navigator.locks.request(%s, { ifAvailable: true }, (lock) => {
			held[%s] = lock ? 1 : 2;
			return lock ? new Promise(() => {}) : undefined;
		}).catch(() => { held[%s] = 1; });
	})()""" % [key, key, key, key], true)
	var until := Time.get_ticks_msec() + 2000
	while Time.get_ticks_msec() < until:
		var answer: Variant = JavaScriptBridge.eval("(window.__ludportGodot || {})[%s] || 0" % key, true)
		if answer != null and int(answer) > 0:
			if int(answer) == 1:
				_locks[name] = true
			return int(answer) == 1
		await tree.process_frame
	return true


## False when what is saved here is gone at the next start: a browser without site storage, or every slot is taken.
func lasts() -> bool:
	return _slot >= 0 and OS.is_userfs_persistent()


func _path(suffix := "") -> String:
	return "%s/%s%s.json" % [DIR, _name, suffix]


## Returns the state and, when found, {"id", "secret"}.
func read(suffix := "") -> Array:
	if _slot < 0 or not FileAccess.file_exists(_path(suffix)):
		return [State.MISSING, null]
	var file := FileAccess.open(_path(suffix), FileAccess.READ)
	if file == null:
		return [State.UNAVAILABLE, null]
	var json := JSON.new()
	if json.parse(file.get_as_text()) != OK or not json.data is Dictionary:
		return [State.UNREADABLE, null]
	var found: Dictionary = json.data
	if not found.get("id") is String or not found.get("secret") is String or found.id == "" or found.secret == "":
		return [State.UNREADABLE, null]
	return [State.FOUND, {"id": found.id, "secret": found.secret}]


## Saves the player and reads it back; false when it didn't stick.
func write(player: Dictionary, suffix := "") -> bool:
	var kept := {"id": player.id, "secret": player.secret}
	if not _write(kept, suffix):
		return false
	var back := read(suffix)
	return back[0] == State.FOUND and back[1] == kept


## Forgets the player on this device.
func erase() -> void:
	DirAccess.remove_absolute(_path())


## Keeps a copy of a damaged file, because a player who recovers with a code writes over it.
func keep_damaged() -> void:
	DirAccess.copy_absolute(_path(), _path(".damaged"))


## A code redemption that hasn't finished: {"requestId", "saved"}, never the code itself. {} when there is none.
func read_pending() -> Dictionary:
	if _slot < 0 or not FileAccess.file_exists(_path(".redeem")):
		return {}
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(_path(".redeem"))) != OK or not json.data is Dictionary:
		return {}
	return json.data if json.data.get("requestId") is String else {}


## {} when it has finished.
func write_pending(pending: Dictionary) -> bool:
	if pending.is_empty():
		DirAccess.remove_absolute(_path(".redeem"))
		return true
	return _write(pending, ".redeem") and read_pending() == pending


## The file is replaced in one go, so a crash halfway leaves the old one.
func _write(what: Dictionary, suffix: String) -> bool:
	if _slot < 0:
		return false
	DirAccess.make_dir_recursive_absolute(DIR)
	var path := _path(suffix)
	var file := FileAccess.open(path + ".new", FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(JSON.stringify(what))
	file.close()
	if OS.has_feature("linux") or OS.has_feature("macos"):
		FileAccess.set_unix_permissions(path + ".new", FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)
	return DirAccess.rename_absolute(path + ".new", path) == OK
