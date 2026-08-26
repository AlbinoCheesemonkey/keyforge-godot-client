# =============================================================================
# zones.gd - where the cards go.
# =============================================================================
# The two fanned hands, the two battlelines, the artifact rows, upgrades
# stacked under their creature - and the gestures that move cards between them:
# rearranging your hand, and the ghost slot showing which flank a dragged
# creature would join.
#
# The recurring idea here is that positions are recorded AS THEY ARE LAID OUT
# rather than read back off the nodes afterwards. Pooled cards are tweened, so
# straight after layout a card still reports where it was LAST render - and
# hit areas, hand slots and the battleline bounds measured from those would all
# describe the previous arrangement. That bug is why hover and dragging used to
# go wrong specifically after a rearrange.
extends RefCounted

const Layout := preload("res://scripts/board/layout.gd")
const Widgets := preload("res://scripts/ui/widgets.gd")

## The board this draws onto.
var _board: Node2D


func _init(board: Node2D) -> void:
	_board = board


## The player's preferred order for their own hand, as a list of card uuids.
##
## Purely a Layout.VIEW preference. The server owns the real hand array and will keep
## sending it in its own order, so this cannot be a mutation of the state - it
## is a sort applied on the way to the screen, re-applied on every render.
## Reordering your hand is not a game action and keyteki is never told about it,
## exactly like physically fanning your cards differently at a table.
var _hand_order: Array = []


## Where each of your hand cards ended up on screen this render, in display
## order: [{uuid, x}, ...]. reorder_hand needs somewhere to compare a dropped
## card's x against, and the laid-out positions are already computed here -
## recomputing the fan a second time would be the only alternative.
var _hand_slots: Array = []


var _drop_layer: Node2D = null


## Where my creature row laid out this render: y, card width, and the x of the
## leftmost and rightmost creatures. Empty row leaves left/right at INF/-INF.
var _my_line: Dictionary = {}


# ---- card zones ------------------------------------------------------------


## A held hand, fanned on an arc. `face_up` also decides which way the fan
## curves: our own hand bows upward from a pivot below the frame, the
## opponent's bows downward from a pivot above it.
##
## Returns the rightmost x any card in the hand actually reaches, so callers
## (deck info, see _build_deck_info) can start "to the right of the hand" at
## the hand's REAL width for this render rather than a fixed guess - a
## 3-card hand and a 20-card hand claim very different amounts of space, and
## the fan's spread is capped independent of count (see Layout.FAN_DEG_MAX below),
## so neither extreme is safe to assume from a constant.
## True if this node is the drag's ghost slot, so board.gd's _clear() leaves it
## alone - it is driven by the pointer mid-drag, not by a gamestate, and a
## re-render arriving during a drag must not delete it.
func owns(node: Node) -> bool:
	return node == _drop_layer


