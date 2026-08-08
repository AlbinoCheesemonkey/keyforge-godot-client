extends Node
## Autoload singleton that talks to the Node.js bridge (godot-client-notes/bridge.js
## in the keyteki repo) over a plain WebSocket.
##
## The bridge speaks JSON text frames shaped like:
##   Godot -> bridge:  {"target": "lobby"|"game", "event": "<name>", "args": [...]}
##   Bridge -> Godot:  {"source": "lobby"|"game"|"bridge", "event": "<name>", "args": [...]}
##
## This script only knows that wire format - it has no idea what any keyteki
## event means. Anything actually interested in game/lobby data should listen
## to the signals below and interpret the payloads itself.

signal connected
signal disconnected
signal connection_error(reason: String)
signal lobby_event(event_name: String, args: Array)
signal game_event(event_name: String, args: Array)
signal bridge_event(event_name: String, args: Array)

var _socket := WebSocketPeer.new()
var _last_state := WebSocketPeer.STATE_CLOSED

func _process(_delta: float) -> void:
	if _socket.get_ready_state() == WebSocketPeer.STATE_CLOSED and _last_state == WebSocketPeer.STATE_CLOSED:
		return

	_socket.poll()
	var state := _socket.get_ready_state()

	if state != _last_state:
		_handle_state_change(state)
		_last_state = state

	if state == WebSocketPeer.STATE_OPEN:
		while _socket.get_available_packet_count() > 0:
			_handle_packet(_socket.get_packet())


func _handle_state_change(state: WebSocketPeer.State) -> void:
	match state:
		WebSocketPeer.STATE_OPEN:
			connected.emit()
		WebSocketPeer.STATE_CLOSED:
			var code := _socket.get_close_code()
			var reason := _socket.get_close_reason()
			if code != -1:
				disconnected.emit()
			else:
				connection_error.emit("Connection failed before it was established")


func _handle_packet(packet: PackedByteArray) -> void:
	var text := packet.get_string_from_utf8()
	var parsed = JSON.parse_string(text)
	if parsed == null or typeof(parsed) != TYPE_DICTIONARY:
		push_warning("BridgeClient: received non-JSON-object message: %s" % text)
		return

	var source: String = parsed.get("source", "")
	var event_name: String = parsed.get("event", "")
	var args: Array = parsed.get("args", [])

	match source:
		"lobby":
			lobby_event.emit(event_name, args)
		"game":
			game_event.emit(event_name, args)
		"bridge":
			bridge_event.emit(event_name, args)
		_:
			push_warning("BridgeClient: unknown source '%s' in message" % source)


## Opens the WebSocket connection to the bridge. Call this once at startup.
func connect_to_bridge(url: String = "ws://localhost:9700") -> void:
	# WebSocketPeer's default inbound buffer (64KB) is too small for keyteki's
	# full gamestate payloads (an initial state with a full board can easily
	# exceed that). Without this, oversized incoming packets get silently
	# dropped/corrupted instead of erroring loudly, which is a nasty thing to
	# debug - it can look like "everything after this one message just stops
	# arriving" rather than a clear error.
	_socket.inbound_buffer_size = 8 * 1024 * 1024

	var err := _socket.connect_to_url(url)
	if err != OK:
		connection_error.emit("connect_to_url failed with error code %d" % err)
		return
	_last_state = _socket.get_ready_state()


func close() -> void:
	_socket.close()


func is_connected_to_bridge() -> bool:
	return _socket.get_ready_state() == WebSocketPeer.STATE_OPEN


## Sends an event on the lobby connection (create/join games, chat, etc).
func send_lobby(event_name: String, args: Array = []) -> void:
	_send("lobby", event_name, args)


## Sends an event on the game-node connection (only valid after a handoff
## has happened - see the "bridge" event "game-connected").
func send_game(event_name: String, args: Array = []) -> void:
	_send("game", event_name, args)


func _send(target: String, event_name: String, args: Array) -> void:
	if not is_connected_to_bridge():
		push_warning("BridgeClient: tried to send '%s' while not connected to the bridge" % event_name)
		return

	var message := {
		"target": target,
		"event": event_name,
		"args": args
	}
	_socket.send_text(JSON.stringify(message))
