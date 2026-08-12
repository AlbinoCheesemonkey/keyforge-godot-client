# =============================================================================
# board.gd - draws a whole KeyForge table from one captured gamestate.
# =============================================================================
# Heavily commented on purpose - this file is the worked example for how the
# client turns server data into things on screen.
#
# Node2D is the base node for anything positioned in 2D space. It draws nothing
# itself; it is a container/anchor whose children draw relative to it. Compare
# card.gd, which extends Sprite2D because a card *is* a picture.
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

# `preload` loads at parse time (when the script is first compiled), so the
# scene is ready before _ready() runs and costs nothing at instantiation.
# `load` would instead fetch it at the moment the line executes. Preload only
# works with a literal path, which is why it can be a const.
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

## Whose point of view the board is drawn from - that player's side goes on
## the bottom of the screen. Set by whatever is driving the board (see
## LiveGame.gd); left empty for saved fixtures, which identify their own
## perspective player instead. See _identify_players for the full rule.
var perspective_username: String = ""

## DEMO ONLY - not driven by any fixture. Set to a card id (e.g. "urchin") to
## preview how a played action card should look: large, centred on the table,
## in view of both players, before it moves to discard. There is no real data
## to drive this from yet - keyteki's wire format has no "being played" pile
## (server/game/player.js), that location only exists as a diff mid-game - so
## this exists purely to judge the size/position now, ahead of animation work
## actually spawning one when a real "play" diff arrives.
@export var demo_resolving_action_id: String = ""

# ---- layout ---------------------------------------------------------------
# Every magic number the layout depends on lives here rather than being buried
# in the drawing code, so the board can be re-proportioned by editing this
# block alone. Godot's 2D origin (0,0) is the TOP-LEFT and y grows DOWNWARD -
# so a bigger y is further down the screen, which is the opposite of graph
# paper and a very common early trip-up.
const VIEW := Vector2(1600, 900)      # must match project.godot's viewport
const BAND_H := 104.0                 # height of each player's dark band
const PLAY_LEFT := 40.0               # rows are centred between these two, not
const PLAY_RIGHT := 1290.0            # in the whole window - the prompt panel
									  # occupies the space to the right
const DIVIDER_Y := 450.0              # the mat's centre seam

# ROW_OPP_HAND and ROW_MY_HAND (below, past the other rows) are chosen by a
# calculation, not eyeballed - see the comment above ROW_MY_HAND for why that
# matters and what the numbers are.
const ROW_OPP_HAND := 100.0
# Creatures always sit NEAREST the centre divider, so the two battlelines face
# each other across it, with artifacts behind their owner's line. That is how
# the cards sit on a physical table and what keyteki's own client does.
# Spacing leaves headroom for a ready creature carrying upgrades, which grows
# its group past the normal row height.
const ROW_OPP_ARTIFACT := 198.0
const ROW_OPP_CREATURE := 372.0
const ROW_MY_CREATURE := 528.0
const ROW_MY_ARTIFACT := 700.0
## Deliberately low: the hand hangs off the frame edge, the way Arena/Slay the
## Spire/Balatro hold it, so it stays out of the play area, and overlapping
## the artifact row behind it is fine - a held hand is naturally closer to the
## viewer than the table. What is NOT fine is a card going fully off-screen,
## which an earlier, eyeballed value (844) actually did: a fanned card's
## centre sags away from the row's nominal y by up to
## FAN_RADIUS*(1-cos(FAN_DEG_MAX/2)) =~ 22.8px (see the fan comment below for
## why), and 844 + that sag + half a hand card's height (93.8) came to 937.8,
## well past the 900px-tall viewport - so the worst-placed card in a big hand
## was losing its bottom ~38px, name banner included. ROW_MY_HAND is set so
## that even that worst-case card's edge lands 4px inside the frame:
##   900 (VIEW.y) - 4 (margin) - 22.8 (max sag) - 93.8 (half card height)
## ROW_OPP_HAND mirrors the same arithmetic off the top edge.
const ROW_MY_HAND := 779.0

# Deck name and its Decklist button live ON THE BAND, to the right of the
# hand, in the gap before the pile slots. Both edges of that gap move (see
# _build_deck_info's own comment for why), so there is no fixed X/width here
# - _build_hand_row and _build_pile_slots each report back the real edge
# they ended up drawing to, and _ready wires those into _build_deck_info
# directly.
#
# The two rows deck info uses ARE fixed, though: same rhythm _build_band
# uses for its own stats (name_y/icon_y are `top + one of these`), shared as
# constants so _build_deck_info can be called separately from the band's
# other contents (see its comment for why it has to be) and still land on
# the same two lines.
const BAND_NAME_Y_OFFSET := 12.0
const BAND_ICON_Y_OFFSET := 66.0

const CARD_W_BOARD := 108.0
const CARD_W_HAND := 134.0
const CARD_W_OPP_HAND := 104.0
const CARD_W_PILE := 56.0
const CARD_GAP := 12.0
# keyteki's card scans are 300x420, so height = width * 1.4. Everything sizes
# cards by *width* and derives height from this, which means one number
# controls a card's footprint.
const CARD_RATIO := 420.0 / 300.0

# Hand fan: cards sit on a very shallow arc and overlap rather than sitting in
# a spaced row. The pivot is far off-screen, so the curve stays subtle. Keep
# the spread tight enough that consecutive cards overlap - a spread wide
# enough to separate them stops reading as a held hand.
const FAN_RADIUS := 1500.0            # distance to the (off-screen) pivot
const FAN_DEG_PER_CARD := 3.0         # arc each extra card adds
const FAN_DEG_MAX := 20.0             # ceiling, so 12 cards do not wrap around

# Upgrades tuck UNDER their creature and stick out past its top edge. The web
# client shows only a ~15px sliver; on a physical table you slide them out far
# enough to actually read, which is the look being copied here.
const UPGRADE_PEEK := 24.0

# The right-hand UI column: everything that is not a card on the table (the
# preview and the prompt) lines up inside this strip, right of the play area.
const RIGHT_COL_LEFT := 1300.0
const RIGHT_COL_W := 280.0

