extends Node2D
## Static board mockup (prototype - branch: board-prototype).
##
## Renders one captured gamestate fixture exactly as the wire format hands it
## over, including the personalization asymmetry: the perspective player's
## piles arrive fully detailed, while the opponent's deck pile is absent
## entirely (only numDeckCards) and their hand is a list of faceless
## {facedown: true} entries. Whoever has a "deck" pile is "me".
##
## Everything on screen - cards, piles, stats, the prompt - is generated from
## the JSON. Nothing is hand-placed in the editor, so this same code becomes
## the starting point for rendering live gamestates later.

const FIXTURE_PATH := "res://godot-client-notes/fixtures/standard.json"
const CardScene := preload("res://scenes/Card.tscn")

# ---- layout (viewport is the project default, 1152x648) --------------------
const VIEW := Vector2(1152, 648)
const PLAY_LEFT := 210.0  # stats/prompt column lives left of this line
const PLAY_RIGHT := 1140.0
const DIVIDER_Y := 314.0

const ROW_OPP_HAND_Y := 68.0
const ROW_OPP_BOARD_Y := 228.0
const ROW_MY_BOARD_Y := 400.0
const ROW_MY_HAND_Y := 572.0

const CARD_W_BOARD := 90.0
const CARD_W_HAND := 96.0
const CARD_W_OPP_HAND := 78.0
const CARD_W_PILE := 60.0
const CARD_GAP := 10.0
const CARD_RATIO := 420.0 / 300.0  # keyteki art is 300x420

const COLOR_TEXT := Color(0.92, 0.92, 0.90)
const COLOR_DIM := Color(0.62, 0.64, 0.62)
const COLOR_AMBER := Color(0.96, 0.77, 0.26)
const COLOR_GOLD := Color(0.98, 0.85, 0.45)

var _me: Dictionary = {}
var _opp: Dictionary = {}


func _ready() -> void:
	var state := _load_fixture()
	if state.is_empty():
		return
	_identify_players(state)

	_build_table()
	_build_stats_block(_opp, Vector2(16, 18), false)
	_build_stats_block(_me, Vector2(16, 446), true)
	_build_prompt_box(_me, Vector2(16, 252))

	_build_hand_row(_opp, ROW_OPP_HAND_Y, false)
	_build_board_row(_opp, ROW_OPP_BOARD_Y)
	_build_board_row(_me, ROW_MY_BOARD_Y)
	_build_hand_row(_me, ROW_MY_HAND_Y, true)

	_make_label("static mockup - %s" % FIXTURE_PATH.get_file(), 11, Color(1, 1, 1, 0.25),
			Vector2(VIEW.x - 250, VIEW.y - 20))

	_maybe_screenshot()


# ---- data ------------------------------------------------------------------

func _load_fixture() -> Dictionary:
	var file := FileAccess.open(FIXTURE_PATH, FileAccess.READ)
	if file == null:
		push_error("Board: fixture not found at %s - generate it with the capture spec (see godot-client-notes)" % FIXTURE_PATH)
		return {}
	var parsed = JSON.parse_string(file.get_as_text())
	if typeof(parsed) != TYPE_DICTIONARY or not parsed.has("players"):
		push_error("Board: fixture at %s is not a gamestate object" % FIXTURE_PATH)
		return {}
	return parsed


func _identify_players(state: Dictionary) -> void:
	# The serializer only includes a "deck" pile for the player this copy of
	# the state was built for - that asymmetry is the reliable marker.
	for player in state["players"].values():
		if player.get("cardPiles", {}).has("deck"):
			_me = player
		else:
			_opp = player


# ---- table dressing --------------------------------------------------------

func _build_table() -> void:
	_make_rect(Vector2.ZERO, VIEW, Color(0.075, 0.11, 0.09))
	# Opponent's half reads slightly darker, like sitting across a table.
	_make_rect(Vector2.ZERO, Vector2(VIEW.x, DIVIDER_Y), Color(0, 0, 0, 0.18))
	_make_rect(Vector2(0, DIVIDER_Y), Vector2(VIEW.x, 2), Color(1, 1, 1, 0.08))
	_make_rect(Vector2(PLAY_LEFT - 10, 0), Vector2(1, VIEW.y), Color(1, 1, 1, 0.05))


# ---- stats -----------------------------------------------------------------

