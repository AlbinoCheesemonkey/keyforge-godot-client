# =============================================================================
# table.gd - the table itself, and the furniture printed on it.
# =============================================================================
# The surface, both players' dark stat bands, the pile slots recessed into
# them, the deck name and its Decklist button, and the reference pane holding
# the token/prophecy cards.
#
# What these have in common is that they are the parts of the board that do NOT
# move: fixed places that cards arrive at, rather than the cards themselves
# (zones.gd) or the things that float over the top (overlays.gd).
#
# Several of these functions RETURN AN EDGE rather than nothing - where the
# pile slots began, where the hand actually ended - because the deck-name
# cluster has to fit in the gap between two boundaries that both move: a
# 3-card hand and a 20-card hand claim very different width, and the slots
# start earlier whenever prophecies or a token card add extra ones.
extends RefCounted

const Layout := preload("res://scripts/board/layout.gd")
const Widgets := preload("res://scripts/ui/widgets.gd")
const Art := preload("res://scripts/ui/art.gd")
const Overlays := preload("res://scripts/board/overlays.gd")

## The board this draws onto.
var _board: Node2D


func _init(board: Node2D) -> void:
	_board = board


# ---- mat -------------------------------------------------------------------


## The table surface texture: this node's override if it has one, else
## keyteki's own generic board art.
##
## bgs/ also holds one background per house, which is what TCO keys off the
## active house - worth doing later, but a per-house surface that changes every
## turn is a bigger decision than a default, so this stays on the neutral one.
func _mat_path() -> String:
	return Paths.resolve(_board.mat_texture_path, Paths.board_bg_dir.path_join("keyforge.png"))


## The surface, its lighting, and the zone plates printed on it.
##
## The old surface was a ~900px marble tile repeated with STRETCH_TILE, which
## was the whole reason the board read as pale grey concrete: card art has
## nowhere to pop against a light neutral ground, and at 1600x900 the repeat
## was plainly visible as a seam down the middle. keyteki already ships the
## board art its own client uses, at 1920x1080 and pre-dimmed - the same 16:9
## as our viewport, so it scales to fit exactly with no tiling and no crop.
func build_mat() -> void:
	var mat_tex: Texture2D = Art.external(_mat_path())
	if mat_tex != null:
		var mat := TextureRect.new()
		mat.texture = mat_tex
		# SCALE, not TILE: one image covering the table. The source is the same
		# aspect as the viewport, so nothing distorts; KEEP_ASPECT_COVERED would
		# be the safer choice if that ever stopped being true.
		mat.stretch_mode = TextureRect.STRETCH_SCALE
		mat.size = Layout.VIEW
		# Knocked well down - see C_MAT_TINT for why this is not optional.
		mat.modulate = Layout.C_MAT_TINT
		_board.add_child(mat)
	else:
		# Fallback so a missing texture gives a plain dark table rather than a
		# black void that looks like a crash.
		Widgets.rect(_board, Vector2.ZERO, Layout.VIEW, Color(0.10, 0.10, 0.12))

	# A real radial falloff, so the surface reads as a lit thing. Drawn OVER the
	# art and UNDER everything else, which is why it lives here rather than as
	# an overlay.
	Widgets.vignette(_board, Layout.VIEW, Layout.VIGNETTE_STRENGTH, Layout.VIGNETTE_RADIUS)

	_build_zone_plates()

	# Centre line, like the printed seam between the two halves of the mat.
	Widgets.rect(_board, Vector2(0, _board.at("Divider").y - 1), Vector2(Layout.VIEW.x, 2),
			Color(0.86, 0.76, 0.48, 0.18))