# Prompt moves to the BOTTOM of the column, so the preview above it can claim
# most of the column's height instead of the two competing for room near the
# top.
const PROMPT_SIZE := Vector2(RIGHT_COL_W, 170.0)
const PROMPT_POS := Vector2(RIGHT_COL_LEFT, VIEW.y - BAND_H - 20.0 - PROMPT_SIZE.y)

# Zoomed card preview: reserved space only for now - nothing drives it yet.
# "Nice and large and readable" is the actual requirement, so it claims the
# full column width and is sized by CARD_RATIO from that, then centred in
# whatever vertical room is left above the prompt.
const PREVIEW_W := RIGHT_COL_W
const PREVIEW_TOP_BOUND := BAND_H + 20.0            # clear of the opponent's band
const PREVIEW_BOTTOM_BOUND := PROMPT_POS.y - 20.0   # clear of the prompt
const PREVIEW_POS := Vector2(
	RIGHT_COL_LEFT,
	(PREVIEW_TOP_BOUND + PREVIEW_BOTTOM_BOUND) / 2.0 - (PREVIEW_W * CARD_RATIO) / 2.0
)

# A resolving action card reads bigger than anything else on the table - it
# is the one moment everyone's attention should be on a single card - so it
# is sized above even the hand cards, not just above the board ones. 280 is
# roughly what the card looked like it should be BEFORE this fix - the glow
# behind it (see _build_resolving_action) was only ever meant to be a subtle
# ~15% halo, but at the old 210 width that halo margin worked out to ~37px
# per side, prominent enough that it read as "the actual target size," with
# the real card sitting small inside it.
const ACTION_RESOLVE_W := 280.0

# NOTE on action cards: there is deliberately no reserved zone for them.
# Physically a played action just gets set down wherever is open in the
# middle of the table, in view of both players, then moves to discard - not
# a fixed spot the way piles are. keyteki's wire format agrees there is no
# fixed spot: cardPiles has no "being played" key (server/game/player.js) -
# it is a transient location that only shows up as a diff mid-game. So
# nothing to build here yet; when animation lands, a played action can be
# spawned directly into that open space rather than into a slot drawn now.

# ---- palette (single place to retheme) ------------------------------------
# Godot Colors are 0.0-1.0 floats, NOT 0-255 bytes. The optional 4th value is
# alpha, so Color(0, 0, 0, 0.30) is 30%-opacity black - used for shadows and
# for tinting a panel without hiding what is behind it.
const C_BAND := Color(0.106, 0.110, 0.125, 0.96)
const C_BAND_EDGE := Color(0.82, 0.72, 0.42, 0.55)
const C_TEXT := Color(0.94, 0.94, 0.92)
const C_DIM := Color(0.66, 0.67, 0.70)
const C_SLOT := Color(0, 0, 0, 0.30)
const C_SLOT_EDGE := Color(1, 1, 1, 0.10)
const C_AMBER := Color(0.98, 0.78, 0.28)
const C_ACTIVE := Color(0.99, 0.87, 0.48)
const C_PANEL := Color(0.09, 0.10, 0.12, 0.94)

# Plain `var` (no @export) = internal state, not shown in the Inspector. The
# leading underscore is a convention meaning "private, do not poke from
# outside" - GDScript does not enforce it, it is a message to humans.
var _me: Dictionary = {}
var _opp: Dictionary = {}
var _icons: Dictionary[String, Texture2D] = {}

func _clear() -> void:
	for child in get_children():
		child.queue_free()


# _ready() is a Godot lifecycle callback: it fires once, automatically, after
# this node and all its children have entered the scene tree. It is the normal
# place to build things. Crucially it does NOT run while you are just looking
# at the scene in the editor - which is why the editor viewport shows an empty
# Node2D and everything only appears when you actually run the scene (F6).
func _ready() -> void:
	# Reading config from the environment lets one build render any fixture
	# from the command line, which is how the screenshot checks work.
	var env_fixture := OS.get_environment("BOARD_FIXTURE")
	if not env_fixture.is_empty():
		fixture_path = env_fixture

	var state := _load_fixture()
	# Bail out quietly if loading failed - _load_fixture already reported why.
	if state.is_empty():
		return

	render(state)

func render(state: Dictionary) -> void:
	_clear()
	_identify_players(state)

	# DRAW ORDER IS CHILD ORDER. Godot draws children in the order they were
	# added, so later add_child calls paint on top of earlier ones. There is no
	# z-index here; the sequence below *is* the layering, back to front.
	# Both hands hang off their own edge of the frame and sit in front of the
	# bands, mirroring each other - held cards, not cards on the table.
	# hideDeckLists is real wire content (server/game/game.js) - true for
	# sealed-style formats where a deck genuinely has not been opened/seen by
	# either player yet, so nobody can browse anybody's list, including their
	# own. Everywhere else, a player normally CAN look up any decklist, own
	# or the opponent's, hence both get a button rather than just the
	# opponent.
	var hide_decks: bool = bool(state.get("hideDeckLists", false))

	_build_mat()
	# Both return where their pile slots begin, so deck info (below) knows
	# its real right-hand boundary for each player.
	var opp_pile_left := _build_band(_opp, 0.0)
	var me_pile_left := _build_band(_me, VIEW.y - BAND_H)

	_build_play_rows(_opp, ROW_OPP_CREATURE, ROW_OPP_ARTIFACT)
	_build_play_rows(_me, ROW_MY_CREATURE, ROW_MY_ARTIFACT)
	# Both return where that hand actually ends, so deck info (below) knows
	# its real left-hand boundary for each player.
	var opp_hand_right := _build_hand_row(_opp, ROW_OPP_HAND, false)
	var me_hand_right := _build_hand_row(_me, ROW_MY_HAND, true)

	# Drawn AFTER the hands, deliberately: a hand card's vertical reach
	# overlaps its own band by design (ROW_*_HAND only guarantees clearing
	# the screen edge, not the band behind it - see ROW_MY_HAND's comment).
	# Built into _build_band, deck info would sometimes render then get
	# painted over by a hand card on top of it. As a separate, later pass it
	# always wins that overlap instead.
	_build_deck_info(_opp, BAND_NAME_Y_OFFSET, BAND_ICON_Y_OFFSET, not hide_decks,
			opp_hand_right, opp_pile_left)
	_build_deck_info(_me, VIEW.y - BAND_H + BAND_NAME_Y_OFFSET, VIEW.y - BAND_H + BAND_ICON_Y_OFFSET, not hide_decks,
			me_hand_right, me_pile_left)

	if not demo_resolving_action_id.is_empty():
		_build_resolving_action(demo_resolving_action_id)

	_build_preview_placeholder()
	_build_prompt(_me)
	if show_log:
		_build_log(state)

	_maybe_screenshot()