func build_hand_row(player: Dictionary, at: Vector2, face_up: bool) -> float:
	var cards: Array = (player.get("cardPiles", {}) as Dictionary).get("hand", [])
	if cards.is_empty():
		return at.x
	var house_chosen: bool = player.get("activeHouse") != null
	# Only YOUR hand reorders - the opponent's is theirs, and face-down anyway.
	if face_up:
		cards = _sorted_hand(cards)
		_hand_slots.clear()
	var w: float = Layout.CARD_W_HAND if face_up else Layout.CARD_W_OPP_HAND
	var count: int = cards.size()
	# Total arc grows with the card count but is capped, so a big hand gets
	# denser rather than wider. `minf` is the float version of min.
	var spread: float = minf(Layout.FAN_DEG_PER_CARD * count, Layout.FAN_DEG_MAX)
	var centre_x: float = at.x
	# `dir` flips the whole construction for the opponent: +1 puts the pivot
	# below the hand (arc bows up), -1 puts it above (arc bows down).
	var dir: float = 1.0 if face_up else -1.0
	# THE KEY IDEA: imagine a huge wheel whose rim passes through the hand.
	# Its centre is Layout.FAN_RADIUS away, far off-screen. Each card sits on the rim
	# and is rotated to match, which is exactly how a real fanned hand behaves.
	var pivot := Vector2(centre_x, at.y + Layout.FAN_RADIUS * dir)
	var rightmost := centre_x
	var built: Array[Node2D] = []
	# The positions/rotations cards are heading FOR, recorded as they are laid
	# out. Reading them back off the nodes afterwards does not work: a pooled
	# card is TWEENED to its new home, so straight after layout it still
	# reports the position it had last render - and the hit-area maths below
	# would be measuring the previous arrangement. That is what made hover and
	# dragging go wrong specifically after a rearrange.
	var built_pos: Array[Vector2] = []
	var built_rot: Array[float] = []

	for i in count:
		# `t` is this card's position along the fan as 0.0 -> 1.0.
		# The count == 1 guard avoids dividing by zero for a single card.
		var t: float = 0.5 if count == 1 else float(i) / float(count - 1)
		# Map t onto the angular spread: leftmost card at -spread/2, rightmost
		# at +spread/2. lerpf(a, b, t) interpolates between a and b.
		# Godot's trig functions take radians, hence deg_to_rad.
		var angle: float = deg_to_rad(lerpf(-spread / 2.0, spread / 2.0, t))
		# Standard polar-to-cartesian: step out from the pivot by Layout.FAN_RADIUS at
		# this angle. sin drives horizontal spread, cos vertical; `-cos * dir`
		# points back toward the screen from wherever the pivot sits.
		var pos := pivot + Vector2(sin(angle), -cos(angle) * dir) * Layout.FAN_RADIUS
		# Opponent hands are face-down: pass null instead of a card id.
		var id: Variant = cards[i].get("id") if face_up else null
		# Rotating each card by its own angle is what makes it a fan rather
		# than an arc of upright cards. uuid still arrives even for facedown
		# opponent cards (Card.js's getSummary sends it regardless of
		# visibility) - only YOUR OWN hand is worth clicking in practice, but
		# wiring both uniformly costs nothing and matches the server, which
		# will simply ignore an illegal click.
		var hand_card: Node2D = _board.card(id, pos, w, false, rad_to_deg(angle) * dir, _board.sleeve(player), str(cards[i].get("uuid", "")))
		# Status applies to the hand as well as the table: canPlay is how the
		# server says "you could play this right now", and selectable/
		# unselectable matter whenever a prompt is targeting cards in hand.
		# The canPlay dim is suppressed until a house has been chosen. Before
		# that choice keyteki reports canPlay false for EVERY card - nothing is
		# playable until you have picked - so dimming on it greys out the whole
		# hand at precisely the moment you are reading it to decide which house
		# to call. activeHouse is null until the choice is made.
		hand_card.set_status(cards[i], face_up and house_chosen)
		# my_hand.gd reads this to decide what may be dragged. face_up is true
		# only for your own hand, so it doubles as "these are yours to hold".
		hand_card.set_meta("in_hand", face_up)
		# Hover lift, on your own hand only - the same test dragging uses.
		# Connected here rather than in _board.card() because this is the only place
		# the effect makes sense: a card in play has nowhere to lift to.
		#
		# The meta guard matters: a POOLED card comes back through here every
		# render, and .bind() builds a fresh Callable each time, so is_connected
		# cannot be relied on to spot the duplicate. Wire each node once.
		if face_up and not hand_card.get_meta("hover_wired", false):
			hand_card.set_meta("hover_wired", true)
			hand_card.hover_started.connect(_on_hand_hover.bind(hand_card))
			hand_card.hover_ended.connect(_on_hand_hover_end.bind(hand_card))
		# w/2 ignores the extra width rotation adds - close enough, since a
		# gap gets added on top of this at the call site anyway.
		hand_card.set_meta("card_type", str(cards[i].get("type", "")))
		if face_up:
			_hand_slots.append({"uuid": str(cards[i].get("uuid", "")), "x": pos.x})
		# Kept so the hit areas can be trimmed once every card's position is
		# known - a card's visible width depends on where its NEIGHBOUR lands,
		# which is not known yet inside this loop.
		built.append(hand_card)
		built_pos.append(pos)
		built_rot.append(angle * dir)
		rightmost = maxf(rightmost, pos.x + w / 2.0)

	_trim_hand_hit_areas(built, built_pos, built_rot)
	return rightmost


