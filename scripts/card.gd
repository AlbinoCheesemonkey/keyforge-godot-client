# =============================================================================
# card.gd - one KeyForge card on screen.
# =============================================================================
# Heavily commented on purpose: this file doubles as a worked example of the
# Godot/GDScript ideas the rest of the client uses.
#
# "extends Sprite2D" means: this script IS a Sprite2D, plus whatever we add
# below. Sprite2D is Godot's built-in node for "draw a texture at a position",
# and it hands us `texture`, `position`, `scale`, `rotation_degrees` and
# `modulate` for free - notice we never declare those anywhere. Think of it
# like subclassing in Python: `class Card(Sprite2D)`.
extends Sprite2D

## A single KeyForge card. Tell it which card to be with set_card(), or make
## it face-down with set_facedown().
##
## Art is never shipped with this project - card faces belong to Ghost
## Galaxy/FFG and the cardback is derived from official sleeve art. Both are
## read from local folders at runtime, so nothing proprietary is committed.
##
## (A `##` comment is a *documentation* comment: Godot shows it in the editor's
## help panel and on hover. A plain `#` is just a note to a human reader.)


# `@export` makes a variable editable in the editor's Inspector panel when you
# select a node using this script. The value saved in the scene file wins over
# the default written here - so a path can be changed without touching code.
# The `: String` is a type hint; GDScript is optionally typed, and typing things
# gets you editor autocomplete plus errors at parse time instead of at runtime.

## public/img/cards/ inside a local keyteki checkout (populated by keyteki's
## `npm run fetchdata`). EMPTY means "wherever the Paths autoload worked it
## out" (scripts/paths.gd), which is the normal case - set this only to point
## one particular scene somewhere unusual.
@export var card_art_dir: String = ""

## Folder holding cardback_<variant>.png, generated from KeyForge sleeve art.
## Empty = ask Paths, as above.
@export var cardback_dir: String = ""

## Physical cards have rounded corners; the scanned faces are square-cut, so
## the corners get masked out on load to stop them reading as flat rectangles.
# `const` = fixed at parse time, can never change while running. `:=` is type
# *inference*: "work out the type from the value" - so this is an int, and
# writing `CORNER_RADIUS = "16"` anywhere would be a parse error.
const CORNER_RADIUS := 16

# `static var` belongs to the *script*, not to any one card - every Card
# instance shares this single dictionary. That is exactly what we want for a
# cache: 40 cards showing the same art should decode that PNG once, not 40
# times. `Dictionary[String, Texture2D]` is a typed dictionary (Godot 4.4+):
# keys must be String, values Texture2D. Typing it also means indexing it
# returns a real Texture2D rather than an untyped Variant.
static var _tex_cache: Dictionary[String, Texture2D] = {}

## client/assets/img/ inside a local keyteki checkout - the token/counter art
## (damage.png, ward.png, armor.png, modifiedPower.png, ...). Same folder
## board.gd reads house sigils and stat icons from. Empty = ask Paths.
@export var ui_icon_dir: String = ""

# Token art is loaded through ui/art.gd rather than _load_texture below,
# because that rounds corners off what it loads - and a 200x200 counter disc
# has no corners to cut, so rounding one would eat its edge. Art caches for us.
const Art := preload("res://scripts/ui/art.gd")

# ---- on-card overlays (ported from keyteki's archonMaker.js) ---------------
# keyteki composites every on-card counter, the modified-power badge and the
# armor badge onto a 300x420 fabric.js canvas - which is EXACTLY the
# resolution of the card art PNG this Sprite2D already loads. So none of the
# numbers below are invented: they are archonMaker.js's own coordinates,
# reused unchanged.
#
# The trick that makes that work is that overlay nodes are added as CHILDREN
# of this sprite and positioned in the texture's own coordinate space. A
# child of a Node2D inherits its parent's transform, so they scale with
# set_display_width() and rotate with set_exhausted() for free - and rotating
# with the card is also what keyteki does, since there the tokens are painted
# into the same canvas that gets rotated (.card-image.exhausted).

const CANVAS := Vector2(300.0, 420.0)   # archonMaker.js:745 - the art size

# The region of the art tokens may occupy: above the card's name banner.
# archonMaker.js:954-957.
const ART_TOP := 30.0
const ART_BOTTOM := 200.0
const ART_LEFT := 30.0
const ART_RIGHT := 270.0
const PREFERRED_TOKEN_W := 90.0
const TOKEN_SPRITE_BASE := 106.0   # authored width the 50px font was sized against

# Both badges are 60px wide with their number centred 30px in from the
# top-left corner. archonMaker.js:891-945.
const BADGE_W := 60.0
const BADGE_POWER_POS := Vector2(10.0, 220.0)
const BADGE_ARMOR_POS := Vector2(230.0, 220.0)

# archonMaker.js:1145 - these four read as a status, not a quantity, so their
# number is suppressed at exactly 1 ("warded", not "warded x1").
const SINGLE_VALUE_COUNTERS := ["ward", "enrage", "doom", "stun"]