# ---- data ------------------------------------------------------------------

func _load_fixture() -> Dictionary:
	# FileAccess.open returns null on failure rather than throwing - GDScript
	# has no exceptions, so checking return values is the norm.
	var file := FileAccess.open(fixture_path, FileAccess.READ)
	if file == null:
		# push_error goes to the Output panel in red and flags the Debugger.
		push_error("Board: fixture not found at %s - generate it with the capture spec (see godot-client-notes)" % fixture_path)
		return {}
	# JSON.parse_string returns a Variant: it could be a Dictionary, an Array,
	# a number, or null if the text was malformed. `Variant` is GDScript's
	# "any type" - you must narrow it before relying on it.
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	# Two guards: is it a dictionary at all, and does it look like a gamestate?
	# The `as Dictionary` cast tells the type checker what we have, so `.has()`
	# resolves. Without it GDScript only knows it is a Variant.
	if typeof(parsed) != TYPE_DICTIONARY or not (parsed as Dictionary).has("players"):
		push_error("Board: fixture at %s is not a gamestate object" % fixture_path)
		return {}
	return parsed


## Works out whose side goes on the bottom of the screen.
##
## Three rules, tried in order - the first two match what the stock client
## does (GameBoard.jsx:135), the middle one keeps fixtures working:
##
## 1. **By username.** If perspective_username names someone in the game, it
##    is them. This is the only rule that works when SPECTATING: a spectator
##    is not a player, so the state they receive personalizes against them
##    and hides BOTH players' private piles - meaning rule 2 finds nobody.
## 2. **By deck pile.** The serializer only includes a "deck" pile for the
##    player a state was built for, so that asymmetry identifies them. This
##    is what the saved fixtures rely on (they carry no username hint), and
##    it is still correct for a real player's own live state.
## 3. **First player.** A spectator with no perspective set has no basis to
##    prefer either seat, so take the first, exactly as the stock client
##    falls back to `Object.values(players)[0]`.
func _identify_players(state: Dictionary) -> void:
	var players: Dictionary = state.get("players", {})
	# Reset both, since render() is now called repeatedly rather than once -
	# stale values from a previous state must not survive into this one.
	_me = {}
	_opp = {}
	if players.is_empty():
		return

	if not perspective_username.is_empty() and players.has(perspective_username):
		_me = players[perspective_username]
	else:
		# Typing the loop variable (`player: Dictionary`) means
		# `player.get(...)` autocompletes and type-checks inside the loop.
		for player: Dictionary in players.values():
			if (player.get("cardPiles", {}) as Dictionary).has("deck"):
				_me = player
				break
		if _me.is_empty():
			_me = players.values()[0]

	# Whoever is left is the opponent. Compared by name rather than by
	# object, so it stays obvious what is being tested.
	var me_name := str(_me.get("name", ""))
	for player: Dictionary in players.values():
		if str(player.get("name", "")) != me_name:
			_opp = player
			break


# ---- mat -------------------------------------------------------------------

func _build_mat() -> void:
	var mat_tex := _load_external(mat_texture_path)
	if mat_tex != null:
		# TextureRect is a Control (UI) node rather than a Sprite2D, chosen
		# purely for STRETCH_TILE: it repeats a small texture to fill a large
		# area, so a ~900px marble tile covers the whole 1600x900 table.
		var mat := TextureRect.new()
		mat.texture = mat_tex
		mat.stretch_mode = TextureRect.STRETCH_TILE
		mat.size = VIEW
		add_child(mat)
	else:
		# Fallback so a missing texture gives a plain neutral table instead of
		# a black void that looks like a crash.
		_rect(Vector2.ZERO, VIEW, Color(0.80, 0.79, 0.76))

	# Soft vignette so the mat reads as a lit surface rather than flat paper.
	# These are just translucent black bars over the top and bottom strips.
	_rect(Vector2.ZERO, Vector2(VIEW.x, 90), Color(0, 0, 0, 0.10))
	_rect(Vector2(0, VIEW.y - 90), Vector2(VIEW.x, 90), Color(0, 0, 0, 0.10))

	# Centre line, like the printed seam between the two halves of the mat.
	_rect(Vector2(0, DIVIDER_Y - 1), Vector2(VIEW.x, 2), Color(0.25, 0.22, 0.18, 0.35))


# ---- stat band -------------------------------------------------------------