## Narrows each hand card's hit area to the strip its neighbour does not cover.
##
## Cards in a fan overlap, and a full-face hit area reaches underneath the card
## drawn on top - so pointing at the visible sliver of one card could hover the
## one beneath it. The visible strip runs from a card's left edge to where the
## next card starts, and the last card keeps its whole face.
##
## The gap is measured along each card's OWN x-axis, not the screen's, because
## fan cards are rotated: rotating the offset back by the card's rotation and
## dividing by its scale converts a board-space distance into the texture-space
## width set_hit_slice expects.
func _trim_hand_hit_areas(built: Array[Node2D], at: Array[Vector2], rot: Array[float]) -> void:
	for i in built.size():
		var card := built[i]
		if i == built.size() - 1:
			card.reset_hit_area()
			continue
		# Target positions, not current ones - see built_pos above.
		var offset: Vector2 = at[i + 1] - at[i]
		var along: float = offset.rotated(-rot[i]).x
		var sx: float = card.scale.x if card.scale.x != 0.0 else 1.0
		card.set_hit_slice(along / sx)


## Splits one player's cards in play into the two rows KeyForge actually uses.
##
## `cardsInPlay` arrives as a single flat array, but creatures and artifacts do
## NOT share a row: creatures form the battleline nearest the centre, artifacts
## sit behind it, closer to their owner. Each card carries a `type` field, which
## is the only thing distinguishing them. keyteki's own client groups the same
## way - see client/Components/GameBoard/PlayerBoard.jsx.
func build_play_rows(player: Dictionary, creature_at: Vector2, artifact_at: Vector2,
		mine: bool = true) -> void:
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
	_build_play_row(creatures, creature_at, true, mine)
	_build_play_row(artifacts, artifact_at, false, mine)


