extends RefCounted
## Saved data and leaderboard calls with retries. Internal.
##
## Network failures, a busy Ludport and rate limits are tried again with the same operation id, so a change that was stored
## but whose answer was lost is answered again instead of stored twice.

const RETRYABLE: Array[String] = ["SAVED_DATA_BUSY", "SAVED_DATA_RATE_LIMITED", "LEADERBOARD_BUSY", "LEADERBOARD_RATE_LIMITED"]
const ATTEMPTS := 5
const TIMEOUT := 10.0


static func op_id() -> String:
	return "op_" + Crypto.new().generate_random_bytes(16).hex_encode()


## who: the player the call is for, {} for none. One player for the whole call, retries included.
static func run(client: LudportClient, method: String, path: String, unreachable: LudportError, who := {}, body: Variant = null, op := "") -> LudportResult:
	var wrong := client._not_usable()
	if wrong:
		return wrong
	var headers: Array[String] = []
	if not who.is_empty():
		headers.append("authorization: Player %s:%s" % [who.id, who.secret])
	if op != "":
		headers.append("idempotency-key: " + op)
	var last := unreachable
	for attempt: int in ATTEMPTS:
		var answer := await client._http(method, path, body, headers, TIMEOUT)
		var error := client._error_in(answer)
		if error == null:
			return LudportResult.good(answer.body)
		if answer.status > 0 and answer.status < 500 and not error.code in RETRYABLE:
			return LudportResult.bad(error)
		last = error if error.code in RETRYABLE else unreachable
		if attempt == ATTEMPTS - 1 or not client.is_inside_tree():
			break
		var after := float(error.details.get("retryAfterSeconds", 0.0))
		for header: String in answer.get("headers", []):
			if header.to_lower().begins_with("retry-after:"):
				after = header.get_slice(":", 1).to_float()
		await client._sleep(maxf(minf(8.0, 0.25 * pow(2.0, attempt)) * randf_range(0.5, 1.0), minf(after, 30.0)))
	return LudportResult.bad(last)
