extends Node
## Live-game viewer for Phase 5's milestone: a human plays a real game, and
## this scene's Board child displays it as it happens.
##
## Reuses the same connect -> login -> lobby -> handoff flow Main.gd proved
## out in Phase 4, but does not quit after the first gamestate - it stays
## connected and calls Board.render() on every "gamestate" event the bridge
## forwards, which is now always a complete state (see bridge.js: it applies
## keyteki's jsondiffpatch diffs itself before forwarding).
##
## Two modes, see the `spectate` export for the full reasoning:
##   spectate = true  (default) - log in as `admin`, watch a game two humans
##       are playing. Godot is never asked to act, so a whole game can be
##       played out. HOW TO RUN: start this scene, then in TWO browser tabs
##       log in as test0 and test1, create a game in one, join from the
##       other, start it, and play both sides. Godot picks it up by itself
##       as soon as the game reports started.
##   spectate = false - occupy test0's seat and auto-confirm the three setup
##       prompts. Proves the click protocol works, but CANNOT play a whole
##       game: Godot deadlocks the match when its own turn arrives.

const LOBBY_HTTP_URL := "http://localhost:4000"
const BRIDGE_WS_URL := "ws://localhost:9700"
const BRIDGE_PORT := 9700
const TEST_PASSWORD := "password"

## SPECTATE (default) is the mode that actually lets a whole game be played.
## Occupying a player seat does not: KeyForge alternates turns, Godot cannot
## click anything yet (that is Phase 6), so a Godot-held seat deadlocks the
## game the moment its turn arrives - which is exactly what happened the
## first time this scene was run against a real match. A spectator is never
## asked to act, so a human can play both seats in two browser tabs and
## Godot just watches, which is what "verify the data populates correctly"
## actually needs.
##
## Set false to go back to occupying test0's seat (auto-confirming only the
## setup prompts) - kept because it is genuinely useful for testing the
## click protocol that Phase 6 will build on.
@export var spectate: bool = true

## Spectating needs an account that is NOT one of the two players, since the
## lobby refuses to let a user watch a game they are already in
## (onWatchGame, server/lobby.js:643). `admin` also has canManageGames, which
## bypasses the allowSpectators check entirely (pendinggame.js:159), so it
## can watch a game however the humans set it up.
const SPECTATOR_USERNAME := "admin"
const PLAYER_USERNAME := "test0"

## Which seat is drawn at the BOTTOM of the board while spectating. Falls
## back to whichever player the state lists first if this name is not in the
## game - see board.gd's _identify_players.
@export var perspective_username: String = "test0"

@onready var _http_request: HTTPRequest = $LoginRequest
@onready var _board: Node2D = $Board

## Counts board redraws, purely so the terminal shows the thing working -
## "gamestate #7" ticking up after each action is the clearest possible
## signal that live updates are arriving and being rendered.
var _update_count: int = 0

## The ONLY prompts this scene will answer by itself. KeyForge's setup phase
## (server/game/gamesteps/setup/setupphase.js) runs three prompts that BOTH
## players must answer before any cards are dealt - so with no interactivity
## built yet (that is Phase 6), a Godot-occupied seat deadlocks the game at
## "waiting for opponent to indicate they are ready" and a live board can
## never be reached at all. This whitelist is deliberately exact rather than
## a general "click the first button" rule: outside these three titles
## nothing is ever clicked, so real gameplay decisions are never made on the
## player's behalf by accident.
const AUTO_CONFIRM_PROMPTS := {
	"First Player": true,   # buttons: each player name, plus "random"
	"Start Game": true,     # buttons: just "Start the Game"
	"Mulligan": true        # buttons: "Keep Hand", "Mulligan" - takes the first
}

## Guards against answering the same prompt twice if two gamestates arrive
## before the server has processed our click.
var _last_auto_confirmed: String = ""

## False until the bridge reports a game-node connection. Guards every
## outbound click - see the connection in _ready.
var _game_ready: bool = false