# archonMaker.js:1146-1173. Drawing order, so a creature's counters always sit
# in the same reading order however they were acquired.
const TOKEN_ORDER := [
	"amber", "damage", "power", "ward", "enrage", "stun", "awakening",
	"corrosion", "depth", "disruption", "doom", "fuse", "glory", "growth",
	"ignorance", "knowledge", "scheme", "time", "warrant", "yea", "nay",
	"wisdom", "hatch", "paint", "trade", "mineralize", "mutation"
]

# Every node added by set_overlays(), so a second call can clear the first.
var _overlays: Array[Node] = []

## How far to turn overlay TEXT against the card, so numbers stay readable.
##
## An exhausted card lies sideways and its overlays, being children, turn with
## it - faithful to keyteki, which rotates the whole canvas. But TCO's cards are
## 65px wide and ours are 108+, so what is a detail there is a wall of sideways
## numbers here, on exactly the creatures you most need to read (the ones that
## just attacked and are carrying damage).
##
## The token ART still turns with the card. Only the numbers are kept upright -
## a damage droplet on its side still reads as a damage droplet, and a "5" on
## its side does not read as a 5.
##
## Taken from the card DATA, never from `rotation`: a pooled card that has just
## exhausted is rewound to its OLD angle so the tween can carry it to the new
## one, so at the moment overlays are drawn `rotation` is still last render's.
var _text_counter_rot: float = 0.0

# ---- status ring / filters (ported from keyteki's tailwind.css:511-656) ----
# keyteki layers ONE ring colour plus an optional CSS filter onto every card.
# The ring says "you may click this"; the filter says "you may not". Both are
# driven entirely by fields already on the wire (selectable/selected/
# unselectable/canPlay/controlled/copying/new), which this client has been
# receiving and throwing away until now.
#
# Ring priority follows the CSS cascade order in tailwind.css, where a later
# rule of equal specificity wins: new(587) < controlled(590) < copying(593)
# < selectable(596) < can-play(611) < selected(623). selectable and can-play
# never collide in practice - Card.jsx only sets can-play when the card is
# neither selected nor selectable.
const RING_SELECTED := Color("0f6b38")
const RING_SELECTABLE := Color("6dd889bf")
const RING_CAN_PLAY := Color("6dd889cc")
const RING_COPYING := Color("d8b4fe")
const RING_CONTROLLED := Color("ffdf14")
const RING_NEW := Color("0dcaf0")

# How far the ring stands out past the card edge, in final on-screen pixels.
# TCO uses 2px on a 65px-wide card; ours are wider, so this is scaled to keep
# the same visual weight rather than looking like a hairline.
const RING_PX := 3.0

# Greyscale needs a real shader - `modulate` can only tint, never desaturate.
# One shader covers both filters keyteki uses, since brightness and saturation
# are all it ever varies.
const FILTER_SHADER := "
shader_type canvas_item;
uniform float saturation = 1.0;
uniform float brightness = 1.0;
void fragment() {
	vec4 c = texture(TEXTURE, UV);
	float grey = dot(c.rgb, vec3(0.299, 0.587, 0.114));
	c.rgb = mix(vec3(grey), c.rgb, saturation) * brightness;
	COLOR = c * COLOR;
}
"

# Compiled once for the whole script rather than per card - a few dozen cards
# rebuilt every render would otherwise recompile this constantly.
static var _filter_shader: Shader = null

# The ring/badge nodes, cleared the same way _overlays is.
var _status_nodes: Array[Node] = []

## The server's own identifier for this specific card instance (not the card
## ID, which just says which KeyForge card it is - two "ancient-bear"s in
## play have the same card id but different uuids). Empty for decorative
## uses (the shadow sprite, the action-resolve demo) that never get clicked.
var card_uuid: String = ""

## Fires when this card is left-clicked, carrying card_uuid straight through -
## this is the whole click protocol keyteki uses (see
## GameBoard.jsx: `sendGameMessage('cardClicked', card.uuid)`). Board.gd
## relays it upward the same way it already does for button_pressed.
signal clicked(uuid: String)

## Fires on right-click, for the card ability menu keyteki shows on play-area
## cards in manual mode (Card.js's getMenu / the `menuItemClick` command).
signal right_clicked(uuid: String)

## Hover in/out, which drive the big card-zoom panel. `card_id` rather than
## uuid, because zooming only needs to know WHICH card to draw large, not
## which instance - and a facedown card has no id to show, so it sends "".
signal hover_started(card_id: String)
signal hover_ended()

# Hand hover: the card lifts and grows slightly while the pointer is over it,
# the way you pull a card part-way out of a fan to look at it.
const HOVER_LIFT := 28.0    # pixels up (negative y - Godot's y grows DOWNWARD)
const HOVER_SCALE := 1.12   # 12% bigger
const HOVER_TIME := 0.12    # seconds, short enough to feel like a response

## Draw layer for a card being dragged: above its neighbours AND above a merely
## hovered one, so the card under the pointer is always the visible one. Still
## far below board.gd's OVERLAY_Z, so a dragged card cannot cover the log or
## the prompt panel.
const DRAG_Z := 2

## Set alongside card_uuid so hover_started can say what to zoom. Left empty
## for facedown cards, which must not reveal themselves on hover.
var card_id: String = ""