## The four printed rectangles saying where cards go: each player's battleline
## and their artifact row.
##
## They exist because of what an empty table looked like without them. The
## board is 1600x900 and a real game often has three or four cards on it, so
## most of the surface is bare - and bare dark surface reads as "nothing has
## loaded" rather than as "this zone is empty". A plate turns the same emptiness
## into a place that is waiting for a card.
##
## Sized from the same numbers the rows lay cards out with, so a plate cannot
## drift out of agreement with what lands on it.
func _build_zone_plates() -> void:
	var left: float = _board.at("PlayLeft").x - Layout.PLATE_PAD
	var right: float = _board.at("PlayRight").x + Layout.PLATE_PAD
	var card_h: float = Layout.CARD_W_BOARD * Layout.CARD_RATIO
	var h: float = card_h + 2.0 * Layout.PLATE_PAD
	for row: String in ["OppArtifact", "OppCreature", "MyCreature", "MyArtifact"]:
		var y: float = _board.at(row).y - h / 2.0
		Widgets.plate(_board, Vector2(left, y), Vector2(right - left, h),
				Layout.C_PLATE, Layout.C_PLATE_RIM, Layout.PLATE_RADIUS)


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
func build_band(player: Dictionary, top: float) -> float:
	Widgets.rect(_board, Vector2(0, top), Vector2(Layout.VIEW.x, Layout.BAND_H), Layout.C_BAND)
	# The gold trim goes on whichever side faces the play area: the bottom edge
	# for the top band, the top edge for the bottom band.
	var edge_y: float = top + Layout.BAND_H - 2.0 if top == 0.0 else top
	Widgets.rect(_board, Vector2(0, edge_y), Vector2(Layout.VIEW.x, 2), Layout.C_BAND_EDGE)

	# `.get(key, default)` never raises on a missing key - essential here,
	# because the wire format genuinely omits fields (see the class docs).
	var stats: Dictionary = player.get("stats", {})
	var name_y: float = top + Layout.BAND_NAME_Y_OFFSET   # first row of the cluster
	var icon_y: float = top + Layout.BAND_ICON_Y_OFFSET   # second row

	# Whose turn it is, as a gold edge stripe rather than a word - it reads at
	# a glance and costs no horizontal room. That mattered: an earlier version
	# spelled it out and the wide stat row left nowhere for the hand to sit.
	var is_active: bool = player.get("activePlayer", false)
	if is_active:
		Widgets.rect(_board, Vector2(0, top), Vector2(5, Layout.BAND_H), Layout.C_ACTIVE)

	# Bombardier, KeyForge's own face - the two player names and the two deck
	# names are the only real headings on the table, and setting them apart
	# from the body text is most of what stops the bands reading as a debug
	# HUD.
	Widgets.label(_board, str(player.get("name", "?")), 20, Layout.C_ACTIVE if is_active else Layout.C_TEXT,
			Vector2(20, name_y), true)

	# House sigils - the active house full size and bright, the other two
	# dimmed, mirroring picking one house per turn.
	# The `if ... is Array else []` guard defends against the key being absent
	# or null; iterating null would crash.
	var houses: Array = stats.get("houses", []) if stats.get("houses") is Array else []
	var active_house: Variant = player.get("activeHouse")
	var hx := 152.0   # running x cursor, advanced by each sigil drawn
	for house: Variant in houses:
		var is_active_house: bool = (house == active_house)
		var tex: Texture2D = _board.icon("house/%s" % house)
		# Icons can legitimately be missing (a house we have no art for), so
		# every icon lookup is null-checked rather than assumed.
		if tex != null:
			var s := Widgets.sprite(_board, tex, Vector2(hx, name_y + 15), 34.0 if is_active_house else 26.0)
			# `modulate` multiplies the node's colour; alpha < 1 fades it.
			s.modulate = Color(1, 1, 1, 1.0 if is_active_house else 0.40)
		hx += 32.0

	# Dark Tidings only. Absent from every other set's state, so it is only
	# drawn when the value is something other than the "neutral" default.
	var tide := str(stats.get("tide", "neutral"))
	if tide != "neutral":
		var tide_color := Color(0.42, 0.88, 0.84) if tide == "high" else Color(0.46, 0.60, 0.88)
		Widgets.label(_board, "TIDE %s" % tide.to_upper(), 13, tide_color, Vector2(hx + 14, name_y + 4))

	# Second row. `x` is a cursor again: each _stat_icon returns the x to
	# continue from, so items pack tightly regardless of how wide the numbers
	# are (amber 5 versus amber 12 shift what follows).
	var x := 20.0
	x = _stat_icon("amber", str(int(stats.get("amber", 0))), x, icon_y, Layout.C_AMBER, 30.0)

	# Key tokens, using the real forged/unforged component art.
	for key_name: String in ["red", "blue", "yellow"]:
		# NOTE: keys is an OBJECT ({red: bool, blue: bool, yellow: bool}), not
		# a count. Assuming a number here silently renders "no keys forged".
		var forged: bool = (stats.get("keys", {}) as Dictionary).get(key_name, false)
		var tex: Texture2D = _board.icon("%skey%s" % ["forged" if forged else "unforged", key_name])
		if tex != null:
			var s := Widgets.sprite(_board, tex, Vector2(x + 16, icon_y), 32.0)
			if not forged:
				s.modulate = Color(1, 1, 1, 0.50)
		x += 32.0
	x += 12.0

	# Chains are usually 0, so the icon is skipped entirely rather than shown
	# as a permanent "0" that means nothing.
	var chains := int(stats.get("chains", 0))
	if chains > 0:
		x = _stat_icon("chains", str(chains), x, icon_y, Layout.C_TEXT, 26.0)
	x = _stat_icon("keyCost", str(int(stats.get("keyCost", 6))), x, icon_y, Layout.C_DIM, 26.0)

	return _build_pile_slots(player, top)


