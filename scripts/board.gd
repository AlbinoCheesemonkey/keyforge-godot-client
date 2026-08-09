extends Node2D
## Static board mockup (prototype - branch: board-prototype).
##
## Renders one captured gamestate fixture exactly as the wire format hands it
## over, including the personalization asymmetry: the perspective player's
## piles arrive fully detailed, while the opponent's deck pile is absent
## entirely (only numDeckCards) and their hand is a list of faceless
## {facedown: true} entries. Whoever has a "deck" pile is "me".
##
## Visual language follows the physical game - a marbled playmat, dark printed
## bands holding the pile slots, real forged/unforged key tokens - laid out
## roughly the way The Crucible Online arranges things, so it stays familiar
## to anyone who plays there.
##
## Everything on screen is generated from the JSON; nothing is hand-placed.

const CardScene := preload("res://scenes/Card.tscn")

## Which captured gamestate to render. Swap for tide/prophecies/token.json to
## see the set-specific zones. Overridable per-run via BOARD_FIXTURE.
@export var fixture_path: String = "res://godot-client-notes/fixtures/standard.json"

## client/assets/img/ inside a local keyteki checkout - house sigils, amber,
## chains, key tokens.
@export var ui_icon_dir: String = "/home/mikey/dev/keyforge/keyteki/client/assets/img/"

## Playmat texture derived from official playmat art.
@export var mat_texture_path: String = "/home/mikey/dev/keyforge/local-assets/playmat_marble.png"

## The game log is off by default: this client's whole reason for existing is
## to show what happened through animation rather than make you read about it.
## Kept as an opt-in fallback for when something is genuinely ambiguous.
@export var show_log: bool = false

# ---- layout ---------------------------------------------------------------
const VIEW := Vector2(1600, 900)
const BAND_H := 104.0
const PLAY_LEFT := 40.0
const PLAY_RIGHT := 1290.0
const DIVIDER_Y := 450.0

## Mirror of ROW_MY_HAND: hangs off the top edge, over the opponent's band.
const ROW_OPP_HAND := 56.0
const ROW_OPP_BOARD := 320.0
const ROW_MY_BOARD := 578.0
## Deliberately below the frame: the hand hangs off the bottom edge, the way
## Arena/Slay the Spire/Balatro hold it, so it stays out of the play area.
const ROW_MY_HAND := 844.0

const CARD_W_BOARD := 108.0
const CARD_W_HAND := 134.0
const CARD_W_OPP_HAND := 104.0
const CARD_W_PILE := 56.0
const CARD_GAP := 12.0
const CARD_RATIO := 420.0 / 300.0

# Hand fan: cards sit on a very shallow arc and overlap rather than sitting in
# a spaced row. The pivot is far off-screen, so the curve stays subtle. Keep
# the spread tight enough that consecutive cards overlap - a spread wide
# enough to separate them stops reading as a held hand.
const FAN_RADIUS := 1500.0
const FAN_DEG_PER_CARD := 3.0
const FAN_DEG_MAX := 20.0

# ---- palette (single place to retheme) ------------------------------------
const C_BAND := Color(0.106, 0.110, 0.125, 0.96)
const C_BAND_EDGE := Color(0.82, 0.72, 0.42, 0.55)
const C_TEXT := Color(0.94, 0.94, 0.92)
const C_DIM := Color(0.66, 0.67, 0.70)
const C_SLOT := Color(0, 0, 0, 0.30)
const C_SLOT_EDGE := Color(1, 1, 1, 0.10)
const C_AMBER := Color(0.98, 0.78, 0.28)
const C_ACTIVE := Color(0.99, 0.87, 0.48)
const C_PANEL := Color(0.09, 0.10, 0.12, 0.94)

var _me: Dictionary = {}
var _opp: Dictionary = {}
var _icons: Dictionary[String, Texture2D] = {}


func _ready() -> void:
	var env_fixture := OS.get_environment("BOARD_FIXTURE")
	if not env_fixture.is_empty():
		fixture_path = env_fixture

	var state := _load_fixture()
	if state.is_empty():
		return
	_identify_players(state)

	# Both hands hang off their own edge of the frame and sit in front of the
	# bands, mirroring each other - held cards, not cards on the table.
	_build_mat()
	_build_band(_opp, 0.0)
	_build_band(_me, VIEW.y - BAND_H)

	_build_creature_row(_opp, ROW_OPP_BOARD)
	_build_creature_row(_me, ROW_MY_BOARD)
	_build_hand_row(_opp, ROW_OPP_HAND, false)
	_build_hand_row(_me, ROW_MY_HAND, true)

	_build_prompt(_me)
	if show_log:
		_build_log(state)

	_maybe_screenshot()