## Set false BEFORE adding to the tree to skip building the hit area
## entirely. The zoom panel needs this: a 300px card sitting under the
## pointer would otherwise pick up its own hover events and flicker between
## showing and hiding forever, and would swallow clicks meant for the board
## underneath. Checked in _ready, so setting it afterwards does nothing.
var interactive: bool = true


## Click detection needs a real CollisionObject2D - Sprite2D itself never
## receives mouse input. An Area2D sized to the card's own texture, added as
## a child, follows this node's position/rotation/scale automatically since
## it lives in the same Node2D transform hierarchy (this is also why the fan
## rotation on hand cards "just works" without extra math here).
func _ready() -> void:
	if texture == null or not interactive:
		return
	var area := Area2D.new()
	area.input_pickable = true
	var shape := CollisionShape2D.new()
	var rect := RectangleShape2D.new()
	# Sizes in the parent's *local* space, before `scale` is applied - Area2D
	# inherits this node's scale like any other child, so using the raw
	# texture size here (not texture size * scale) is correct, not a bug.
	rect.size = texture.get_size()
	shape.shape = rect
	_hit_shape = shape
	area.add_child(shape)
	add_child(area)
	area.input_event.connect(_on_area_input_event)
	# mouse_entered/exited come free with input_pickable, and drive the zoom
	# panel. Deliberately NOT gated on card_uuid: a facedown opponent card has
	# a uuid but must not zoom, while the demo action card has no uuid and
	# arguably should - card_id is the honest test for "is there art to show".
	area.mouse_entered.connect(func() -> void:
		if not card_id.is_empty():
			hover_started.emit(card_id)
	)
	area.mouse_exited.connect(func() -> void:
		if not card_id.is_empty():
			hover_ended.emit()
	)


func _on_area_input_event(_viewport: Node, event: InputEvent, _shape_idx: int) -> void:
	if card_uuid.is_empty():
		return
	if not (event is InputEventMouseButton) or not event.pressed:
		return
	if event.button_index == MOUSE_BUTTON_LEFT:
		clicked.emit(card_uuid)
	elif event.button_index == MOUSE_BUTTON_RIGHT:
		right_clicked.emit(card_uuid)


## Where card faces are read from: this node's override if it has one, else
## whatever the Paths autoload resolved at startup.
func _art_dir() -> String:
	return Paths.resolve(card_art_dir, Paths.card_art_dir)


## Loads this card's face by its keyteki card id (e.g. "ancient-bear").
func set_card(card_id: String) -> void:
	# `path_join` glues path segments with the right separator, and tolerates a
	# trailing slash on the folder - safer than "dir + "/" + name".
	# `-> void` on the function means it returns nothing.
	var tex := _load_texture(_art_dir().path_join(card_id + ".png"))
	if tex == null:
		# push_warning prints to Godot's Output panel in yellow and does NOT
		# stop the game - right for "this one card is missing art". Use
		# push_error for genuine faults. `%` formats like Python's old-style
		# `"%s" % value`; multiple values go in an array.
		push_warning("Card: no art for '%s' in %s" % [card_id, _art_dir()])
		# Degrade to a face-down card rather than an invisible one, so a typo'd
		# id shows up as an obviously wrong card instead of a hole in the board.
		set_facedown()
		return
	# `texture` is inherited from Sprite2D. Assigning it is all it takes to
	# change what is drawn - no manual redraw call needed.
	texture = tex


## Shows a card back. Each player gets their own sleeve colour so it is
## obvious at a glance whose face-down cards you are looking at.
# `variant: String = "blue"` is a default argument: set_facedown() and
# set_facedown("red") are both valid calls.
func set_facedown(variant: String = "blue") -> void:
	var backs := Paths.resolve(cardback_dir, Paths.cardback_dir)
	var tex := _load_texture(backs.path_join("cardback_%s.png" % variant))
	if tex == null:
		push_warning("Card: no cardback '%s' in %s" % [variant, backs])
		return
	texture = tex


## Exhausted cards lie sideways, the same convention the web client uses.
func set_exhausted(exhausted: bool = true) -> void:
	# GDScript has a ternary like Python's: `A if cond else B`.
	# Sprite2D rotates around its own centre by default, which is what we want
	# here - the card pivots in place rather than swinging around a corner.
	rotation_degrees = 90.0 if exhausted else 0.0


## Scales the sprite so the card renders `w` pixels wide whatever the source
## resolution is. Call after set_card()/set_facedown().
func set_display_width(w: float) -> void:
	# Guard: if no texture loaded, get_width() below would crash on null.
	if texture != null:
		# `scale` is a multiplier, not a pixel size - 1.0 means "native size".
		# So the factor is target_width / actual_width. Vector2.ONE is (1,1),
		# and multiplying it scales x and y together, preserving aspect ratio.
		# float() avoids integer division truncating the result to 0.
		scale = Vector2.ONE * (w / float(texture.get_width()))