func _ready() -> void:
	# The log has never been exercised against a real, scrolling game before -
	# this is the point of the test, so it is forced on here rather than left
	# at Board's own default.
	_board.show_log = true

	BridgeClient.connection_error.connect(func(reason: String) -> void:
		push_error("[LiveGame] bridge connection error: %s" % reason)
	)
	BridgeClient.game_event.connect(_on_game_event)
	# The board reports clicks without knowing anything about the network -
	# this is where a click actually becomes a game-node command.
	_board.button_pressed.connect(_send_button)
	_board.card_clicked.connect(_send_card_click)
	_board.menu_item_chosen.connect(_send_menu_item)
	# The board can be clicked from the moment it draws, which is BEFORE the
	# game-node connection exists (it renders a leftover state while the lobby
	# is still setting the match up). Sending then makes the bridge complain
	# and dumps a GDScript backtrace, so clicks are simply dropped until there
	# is somewhere to send them.
	BridgeClient.bridge_event.connect(func(event_name: String, _args: Array) -> void:
		if event_name == "game-connected":
			_game_ready = true
		elif event_name == "game-disconnected":
			_game_ready = false
	)

	if spectate:
		_board.perspective_username = perspective_username
		_run_spectate()
	else:
		_run_setup()


## Fires for every event on the game-node connection, not just "gamestate" -
## everything else (prompts, chat, etc.) is irrelevant to rendering and
## ignored here.
func _on_game_event(event_name: String, args: Array) -> void:
	if event_name == "gamestate":
		_update_count += 1
		print("[LiveGame] gamestate #%d received - redrawing board" % _update_count)
		_board.render(args[0])
		# Spectators are never prompted, and must never answer on a real
		# player's behalf even if a prompt appears in the state they can see.
		if not spectate:
			_maybe_auto_confirm(args[0])


## Watches a game two humans are playing, rather than sitting in a seat.
## See the `spectate` export for why this is the mode that actually works.
func _run_spectate() -> void:
	await _ensure_bridge()
	print("[LiveGame] connecting to bridge at %s ..." % BRIDGE_WS_URL)
	BridgeClient.connect_to_bridge(BRIDGE_WS_URL)
	await BridgeClient.connected
	print("[LiveGame] connected to bridge")

	var token: String = await _login(SPECTATOR_USERNAME)
	print("[LiveGame] logged in as %s (spectator)" % SPECTATOR_USERNAME)

	BridgeClient.send_lobby("authenticate", [token])
	await get_tree().create_timer(1.0).timeout

	print("[LiveGame] waiting for a STARTED game to watch - set one up in two browser tabs")
	var game_id: String = await _wait_for_started_game()
	print("[LiveGame] watching game %s" % game_id)

	# Only a game that has already STARTED hands a spectator off to the game
	# node; onWatchGame (server/lobby.js:643) sends the lobby's own pending
	# gamestate instead when it has not, which carries no board at all.
	BridgeClient.send_lobby("watchgame", [game_id])

	await _wait_for_bridge_event("game-connected")
	print("[LiveGame] connected to the game node - rendering live gamestate as it arrives")


## Blocks until some game in the lobby's list reports started == true.
## Watches every event that carries game summaries: "games" is the full list
## sent on connect, "newgame"/"updategame" are the incremental broadcasts.
func _wait_for_started_game() -> String:
	while true:
		var received: Array = await BridgeClient.lobby_event
		var event_name: String = received[0]
		if not event_name in ["games", "newgame", "updategame"]:
			continue
		if (received[1] as Array).is_empty():
			continue
		var payload: Variant = received[1][0]
		# broadcastGameMessage sends an ARRAY of summaries; be tolerant of a
		# single object too rather than assuming which one arrived.
		var games: Array = payload if payload is Array else [payload]
		for game: Dictionary in games:
			if game.get("started", false):
				return str(game.get("id", ""))
	return ""