func _build_stats_block(player: Dictionary, pos: Vector2, is_me: bool) -> void:
	var stats: Dictionary = player.get("stats", {})
	var y := pos.y

	_make_label(player.get("name", "?"), 19, COLOR_TEXT if is_me else COLOR_DIM, Vector2(pos.x, y))
	y += 26

	if player.get("activePlayer", false):
		_make_label("> YOUR TURN" if is_me else "> ACTIVE TURN", 14, COLOR_GOLD, Vector2(pos.x, y))
		y += 22

	var house = player.get("activeHouse")
	if house != null:
		_make_label("House: %s" % house, 14, COLOR_TEXT, Vector2(pos.x, y))
		y += 22

	_make_label("Amber: %d" % int(stats.get("amber", 0)), 15, COLOR_AMBER, Vector2(pos.x, y))
	y += 24

	_make_label("Keys:", 15, COLOR_TEXT, Vector2(pos.x, y))
	_build_key_squares(stats.get("keys", {}), Vector2(pos.x + 52, y + 3))
	y += 24

	_make_label("Chains: %d" % int(stats.get("chains", 0)), 14, COLOR_DIM, Vector2(pos.x, y))
	y += 22

	_make_label("Key cost: %d" % int(stats.get("keyCost", 6)), 14, COLOR_DIM, Vector2(pos.x, y))


func _build_key_squares(keys: Dictionary, pos: Vector2) -> void:
	var colors := {
		"red": Color(0.85, 0.25, 0.25),
		"blue": Color(0.25, 0.45, 0.85),
		"yellow": Color(0.90, 0.75, 0.20),
	}
	var i := 0
	for key_name in ["red", "blue", "yellow"]:
		var forged: bool = keys.get(key_name, false)
		var color: Color = colors[key_name] if forged else Color(0.22, 0.23, 0.25)
		_make_rect(pos + Vector2(i * 22, 0), Vector2(16, 16), color)
		i += 1


## The prompt is real wire data too (promptTitle/menuTitle/buttons arrive on
## whichever player's copy of the state has an active prompt).
func _build_prompt_box(player: Dictionary, pos: Vector2) -> void:
	var prompt_title = player.get("promptTitle")
	var menu_title = player.get("menuTitle")
	if prompt_title == null and menu_title == null:
		return
	if typeof(menu_title) == TYPE_DICTIONARY:
		menu_title = menu_title.get("text", "")

	_make_rect(pos, Vector2(178, 130), Color(0, 0, 0, 0.28))
	if prompt_title != null:
		_make_label(str(prompt_title), 15, COLOR_GOLD, pos + Vector2(9, 8))
	if menu_title != null:
		var label := _make_label(str(menu_title), 13, COLOR_DIM, pos + Vector2(9, 32))
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		label.size = Vector2(160, 52)

	var buttons = player.get("buttons")
	if buttons is Array and not buttons.is_empty():
		var by := pos.y + 92
		_make_rect(Vector2(pos.x + 9, by), Vector2(92, 26), Color(0.22, 0.25, 0.30))
		var text := _make_label(str(buttons[0].get("text", "")), 13, COLOR_TEXT, Vector2(pos.x + 9, by + 4))
		text.size = Vector2(92, 18)
		text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER


# ---- card zones ------------------------------------------------------------

func _build_hand_row(player: Dictionary, y: float, face_up: bool) -> void:
	var cards: Array = player.get("cardPiles", {}).get("hand", [])
	if cards.is_empty():
		return
	var w := CARD_W_HAND if face_up else CARD_W_OPP_HAND
	var total := cards.size() * w + (cards.size() - 1) * CARD_GAP
	var x := (PLAY_LEFT + PLAY_RIGHT) / 2.0 - total / 2.0 + w / 2.0
	for card_data in cards:
		var card_id = card_data.get("id") if card_data is Dictionary else null
		_spawn_card(card_id if face_up else null, Vector2(x, y), w)
		x += w + CARD_GAP