## Draws this card's counters and its power/armor badges, from the card's own
## wire dictionary. Call after set_card()/set_display_width()/set_exhausted().
##
## Faithful to keyteki: it only draws for cards in the play area, because that
## is the only place keyteki draws them (archonMaker.js:883 gates the whole
## block on `card.location === 'play area'`). Hand and pile cards stay clean.
func set_overlays(card_data: Dictionary) -> void:
	# Rebuild from scratch, so calling this twice does not double-draw. The
	# board tears every card down each render today, but that is a property of
	# today's board, not something this should quietly depend on.
	for node in _overlays:
		node.queue_free()
	_overlays.clear()

	if texture == null:
		return
	if str(card_data.get("location", "")) != "play area":
		return

	_text_counter_rot = -PI / 2.0 if bool(card_data.get("exhausted", false)) else 0.0

	var tokens: Dictionary = card_data.get("tokens", {}) if card_data.get("tokens") is Dictionary else {}

	# --- the two badges, creatures only (archonMaker.js:884-946) -----------
	if str(card_data.get("type", "")) == "creature":
		# The modified-power badge deliberately does NOT fire for power
		# COUNTERS - those already draw as their own token in the grid, and
		# showing them twice would double-count. Subtracting them is what
		# makes this mean "an effect changed power" rather than merely
		# "power differs from printed".
		var modified_power: int = _num(card_data.get("modifiedPower"))
		var total_power: int = modified_power - _num(tokens.get("power"))
		if modified_power != 0 and total_power != _num(card_data.get("powerPrinted")):
			_badge("modifiedPower", BADGE_POWER_POS, str(total_power))

		# NOTE the asymmetry, which is keyteki's rather than a bug here: the
		# badge APPEARS when the card has printed armor, but the number it
		# shows is the armor COUNTER. That reads oddly (printed-armor 1 with
		# no counter shows "0") until you know the engine keeps tokens.armor
		# topped up to the live remaining armor on each state check
		# (game.js:1452) - so the counter really is the number that matters.
		if tokens.has("armor") or _num(card_data.get("armorPrinted")) != 0:
			_badge("armor", BADGE_ARMOR_POS, str(_num(tokens.get("armor"))))

	# --- the counter grid (archonMaker.js:948-1030) ------------------------
	var counters: Array = _counters_for(card_data)
	if counters.is_empty():
		return

	var total: int = counters.size()
	var grid: Dictionary = _solve_grid(total)
	var cols: int = grid["cols"]
	var rows: int = grid["rows"]
	var token_w: float = grid["width"]

	var centre := Vector2((ART_LEFT + ART_RIGHT) / 2.0, (ART_TOP + ART_BOTTOM) / 2.0)
	var start_y: float = centre.y - (float(rows - 1) * token_w) / 2.0

	for i in total:
		var counter: Dictionary = counters[i]
		@warning_ignore("integer_division")
		var row: int = i / cols
		var col: int = i % cols
		# Each row is centred on its own, so a short trailing row sits under
		# the middle of the row above rather than hanging off to the left.
		var in_row: int = mini(cols, total - row * cols)
		var row_start_x: float = centre.x - (float(in_row - 1) * token_w) / 2.0
		var pos := Vector2(row_start_x + float(col) * token_w, start_y + float(row) * token_w)

		var tex := _icon(str(counter["name"]))
		if tex == null:
			# An unknown counter type costs one glyph, not the whole card.
			push_warning("Card: no token art for '%s'" % counter["name"])
			continue
		# `fade` is a broken ward: keyteki keeps drawing it, dimmed, so you can
		# see the ward was spent instead of having it silently disappear.
		var alpha: float = 0.6 if counter["fade"] else 1.0
		_overlays.append(_canvas_sprite(tex, pos, token_w, alpha))

		if counter["showValue"]:
			var s: float = token_w / TOKEN_SPRITE_BASE
			# The 4px/-1px nudge is archonMaker's own optical centring - the
			# power token's artwork is not centred within its own square.
			var dx: float = (4.0 if counter["name"] == "power" else -1.0) * s
			_overlays.append(_canvas_label(str(counter["count"]), pos + Vector2(dx, 0), 50.0 * s))