## Answers a setup-phase prompt on this player's behalf - see
## AUTO_CONFIRM_PROMPTS for why this narrow exception exists and why it is a
## whitelist rather than a general rule.
##
## Clicking a prompt button means emitting the game-node event literally
## named "game", whose FIRST argument is the command and the rest are its
## arguments (onGameMessage, server/gamenode/gameserver.js:618, which then
## calls game[command](username, ...args)). The command is already on the
## button when it reaches us - uiprompt.js:42 defaults it to "menuButton" -
## so this passes through exactly what the stock client's button handler
## passes (ActivePlayerPrompt.jsx:188), no field invented locally.
func _maybe_auto_confirm(state: Dictionary) -> void:
	# The prompt fields ride on the perspective player's own entry, which is
	# the one carrying a "deck" pile (the same asymmetry board.gd uses to
	# tell the two players apart).
	var me: Dictionary = {}
	for player: Dictionary in state.get("players", {}).values():
		if (player.get("cardPiles", {}) as Dictionary).has("deck"):
			me = player
			break
	if me.is_empty():
		return

	var prompt_title := str(me.get("promptTitle", ""))
	if not AUTO_CONFIRM_PROMPTS.has(prompt_title):
		return

	var buttons: Variant = me.get("buttons")
	if not (buttons is Array) or (buttons as Array).is_empty():
		return

	var button: Dictionary = buttons[0]
	var signature := "%s/%s" % [prompt_title, button.get("text", "")]
	if signature == _last_auto_confirmed:
		return
	_last_auto_confirmed = signature

	print("[LiveGame] auto-confirming setup prompt '%s' -> '%s'" % [prompt_title, button.get("text", "")])
	_send_button(button)


## Turns a raw button dict (as it arrives on the wire) into the click itself.
## See the comment on _maybe_auto_confirm for why this is the whole protocol:
## the game-node event is "game", whose first argument is the command and the
## rest its arguments (onGameMessage, server/gamenode/gameserver.js:618).
func _send_button(button: Dictionary) -> void:
	if not _game_ready:
		return
	print("[LiveGame] sending button '%s' (arg=%s)" % [button.get("text", ""), button.get("arg")])
	BridgeClient.send_game("game", [
		button.get("command", "menuButton"),
		button.get("arg"),
		button.get("uuid"),
		button.get("method")
	])


## A card click is its own, simpler message - not a "game" command with a
## command/arg/uuid/method tuple like a button. The stock client sends it as
## sendGameMessage('cardClicked', card.uuid) (GameBoard.jsx), which the
## socket middleware turns into socket.emit('game', 'cardClicked', card.uuid)
## - so the bridge's ["game", [command, ...args]] shape becomes
## ["cardClicked", uuid] here, not the button tuple. The server (game.js
## cardClicked -> this.pipeline.handleCardClicked) works out from context
## whether that means "play this", "reap with this creature", "select this as
## a target", etc. - Godot never needs to know which.
func _send_card_click(uuid: String) -> void:
	if not _game_ready:
		return
	print("[LiveGame] card clicked: %s" % uuid)
	BridgeClient.send_game("game", ["cardClicked", uuid])


## A card's ability-menu entry. Its own command, again taking the card's uuid
## as the first argument and the raw menu item as the second - the stock
## client sends exactly `sendGameMessage('menuItemClick', card.uuid, menuItem)`
## (GameBoard.jsx:253), which the server hands to game.menuItemClick
## (game.js:475). Nothing is reshaped here; the item goes over as it arrived.
func _send_menu_item(uuid: String, item: Dictionary) -> void:
	if not _game_ready:
		return
	print("[LiveGame] menu item '%s' on %s" % [item.get("text", ""), uuid])
	BridgeClient.send_game("game", ["menuItemClick", uuid, item])