## DECK / DISCARD / ARCHIVE printed into the band, as the real mat does, with
## actual card stacks sitting in the slots.
## Returns the x where the slot area begins (its leftmost edge), so callers
## know how much room is actually free to its left - the slot count varies
## (3 normally, more with prophecies/a token), so that edge moves per player,
## not just per fixture.
func _build_pile_slots(player: Dictionary, top: float) -> float:
	var piles: Dictionary = player.get("cardPiles", {})
	var pile_h := Layout.CARD_W_PILE * Layout.CARD_RATIO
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
	var purged: Array = piles.get("purged", [])
	var slots: Array[Dictionary] = [
		{"label": "DECK", "count": deck_count, "top_id": null, "stack": true, "pile": "deck"},
		{"label": "DISCARD", "count": discard.size(),
			"top_id": discard.back().get("id") if not discard.is_empty() else null,
			"stack": false, "pile": "discard"},
		{"label": "ARCHIVE", "count": archives_count, "top_id": null, "stack": false, "pile": "archives"},
	]
	# PURGED had no slot at all until now, so purged cards simply vanished
	# from the board. keyteki only shows it when it is non-empty (or in manual
	# mode), and the same rule applies here - an always-visible empty slot on
	# every board would be noise, since most games purge nothing.
	if not purged.is_empty():
		slots.append({"label": "PURGED", "count": purged.size(),
				"top_id": purged.back().get("id"), "stack": false, "pile": "purged"})

	# NOTE: the set-specific "37th card" zones (tokenCard, prophecyCards) used
	# to get pile slots here. They now live in the right column's reference
	# pane instead - see _build_reference_pane - which is where TCO keeps them
	# and where there is room to show them as real cards rather than 56px
	# thumbnails. Drawing them in both places just duplicated them.

	# Right-align the whole group: start far enough left that the last slot
	# ends 24px from the window edge, whatever the slot count turned out to be.
	var x: float = Layout.VIEW.x - 24.0 - slots.size() * (Layout.CARD_W_PILE + 14.0)
	var area_left := x   # `x` becomes a running cursor below - keep the start.
	for slot: Dictionary in slots:
		var cx: float = x + Layout.CARD_W_PILE / 2.0   # slot centre; cards are centred
		var highlight: bool = slot.get("highlight", false)
		# The printed recess: a slightly oversized dark rectangle behind the
		# card, so an empty slot still reads as a place a card belongs.
		Widgets.rect(_board, Vector2(cx - Layout.CARD_W_PILE / 2.0 - 3, mid - pile_h / 2.0 - 3),
				Vector2(Layout.CARD_W_PILE + 6, pile_h + 6),
				Layout.C_ACTIVE * Color(1, 1, 1, 0.35) if highlight else Layout.C_SLOT)
		# 1px lighter line along the top edge = a shallow bevel.
		Widgets.rect(_board, Vector2(cx - Layout.CARD_W_PILE / 2.0 - 3, mid - pile_h / 2.0 - 3), Vector2(Layout.CARD_W_PILE + 6, 1), Layout.C_SLOT_EDGE)

		var count: int = slot["count"]
		var back: String = _board.sleeve(player)
		if count > 0:
			if slot["stack"]:
				# Three offset backs suggest depth without drawing 23 cards.
				for i in range(mini(3, count)):
					_board.card(null, Vector2(cx + i * 2 - 2, mid + i * 2 - 2), Layout.CARD_W_PILE, false, 0.0, back)
			else:
				# top_id null here means face-down (e.g. archives are hidden).
				_board.card(slot["top_id"], Vector2(cx, mid), Layout.CARD_W_PILE, false, 0.0, back)

		# Single-card zones read better without a redundant "1".
		var text: String = slot["label"] if count <= 1 else "%s %d" % [slot["label"], count]
		# Labels are positioned by their top-left corner, so to centre text
		# under a slot we start it half its width to the left and let the
		# label's own alignment do the centring.
		var label := Widgets.label(_board, text, 10, Layout.C_DIM, Vector2(cx - 45, mid + pile_h / 2.0 + 6))
		label.size = Vector2(90, 12)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER

		# An invisible button over the whole slot makes the pile openable.
		# Only piles whose contents this player is actually allowed to see get
		# one: the wire format already enforces that (the opponent's deck is
		# absent entirely, their archives arrive as facedown entries), so the
		# test is simply "did the server send us real cards for this pile?".
		var pile_name := str(slot.get("pile", ""))
		var contents: Array = piles.get(pile_name, []) if piles.get(pile_name) is Array else []
		if not contents.is_empty() and Overlays.pile_is_viewable(pile_name, contents):
			var hit := Button.new()
			hit.flat = true
			hit.position = Vector2(cx - Layout.CARD_W_PILE / 2.0 - 3, mid - pile_h / 2.0 - 3)
			hit.size = Vector2(Layout.CARD_W_PILE + 6, pile_h + 6)
			hit.tooltip_text = "View %s" % slot["label"]
			var title: String = "%s - %s" % [str(player.get("name", "")), slot["label"]]
			hit.pressed.connect(func() -> void: _board.overlays().show_pile(title, contents))
			_board.add_child(hit)
		x += Layout.CARD_W_PILE + 14.0

	return area_left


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
func build_deck_info(player: Dictionary, name_y: float, icon_y: float, show_button: bool,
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

	var name_label := Widgets.label(_board, deck_name, 16, Layout.C_TEXT, Vector2(x, name_y), true)
	name_label.size = Vector2(w, 22)
	name_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART

	if not show_button:
		return

	# A REAL button now. It was a rectangle with a label on it, wired to
	# nothing - it looked exactly like the working buttons beside it, did not
	# respond to a hover, and did nothing when clicked. A control that lies
	# about being a control is worse than no control.
	var bw := minf(118.0, w)
	var bh := 26.0
	var by := icon_y - bh / 2.0
	var cards := _decklist_cards(player)
	var btn := Widgets.prompt_button(_board, "Decklist", Vector2(x, by), Vector2(bw, bh))
	if cards.is_empty():
		btn.disabled = true
		return
	btn.pressed.connect(func() -> void: _board.overlays().show_pile(deck_name, cards))


## Opens a player's decklist as if the button had been pressed. Exists so the
## screenshot harness can capture the popup, which it otherwise never could -
## it renders one frame and quits, and has no way to click anything.
func open_decklist(player: Dictionary) -> void:
	var cards := _decklist_cards(player)
	if cards.is_empty():
		return
	var deck_name := str((player.get("deckData", {}) as Dictionary).get("name", "Decklist"))
	_board.overlays().show_pile(deck_name, cards)


## A player's whole deck, as the pile popup wants it.
##
## deckData.cards arrives GROUPED - [{count: 3, card: {...}}, ...] - because
## that is how a deck is written down. A decklist has to show the copies:
## knowing you have three Ancient Bears rather than one is most of what you
## consult a decklist for. So each entry is expanded to its count, which is
## also why the popup had to learn to fit 36 tiles.
##
## No uuids: these are deck ENTRIES, not card instances on a board, so nothing
## here is clickable - which the popup already handles, since it only wires a
## click when a card carries a uuid.
func _decklist_cards(player: Dictionary) -> Array:
	var deck_data: Dictionary = player.get("deckData", {}) if player.get("deckData") is Dictionary else {}
	var entries: Array = deck_data.get("cards", []) if deck_data.get("cards") is Array else []
	var out: Array = []
	for entry: Variant in entries:
		if not (entry is Dictionary):
			continue
		var card: Variant = (entry as Dictionary).get("card")
		if not (card is Dictionary):
			continue
		var id: Variant = (card as Dictionary).get("id")
		if id == null:
			continue
		for _i in maxi(1, int((entry as Dictionary).get("count", 1))):
			out.append({"id": id})
	return out


## The top of the right column: the pieces of state that belong to a player
## but are not cards in play - the token creature card, the prophecy cards,
## and the tide card. TCO gives these their own pane (ReferenceCardPane.jsx);
## this client previously had nowhere to put them, so `tokenCard` and
## `prophecyCards` only ever showed up as extra pile slots.
func build_reference_pane(player: Dictionary) -> void:
	var y: float = _board.at("ReferencePane").y
	var x: float = _board.at("ReferencePane").x

	var token_card: Variant = player.get("tokenCard")
	if token_card is Dictionary:
		var label := Widgets.label(_board, "TOKEN", 10, Layout.C_DIM, Vector2(x, y))
		label.size = Vector2(Layout.RIGHT_COL_W, 12)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		y += 14.0
		_board.card(str((token_card as Dictionary).get("id", "")),
				Vector2(x + Layout.RIGHT_COL_W / 2.0, y + Layout.REF_CARD_W * Layout.CARD_RATIO / 2.0), Layout.REF_CARD_W)
		y += Layout.REF_CARD_W * Layout.CARD_RATIO + 12.0

	var prophecies: Array = player.get("prophecyCards", []) if player.get("prophecyCards") is Array else []
	if not prophecies.is_empty():
		var label := Widgets.label(_board, "PROPHECIES", 10, Layout.C_DIM, Vector2(x, y))
		label.size = Vector2(Layout.RIGHT_COL_W, 12)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		y += 14.0
		# Two columns, as TCO lays them out (.prophecy-grid).
		var pw: float = (Layout.RIGHT_COL_W - 18.0) / 2.0
		var ph: float = pw * Layout.CARD_RATIO
		for i in prophecies.size():
			@warning_ignore("integer_division")
			var row: int = i / 2
			var col: int = i % 2
			var p: Dictionary = prophecies[i]
			var node: Node2D = _board.card(str(p.get("id", "")),
					Vector2(x + 6.0 + pw / 2.0 + float(col) * (pw + 6.0),
							y + ph / 2.0 + float(row) * (ph + 6.0)), pw)
			# An active prophecy is the one that can actually fire, so it is
			# the only one shown at full strength.
			if not bool(p.get("activeProphecy", false)):
				node.modulate = Color(1, 1, 1, 0.55)


## Draws an icon with its value beside it, and returns the x to carry on from.
func _stat_icon(icon_name: String, value: String, x: float, mid: float, color: Color, size: float) -> float:
	var tex: Texture2D = _board.icon(icon_name)
	if tex != null:
		# Sprites are centred on their position; the +size/2 converts the
		# left-edge cursor `x` into a centre point.
		Widgets.sprite(_board, tex, Vector2(x + size / 2.0, mid), size)
	# Labels anchor top-left, so shift up by roughly half the text height.
	Widgets.label(_board, value, 18, color, Vector2(x + size + 4, mid - 13))
	# Rough advance: 14px per digit. Approximate on purpose - measuring real
	# text width needs a font lookup, and this is close enough for a HUD.
	return x + size + 4 + 14.0 * value.length() + 10.0