## Applies the selection/playability ring and dimming filter for one card.
## Call AFTER set_display_width(), since the ring is sized from the card's
## final on-screen width. Safe to call on hand and pile cards too - unlike
## set_overlays, these states are not play-area-only.
## `mine` says whether this card belongs to the player looking at the screen.
## It gates ONLY the "you cannot play this" dim: canPlay means "the viewer can
## play this right now", so it is false on every opponent card by definition -
## which is a statement about whose turn it is, not about the card. Dimming on
## it greys out the entire opposing board permanently.
##
## The `unselectable` dim is deliberately NOT gated: "not a legal target" is
## true of anyone's card during a selection prompt, and should show on both
## sides of the table.
func set_status(card_data: Dictionary, mine: bool = true) -> void:
	for node in _status_nodes:
		node.queue_free()
	_status_nodes.clear()
	material = null
	if texture == null:
		return

	_text_counter_rot = -PI / 2.0 if bool(card_data.get("exhausted", false)) else 0.0

	var selected: bool = bool(card_data.get("selected", false))
	var selectable: bool = bool(card_data.get("selectable", false))
	var unselectable: bool = bool(card_data.get("unselectable", false))
	var can_play: bool = bool(card_data.get("canPlay", false))

	# --- the ring, highest priority first ---------------------------------
	var ring := Color(0, 0, 0, 0)
	if selected:
		ring = RING_SELECTED
	elif selectable:
		ring = RING_SELECTABLE
	elif can_play and not unselectable:
		ring = RING_CAN_PLAY
	elif bool(card_data.get("copying", false)):
		ring = RING_COPYING
	elif bool(card_data.get("controlled", false)):
		ring = RING_CONTROLLED
	elif bool(card_data.get("new", false)):
		ring = RING_NEW
	if ring.a > 0.0:
		_draw_ring(ring)

	# --- the dimming filter -----------------------------------------------
	# Only two things dim a card, and NEITHER of them is exhaustion. keyteki's
	# .card-image.exhausted (tailwind.css:481) is rotation and nothing else -
	# no filter, no opacity - so an exhausted card here is turned sideways and
	# left at full brightness. Dimming it as well was an invention of this
	# client, and it read as "this card is disabled" on a board where half the
	# creatures are legitimately spent.
	var saturation := 1.0
	var brightness := 1.0
	if unselectable:
		# The strongest signal in the game: "this is not a legal target".
		saturation = 0.0
		brightness = 0.7
	elif mine and not can_play and card_data.has("canPlay") and not selected and not selectable:
		saturation *= 0.86
		brightness *= 0.78

	if not is_equal_approx(saturation, 1.0) or not is_equal_approx(brightness, 1.0):
		if _filter_shader == null:
			_filter_shader = Shader.new()
			_filter_shader.code = FILTER_SHADER
		var mat := ShaderMaterial.new()
		mat.shader = _filter_shader
		# Parameters are set AFTER the material is attached, not before, and
		# this order is load-bearing. Setting them straight after `mat.shader
		# = ...` silently drops the FIRST one: the shader has only just been
		# compiled from source and its uniform list is not published yet, so
		# the first write lands nowhere and the uniform keeps its declared
		# default. The symptom is maddeningly specific - `brightness` (set
		# second) worked perfectly while `saturation` (set first) did nothing
		# at all, which reads like a bug in the shader rather than in the
		# order of two adjacent lines.
		material = mat
		mat.set_shader_parameter("saturation", saturation)
		mat.set_shader_parameter("brightness", brightness)

	# --- the selected tick ------------------------------------------------
	if selected:
		_draw_selected_badge()


## The ring is the card's own silhouette, drawn slightly larger and behind it -
## the same trick board.gd already uses for card drop shadows. Doing it this
## way means the ring follows the art's rounded corners exactly, which a plain
## rectangle outline could not.
func _draw_ring(colour: Color) -> void:
	var w: float = float(texture.get_width()) * scale.x
	if w <= 0.0:
		return
	var s := Sprite2D.new()
	s.texture = texture
	# Relative scale, since this is a child: grow by RING_PX on every side.
	s.scale = Vector2.ONE * ((w + 2.0 * RING_PX) / w)
	s.self_modulate = colour
	# Children normally paint OVER their parent; this puts it underneath so
	# only the outer few pixels show, reading as an outline.
	s.show_behind_parent = true
	add_child(s)
	_status_nodes.append(s)


## keyteki marks a selected card with a small green tick disc in its top-right
## corner (tailwind.css:629-648) - a second, unmistakable signal beyond the
## ring, which matters when several cards are ringed at once.
func _draw_selected_badge() -> void:
	# TCO's 16px badge inset 4px on a 65px card, expressed in the card art's
	# own 300-wide space so it scales with everything else here.
	var badge: float = 16.0 / 65.0 * CANVAS.x
	var inset: float = 4.0 / 65.0 * CANVAS.x
	var centre := Vector2(CANVAS.x - inset - badge / 2.0, inset + badge / 2.0)

	var f: float = _canvas_scale()
	var px: float = badge * f
	var panel := Panel.new()
	var style := StyleBoxFlat.new()
	style.bg_color = RING_SELECTED
	# Half the box's size makes the corners meet - i.e. a circle.
	style.set_corner_radius_all(int(px / 2.0))
	style.border_width_bottom = 2
	style.border_width_top = 2
	style.border_width_left = 2
	style.border_width_right = 2
	style.border_color = Color(1, 1, 1, 0.35)
	panel.add_theme_stylebox_override("panel", style)
	panel.size = Vector2(px, px)
	panel.position = _canvas_to_local(centre) - panel.size / 2.0
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(panel)
	_status_nodes.append(panel)

	var tick := _canvas_label("✓", centre, badge * 0.72)
	_status_nodes.append(tick)


## One 60px badge plus its centred number - the shape both the modified-power
## and armor overlays share (archonMaker.js:891-945). `pos` is the badge's
## TOP-LEFT, matching fabric's default image origin.
func _badge(icon_name: String, pos: Vector2, value: String) -> void:
	var tex := _icon(icon_name)
	if tex == null:
		return
	var centre := pos + Vector2(BADGE_W, BADGE_W) / 2.0
	_overlays.append(_canvas_sprite(tex, centre, BADGE_W, 1.0))
	_overlays.append(_canvas_label(value, centre, 35.0))