# ---- data ------------------------------------------------------------------

func _load_fixture() -> Dictionary:
	var file := FileAccess.open(fixture_path, FileAccess.READ)
	if file == null:
		push_error("Board: fixture not found at %s - generate it with the capture spec (see godot-client-notes)" % fixture_path)
		return {}
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	if typeof(parsed) != TYPE_DICTIONARY or not (parsed as Dictionary).has("players"):
		push_error("Board: fixture at %s is not a gamestate object" % fixture_path)
		return {}
	return parsed


func _identify_players(state: Dictionary) -> void:
	# The serializer only includes a "deck" pile for the player this copy of
	# the state was built for - that asymmetry is the reliable marker.
	for player: Dictionary in state["players"].values():
		if (player.get("cardPiles", {}) as Dictionary).has("deck"):
			_me = player
		else:
			_opp = player


# ---- mat -------------------------------------------------------------------

func _build_mat() -> void:
	var mat_tex := _load_external(mat_texture_path)
	if mat_tex != null:
		var mat := TextureRect.new()
		mat.texture = mat_tex
		mat.stretch_mode = TextureRect.STRETCH_TILE
		mat.size = VIEW
		add_child(mat)
	else:
		_rect(Vector2.ZERO, VIEW, Color(0.80, 0.79, 0.76))

	# Soft vignette so the mat reads as a lit surface rather than flat paper.
	_rect(Vector2.ZERO, Vector2(VIEW.x, 90), Color(0, 0, 0, 0.10))
	_rect(Vector2(0, VIEW.y - 90), Vector2(VIEW.x, 90), Color(0, 0, 0, 0.10))

	# Centre line, like the printed seam between the two halves of the mat.
	_rect(Vector2(0, DIVIDER_Y - 1), Vector2(VIEW.x, 2), Color(0.25, 0.22, 0.18, 0.35))


# ---- stat band -------------------------------------------------------------

## The dark printed band along a player's edge of the mat. Everything is kept
## in a tight cluster at the left and the pile slots at the right, so the
## middle stays clear for the held hand to sit over.
func _build_band(player: Dictionary, top: float) -> void:
	_rect(Vector2(0, top), Vector2(VIEW.x, BAND_H), C_BAND)
	var edge_y: float = top + BAND_H - 2.0 if top == 0.0 else top
	_rect(Vector2(0, edge_y), Vector2(VIEW.x, 2), C_BAND_EDGE)

	var stats: Dictionary = player.get("stats", {})
	var name_y: float = top + 12.0
	var icon_y: float = top + 66.0

	# Whose turn it is, as a gold edge stripe rather than a word - it reads at
	# a glance and costs no horizontal room.
	var is_active: bool = player.get("activePlayer", false)
	if is_active:
		_rect(Vector2(0, top), Vector2(5, BAND_H), C_ACTIVE)

	_label(str(player.get("name", "?")), 19, C_ACTIVE if is_active else C_TEXT,
			Vector2(20, name_y))

	# House sigils - the active house full size and bright, the other two
	# dimmed, mirroring picking one house per turn.
	var houses: Array = stats.get("houses", []) if stats.get("houses") is Array else []
	var active_house: Variant = player.get("activeHouse")
	var hx := 152.0
	for house: Variant in houses:
		var is_active_house: bool = (house == active_house)
		var tex := _icon("house/%s" % house)
		if tex != null:
			var s := _sprite(tex, Vector2(hx, name_y + 15), 34.0 if is_active_house else 26.0)
			s.modulate = Color(1, 1, 1, 1.0 if is_active_house else 0.40)
		hx += 32.0

	# Dark Tidings only.
	var tide := str(stats.get("tide", "neutral"))
	if tide != "neutral":
		var tide_color := Color(0.42, 0.88, 0.84) if tide == "high" else Color(0.46, 0.60, 0.88)
		_label("TIDE %s" % tide.to_upper(), 13, tide_color, Vector2(hx + 14, name_y + 4))

	var x := 20.0
	x = _stat_icon("amber", str(int(stats.get("amber", 0))), x, icon_y, C_AMBER, 30.0)

	# Key tokens, using the real forged/unforged component art.
	for key_name: String in ["red", "blue", "yellow"]:
		var forged: bool = (stats.get("keys", {}) as Dictionary).get(key_name, false)
		var tex := _icon("%skey%s" % ["forged" if forged else "unforged", key_name])
		if tex != null:
			var s := _sprite(tex, Vector2(x + 16, icon_y), 32.0)
			if not forged:
				s.modulate = Color(1, 1, 1, 0.50)
		x += 32.0
	x += 12.0

	var chains := int(stats.get("chains", 0))
	if chains > 0:
		x = _stat_icon("chains", str(chains), x, icon_y, C_TEXT, 26.0)
	x = _stat_icon("keyCost", str(int(stats.get("keyCost", 6))), x, icon_y, C_DIM, 26.0)

	_build_pile_slots(player, top)


