class_name LudportResult
extends RefCounted
## The answer to a call that asks Ludport something: check ok, then read value or error.
## [codeblock]
## var joined := await client.join({"room": "FRIENDS"})
## if not joined.ok:
##     label.text = joined.error.player_message
##     return
## room = joined.room
## [/codeblock]

## True when it worked.
var ok: bool:
	get:
		return error == null
## What Ludport answered; what it holds is described at each call.
var value: Variant
## Why it didn't work; null when it did.
var error: LudportError
## After [method LudportClient.join]: the room.
var room: LudportRoom:
	get:
		return value as LudportRoom


static func good(p_value: Variant) -> LudportResult:
	var r := LudportResult.new()
	r.value = p_value
	return r


static func bad(p_error: LudportError) -> LudportResult:
	var r := LudportResult.new()
	r.error = p_error
	return r