func _run_setup() -> void:
	await _reset_server()
	await _ensure_bridge()
	print("[LiveGame] connecting to bridge at %s ..." % BRIDGE_WS_URL)
	BridgeClient.connect_to_bridge(BRIDGE_WS_URL)
	await BridgeClient.connected
	print("[LiveGame] connected to bridge")

	var token: String = await _login(PLAYER_USERNAME)
	print("[LiveGame] login succeeded")

	var deck_id: int = await _fetch_first_deck_id(token)
	print("[LiveGame] using deck id %d" % deck_id)

	BridgeClient.send_lobby("authenticate", [token])
	# Give the lobby connection a moment to finish authenticating before
	# issuing commands that require socket.user to be set.
	await get_tree().create_timer(1.0).timeout

	# Defensive: a previous, incomplete run can leave this account sitting in
	# an unfinished pending game, which would make "newgame" silently no-op.
	BridgeClient.send_lobby("leavegame")
	await get_tree().create_timer(0.5).timeout

	print("[LiveGame] creating a new game...")
	# gameFormat MUST be one of the client's real formats (normal, unchained,
	# sealed, reversal, adaptive-bo1, alliance - see GameFormats.jsx), NOT
	# "keyforge". The server happily accepts any string, but the browser
	# lobby filters the list with
	#   if (!gameFilter[game.gameFormat] || !gameFilter[game.gameType])
	# (GameList.jsx:161), and gameFilter has no key for an unknown format, so
	# undefined -> falsy -> the game is silently skipped from the rendered
	# list. The symptom is maddening rather than obvious: the lobby header
	# counts "1 game" (that count is unfiltered) while showing no rows at
	# all, and the game is perfectly real and joinable the whole time.
	# gameType must likewise stay one of beginner/casual/competitive.
	BridgeClient.send_lobby("newgame", [{
		"gameType": "casual",
		"gameFormat": "normal",
		"gamePrivate": false,
		"quickJoin": false
	}])
	var game_id: String = await _wait_for_own_new_game()
	print("[LiveGame] game created: %s" % game_id)

	BridgeClient.send_lobby("selectdeck", [game_id, deck_id, false])
	print("[LiveGame] deck selected")
	# The bot is started HERE, not at launch: it joins the first game it can
	# find, so it has to come up after the game exists or it finds nothing and
	# gives up. This is the same ordering test-game.sh had to get right.
	_start_partner_bot()

	# NOT a fixed wait: onStartGame (server/lobby.js) only checks that every
	# player CURRENTLY IN THE GAME has a deck - it never checks the player
	# count is 2. So a fixed delay is a real race, not just an ergonomics
	# issue: if it elapses before a second player has joined, startgame
	# happily starts a solo game (vacuously true - nobody without a deck to
	# find), which immediately vanishes from the joinable game list. Waiting
	# for actual confirmation - 2 players, both with a deck - has no such
	# race regardless of how long a human takes to click through the browser.
	await _wait_for_second_player_ready(game_id)

	print("[LiveGame] starting the game...")
	BridgeClient.send_lobby("startgame", [game_id])

	var handoff_args: Array = await _wait_for_lobby_event("handoff")
	print("[LiveGame] handoff received for game node '%s'" % handoff_args[0].get("name"))

	await _wait_for_bridge_event("game-connected")
	print("[LiveGame] bridge connected to the game node - rendering live gamestate as it arrives")


func _login(username: String) -> String:
	var headers := ["Content-Type: application/json"]
	var body := JSON.stringify({"username": username, "password": TEST_PASSWORD})
	_http_request.request(LOBBY_HTTP_URL + "/api/account/login", headers, HTTPClient.METHOD_POST, body)
	var result: Array = await _http_request.request_completed
	var response_code: int = result[1]
	var body_bytes: PackedByteArray = result[3]

	if response_code != 200:
		push_error("[LiveGame] login failed with HTTP status %d: %s" % [response_code, body_bytes.get_string_from_utf8()])
		return ""

	var parsed = JSON.parse_string(body_bytes.get_string_from_utf8())
	if parsed == null or not parsed.has("token"):
		push_error("[LiveGame] login response had no token: %s" % body_bytes.get_string_from_utf8())
		return ""

	return parsed["token"]