## DECK / DISCARD / ARCHIVE printed into the band, as the real mat does, with
## actual card stacks sitting in the slots.
func _build_pile_slots(player: Dictionary, top: float) -> void:
	var piles: Dictionary = player.get("cardPiles", {})
	var pile_h := CARD_W_PILE * CARD_RATIO
	var mid: float = top + 8.0 + pile_h / 2.0
	var discard: Array = piles.get("discard", [])
	var deck_count := int(player.get("numDeckCards", 0))
	var archives_count := int(player.get("numArchivesCards", 0))

	var slots: Array[Dictionary] = [
		{"label": "DECK", "count": deck_count, "top_id": null, "stack": true},
		{"label": "DISCARD", "count": discard.size(),
			"top_id": discard.back().get("id") if not discard.is_empty() else null, "stack": false},
		{"label": "ARCHIVE", "count": archives_count, "top_id": null, "stack": false},
	]

	# Extra slots for the set-specific "37th card" mechanics, when present.
	var token_card: Variant = player.get("tokenCard")
	if token_card is Dictionary:
		slots.append({"label": "TOKEN", "count": 1, "top_id": (token_card as Dictionary).get("id"), "stack": false})
	var prophecies: Array = player.get("prophecyCards", []) if player.get("prophecyCards") is Array else []
	for prophecy: Dictionary in prophecies:
		slots.append({"label": "PROPHECY", "count": 1, "top_id": prophecy.get("id"), "stack": false,
				"highlight": prophecy.get("activeProphecy", false)})

	var x: float = VIEW.x - 24.0 - slots.size() * (CARD_W_PILE + 14.0)
	for slot: Dictionary in slots:
		var cx: float = x + CARD_W_PILE / 2.0
		var highlight: bool = slot.get("highlight", false)
		_rect(Vector2(cx - CARD_W_PILE / 2.0 - 3, mid - pile_h / 2.0 - 3),
				Vector2(CARD_W_PILE + 6, pile_h + 6),
				C_ACTIVE * Color(1, 1, 1, 0.35) if highlight else C_SLOT)
		_rect(Vector2(cx - CARD_W_PILE / 2.0 - 3, mid - pile_h / 2.0 - 3), Vector2(CARD_W_PILE + 6, 1), C_SLOT_EDGE)

		var count: int = slot["count"]
		var back: String = _sleeve(player)
		if count > 0:
			if slot["stack"]:
				for i in range(mini(3, count)):
					_card(null, Vector2(cx + i * 2 - 2, mid + i * 2 - 2), CARD_W_PILE, false, 0.0, back)
			else:
				_card(slot["top_id"], Vector2(cx, mid), CARD_W_PILE, false, 0.0, back)

		var text: String = slot["label"] if count <= 1 else "%s %d" % [slot["label"], count]
		var label := _label(text, 10, C_DIM, Vector2(cx - 45, mid + pile_h / 2.0 + 6))
		label.size = Vector2(90, 12)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		x += CARD_W_PILE + 14.0


# ---- card zones ------------------------------------------------------------