## Reads a wire field as a number, treating "absent" and "present but null"
## the same way.
##
## This is not defensive padding - it is required. Dictionary.get(key, default)
## only falls back when the key is MISSING, and keyteki sends plenty of keys
## with an explicit JSON null: `powerPrinted` and `armorPrinted` are null on
## every artifact and upgrade, for instance. Calling int(null) is a hard
## runtime error in GDScript ("Nonexistent 'int' constructor"), so every
## numeric field coming off the wire goes through here.
static func _num(value: Variant) -> int:
	if value is int:
		return value
	if value is float:
		return int(value)
	return 0


## Flattens a card's tokens into the drawable counter list, in keyteki's own
## order. Direct port of getCountersForCard (archonMaker.js:1144-1206).
static func _counters_for(card_data: Dictionary) -> Array:
	var out: Array = []
	var tokens: Dictionary = card_data.get("tokens", {}) if card_data.get("tokens") is Dictionary else {}
	for key: String in tokens.keys():
		# armor is skipped here because it has its own dedicated badge.
		if key == "armor":
			continue
		var count: int = _num(tokens[key])
		out.append({
			"name": key,
			"count": count,
			"fade": key == "ward" and bool(card_data.get("wardBroken", false)),
			"showValue": count > 1 or not (key in SINGLE_VALUE_COUNTERS)
		})

	# Counters on an attached upgrade roll UP into the host creature's grid
	# rather than drawing on the upgrade itself - which is right, because in
	# play an upgrade is mostly hidden behind the creature wearing it.
	var upgrades: Array = card_data.get("upgrades", []) if card_data.get("upgrades") is Array else []
	for upgrade: Dictionary in upgrades:
		out.append_array(_counters_for(upgrade))

	out = out.filter(func(c: Dictionary) -> bool: return c["count"] >= 0)
	# Unknown names land at -1 and therefore sort first, exactly as the JS
	# comparator `order.indexOf(a) - order.indexOf(b)` does.
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return TOKEN_ORDER.find(a["name"]) < TOKEN_ORDER.find(b["name"])
	)

	# pseudoDamage is damage about to land (mid-prompt): drawn faded, and
	# always first, so it reads as pending rather than already dealt.
	var pseudo: int = _num(card_data.get("pseudoDamage"))
	if pseudo != 0:
		out.push_front({"name": "damage", "count": pseudo, "fade": true, "showValue": true})

	return out


## Picks the (cols, rows) that lets `total` tokens draw as large as possible
## inside the art box, capped at PREFERRED_TOKEN_W. Ties go to fewer rows,
## then fewer columns, for the most compact arrangement.
## Port of archonMaker.js:968-987.
static func _solve_grid(total: int) -> Dictionary:
	var art_w: float = ART_RIGHT - ART_LEFT
	var art_h: float = ART_BOTTOM - ART_TOP
	var best_cols: int = 1
	var best_rows: int = total
	var best_w: float = -INF
	for c in range(1, total + 1):
		var r: int = ceili(float(total) / float(c))
		var tw: float = minf(PREFERRED_TOKEN_W, minf(art_w / float(c), art_h / float(r)))
		if tw > best_w or (is_equal_approx(tw, best_w) and (r < best_rows or (r == best_rows and c < best_cols))):
			best_cols = c
			best_rows = r
			best_w = tw
	return {"cols": best_cols, "rows": best_rows, "width": best_w}


## Places a sprite by its CENTRE, in the card art's own 300x420 coordinates.
## Converting through the real texture size rather than assuming 300x420 keeps
## this correct if a card's art ever ships at a different resolution.
func _canvas_sprite(tex: Texture2D, canvas_pos: Vector2, canvas_w: float, alpha: float) -> Sprite2D:
	var s := Sprite2D.new()
	s.texture = tex
	s.position = _canvas_to_local(canvas_pos)
	s.scale = Vector2.ONE * ((canvas_w * _canvas_scale()) / float(tex.get_width()))
	s.modulate = Color(1, 1, 1, alpha)
	add_child(s)
	return s


## A number centred on `canvas_pos`, styled like keyteki's token text: near
## white with a heavy black outline, so it stays readable over any art
## (archonMaker.js:726-738 - fill #fdfbfa, black stroke, paintFirst stroke).
func _canvas_label(text: String, canvas_pos: Vector2, canvas_font_size: float) -> Label:
	var f: float = _canvas_scale()
	var size_px: float = canvas_font_size * f
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", maxi(1, int(round(size_px))))
	l.add_theme_color_override("font_color", Color(0.992, 0.984, 0.980))
	l.add_theme_color_override("font_outline_color", Color.BLACK)
	l.add_theme_constant_override("outline_size", maxi(2, int(round(size_px * 0.10))))
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	# Without this a Control swallows the click before the Area2D below ever
	# sees it, which would silently break card clicking.
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.size = Vector2(size_px * 4.0, size_px * 1.6)
	l.position = _canvas_to_local(canvas_pos) - l.size / 2.0
	# Rotating a Control turns it about its top-left unless told otherwise, and
	# these are positioned by their centre - without the pivot an upright number
	# would swing off the token it belongs to.
	if not is_zero_approx(_text_counter_rot):
		l.pivot_offset = l.size / 2.0
		l.rotation = _text_counter_rot
	add_child(l)
	return l