func _fetch_first_deck_id(token: String) -> int:
	var headers := ["Authorization: Bearer %s" % token]
	_http_request.request(LOBBY_HTTP_URL + "/api/decks?page=1&pageSize=10", headers, HTTPClient.METHOD_GET)
	var result: Array = await _http_request.request_completed
	var response_code: int = result[1]
	var body_bytes: PackedByteArray = result[3]

	if response_code != 200:
		push_error("[LiveGame] fetching decks failed with HTTP status %d: %s" % [response_code, body_bytes.get_string_from_utf8()])
		return -1

	var parsed = JSON.parse_string(body_bytes.get_string_from_utf8())
	var decks: Array = parsed.get("decks", [])
	if decks.is_empty():
		push_error("[LiveGame] no decks found for %s" % PLAYER_USERNAME)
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


## Blocks until the given pending game has 2 players, both with a deck
## selected - see the race-condition note at the call site for why this
## replaces a fixed timer rather than just making the timer longer.
##
## Listens for the LOBBY's "gamestate" event specifically, NOT "updategame",
## for two reasons found by reading server/lobby.js rather than by guessing:
##   - updategame is broadcast (broadcastGameMessage, lobby.js:232) and sends
##     an ARRAY of game summaries; the lobby's gamestate (sendGameState,
##     lobby.js:296) sends ONE summary object.
##   - more importantly, broadcastGameMessage calls getSummary() with no
##     active player, and getSummary (pendinggame.js:310) returns
##     `deck: {}` for EVERY player in that case. A "does everyone have a
##     deck?" test against updategame is therefore false forever, however
##     long you wait. sendGameState passes the player's name, so its copy
##     carries the real deck info.
##
## Note this is the lobby's pending-game "gamestate", which is a completely
## different thing from the game node's board "gamestate" that _on_game_event
## renders - they only share a name. Source ("lobby" vs "game") tells them
## apart, which is what BridgeClient's separate signals already do for us.
func _wait_for_second_player_ready(game_id: String) -> void:
	while true:
		var args: Array = await _wait_for_lobby_event("gamestate")
		var game: Dictionary = args[0]
		if str(game.get("id", "")) != game_id:
			continue
		var players: Dictionary = game.get("players", {})
		if players.size() < 2:
			continue
		var all_have_decks := true
		for player: Dictionary in players.values():
			if (player.get("deck", {}) as Dictionary).is_empty():
				all_have_decks = false
				break
		if all_have_decks:
			print("[LiveGame] both players ready (%d players, all decks selected)" % players.size())
			return


func _wait_for_own_new_game() -> String:
	while true:
		var args: Array = await _wait_for_lobby_event("newgame")
		var games: Array = args[0]
		for g in games:
			if g.get("owner") == PLAYER_USERNAME:
				return g.get("id")
	return ""


# ---- launching the supporting processes ---------------------------------------
# Playing a test game needs three things running: keyteki (docker, left alone -
# it is a persistent service), the bridge, and something on the other seat.
# Starting those by hand made the single most valuable test - does a real match
# work end to end - also the most annoying to run, so it got run rarely.
#
# Godot starting them itself is what turns that into pressing play.

## Off if you would rather run the bridge and bot yourself in a terminal, which
## is easier to debug when one of THEM is what is broken.
@export var autostart_services: bool = true

## Only the processes WE started. A bridge that was already listening is
## somebody else's and must survive us quitting.
var _spawned_pids: Array[int] = []


## Makes sure something is listening on the bridge port, starting one if not.
func _ensure_bridge() -> void:
	if not autostart_services:
		return
	if await _port_is_open(BRIDGE_PORT):
		print("[LiveGame] bridge already listening on %d - reusing it" % BRIDGE_PORT)
		return
	print("[LiveGame] starting the bridge...")
	if _spawn_node("bridge.js") < 0:
		return
	# Poll rather than guess a sleep: node takes a wildly variable time to boot
	# depending on whether the module cache is warm.
	for _i in 40:
		await get_tree().create_timer(0.25).timeout
		if await _port_is_open(BRIDGE_PORT):
			print("[LiveGame] bridge is up")
			return
	push_error("[LiveGame] bridge never started listening on %d - is node installed, and has `npm install` been run in bridge/?" % BRIDGE_PORT)