## A held hand, fanned on an arc. `face_up` also decides which way the fan
## curves: our own hand bows upward from a pivot below the frame, the
## opponent's bows downward from a pivot above it.
func _build_hand_row(player: Dictionary, y: float, face_up: bool) -> void:
	var cards: Array = (player.get("cardPiles", {}) as Dictionary).get("hand", [])
	if cards.is_empty():
		return
	var w: float = CARD_W_HAND if face_up else CARD_W_OPP_HAND
	var count: int = cards.size()
	var spread: float = minf(FAN_DEG_PER_CARD * count, FAN_DEG_MAX)
	var centre_x: float = (PLAY_LEFT + PLAY_RIGHT) / 2.0
	var dir: float = 1.0 if face_up else -1.0
	var pivot := Vector2(centre_x, y + FAN_RADIUS * dir)

	for i in count:
		var t: float = 0.5 if count == 1 else float(i) / float(count - 1)
		var angle: float = deg_to_rad(lerpf(-spread / 2.0, spread / 2.0, t))
		var pos := pivot + Vector2(sin(angle), -cos(angle) * dir) * FAN_RADIUS
		var id: Variant = cards[i].get("id") if face_up else null
		_card(id, pos, w, false, rad_to_deg(angle) * dir, _sleeve(player))


func _build_creature_row(player: Dictionary, y: float) -> void:
	var cards: Array = (player.get("cardPiles", {}) as Dictionary).get("cardsInPlay", [])
	if cards.is_empty():
		return
	# A sideways (exhausted) card eats its own height in horizontal space.
	var widths: Array[float] = []
	for card_data: Dictionary in cards:
		widths.append(CARD_W_BOARD * CARD_RATIO if card_data.get("exhausted", false) else CARD_W_BOARD)
	var total: float = (cards.size() - 1) * CARD_GAP
	for w: float in widths:
		total += w
	var x: float = (PLAY_LEFT + PLAY_RIGHT) / 2.0 - total / 2.0
	for i in cards.size():
		x += widths[i] / 2.0
		_card(cards[i].get("id"), Vector2(x, y), CARD_W_BOARD, cards[i].get("exhausted", false))
		x += widths[i] / 2.0 + CARD_GAP


# ---- panels ----------------------------------------------------------------

## Prompt data is real wire content - promptTitle/menuTitle/buttons appear on
## whichever player's copy of the state currently has a prompt.
func _build_prompt(player: Dictionary) -> void:
	var prompt_title: Variant = player.get("promptTitle")
	var menu_title: Variant = player.get("menuTitle")
	if prompt_title == null and menu_title == null:
		return
	if menu_title is Dictionary:
		menu_title = (menu_title as Dictionary).get("text", "")

	var pos := Vector2(1318, 372)
	var size := Vector2(258, 168)
	_rect(pos + Vector2(3, 4), size, Color(0, 0, 0, 0.30))
	_rect(pos, size, C_PANEL)
	_rect(pos, Vector2(size.x, 30), Color(1, 1, 1, 0.05))
	_rect(pos + Vector2(0, 30), Vector2(size.x, 1), C_BAND_EDGE)

	if prompt_title != null:
		var t := _label(str(prompt_title).to_upper(), 14, C_ACTIVE, pos + Vector2(0, 7))
		t.size = Vector2(size.x, 20)
		t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	if menu_title != null:
		var m := _label(str(menu_title), 13, C_DIM, pos + Vector2(14, 44))
		m.size = Vector2(size.x - 28, 60)
		m.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART

	var buttons: Variant = player.get("buttons")
	if buttons is Array and not (buttons as Array).is_empty():
		var by: float = pos.y + size.y - 44
		for button: Dictionary in buttons:
			_rect(Vector2(pos.x + 14, by), Vector2(size.x - 28, 30), Color(0.20, 0.22, 0.27))
			_rect(Vector2(pos.x + 14, by), Vector2(size.x - 28, 1), C_BAND_EDGE)
			var bt := _label(str(button.get("text", "")), 13, C_TEXT, Vector2(pos.x + 14, by + 6))
			bt.size = Vector2(size.x - 28, 18)
			bt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			by += 36.0


## Opt-in fallback only - see show_log.
func _build_log(state: Dictionary) -> void:
	var messages: Array = state.get("messages", [])
	var pos := Vector2(1318, 120)
	var size := Vector2(258, 230)
	_rect(pos, size, C_PANEL)
	var y: float = pos.y + 8
	for entry: Dictionary in messages.slice(maxi(0, messages.size() - 9)):
		var line := _label(_flatten_message(entry.get("message", [])), 11, C_DIM, Vector2(pos.x + 10, y))
		line.size = Vector2(size.x - 20, 24)
		line.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		y += 25.0


