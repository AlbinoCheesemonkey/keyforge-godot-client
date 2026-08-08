extends Node
## Phase 4 smoke test, extended to prove Godot itself (not a helper script)
## can drive the whole flow through to a live game-node connection:
## connect to the bridge -> log in over HTTP -> authenticate the lobby ->
## create a game -> select a deck -> wait for a second player (driven by a
## throwaway Node.js "partner" script during testing) -> start the game ->
## receive the handoff -> confirm the bridge opened the game-node connection
## -> receive a live gamestate.
##
## This does NOT yet do anything with the gamestate's contents - that's
## Phase 5 territory. Here we only prove the event arrives and is valid JSON.

const LOBBY_HTTP_URL := "http://localhost:4000"
const BRIDGE_WS_URL := "ws://localhost:9700"
const TEST_USERNAME := "test0"
const TEST_PASSWORD := "password"

## If true, quits automatically once the test finishes (or times out) -
## useful for running this scene headless (`godot --headless`) as a check.
@export var auto_quit_for_testing: bool = true

@onready var _http_request: HTTPRequest = $LoginRequest


func _ready() -> void:
	BridgeClient.connection_error.connect(_on_bridge_connection_error)
	BridgeClient.bridge_event.connect(func(event_name, args): print("[Main] [debug] bridge event '%s': %s" % [event_name, JSON.stringify(args)]))
	BridgeClient.lobby_event.connect(func(event_name, _args): print("[Main] [debug] lobby event '%s'" % event_name))
	BridgeClient.game_event.connect(func(event_name, _args): print("[Main] [debug] game event '%s'" % event_name))

	if auto_quit_for_testing:
		get_tree().create_timer(30.0).timeout.connect(func():
			push_error("[Main] test timed out after 30s")
			get_tree().quit(1)
		)

	_run_test()


func _run_test() -> void:
	print("[Main] connecting to bridge at %s ..." % BRIDGE_WS_URL)
	BridgeClient.connect_to_bridge(BRIDGE_WS_URL)
	await BridgeClient.connected
	print("[Main] connected to bridge")

	var token: String = await _login()
	print("[Main] login succeeded")

	var deck_id: int = await _fetch_first_deck_id(token)
	print("[Main] using deck id %d" % deck_id)

	BridgeClient.send_lobby("authenticate", [token])
	# Give the lobby connection a moment to finish authenticating before we
	# start issuing commands that require socket.user to be set.
	await get_tree().create_timer(1.0).timeout

	# Defensive: if a previous, incomplete test run left this account sitting
	# in an unfinished pending game, "newgame" would silently no-op (the
	# server only lets a user own one pending game at a time). Leaving any
	# such game first is harmless even if there wasn't one.
	BridgeClient.send_lobby("leavegame")
	await get_tree().create_timer(0.5).timeout

	print("[Main] creating a new game...")
	BridgeClient.send_lobby("newgame", [{
		"gameType": "casual",
		"gameFormat": "keyforge",
		"gamePrivate": false,
		"quickJoin": false
	}])
	var game_id: String = await _wait_for_own_new_game()
	print("[Main] game created: %s" % game_id)

	BridgeClient.send_lobby("selectdeck", [game_id, deck_id, false])
	print("[Main] deck selected, waiting for a second player to join and pick a deck...")
	# Mirrors the fixed-delay approach used in the earlier Node.js end-to-end
	# test - good enough for a smoke test; a real client would instead watch
	# "updategame" until both players have a deck selected.
	await get_tree().create_timer(4.0).timeout

	print("[Main] starting the game...")
	BridgeClient.send_lobby("startgame", [game_id])

	var handoff_args: Array = await _wait_for_lobby_event("handoff")
	print("[Main] handoff received for game node '%s'" % handoff_args[0].get("name"))

	await _wait_for_bridge_event("game-connected")
	print("[Main] bridge connected to the game node")

	var gamestate_args: Array = await _wait_for_game_event("gamestate")
	print("[Main] received gamestate (%d top-level keys)" % gamestate_args[0].keys().size())
	print("[Main] SUCCESS: Godot drove the full flow through to a live game-node connection")

	if auto_quit_for_testing:
		get_tree().quit()


func _login() -> String:
	var headers := ["Content-Type: application/json"]
	var body := JSON.stringify({"username": TEST_USERNAME, "password": TEST_PASSWORD})
	_http_request.request(LOBBY_HTTP_URL + "/api/account/login", headers, HTTPClient.METHOD_POST, body)
	var result: Array = await _http_request.request_completed
	var response_code: int = result[1]
	var body_bytes: PackedByteArray = result[3]

	if response_code != 200:
		push_error("[Main] login failed with HTTP status %d: %s" % [response_code, body_bytes.get_string_from_utf8()])
		get_tree().quit(1)
		return ""

	var parsed = JSON.parse_string(body_bytes.get_string_from_utf8())
	if parsed == null or not parsed.has("token"):
		push_error("[Main] login response had no token: %s" % body_bytes.get_string_from_utf8())
		get_tree().quit(1)
		return ""

	return parsed["token"]


func _fetch_first_deck_id(token: String) -> int:
	var headers := ["Authorization: Bearer %s" % token]
	_http_request.request(LOBBY_HTTP_URL + "/api/decks?page=1&pageSize=10", headers, HTTPClient.METHOD_GET)
	var result: Array = await _http_request.request_completed
	var response_code: int = result[1]
	var body_bytes: PackedByteArray = result[3]

	if response_code != 200:
		push_error("[Main] fetching decks failed with HTTP status %d: %s" % [response_code, body_bytes.get_string_from_utf8()])
		get_tree().quit(1)
		return -1

	var parsed = JSON.parse_string(body_bytes.get_string_from_utf8())
	var decks: Array = parsed.get("decks", [])
	if decks.is_empty():
		push_error("[Main] no decks found for %s" % TEST_USERNAME)
		get_tree().quit(1)
		return -1

	return decks[0]["id"]


func _wait_for_lobby_event(target_event: String) -> Array:
	while true:
		var received: Array = await BridgeClient.lobby_event
		if received[0] == target_event:
			return received[1]
	return []


func _wait_for_bridge_event(target_event: String) -> Array:
	while true:
		var received: Array = await BridgeClient.bridge_event
		if received[0] == target_event:
			return received[1]
	return []


func _wait_for_game_event(target_event: String) -> Array:
	while true:
		var received: Array = await BridgeClient.game_event
		if received[0] == target_event:
			return received[1]
	return []


func _wait_for_own_new_game() -> String:
	while true:
		var args: Array = await _wait_for_lobby_event("newgame")
		var games: Array = args[0]
		for g in games:
			if g.get("owner") == TEST_USERNAME:
				return g.get("id")
	return ""


func _on_bridge_connection_error(reason: String) -> void:
	push_error("[Main] bridge connection error: %s" % reason)
	get_tree().quit(1)
