class_name LudportIdentity
extends RefCounted
## Moving this player to another device, as client.identity. For games with saved data.
##
## On the old device [method move_code] gives a short code to type on the new one, where [method redeem] makes that device
## the same player. For a lost device [method recovery_code] gives a long code that the player keeps outside the device.
## Put these in a settings screen and never show a code to other players. A room the player is in keeps the old player:
## leave it before redeem and join again after.

const TRIES := 3

var _client: WeakRef


func _init(client: LudportClient) -> void:
	_client = weakref(client)


## A code for the new device, good for 15 minutes and one use; a new one ends the last one. value is {"code", "expiresAt"}.
func move_code() -> LudportResult:
	return await _call_as_player("POST", "/move-code")


## A new recovery code, shown once; value is the code. Ask the player to keep it outside this device (a password manager,
## or paper), then call [method confirm_recovery_code]. Until then the earlier code keeps working.
func recovery_code() -> LudportResult:
	var r := await _call_as_player("POST", "/recovery-code")
	return LudportResult.good(r.value.recoveryCode) if r.ok else r


## The player has kept the new recovery code: from now on it is the one that works.
func confirm_recovery_code(code: String) -> LudportResult:
	return await _call_as_player("POST", "/recovery-code/confirm", {"recoveryCode": code}, TRIES)


## Makes this device the player that a move or recovery code belongs to. value is {"kind": "move" or "recovery",
## "recoveryCode", "previous"}: after a recovery code, recoveryCode is the player's new one, to show and keep like the
## first; previous is the id of the player this device was before. Both are "" when there is none. When it fails, typing
## the same code again on this device goes on where it stopped.
func redeem(code: String, label := "") -> LudportResult:
	var c: LudportClient = _client.get_ref()
	var wrong := await _ready_to_change()
	if wrong:
		return wrong
	# A join or save that starts now waits, so it can't make another player for this device in the meantime.
	var turn := await c._take_turn()
	var result := await _redeem(c, code, label)
	if turn:
		c._made_player()
	return result


func _redeem(c: LudportClient, code: String, label: String) -> LudportResult:
	# Kept on this device before anything is sent, so the same code typed again after a lost answer or a closed game goes on
	# with the same request. A recovery code is used up only after this device has stored the player, so it is never lost.
	var pending := c._store.read_pending()
	var request: String = pending.get("requestId", "r_" + Crypto.new().generate_random_bytes(16).hex_encode())
	if not c._store.write_pending({"requestId": request}):
		return LudportResult.bad(c._store_error("PLAYER_CREDENTIALS_NOT_SAVED"))
	var body := {"code": code, "requestId": request}
	if label != "":
		body.label = label
	var r := await _call("POST", "/redeem", {}, body, TRIES)
	if not r.ok:
		return r
	var before := c.player_id
	if not c._become(r.value.player):
		return LudportResult.bad(c._store_error("PLAYER_CREDENTIALS_NOT_SAVED"))
	var next: String = r.value.get("recoveryCode", "")
	if r.value.get("completeRequired", false):
		c._store.write_pending({"requestId": request, "saved": true})
		var completed := await _complete(c, request)
		if not completed.ok:
			return completed
		next = completed.value
	c._store.write_pending({})
	return LudportResult.good({"kind": r.value.kind, "recoveryCode": next, "previous": "" if before == c.player_id else before})


## Call this at every start: it finishes a recovery that stopped halfway, for example when the game was closed. value is
## the player's new recovery code, to show and keep, or "" when nothing was waiting.
func resume() -> LudportResult:
	var c: LudportClient = _client.get_ref()
	var wrong := await _ready_to_change()
	if wrong:
		return wrong
	var pending := c._store.read_pending()
	if not pending.get("saved", false) or c.player_id == "":
		return LudportResult.good("")
	var completed := await _complete(c, pending.requestId)
	if completed.ok:
		c._store.write_pending({})
	return completed


## The player's devices. value is {"devices": [{"id", "label", "createdAt", "lastSeenAt", "current"}], "hasRecoveryCode"}.
func devices() -> LudportResult:
	return await _call_as_player("GET", "/devices")


## Removes a device: it can no longer play as this player. The only device can't be removed without a recovery code.
## Removing this device forgets the player here.
func revoke_device(id: String) -> LudportResult:
	var r := await _call_as_player("DELETE", "/devices/" + id.uri_encode())
	if r.ok and r.value.get("current", false):
		(_client.get_ref() as LudportClient)._forget_player()
	return r


## Uses up the typed recovery code and answers the player's next one. Safe to repeat.
func _complete(c: LudportClient, request: String) -> LudportResult:
	var r := await _call("POST", "/redeem/complete", c._player.duplicate(), {"requestId": request}, TRIES)
	return LudportResult.good(r.value.recoveryCode) if r.ok else r


## Why this device can't become another player right now, or null.
func _ready_to_change() -> LudportResult:
	var c: LudportClient = _client.get_ref()
	var wrong := c._not_usable()
	if wrong:
		return wrong
	await c._load_player()
	if not c._store.lasts():
		return LudportResult.bad(c._store_error("PLAYER_STORAGE_BLOCKED"))
	if c._store_problem == "PLAYER_STORAGE_UNAVAILABLE":
		return LudportResult.bad(c._store_error(c._store_problem))
	return null


func _call_as_player(method: String, path: String, body: Variant = null, tries := 1) -> LudportResult:
	var who := await (_client.get_ref() as LudportClient)._data_player()
	return await _call(method, path, who.value, body, tries) if who.ok else who


## tries: more than 1 only where Ludport answers a repeated request the same way.
func _call(method: String, path: String, who: Dictionary, body: Variant, tries: int) -> LudportResult:
	var c: LudportClient = _client.get_ref()
	var headers: Array[String] = []
	if not who.is_empty():
		headers.append("authorization: Player %s:%s" % [who.id, who.secret])
	var last: LudportError
	for attempt: int in tries:
		if attempt > 0:
			await c._sleep(0.3 * pow(2.0, attempt - 1))
		var answer := await c._http(method, "/v1/data/%s/identity%s" % [c.public_key.uri_encode(), path], body, headers)
		last = c._error_in(answer)
		if last == null:
			return LudportResult.good(answer.body)
		if answer.status == 0:
			last = LudportError.new("SAVED_DATA_UNREACHABLE", "Ludport could not be reached, so it is not known whether this went through.", "Try again in a moment. A code that was used anyway can be made again on the other device.", last.details)
		elif answer.status < 500:
			break
		if not c.is_inside_tree():
			break
	return LudportResult.bad(last)
