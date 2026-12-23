extends SceneTree
## A second copy of the game, started by live.gd: joins once and prints its player.


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var client := LudportClient.new()
	client.public_key = OS.get_environment("LUDPORT_TEST_PUBLIC_KEY")
	client.base_url = OS.get_environment("LUDPORT_TEST_BASE_URL")
	client.test = true
	root.add_child(client)
	var joined := await client.join()
	print("PLAYER ", joined.room.my_id if joined.ok else str(joined.error))
	quit()