## keyteki log entries are arrays mixing plain strings, numbers and objects
## carrying a name/label - flatten them into something printable.
func _flatten_message(parts: Variant) -> String:
	if parts is String:
		return parts
	if not (parts is Array):
		return str(parts)
	var out := ""
	for part: Variant in parts:
		if part is Dictionary:
			var d := part as Dictionary
			out += str(d.get("name", d.get("label", "")))
		else:
			out += str(part)
	return out


# ---- helpers ---------------------------------------------------------------

## card_id == null means face-down. `rot_deg` tilts the card (used by the hand
## fan); exhausted cards ignore it and lie flat sideways. `back` picks which
## sleeve colour a face-down card wears.
func _card(card_id: Variant, pos: Vector2, width: float, exhausted: bool = false,
		rot_deg: float = 0.0, back: String = "blue") -> Node2D:
	var card := CardScene.instantiate()
	if card_id is String:
		card.set_card(card_id)
	else:
		card.set_facedown(back)
	card.set_display_width(width)
	card.set_exhausted(exhausted)
	if not exhausted:
		card.rotation_degrees = rot_deg
	card.position = pos

	# Physical cards sit above the mat and cast a shadow - same sprite in
	# black, nudged, added first so it draws underneath.
	var shadow := Sprite2D.new()
	shadow.texture = card.texture
	shadow.scale = card.scale
	shadow.rotation = card.rotation
	shadow.self_modulate = Color(0, 0, 0, 0.30)
	shadow.position = pos + Vector2(3, 5)
	add_child(shadow)

	add_child(card)
	return card


## Draws an icon with its value beside it, and returns the x to carry on from.
func _stat_icon(icon_name: String, value: String, x: float, mid: float, color: Color, size: float) -> float:
	var tex := _icon(icon_name)
	if tex != null:
		_sprite(tex, Vector2(x + size / 2.0, mid), size)
	_label(value, 18, color, Vector2(x + size + 4, mid - 13))
	return x + size + 4 + 14.0 * value.length() + 10.0


## Each side sleeves their deck differently, so a face-down card always says
## whose it is without needing a label.
func _sleeve(player: Dictionary) -> String:
	return "blue" if player == _me else "red"


func _icon(icon_name: String) -> Texture2D:
	if _icons.has(icon_name):
		return _icons[icon_name]
	var tex := _load_external(ui_icon_dir.path_join(icon_name + ".png"))
	if tex == null:
		push_warning("Board: missing icon '%s' in %s" % [icon_name, ui_icon_dir])
	else:
		_icons[icon_name] = tex
	return tex


func _load_external(path: String) -> Texture2D:
	if not FileAccess.file_exists(path):
		return null
	var image := Image.load_from_file(path)
	if image == null:
		return null
	return ImageTexture.create_from_image(image)


func _sprite(tex: Texture2D, pos: Vector2, display_size: float) -> Sprite2D:
	var s := Sprite2D.new()
	s.texture = tex
	s.position = pos
	s.scale = Vector2.ONE * (display_size / float(tex.get_width()))
	add_child(s)
	return s


func _label(text: String, font_size: int, color: Color, pos: Vector2) -> Label:
	var label := Label.new()
	label.text = text
	label.position = pos
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.55))
	label.add_theme_constant_override("shadow_offset_x", 1)
	label.add_theme_constant_override("shadow_offset_y", 1)
	add_child(label)
	return label


func _rect(pos: Vector2, size: Vector2, color: Color) -> ColorRect:
	var rect := ColorRect.new()
	rect.position = pos
	rect.size = size
	rect.color = color
	add_child(rect)
	return rect


# ---- self-check ------------------------------------------------------------

## Set BOARD_SCREENSHOT=/path/out.png to render one frame, save it and quit -
## lets the layout be checked from a script instead of eyeballing a window.
func _maybe_screenshot() -> void:
	var out := OS.get_environment("BOARD_SCREENSHOT")
	if out.is_empty():
		return
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	print("[Board] screenshot saved to %s (err=%d)" % [out, image.save_png(out)])
	get_tree().quit()