## One row of cards in play. `at` is the row's ANCHOR, and `centred` decides
## what that word means: true centres the row on `at.x` (the battlelines),
## false treats `at.x` as the row's left edge (the artifact rows). Both read
## `at.y` as the row's vertical position. The anchors are the Marker2D nodes
## in Board.tscn, so all of this is draggable in the editor.
func _build_play_row(cards: Array, at: Vector2, centred: bool, mine: bool = true) -> void:
	if cards.is_empty():
		return
	# Cards SHRINK to fit their row rather than overlapping. The clamp is what
	# keeps that from being visually jittery: the width is only ever reduced,
	# never grown past Layout.CARD_W_BOARD, so an ordinary board stays rock-steady at
	# the normal size and only a genuinely crowded row compresses. Without the
	# upper clamp, cards would swell and shrink between turns as creatures come
	# and go, which reads as the board twitching.
	#
	# A sideways (exhausted) card eats its own HEIGHT in horizontal space, so
	# it costs Layout.CARD_RATIO times as much room as an upright one. Counting the
	# row in those units is what lets one division solve for the width.
	var available: float = _board.at("PlayRight").x - _board.at("PlayLeft").x
	var span_units: float = 0.0
	for card_data: Dictionary in cards:
		span_units += Layout.CARD_RATIO if card_data.get("exhausted", false) else 1.0
	var fit_w: float = (available - float(cards.size() - 1) * Layout.CARD_GAP) / span_units
	var card_w: float = clampf(fit_w, Layout.CARD_W_BOARD_MIN, Layout.CARD_W_BOARD)

	var widths: Array[float] = []
	for card_data: Dictionary in cards:
		widths.append(card_w * Layout.CARD_RATIO if card_data.get("exhausted", false) else card_w)
	var cards_width: float = 0.0
	for w: float in widths:
		cards_width += w

	# Fallback for the genuinely extreme case: if even Layout.CARD_W_BOARD_MIN cannot
	# fit the row, stop shrinking (they would become unreadable) and fall back
	# to the old behaviour of closing the gap until the cards overlap, exactly
	# as a real player fans a crowded row. Solving for the gap that makes the
	# row fit yields a negative number, which IS the overlap.
	var gap: float = Layout.CARD_GAP
	if cards.size() > 1 and cards_width + (cards.size() - 1) * Layout.CARD_GAP > available:
		gap = (available - cards_width) / float(cards.size() - 1)

	var total: float = cards_width + (cards.size() - 1) * gap
	var x: float = at.x - total / 2.0 if centred else at.x
	# Keep the row inside the span its width was just budgeted against.
	#
	# The fit maths above divides up PlayLeft..PlayRight, but the row is
	# POSITIONED from its own marker, and nothing made those two agree. Drag the
	# marker outside the span and the cards are drawn off the viewport, silently
	# - which is exactly what MyArtifact at x=1455 did: a nine-artifact board
	# rendered as two slivers at the screen edge and seven cards nobody could
	# see. Clamping here means a future editor drag can misplace a row but can
	# never lose it.
	#
	# maxf guards the genuinely-too-wide case (the overlap fallback above), where
	# span_right - total is left of span_left and would otherwise clamp
	# backwards.
	var span_left: float = _board.at("PlayLeft").x
	var span_right: float = _board.at("PlayRight").x
	x = clampf(x, span_left, maxf(span_left, span_right - total))
	# Remember where MY battleline sits, so a dragged card can be shown the
	# flank it would join. Recorded during layout for the same reason the hand
	# hit areas are: pooled cards are tweened, so their node positions lag a
	# render behind and cannot be measured afterwards.
	if centred and mine:
		_my_line = {"y": at.y, "w": card_w, "left": INF, "right": -INF}
	for i in cards.size():
		# Cards are positioned by their CENTRE, so advance half a width, place,
		# then advance the other half plus the gap.
		x += widths[i] / 2.0
		# Taunt is shown POSITIONALLY, not with a glow: keyteki nudges a taunt
		# creature toward the centre line so it visibly stands in front of its
		# neighbours (tailwind.css:1269 and :1312 - +15px on the opponent's
		# side, -15px on ours, both meaning "forward"). Which side we are on
		# is decided by the row's own y, so this needs no extra argument.
		var nudge: float = 0.0
		if cards[i].get("taunt", false):
			# Scaled with the row's card width so the gesture stays in
			# proportion when a crowded row has shrunk its cards.
			nudge = Layout.TAUNT_NUDGE * (card_w / Layout.CARD_W_BOARD)
			if at.y >= _board.at("Divider").y:
				nudge = -nudge
		if centred and mine:
			_my_line["left"] = minf(float(_my_line["left"]), x)
			_my_line["right"] = maxf(float(_my_line["right"]), x)
		_card_with_upgrades(cards[i], Vector2(x, at.y + nudge), card_w, mine)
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
## `width` is the row's computed card width - see _build_play_row, which
## shrinks cards to fit rather than letting them overlap.
func _card_with_upgrades(card_data: Dictionary, pos: Vector2, width: float = Layout.CARD_W_BOARD,
		mine: bool = true) -> void:
	var upgrades: Array = card_data.get("upgrades", []) if card_data.get("upgrades") is Array else []
	var exhausted: bool = card_data.get("exhausted", false)
	if upgrades.is_empty():
		var solo: Node2D = _board.card(card_data.get("id"), pos, width, exhausted, 0.0, "blue", str(card_data.get("uuid", "")))
		# Counters/badges are drawn BY the card, in its own art coordinates -
		# see card.gd's set_overlays. Passing the whole dict rather than just
		# the tokens because the badges also need type/modifiedPower/armor.
		solo.set_overlays(card_data)
		solo.set_status(card_data, mine)
		_board.pool().note_damage(solo, card_data)
		_board.cards_by_uuid()[str(card_data.get("uuid", ""))] = card_data
		return

	# The peek scales with the card, so a shrunken row's upgrades stay in
	# proportion instead of sticking out as far as full-size ones would.
	var peek: float = Layout.UPGRADE_PEEK * (width / Layout.CARD_W_BOARD)
	# Shift the creature down by half the stack, so the whole group stays
	# centred on the row instead of the creature sitting at the row's edge.
	var base := pos + Vector2(0, upgrades.size() * peek / 2.0)

	for i in upgrades.size():
		# i = 0 is furthest back, so it sticks out the most (highest).
		# Upgrades are never exhausted visually - `false` is passed regardless
		# of the creature's own state.
		var up_y: float = base.y - (upgrades.size() - i) * peek
		_board.card(upgrades[i].get("id"), Vector2(base.x, up_y), width, false, 0.0, "blue", str(upgrades[i].get("uuid", "")))

	var host: Node2D = _board.card(card_data.get("id"), base, width, exhausted, 0.0, "blue", str(card_data.get("uuid", "")))
	# The host draws its upgrades' counters too - card.gd's _counters_for
	# recurses into `upgrades`, matching keyteki, which rolls them up rather
	# than drawing them on a sub-card that is mostly hidden anyway.
	host.set_overlays(card_data)
	host.set_status(card_data, mine)
	_board.pool().note_damage(host, card_data)
	_board.cards_by_uuid()[str(card_data.get("uuid", ""))] = card_data


