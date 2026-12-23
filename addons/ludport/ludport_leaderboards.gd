class_name LudportLeaderboards
extends RefCounted
## Global leaderboards, as client.leaderboards: one ranking for the whole game, across rooms, servers and regions. No room
## is needed, so single-player games can use them too. Create a leaderboard first, in the dashboard or through your agent.
##
## Send a score when a run or match ends, not while playing. Scores come from the player's device: fine for casual games,
## not cheat-proof.

const Calls := preload("ludport_calls.gd")

var _client: WeakRef


func _init(client: LudportClient) -> void:
	_client = weakref(client)


func _path(board := "", rest := "") -> String:
	var c: LudportClient = _client.get_ref()
	return "/v1/leaderboards/" + c.public_key.uri_encode() + ("/" + board.uri_encode() if board != "" else "") + rest


static func _unreachable() -> LudportError:
	return LudportError.new("LEADERBOARD_UNREACHABLE", "Ludport could not be reached, so it is not known whether this score was stored.", "Keep the score and send it again later: only a better score changes the leaderboard, so sending it twice is safe.")


## Sends a score. Only a better one than the player's best is stored. Times are milliseconds. name is what everyone sees;
## without it, the client's player_name. value is {"improved", "you": {"rank", "score", "name"}, "entries"}.
func submit(board: String, score: float, name := "") -> LudportResult:
	var c: LudportClient = _client.get_ref()
	var who := await c._data_player()
	if not who.ok:
		if who.error.code == "SAVED_DATA_OFF":
			return LudportResult.bad(LudportError.new("LEADERBOARDS_OFF", "Leaderboards are not open for this game.", "Create a leaderboard first (dashboard, or manage_leaderboards with action: 'create')."))
		return who
	var body := {"score": score}
	var shown := name if name != "" else c.player_name
	if shown != "":
		body.name = shown
	return await Calls.run(c, "POST", _path(board, "/scores"), _unreachable(), who.value, body, Calls.op_id())


## The best scores, 100 at most, and this player's own place. value is {"board", "top": [{"rank", "name", "score", "you"}],
## "you"}: "you" is only in the row of this player, and value.you is null without a score.
func top(board: String, limit := 10, offset := 0) -> LudportResult:
	var c: LudportClient = _client.get_ref()
	return await Calls.run(c, "GET", _path(board, "?limit=%d&offset=%d" % [limit, offset]), _unreachable(), await c._known_player())


## This player's place, or null without a score.
func me(board: String) -> LudportResult:
	var c: LudportClient = _client.get_ref()
	if (await c._known_player()).is_empty():
		return LudportResult.good(null)
	var r := await top(board, 1)
	return LudportResult.good(r.value.you) if r.ok else r


## The game's leaderboards. value is a list.
func list() -> LudportResult:
	var r := await Calls.run(_client.get_ref(), "GET", _path(), _unreachable())
	return LudportResult.good(r.value.leaderboards) if r.ok else r


## Removes this player's scores from every leaderboard of the game, for a "delete my data" button. value is how many.
func remove_mine() -> LudportResult:
	var c: LudportClient = _client.get_ref()
	var who := await c._known_player()
	if who.is_empty():
		return LudportResult.good(0)
	var r := await Calls.run(c, "DELETE", _path("", "/player"), _unreachable(), who)
	return LudportResult.good(int(r.value.removed)) if r.ok else r