func _start_partner_bot() -> void:
	if not autostart_services:
		print("[LiveGame] autostart off - join as test1 yourself (browser, or node bridge/partner-bot.js)")
		return
	print("[LiveGame] starting the partner bot on test1's seat...")
	_spawn_node("partner-bot.js")


## Starts a node script from bridge/. No working directory is set because none
## is needed: node resolves require() from the SCRIPT's own directory upward,
## so bridge/node_modules is found either way.
func _spawn_node(script_file: String) -> int:
	var path := ProjectSettings.globalize_path("res://bridge/%s" % script_file)
	if not FileAccess.file_exists(path):
		push_error("[LiveGame] cannot find %s" % path)
		return -1
	var pid := OS.create_process("node", [path])
	if pid <= 0:
		push_error("[LiveGame] failed to start %s - is node on PATH?" % script_file)
		return -1
	_spawned_pids.append(pid)
	return pid


## True if something accepts a TCP connection on this port. Used instead of
## just spawning a bridge regardless, because a second one cannot bind the port
## and would die immediately, leaving a confusing error and no bridge.
func _port_is_open(port: int) -> bool:
	var probe := StreamPeerTCP.new()
	if probe.connect_to_host("127.0.0.1", port) != OK:
		return false
	for _i in 30:
		probe.poll()
		var status := probe.get_status()
		if status == StreamPeerTCP.STATUS_CONNECTED:
			probe.disconnect_from_host()
			return true
		if status == StreamPeerTCP.STATUS_ERROR:
			return false
		await get_tree().process_frame
	probe.disconnect_from_host()
	return false


## Kills only what we started. Without this every run leaves a bridge holding
## port 9700, and the NEXT run silently reuses a stale one wired to a game that
## no longer exists - which looks like the client being broken.
func _exit_tree() -> void:
	for pid in _spawned_pids:
		OS.kill(pid)
	_spawned_pids.clear()


## Path to keyteki's compose file, so the reset below needs no working
## directory. Point this elsewhere if your checkout moves.
@export var compose_file: String = "/home/mikey/dev/keyforge/keyteki/docker-compose.yml"

## Restart keyteki's lobby and node before each run.
##
## ON by default, and worth understanding why: keyteki keeps games in server
## MEMORY, and a STARTED game cannot be cleared with leavegame. Worse, on
## reconnect the lobby immediately re-sends that game's handoff, which hijacks
## the new run - the bot sits there retrying joingame forever against a game
## nobody is playing. Since every launch leaves exactly such a game behind,
## without this the harness works once and then fails on every subsequent run,
## which is the opposite of easy to launch.
##
## The cost is ~10s per launch and the destruction of any game in progress.
## That is the right trade for a test harness driving test0/test1, and the
## wrong one if you are ever playing something you care about - hence the
## switch.
@export var reset_server_on_start: bool = true

func _reset_server() -> void:
	if not reset_server_on_start:
		return
	if not FileAccess.file_exists(compose_file):
		push_warning("[LiveGame] no compose file at %s - skipping reset" % compose_file)
		return
	print("[LiveGame] restarting keyteki lobby+node to clear stale games...")
	var out: Array = []
	OS.execute("docker", ["compose", "-f", compose_file, "restart", "lobby", "node"], out, true)
	# Poll with a real HTTP request, not a port check. The lobby ACCEPTS TCP
	# connections well before express is ready to serve, so a port check
	# returns true too early and the first API call comes back as status 0 -
	# which looks like a broken client rather than a server still booting.
	for _i in 60:
		await get_tree().create_timer(0.5).timeout
		if await _lobby_is_serving():
			print("[LiveGame] keyteki is back")
			return
	push_error("[LiveGame] keyteki did not come back after restart")


## True once the lobby actually answers an HTTP request, whatever the status -
## any real response means express is up and routing.
func _lobby_is_serving() -> bool:
	if _http_request.request(LOBBY_HTTP_URL) != OK:
		return false
	var result: Array = await _http_request.request_completed
	return int(result[1]) > 0