## Applies the player's preferred hand order on the way to the screen.
##
## Cards the player has never moved keep the server's order, and a card that is
## not in _hand_order yet - one just drawn - goes to the RIGHT-HAND END, which
## is where a real player puts a card they have just picked up.
func _sorted_hand(cards: Array) -> Array:
	if _hand_order.is_empty():
		return cards
	var known: Array = []
	var unknown: Array = []
	for c: Dictionary in cards:
		if _hand_order.has(str(c.get("uuid", ""))):
			known.append(c)
		else:
			unknown.append(c)
	known.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return _hand_order.find(str(a.get("uuid", ""))) < _hand_order.find(str(b.get("uuid", "")))
	)
	return known + unknown


## Moves a hand card to wherever it was dropped. `to_x` is the dropped card's
## own x; its new index is simply how many OTHER hand cards now sit to its
## left. Returns false if the move could not be applied, so the caller can put
## the card back rather than leave it stranded under the cursor.
##
## Rebuilding from _board.last_state() rather than nudging nodes around is what makes
## the card slide into its new slot: the pool matches it by uuid and tweens it
## there, and every other card shuffles along the fan for free.
func reorder_hand(uuid: String, to_x: float) -> bool:
	if uuid.is_empty() or _hand_slots.is_empty() or _board.last_state().is_empty():
		return false
	var order: Array = []
	var index := 0
	for slot: Dictionary in _hand_slots:
		var other := str(slot["uuid"])
		if other == uuid:
			continue
		if to_x > float(slot["x"]):
			index += 1
		order.append(other)
	if not order.has(uuid):
		order.insert(mini(index, order.size()), uuid)
	_hand_order = order
	_board.render(_board.last_state())
	return true