## Card-art coordinates -> this sprite's local space. Sprite2D is centred on
## its position by default, so local (0,0) is the middle of the card while the
## art's own origin is its top-left corner - hence the half-size shift.
func _canvas_to_local(canvas_pos: Vector2) -> Vector2:
	var tex_size := Vector2(texture.get_size())
	return (canvas_pos / CANVAS - Vector2(0.5, 0.5)) * tex_size


## How many texture pixels one art-space unit is worth (1.0 for the usual
## 300px-wide art).
func _canvas_scale() -> float:
	return float(texture.get_width()) / CANVAS.x


## Token/badge art, cached. Deliberately NOT _load_texture: that rounds
## corners, which would clip a circular counter's edge.
func _icon(icon_name: String) -> Texture2D:
	return Art.icon(icon_name, ui_icon_dir)


# `static func` can be called without an instance, and can only touch other
# static members (like _tex_cache above). Loading a PNG has nothing to do with
# any particular card, so static is the honest signature.
static func _load_texture(path: String) -> Texture2D:
	# Cache hit: hand back the already-decoded texture. This is the whole
	# reason the cache exists - Image.load_from_file below decodes the PNG on
	# the CPU and uploads it to the GPU, which is far too slow to repeat.
	if _tex_cache.has(path):
		return _tex_cache[path]
	# load() only handles files Godot imported from res://. This art lives
	# outside the project, so it is read from disk and converted by hand.
	if not FileAccess.file_exists(path):
		return null
	# An Image is raw pixels in main memory - you can read and edit them, but
	# nothing can draw it yet.
	var image := Image.load_from_file(path)
	if image == null:
		return null
	_round_corners(image, CORNER_RADIUS)
	# ImageTexture is the GPU-side object a Sprite2D can actually draw. This is
	# the CPU -> GPU upload, hence caching the result.
	var tex := ImageTexture.create_from_image(image)
	_tex_cache[path] = tex
	return tex


## Punches transparent corners into an image, in place. Only the four corner
## squares are touched, so this stays cheap regardless of image size.
static func _round_corners(image: Image, radius: int) -> void:
	# Guarantee an alpha channel exists - a JPEG-sourced image may be RGB only,
	# and you cannot write transparency into a format that has no alpha.
	image.convert(Image.FORMAT_RGBA8)
	var w := image.get_width()
	var h := image.get_height()
	# Clamp so a silly radius on a tiny image cannot overlap itself.
	# `mini` is integer min (there is `minf` for floats).
	var r := mini(radius, mini(w, h) / 2)
	# Two nested 0/1 loops = the four corners: (0,0) (0,1) (1,0) (1,1).
	for cx in [0, 1]:
		for cy in [0, 1]:
			# Centre of the rounding arc for this corner.
			# For the left corners the arc centre sits `r` in from the left
			# edge; for the right corners, `r` in from the right edge.
			var ox := r if cx == 0 else w - r
			var oy := r if cy == 0 else h - r
			# Walk only the r x r square in this corner - for a 300x420 card
			# with r=16 that is 4 x 256 = ~1k pixels, versus 126k for the whole
			# image. This is why the function is cheap.
			for px in range(r):
				for py in range(r):
					# Mirror the local px/py into real image coordinates.
					var x := px if cx == 0 else w - 1 - px
					var y := py if cy == 0 else h - 1 - py
					# Distance from this pixel to the arc centre decides
					# whether it is inside the rounded corner or outside it.
					var dist := Vector2(x - ox, y - oy).length()
					if dist > float(r):
						# Outside the arc: fully transparent.
						# Colour is read, modified, written back - get_pixel
						# returns a copy, so editing it alone changes nothing.
						var c := image.get_pixel(x, y)
						c.a = 0.0
						image.set_pixel(x, y, c)
					elif dist > float(r) - 1.0:
						# Within 1px of the edge: fade alpha from 1 down to 0
						# across that band. Without this the corner is a hard
						# stair-stepped curve; this is cheap anti-aliasing.
						var c2 := image.get_pixel(x, y)
						c2.a = float(r) - dist  # 1px feather
						image.set_pixel(x, y, c2)


## Plays one of the animations authored on the AnimationPlayer in Card.tscn.
##
## This is the seam between the two halves of the animation work. Motion
## BETWEEN zones stays in board.gd as tweens, because a card's destination is
## computed from a board that changes every turn and cannot be keyframed. What
## a card does IN PLACE - flashing when damaged, and later flipping, dying,
## readying - is a fixed motion on a single known object, so it is authored
## visually on a timeline instead, and board.gd only has to name it.
##
## Deliberately forgiving: an unknown animation name, or a Card built before
## the AnimationPlayer existed, does nothing rather than erroring. These are
## decorative, and a missing flourish must never break a render.
func play_effect(anim: StringName) -> void:
	var player := get_node_or_null("AnimationPlayer") as AnimationPlayer
	if player == null or not player.has_animation(anim):
		return
	# stop() first so a re-trigger restarts from the top; play() alone would
	# carry on from wherever an interrupted run had got to.
	player.stop()
	player.play(anim)