## The dark printed band along a player's edge of the mat. Everything is kept
## in a tight cluster at the left and the pile slots at the right. The deck
## name and its Decklist button also live on this band, in the empty middle,
## but are NOT drawn here - see _build_deck_info for why that has to happen
## as a separate, later pass. Returns where the pile slots began (their
## leftmost edge), which is exactly the right-hand boundary that later pass
## needs to know.
# `top` is the band's y position, which is the only difference between the two
# players' bands - passing it in means one function serves both.
func _build_band(player: Dictionary, top: float) -> float:
	_rect(Vector2(0, top), Vector2(VIEW.x, BAND_H), C_BAND)
	# The gold trim goes on whichever side faces the play area: the bottom edge
	# for the top band, the top edge for the bottom band.
	var edge_y: float = top + BAND_H - 2.0 if top == 0.0 else top
	_rect(Vector2(0, edge_y), Vector2(VIEW.x, 2), C_BAND_EDGE)

	# `.get(key, default)` never raises on a missing key - essential here,
	# because the wire format genuinely omits fields (see the class docs).
	var stats: Dictionary = player.get("stats", {})
	var name_y: float = top + BAND_NAME_Y_OFFSET   # first row of the cluster
	var icon_y: float = top + BAND_ICON_Y_OFFSET   # second row

	# Whose turn it is, as a gold edge stripe rather than a word - it reads at
	# a glance and costs no horizontal room. That mattered: an earlier version
	# spelled it out and the wide stat row left nowhere for the hand to sit.
	var is_active: bool = player.get("activePlayer", false)
	if is_active:
		_rect(Vector2(0, top), Vector2(5, BAND_H), C_ACTIVE)

	_label(str(player.get("name", "?")), 19, C_ACTIVE if is_active else C_TEXT,
			Vector2(20, name_y))

	# House sigils - the active house full size and bright, the other two
	# dimmed, mirroring picking one house per turn.
	# The `if ... is Array else []` guard defends against the key being absent
	# or null; iterating null would crash.
	var houses: Array = stats.get("houses", []) if stats.get("houses") is Array else []
	var active_house: Variant = player.get("activeHouse")
	var hx := 152.0   # running x cursor, advanced by each sigil drawn
	for house: Variant in houses:
		var is_active_house: bool = (house == active_house)
		var tex := _icon("house/%s" % house)
		# Icons can legitimately be missing (a house we have no art for), so
		# every icon lookup is null-checked rather than assumed.
		if tex != null:
			var s := _sprite(tex, Vector2(hx, name_y + 15), 34.0 if is_active_house else 26.0)
			# `modulate` multiplies the node's colour; alpha < 1 fades it.
			s.modulate = Color(1, 1, 1, 1.0 if is_active_house else 0.40)
		hx += 32.0

	# Dark Tidings only. Absent from every other set's state, so it is only
	# drawn when the value is something other than the "neutral" default.
	var tide := str(stats.get("tide", "neutral"))
	if tide != "neutral":
		var tide_color := Color(0.42, 0.88, 0.84) if tide == "high" else Color(0.46, 0.60, 0.88)
		_label("TIDE %s" % tide.to_upper(), 13, tide_color, Vector2(hx + 14, name_y + 4))

	# Second row. `x` is a cursor again: each _stat_icon returns the x to
	# continue from, so items pack tightly regardless of how wide the numbers
	# are (amber 5 versus amber 12 shift what follows).
	var x := 20.0
	x = _stat_icon("amber", str(int(stats.get("amber", 0))), x, icon_y, C_AMBER, 30.0)

	# Key tokens, using the real forged/unforged component art.
	for key_name: String in ["red", "blue", "yellow"]:
		# NOTE: keys is an OBJECT ({red: bool, blue: bool, yellow: bool}), not
		# a count. Assuming a number here silently renders "no keys forged".
		var forged: bool = (stats.get("keys", {}) as Dictionary).get(key_name, false)
		var tex := _icon("%skey%s" % ["forged" if forged else "unforged", key_name])
		if tex != null:
			var s := _sprite(tex, Vector2(x + 16, icon_y), 32.0)
			if not forged:
				s.modulate = Color(1, 1, 1, 0.50)
		x += 32.0
	x += 12.0

	# Chains are usually 0, so the icon is skipped entirely rather than shown
	# as a permanent "0" that means nothing.
	var chains := int(stats.get("chains", 0))
	if chains > 0:
		x = _stat_icon("chains", str(chains), x, icon_y, C_TEXT, 26.0)
	x = _stat_icon("keyCost", str(int(stats.get("keyCost", 6))), x, icon_y, C_DIM, 26.0)

	return _build_pile_slots(player, top)


## DECK / DISCARD / ARCHIVE printed into the band, as the real mat does, with
## actual card stacks sitting in the slots.
## Returns the x where the slot area begins (its leftmost edge), so callers
## know how much room is actually free to its left - the slot count varies
## (3 normally, more with prophecies/a token), so that edge moves per player,
## not just per fixture.
func _build_pile_slots(player: Dictionary, top: float) -> float:
	var piles: Dictionary = player.get("cardPiles", {})
	var pile_h := CARD_W_PILE * CARD_RATIO
	var mid: float = top + 8.0 + pile_h / 2.0
	var discard: Array = piles.get("discard", [])
	# Counts come from numDeckCards/numArchivesCards, which exist for BOTH
	# players, rather than from the pile arrays - the opponent's deck array is
	# not in the JSON at all, and their archive is hidden.
	var deck_count := int(player.get("numDeckCards", 0))
	var archives_count := int(player.get("numArchivesCards", 0))

	# Describing the slots as data, then drawing them in one loop below, keeps
	# the drawing code identical for the fixed piles and the optional
	# set-specific ones. Adding a new zone means appending a dictionary.
	var slots: Array[Dictionary] = [
		{"label": "DECK", "count": deck_count, "top_id": null, "stack": true},
		{"label": "DISCARD", "count": discard.size(),
			"top_id": discard.back().get("id") if not discard.is_empty() else null, "stack": false},
		{"label": "ARCHIVE", "count": archives_count, "top_id": null, "stack": false},
	]

	# Extra slots for the set-specific "37th card" mechanics, when present.
	# Both are simply absent from states of other sets, so presence is the test.
	var token_card: Variant = player.get("tokenCard")
	if token_card is Dictionary:
		slots.append({"label": "TOKEN", "count": 1, "top_id": (token_card as Dictionary).get("id"), "stack": false})
	var prophecies: Array = player.get("prophecyCards", []) if player.get("prophecyCards") is Array else []
	for prophecy: Dictionary in prophecies:
		slots.append({"label": "PROPHECY", "count": 1, "top_id": prophecy.get("id"), "stack": false,
				"highlight": prophecy.get("activeProphecy", false)})

	# Right-align the whole group: start far enough left that the last slot
	# ends 24px from the window edge, whatever the slot count turned out to be.
	var x: float = VIEW.x - 24.0 - slots.size() * (CARD_W_PILE + 14.0)
	var area_left := x   # `x` becomes a running cursor below - keep the start.
	for slot: Dictionary in slots:
		var cx: float = x + CARD_W_PILE / 2.0   # slot centre; cards are centred
		var highlight: bool = slot.get("highlight", false)
		# The printed recess: a slightly oversized dark rectangle behind the
		# card, so an empty slot still reads as a place a card belongs.
		_rect(Vector2(cx - CARD_W_PILE / 2.0 - 3, mid - pile_h / 2.0 - 3),
				Vector2(CARD_W_PILE + 6, pile_h + 6),
				C_ACTIVE * Color(1, 1, 1, 0.35) if highlight else C_SLOT)
		# 1px lighter line along the top edge = a shallow bevel.
		_rect(Vector2(cx - CARD_W_PILE / 2.0 - 3, mid - pile_h / 2.0 - 3), Vector2(CARD_W_PILE + 6, 1), C_SLOT_EDGE)

		var count: int = slot["count"]
		var back: String = _sleeve(player)
		if count > 0:
			if slot["stack"]:
				# Three offset backs suggest depth without drawing 23 cards.
				for i in range(mini(3, count)):
					_card(null, Vector2(cx + i * 2 - 2, mid + i * 2 - 2), CARD_W_PILE, false, 0.0, back)
			else:
				# top_id null here means face-down (e.g. archives are hidden).
				_card(slot["top_id"], Vector2(cx, mid), CARD_W_PILE, false, 0.0, back)

		# Single-card zones read better without a redundant "1".
		var text: String = slot["label"] if count <= 1 else "%s %d" % [slot["label"], count]
		# Labels are positioned by their top-left corner, so to centre text
		# under a slot we start it half its width to the left and let the
		# label's own alignment do the centring.
		var label := _label(text, 10, C_DIM, Vector2(cx - 45, mid + pile_h / 2.0 + 6))
		label.size = Vector2(90, 12)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		x += CARD_W_PILE + 14.0

	return area_left