## Lifts a hovered hand card. Raising it above its neighbours is card.gd's job
## via z_index - see set_hovered - rather than a move_child here.
##
## Reordering children was the obvious approach and the wrong one. Moving a
## card to the end shifts every sibling after it, so hovering a second card
## before the first settles leaves the stored indices stale and cards stay
## stacked wrongly; and the end of the child list is AFTER the overlay layers,
## so a hovered card drew over the log and the prompt panel too. z_index is a
## per-node property that changes nothing about child order, so there is
## nothing to restore and nothing to get out of step.
func _on_hand_hover(_id: String, card: Node2D) -> void:
	# Checked HERE rather than by connecting only hand cards, because the
	# connection outlives the hand. Card nodes are pooled: play a card and the
	# same node is reused on the table, still carrying the hover wiring it was
	# given while in your hand - so it would lift on the board too. in_hand is
	# rewritten on every card every render, so asking at hover time is the
	# version that cannot go stale.
	if not card.get_meta("in_hand", false):
		return
	# Not while the card is still travelling. A rearrange re-renders and slides
	# every card to a new slot; if the pointer is resting over the hand, cards
	# arrive under it and hover fires MID-SLIDE. set_hovered would then record
	# a moving position as the base it must return to, and two tweens would
	# write `position` at once - so the card judders and settles somewhere it
	# was never meant to be. Waiting for the slide to finish costs nothing:
	# the pointer is still there, and mouse_entered fires again on the next
	# move.
	if _board.pool().is_moving(card):
		return
	card.set_hovered(true)


func _on_hand_hover_end(card: Node2D) -> void:
	# No in_hand check: a card that left the hand mid-hover must still be
	# allowed to drop back, or it would keep the lift permanently.
	card.set_hovered(false)


# ---- dropping a card onto the battleline -------------------------------------


## Where a creature dropped at `x` would land, as a board position.
##
## keyteki only ever offers the two FLANKS for an ordinary creature play
## (PutIntoPlayAction.js:116 builds ['Left', 'Right']), so the drop does not
## choose an arbitrary slot - it chooses a side. Which side is decided by the
## midpoint of the existing line, which is what makes the answer feel obvious:
## drop it nearer the left end and it joins the left end.
func flank_for(x: float) -> String:
	if _my_line.is_empty() or float(_my_line.get("left", INF)) == INF:
		return "Left"
	var mid: float = (float(_my_line["left"]) + float(_my_line["right"])) / 2.0
	return "Left" if x < mid else "Right"


func _flank_slot(x: float) -> Vector2:
	var y: float = float(_my_line.get("y", _board.at("MyCreature").y)) if not _my_line.is_empty() \
			else _board.at("MyCreature").y
	if _my_line.is_empty() or float(_my_line.get("left", INF)) == INF:
		# Empty battleline: the card would be the whole line, so the slot is
		# the row's own anchor.
		return Vector2(_board.at("MyCreature").x, y)
	var w: float = float(_my_line.get("w", Layout.CARD_W_BOARD))
	if flank_for(x) == "Left":
		return Vector2(float(_my_line["left"]) - w - Layout.CARD_GAP, y)
	return Vector2(float(_my_line["right"]) + w + Layout.CARD_GAP, y)


## Draws a ghost slot where a dragged creature would land. Called every frame
## of a drag, so it moves the existing marker rather than rebuilding it.
func show_drop_preview(x: float) -> void:
	var at := _flank_slot(x)
	var w: float = float(_my_line.get("w", Layout.CARD_W_BOARD))
	var h: float = w * Layout.CARD_RATIO
	if _drop_layer == null:
		_drop_layer = Node2D.new()
		# Above the table so it is not hidden behind a creature, below the
		# overlays and below the dragged card itself.
		_drop_layer.z_index = 1
		_board.add_child(_drop_layer)
		var fill := Widgets.panel_rect(Vector2.ZERO, Vector2(w, h), Color(1.0, 0.83, 0.35, 0.16))
		fill.name = "Fill"
		_drop_layer.add_child(fill)
		var edge := Widgets.panel_rect(Vector2.ZERO, Vector2(w, 3.0), Layout.C_ACTIVE)
		edge.name = "Edge"
		_drop_layer.add_child(edge)
	# _panel_rect positions by top-left; the slot is a centre.
	var top_left := at - Vector2(w, h) / 2.0
	(_drop_layer.get_node("Fill") as ColorRect).position = top_left
	(_drop_layer.get_node("Edge") as ColorRect).position = top_left


func hide_drop_preview() -> void:
	if _drop_layer != null:
		_drop_layer.queue_free()
		_drop_layer = null