func _build_board_row(player: Dictionary, y: float) -> void:
	_build_piles(player, y)
	var cards: Array = player.get("cardPiles", {}).get("cardsInPlay", [])
	if cards.is_empty():
		return
	# A sideways card occupies its height's worth of horizontal space.
	var widths: Array[float] = []
	for card_data in cards:
		widths.append(CARD_W_BOARD * CARD_RATIO if card_data.get("exhausted", false) else CARD_W_BOARD)
	var total := (cards.size() - 1) * CARD_GAP
	for w in widths:
		total += w
	# Center the group in the space right of the piles.
	var x := (430.0 + PLAY_RIGHT) / 2.0 - total / 2.0
	for i in cards.size():
		x += widths[i] / 2.0
		_spawn_card(cards[i].get("id"), Vector2(x, y), CARD_W_BOARD, cards[i].get("exhausted", false))
		x += widths[i] / 2.0 + CARD_GAP


## Deck, discard and archives for one player. Counts come from the fields
## that exist for BOTH players (numDeckCards/numArchivesCards) so the same
## code works for the opponent, whose deck pile doesn't exist in the JSON.
func _build_piles(player: Dictionary, y: float) -> void:
	var piles: Dictionary = player.get("cardPiles", {})
	var pile_h := CARD_W_PILE * CARD_RATIO
	var slot_size := Vector2(CARD_W_PILE, pile_h)
	var deck_count := int(player.get("numDeckCards", 0))
	var discard: Array = piles.get("discard", [])
	var archives_count := int(player.get("numArchivesCards", 0))

	var centers := { "deck": 252.0, "discard": 322.0, "archives": 392.0 }
	for cx in centers.values():
		_make_rect(Vector2(cx - CARD_W_PILE / 2.0, y - pile_h / 2.0), slot_size, Color(1, 1, 1, 0.06))

	if deck_count > 0:
		for i in range(3):  # a little offset stack so it reads as a pile
			var offset := Vector2(i * 3 - 3, i * 3 - 3)
			_spawn_card(null, Vector2(centers["deck"], y) + offset, CARD_W_PILE)
	_pile_label("Deck %d" % deck_count, centers["deck"], y, pile_h)

	if not discard.is_empty():
		# Last element as the visible top - purely cosmetic for a mockup.
		_spawn_card(discard.back().get("id"), Vector2(centers["discard"], y), CARD_W_PILE)
	_pile_label("Discard %d" % discard.size(), centers["discard"], y, pile_h)

	if archives_count > 0:
		_spawn_card(null, Vector2(centers["archives"], y), CARD_W_PILE)
	_pile_label("Archives %d" % archives_count, centers["archives"], y, pile_h)


# ---- small helpers ---------------------------------------------------------

## card_id == null means face-down.
func _spawn_card(card_id, pos: Vector2, width: float, exhausted: bool = false) -> Node:
	var card := CardScene.instantiate()
	if card_id is String:
		card.set_card(card_id)
	else:
		card.set_facedown()
	card.set_display_width(width)
	card.set_exhausted(exhausted)
	card.position = pos

	# Soft drop shadow: same sprite, black, nudged - added first so it draws
	# underneath the card itself.
	var shadow := Sprite2D.new()
	shadow.texture = card.texture
	shadow.scale = card.scale
	shadow.rotation = card.rotation
	shadow.self_modulate = Color(0, 0, 0, 0.35)
	shadow.position = pos + Vector2(3, 5)
	add_child(shadow)

	add_child(card)
	return card


func _pile_label(text: String, center_x: float, row_y: float, pile_h: float) -> void:
	var label := _make_label(text, 12, COLOR_DIM, Vector2(center_x - 40, row_y + pile_h / 2.0 + 6))
	label.size = Vector2(80, 14)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER


func _make_label(text: String, font_size: int, color: Color, pos: Vector2) -> Label:
	var label := Label.new()
	label.text = text
	label.position = pos
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	add_child(label)
	return label


func _make_rect(pos: Vector2, size: Vector2, color: Color) -> ColorRect:
	var rect := ColorRect.new()
	rect.position = pos
	rect.size = size
	rect.color = color
	add_child(rect)
	return rect


# ---- self-check ------------------------------------------------------------

## Set BOARD_SCREENSHOT=/path/out.png to render one frame, save it and quit -
## lets the layout be verified from a script instead of eyeballing a window.
func _maybe_screenshot() -> void:
	var out := OS.get_environment("BOARD_SCREENSHOT")
	if out.is_empty():
		return
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	var err := image.save_png(out)
	print("[Board] screenshot saved to %s (err=%d)" % [out, err])
	get_tree().quit()