# ---- card zones ------------------------------------------------------------

## A held hand, fanned on an arc. `face_up` also decides which way the fan
## curves: our own hand bows upward from a pivot below the frame, the
## opponent's bows downward from a pivot above it.
##
## Returns the rightmost x any card in the hand actually reaches, so callers
## (deck info, see _build_deck_info) can start "to the right of the hand" at
## the hand's REAL width for this render rather than a fixed guess - a
## 3-card hand and a 20-card hand claim very different amounts of space, and
## the fan's spread is capped independent of count (see FAN_DEG_MAX below),
## so neither extreme is safe to assume from a constant.
func _build_hand_row(player: Dictionary, y: float, face_up: bool) -> float:
	var cards: Array = (player.get("cardPiles", {}) as Dictionary).get("hand", [])
	if cards.is_empty():
		return (PLAY_LEFT + PLAY_RIGHT) / 2.0
	var w: float = CARD_W_HAND if face_up else CARD_W_OPP_HAND
	var count: int = cards.size()
	# Total arc grows with the card count but is capped, so a big hand gets
	# denser rather than wider. `minf` is the float version of min.
	var spread: float = minf(FAN_DEG_PER_CARD * count, FAN_DEG_MAX)
	var centre_x: float = (PLAY_LEFT + PLAY_RIGHT) / 2.0
	# `dir` flips the whole construction for the opponent: +1 puts the pivot
	# below the hand (arc bows up), -1 puts it above (arc bows down).
	var dir: float = 1.0 if face_up else -1.0
	# THE KEY IDEA: imagine a huge wheel whose rim passes through the hand.
	# Its centre is FAN_RADIUS away, far off-screen. Each card sits on the rim
	# and is rotated to match, which is exactly how a real fanned hand behaves.
	var pivot := Vector2(centre_x, y + FAN_RADIUS * dir)
	var rightmost := centre_x

	for i in count:
		# `t` is this card's position along the fan as 0.0 -> 1.0.
		# The count == 1 guard avoids dividing by zero for a single card.
		var t: float = 0.5 if count == 1 else float(i) / float(count - 1)
		# Map t onto the angular spread: leftmost card at -spread/2, rightmost
		# at +spread/2. lerpf(a, b, t) interpolates between a and b.
		# Godot's trig functions take radians, hence deg_to_rad.
		var angle: float = deg_to_rad(lerpf(-spread / 2.0, spread / 2.0, t))
		# Standard polar-to-cartesian: step out from the pivot by FAN_RADIUS at
		# this angle. sin drives horizontal spread, cos vertical; `-cos * dir`
		# points back toward the screen from wherever the pivot sits.
		var pos := pivot + Vector2(sin(angle), -cos(angle) * dir) * FAN_RADIUS
		# Opponent hands are face-down: pass null instead of a card id.
		var id: Variant = cards[i].get("id") if face_up else null
		# Rotating each card by its own angle is what makes it a fan rather
		# than an arc of upright cards.
		_card(id, pos, w, false, rad_to_deg(angle) * dir, _sleeve(player))
		# w/2 ignores the extra width rotation adds - close enough, since a
		# gap gets added on top of this at the call site anyway.
		rightmost = maxf(rightmost, pos.x + w / 2.0)

	return rightmost


## Splits one player's cards in play into the two rows KeyForge actually uses.
##
## `cardsInPlay` arrives as a single flat array, but creatures and artifacts do
## NOT share a row: creatures form the battleline nearest the centre, artifacts
## sit behind it, closer to their owner. Each card carries a `type` field, which
## is the only thing distinguishing them. keyteki's own client groups the same
## way - see client/Components/GameBoard/PlayerBoard.jsx.
func _build_play_rows(player: Dictionary, creature_y: float, artifact_y: float) -> void:
	var cards: Array = (player.get("cardPiles", {}) as Dictionary).get("cardsInPlay", [])
	var creatures: Array = []
	var artifacts: Array = []
	for card_data: Dictionary in cards:
		if str(card_data.get("type", "")) == "creature":
			creatures.append(card_data)
		else:
			# Artifacts, plus anything unusual manual mode may leave in play.
			# keyteki gives those oddities a third row; there is no vertical
			# room for one here, so they share the artifact row rather than
			# being silently dropped.
			artifacts.append(card_data)
	# The battleline is centred; artifacts are left-aligned so the two rows do
	# not compete for the eye, and so a long artifact row grows away from the
	# hand rather than toward it.
	_build_play_row(creatures, creature_y, true)
	_build_play_row(artifacts, artifact_y, false)