## Lifts and enlarges this card while the pointer is over it.
##
## Base position and scale belong to board.gd, which recomputes them on every
## render - so they are captured when a hover starts and restored verbatim on
## exit. Offsetting from a REMEMBERED base, rather than nudging the current
## values, is what stops repeated hovers from creeping the card up the screen.
var _hover_base_pos: Vector2
var _hover_base_scale: Vector2
var _hover_captured := false
var _hover_tween: Tween

func set_hovered(on: bool) -> void:
	if on and not _hover_captured:
		_hover_base_pos = position
		_hover_base_scale = scale
		_hover_captured = true
	if not _hover_captured:
		return

	# Kill the previous tween first, or sweeping quickly across the hand leaves
	# several tweens all writing position every frame and the card judders.
	if _hover_tween and _hover_tween.is_valid():
		_hover_tween.kill()

	var target_pos := _hover_base_pos
	var target_scale := _hover_base_scale
	# Draw above the neighbouring cards while lifted, and drop straight back
	# afterwards. z_index beats sibling order without disturbing it, so there
	# is no bookkeeping to get out of step - and the overlay layers sit far
	# higher still (board.gd's OVERLAY_Z), so a lifted card cannot cover the
	# log or the prompt.
	z_index = 1 if on else 0
	if on:
		# The lift is along the card's OWN up, not the screen's, so a card
		# tilted by the fan lifts along its own axis and stays in the arc
		# instead of sliding sideways out of it.
		target_pos += Vector2(0, -HOVER_LIFT).rotated(rotation)
		target_scale *= HOVER_SCALE

	_hover_tween = create_tween().set_parallel(true)
	_hover_tween.set_ease(Tween.EASE_OUT).set_trans(Tween.TRANS_CUBIC)
	_hover_tween.tween_property(self, "position", target_pos, HOVER_TIME)
	_hover_tween.tween_property(self, "scale", target_scale, HOVER_TIME)

	if not on:
		# Forget the base once settled, so the NEXT hover re-reads it - the
		# card may legitimately have moved in the meantime.
		_hover_captured = false


## Drops any hover offset immediately, without animating, and forgets the base.
##
## Called by board.gd when a card is REUSED across a render. A pooled card that
## was mid-hover would otherwise have its lifted position captured as the new
## base by the movement tween, and the lift would become permanent.
func clear_hover() -> void:
	_abandon_hover(true)


## Stops a hover and forgets its remembered base, optionally putting the card
## back where the hover found it.
##
## The two callers want opposite things from the same bookkeeping. A re-render
## must RESTORE first, or the movement tween would read a lifted position as
## the point to animate from and bake the offset in permanently. A drag must
## NOT restore, because the pointer is about to own the position anyway - but
## it must still forget the base, or the next hover would animate from a
## position recorded before the drag moved the card.
func _abandon_hover(restore: bool) -> void:
	if _hover_tween and _hover_tween.is_valid():
		_hover_tween.kill()
	if _hover_captured and restore:
		position = _hover_base_pos
		scale = _hover_base_scale
	_hover_captured = false


## Raises this card while it is being dragged, and puts it back on drop.
##
## Also ABANDONS any hover in progress - not just visually. A hover tween and a
## drag both write `position` every frame, so leaving the tween running means
## the two fight over the card and it judders under the pointer. Forgetting the
## captured base as well is what stops the next hover animating from a stale
## position recorded before the drag moved the card.
func set_dragging(on: bool) -> void:
	if on:
		_abandon_hover(false)
	z_index = DRAG_Z if on else 0


## The collision rectangle, kept so the hit area can be narrowed later - see
## set_hit_slice. Null on cards built with interactive = false, which have no
## hit area at all.
var _hit_shape: CollisionShape2D = null


## Restricts this card's clickable/hoverable area to the leftmost `local_width`
## of its face, measured in the card's own texture space.
##
## Why this exists: cards in a hand OVERLAP, and a full-face hit area extends
## underneath the card drawn on top of it. Pointing at the visible sliver of
## one card could therefore hover the card beneath, which is the "funny" part
## of hover in a fan. Each card is given only the strip that is actually
## visible - from its left edge to wherever its right-hand neighbour starts -
## so what you point at is what responds.
##
## Left, specifically, because the fan is built left to right and later cards
## draw on top: a card is occluded on its RIGHT by its successor. The last card
## in the fan has no successor and keeps its whole face.
func set_hit_slice(local_width: float) -> void:
	if _hit_shape == null or texture == null:
		return
	var full := texture.get_size()
	var rect := _hit_shape.shape as RectangleShape2D
	if rect == null:
		return
	# A non-positive or oversized slice means "no occlusion" - restore the
	# whole face rather than clamping to something arbitrary.
	if local_width <= 0.0 or local_width >= full.x:
		rect.size = full
		_hit_shape.position = Vector2.ZERO
		return
	rect.size = Vector2(local_width, full.y)
	# The shape is centred on its own position, and the card's origin is its
	# centre - so the strip's centre sits half a slice in from the left edge.
	_hit_shape.position = Vector2(-full.x / 2.0 + local_width / 2.0, 0.0)


## Back to the full face. Pooled cards outlive a render, so a card sliced while
## it was in the hand would keep that narrow hit area after being played -
## the same stale-state trap as in_hand and the hover wiring.
func reset_hit_area() -> void:
	set_hit_slice(0.0)