## One row of cards in play. `centred` false means left-aligned from PLAY_LEFT.
func _build_play_row(cards: Array, y: float, centred: bool) -> void:
	if cards.is_empty():
		return
	# A sideways (exhausted) card eats its own height in horizontal space.
	# So widths are measured first, then the row is placed - you cannot centre
	# correctly until you know the true total.
	var widths: Array[float] = []
	for card_data: Dictionary in cards:
		widths.append(CARD_W_BOARD * CARD_RATIO if card_data.get("exhausted", false) else CARD_W_BOARD)
	var cards_width: float = 0.0
	for w: float in widths:
		cards_width += w

	# Boards can get big - nine or more artifacts is rare but legal, and a wide
	# battleline is routine. Rather than shrinking the cards (which makes them
	# unreadable), close up the gap and let them overlap, exactly as a real
	# player fans a crowded row. Solving for the gap that makes the row exactly
	# fit yields a negative number once the cards alone overflow, which IS the
	# overlap - so one formula covers both cases.
	var available: float = PLAY_RIGHT - PLAY_LEFT
	var gap: float = CARD_GAP
	if cards.size() > 1 and cards_width + (cards.size() - 1) * CARD_GAP > available:
		gap = (available - cards_width) / float(cards.size() - 1)

	var total: float = cards_width + (cards.size() - 1) * gap
	var x: float = (PLAY_LEFT + PLAY_RIGHT) / 2.0 - total / 2.0 if centred else PLAY_LEFT
	for i in cards.size():
		# Cards are positioned by their CENTRE, so advance half a width, place,
		# then advance the other half plus the gap.
		x += widths[i] / 2.0
		_card_with_upgrades(cards[i], Vector2(x, y))
		x += widths[i] / 2.0 + gap


## A card in play, plus any upgrades attached to it.
##
## Upgrades stay upright and stacked straight up, whatever the creature
## underneath does: when the creature exhausts (rotates sideways), its
## upgrades neither move nor rotate - only the creature card turns. This
## trades some physical literalness (an upgrade is really slid under its
## creature and would turn with it) for something that can never collide with
## a neighbouring card in a crowded row, and for upgrades that stay easy to
## read regardless of board state.
##
## They are drawn first, so they sit behind the creature. The stack is
## centred on `pos`, so adding upgrades grows the group evenly rather than
## shunting the creature off its row.
func _card_with_upgrades(card_data: Dictionary, pos: Vector2) -> void:
	var upgrades: Array = card_data.get("upgrades", []) if card_data.get("upgrades") is Array else []
	var exhausted: bool = card_data.get("exhausted", false)
	if upgrades.is_empty():
		_card(card_data.get("id"), pos, CARD_W_BOARD, exhausted)
		return

	# Shift the creature down by half the stack, so the whole group stays
	# centred on the row instead of the creature sitting at the row's edge.
	var base := pos + Vector2(0, upgrades.size() * UPGRADE_PEEK / 2.0)

	for i in upgrades.size():
		# i = 0 is furthest back, so it sticks out the most (highest).
		# Upgrades are never exhausted visually - `false` is passed regardless
		# of the creature's own state.
		var up_y: float = base.y - (upgrades.size() - i) * UPGRADE_PEEK
		_card(upgrades[i].get("id"), Vector2(base.x, up_y), CARD_W_BOARD, false)

	_card(card_data.get("id"), base, CARD_W_BOARD, exhausted)


# ---- panels ----------------------------------------------------------------

## The deck's name, real wire content (player.deckData.name - server/game/
## player.js), plus its Decklist button - both live directly on the band, in
## the same two-row cluster rhythm as the stats beside them (name_y for the
## top row, icon_y for the bottom), not floating in the open mat.
##
## Positioned to the RIGHT of the hand, between wherever this particular
## hand actually ends (`left_x`) and wherever the pile slots actually begin
## (`right_x`) - both computed and passed in by the caller rather than fixed
## constants here, because both edges genuinely move: a 3-card hand and a
## 20-card hand claim very different width (see _build_hand_row), and the
## pile slots start earlier whenever prophecies or a token card add extra
## ones (see _build_pile_slots). A fixed gap sized for the common case
## collided with either edge under a fixture that did not match it.
##
## Called separately from _build_band, and specifically AFTER both hands are
## drawn (see the call site in _ready) rather than from inside _build_band
## itself - a hand card's vertical reach overlaps its own band by design, so
## drawing this as part of the band would sometimes get it painted over by a
## hand card added later. As its own last pass it always wins that overlap.
##
## No click handling on the button - the same "reserve the space, don't wire
## it up yet" treatment as the card-zoom preview.
func _build_deck_info(player: Dictionary, name_y: float, icon_y: float, show_button: bool,
		left_x: float, right_x: float) -> void:
	var deck_name := str(player.get("deckData", {}).get("name", ""))
	if deck_name.is_empty():
		return

	var gap := 24.0
	var x := left_x + gap
	var w := right_x - gap - x
	# Degrades rather than draws garbage if two fixtures' worth of crowding
	# ever met at once (a huge hand AND a prophecy-heavy board): skip instead
	# of rendering text into a sliver too narrow to read.
	if w < 60.0:
		return

	var name_label := _label(deck_name, 15, C_TEXT, Vector2(x, name_y))
	name_label.size = Vector2(w, 22)
	name_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART

	if not show_button:
		return

	var bw := minf(118.0, w)
	var bh := 26.0
	var by := icon_y - bh / 2.0
	_rect(Vector2(x, by), Vector2(bw, bh), Color(0.20, 0.22, 0.27))
	_rect(Vector2(x, by), Vector2(bw, 1), C_BAND_EDGE)
	var bt := _label("Decklist", 12, C_TEXT, Vector2(x, by + 6))
	bt.size = Vector2(bw, 16)
	bt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER


## DEMO ONLY - see demo_resolving_action_id. Draws one card, large, centred on
## the table where both players can read it - the physical convention for a
## played action card while it resolves, before it moves to discard. A soft
## gold glow behind it is the only embellishment: the point is that nothing
## else on the table should be competing for attention with it.
func _build_resolving_action(card_id: String) -> void:
	var center := Vector2((PLAY_LEFT + PLAY_RIGHT) / 2.0, DIVIDER_Y)
	_card(card_id, center, ACTION_RESOLVE_W)


## Reserved space for a zoomed view of whichever card the player is hovering.
## No hover detection is wired up yet - this only claims the screen real
## estate and draws a placeholder so the layout can be judged now rather
## than guessed at later once hovering is implemented.
func _build_preview_placeholder() -> void:
	var h := PREVIEW_W * CARD_RATIO
	_rect(PREVIEW_POS, Vector2(PREVIEW_W, h), Color(0, 0, 0, 0.20))
	_rect(PREVIEW_POS, Vector2(PREVIEW_W, 1), C_SLOT_EDGE)
	_rect(PREVIEW_POS + Vector2(0, h - 1), Vector2(PREVIEW_W, 1), C_SLOT_EDGE)
	_rect(PREVIEW_POS, Vector2(1, h), C_SLOT_EDGE)
	_rect(PREVIEW_POS + Vector2(PREVIEW_W - 1, 0), Vector2(1, h), C_SLOT_EDGE)

	var label := _label("card preview", 15, C_DIM, PREVIEW_POS + Vector2(0, h / 2.0 - 10))
	label.size = Vector2(PREVIEW_W, 20)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER


## Prompt data is real wire content - promptTitle/menuTitle/buttons appear on
## whichever player's copy of the state currently has a prompt.
func _build_prompt(player: Dictionary) -> void:
	var prompt_title: Variant = player.get("promptTitle")
	var menu_title: Variant = player.get("menuTitle")
	# No prompt for this player: draw nothing at all rather than an empty box.
	if prompt_title == null and menu_title == null:
		return
	# menuTitle is sometimes a plain string and sometimes {text, values} - the
	# server uses the dictionary form when the message has substitutions.
	if menu_title is Dictionary:
		menu_title = (menu_title as Dictionary).get("text", "")

	var pos := PROMPT_POS
	var size := PROMPT_SIZE
	# Drop shadow first (offset, translucent black), then the panel over it.
	_rect(pos + Vector2(3, 4), size, Color(0, 0, 0, 0.30))
	_rect(pos, size, C_PANEL)
	_rect(pos, Vector2(size.x, 30), Color(1, 1, 1, 0.05))   # title bar
	_rect(pos + Vector2(0, 30), Vector2(size.x, 1), C_BAND_EDGE)

	if prompt_title != null:
		var t := _label(str(prompt_title).to_upper(), 14, C_ACTIVE, pos + Vector2(0, 7))
		# Give the label the panel's full width so centring works against it.
		t.size = Vector2(size.x, 20)
		t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	if menu_title != null:
		var m := _label(str(menu_title), 13, C_DIM, pos + Vector2(14, 44))
		m.size = Vector2(size.x - 28, 60)
		# Prompts can be long sentences, so wrap instead of overflowing.
		m.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART

	var buttons: Variant = player.get("buttons")
	if buttons is Array and not (buttons as Array).is_empty():
		var by: float = pos.y + size.y - 44   # stack upward from the bottom
		for button: Dictionary in buttons:
			_rect(Vector2(pos.x + 14, by), Vector2(size.x - 28, 30), Color(0.20, 0.22, 0.27))
			_rect(Vector2(pos.x + 14, by), Vector2(size.x - 28, 1), C_BAND_EDGE)
			var bt := _label(str(button.get("text", "")), 13, C_TEXT, Vector2(pos.x + 14, by + 6))
			bt.size = Vector2(size.x - 28, 18)
			bt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			by += 36.0


## Opt-in fallback only - see show_log.
##
## Lives on the LEFT, deliberately. It was previously at x=1318, which is
## inside the right-hand UI column (RIGHT_COL_LEFT = 1300) and so sat
## directly on top of the card preview - invisible until show_log was turned
## on for the first live game, which is exactly when it showed up.
##
## Honest caveat: at 1600x900 there is no genuinely empty space on the left
## either. The artifact rows are left-aligned from PLAY_LEFT, so a long
## artifact row WILL pass behind this panel. It is therefore drawn
## translucent and kept narrow, and it is opt-in anyway. A real fix means
## either narrowing the play area when the log is on, or making the log an
## overlay that can be toggled at runtime - a layout decision, deferred.
func _build_log(state: Dictionary) -> void:
	var messages: Array = state.get("messages", [])
	var size := Vector2(240, 230)
	# Vertically centred on the mat's seam so it sits between the two
	# battlelines rather than covering either player's cards in play.
	var pos := Vector2(16, DIVIDER_Y - size.y / 2.0)
	_rect(pos, size, Color(C_PANEL.r, C_PANEL.g, C_PANEL.b, 0.82))
	var y: float = pos.y + 8
	# slice() takes the tail of the array; maxi() clamps at 0 so a short log
	# does not produce a negative start index.
	for entry: Dictionary in messages.slice(maxi(0, messages.size() - 9)):
		var line := _label(_flatten_message(entry.get("message", [])), 11, C_DIM, Vector2(pos.x + 10, y))
		line.size = Vector2(size.x - 20, 24)
		line.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		y += 25.0


## keyteki log entries are arrays mixing plain strings, numbers and objects
## carrying a name/label - flatten them into something printable.
##
## Crucially the structure NESTS: `formatArray` (server/game/gamechat.js:156)
## wraps a sub-message as `{message: [...]}`, whose value is another fragment
## array of exactly the same shape. Without recursing into that, those
## fragments fall through to `str(...)` and dump a raw Godot dictionary into
## the log - which is exactly what a live game showed, since every fixture
## built so far had only flat messages.
func _flatten_message(parts: Variant) -> String:
	# Defensive on both ends: the field is usually an Array but not always.
	if parts is String:
		return parts
	if parts is Dictionary:
		# A lone fragment rather than a list of them - unwrap it the same way
		# the loop below would.
		return _flatten_fragment(parts as Dictionary)
	if not (parts is Array):
		return str(parts)
	var out := ""
	for part: Variant in parts:
		if part is Dictionary:
			out += _flatten_fragment(part as Dictionary)
		else:
			out += str(part)
	return out


## One fragment of a log message. Order matters: a nested {message: [...]}
## must be recursed into BEFORE falling back to name/label, since a wrapper
## carries no name of its own.
func _flatten_fragment(d: Dictionary) -> String:
	if d.has("message"):
		return _flatten_message(d["message"])
	# Card/player references carry a "name"; links carry a "label".
	if d.has("name"):
		return str(d["name"])
	if d.has("label"):
		return str(d["label"])
	return ""


# ---- helpers ---------------------------------------------------------------
# Small factory functions. Everything on screen is created in code, so these
# keep the building functions above readable rather than drowning in
# five-line node setups.

## card_id == null means face-down. `rot_deg` tilts the card (used by the hand
## fan); exhausted cards ignore it and lie flat sideways. `back` picks which
## sleeve colour a face-down card wears.
func _card(card_id: Variant, pos: Vector2, width: float, exhausted: bool = false,
		rot_deg: float = 0.0, back: String = "blue") -> Node2D:
	# instantiate() makes a fresh copy of the Card scene - the equivalent of
	# constructing an object from a class. The preloaded scene is the template;
	# each call produces an independent node.
	var card := CardScene.instantiate()
	if card_id is String:
		card.set_card(card_id)
	else:
		card.set_facedown(back)
	# Order matters: set the texture first, because set_display_width divides
	# by the texture's width and would do nothing on a card with no texture.
	card.set_display_width(width)
	card.set_exhausted(exhausted)
	# Exhausted already means rotated 90 degrees, so a fan tilt would fight it.
	if not exhausted:
		card.rotation_degrees = rot_deg
	card.position = pos

	# Physical cards sit above the mat and cast a shadow - same sprite in
	# black, nudged, added first so it draws underneath.
	# `self_modulate` tints only this node; `modulate` would also tint its
	# children. Reusing the card's own texture means the shadow matches the
	# card's silhouette exactly, rounded corners and all.
	var shadow := Sprite2D.new()
	shadow.texture = card.texture
	shadow.scale = card.scale
	shadow.rotation = card.rotation
	shadow.self_modulate = Color(0, 0, 0, 0.30)
	shadow.position = pos + Vector2(3, 5)
	add_child(shadow)

	# Added second, so the card paints over its own shadow.
	add_child(card)
	return card


## Draws an icon with its value beside it, and returns the x to carry on from.
func _stat_icon(icon_name: String, value: String, x: float, mid: float, color: Color, size: float) -> float:
	var tex := _icon(icon_name)
	if tex != null:
		# Sprites are centred on their position; the +size/2 converts the
		# left-edge cursor `x` into a centre point.
		_sprite(tex, Vector2(x + size / 2.0, mid), size)
	# Labels anchor top-left, so shift up by roughly half the text height.
	_label(value, 18, color, Vector2(x + size + 4, mid - 13))
	# Rough advance: 14px per digit. Approximate on purpose - measuring real
	# text width needs a font lookup, and this is close enough for a HUD.
	return x + size + 4 + 14.0 * value.length() + 10.0


## Each side sleeves their deck differently, so a face-down card always says
## whose it is without needing a label.
func _sleeve(player: Dictionary) -> String:
	# Dictionaries compare by reference here: _me holds the same object we
	# stored in _identify_players, so this is an identity test.
	return "blue" if player == _me else "red"


func _icon(icon_name: String) -> Texture2D:
	# Same caching rationale as card.gd: the key tokens and sigils are drawn
	# for both players, so each PNG is decoded once per run.
	if _icons.has(icon_name):
		return _icons[icon_name]
	var tex := _load_external(ui_icon_dir.path_join(icon_name + ".png"))
	if tex == null:
		# Warn rather than error: a missing icon costs one glyph, not the board.
		push_warning("Board: missing icon '%s' in %s" % [icon_name, ui_icon_dir])
	else:
		# Only successful loads are cached, so a file appearing later is picked
		# up on the next run instead of being remembered as missing.
		_icons[icon_name] = tex
	return tex


## Reads an image from anywhere on disk (not just res://) and uploads it.
func _load_external(path: String) -> Texture2D:
	if not FileAccess.file_exists(path):
		return null
	var image := Image.load_from_file(path)
	if image == null:
		return null
	return ImageTexture.create_from_image(image)


func _sprite(tex: Texture2D, pos: Vector2, display_size: float) -> Sprite2D:
	# Sprite2D.new() creates a node that is NOT in the scene tree yet - nothing
	# renders until add_child puts it there.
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
	# Theme overrides change this one node's appearance without defining a
	# whole Theme resource. The override *name* must match Godot's internal
	# property name exactly ("font_size", "font_color"), or it silently does
	# nothing - a common and confusing gotcha.
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	# A 1px dark shadow keeps light text legible over the pale marble mat.
	label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.55))
	label.add_theme_constant_override("shadow_offset_x", 1)
	label.add_theme_constant_override("shadow_offset_y", 1)
	add_child(label)
	return label


func _rect(pos: Vector2, size: Vector2, color: Color) -> ColorRect:
	# ColorRect is the simplest possible "filled rectangle" node. Used here for
	# bands, slots, panels, shadows and separator lines - a 1px-tall rect is a
	# perfectly good line.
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
	# `await` pauses this function until the signal fires, without blocking the
	# engine. We need the frame to have actually been drawn before reading it
	# back - two frames because the first completes the frame that was already
	# in flight when _ready ran, and the second is the one containing our nodes.
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	# Pull the rendered frame off the GPU back into a CPU-side Image so it can
	# be written to disk.
	var image := get_viewport().get_texture().get_image()
	print("[Board] screenshot saved to %s (err=%d)" % [out, image.save_png(out)])
	get_tree().quit()
