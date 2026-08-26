# =============================================================================
# card_pool.gd - card nodes that survive from one gamestate to the next.
# =============================================================================
# This is the file every animation in the client rests on.
#
# render() used to tear the whole board down and rebuild it, so a card moving
# from hand to play was one node destroyed and a DIFFERENT node born somewhere
# else - nothing that could be animated, because nothing persisted. Card nodes
# are now kept in a dictionary keyed by uuid and reused across renders, so a
# card that comes back at a new position SLIDES there instead of teleporting.
#
# Keying on uuid is safe because keyteki assigns one per card object in
# GameObject's constructor (server/game/GameObject.js:14) and never reassigns
# it - a card keeps its uuid as it moves hand -> play -> discard.
#
# CLAIM THEN SWEEP is the pattern that makes it work. You cannot decide
# mid-render that a card is gone, because a card not drawn YET looks exactly
# like one that has left. So every card claims itself as it is drawn, and only
# afterwards is whatever went unclaimed swept up.
#
# THE TRAP POOLING CREATES: a reused node carries everything it had before.
# Every bug of the form "a played card still behaves as though it were in my
# hand" came from this. Anything true of a card only while it is in a
# particular place must be cleared on EVERY card EVERY render and
# re-established by whoever owns that place - see reset_state().
extends RefCounted

const Layout := preload("res://scripts/board/layout.gd")
const CardScene := preload("res://scenes/Card.tscn")

## The board these cards are children of.
var _board: Node2D


func _init(board: Node2D) -> void:
	_board = board


## Opens the pooling window. From here until finish() every card built is a
## board card and may be reused on a later render. Cards built OUTSIDE that
## window - the hover zoom, pile popups, the reference pane - must never enter
## the pool: they get reparented into overlay layers and would otherwise be
## handed back later as if they were board cards.
func begin() -> void:
	_pooling = true
	_claimed.clear()
	_damage_now.clear()
	_cards_by_uuid.clear()


## Closes the window and frees the cards that really left the board.
func finish() -> void:
	_pooling = false
	_sweep_unclaimed_cards()
	# This render's damage becomes the baseline the NEXT one compares against.
	# Done after the sweep so a card that left takes its entry with it, and
	# cannot flash on some later render if the same uuid reappears.
	_prev_damage = _damage_now.duplicate()


## True if this node is a pooled card, so board.gd's _clear() leaves it alone.
static func is_pooled(node: Node) -> bool:
	return node.has_meta("pooled")


## The wire dictionary for every card drawn this render, by uuid, so a
## right-click can find that card's own  array.
func cards_by_uuid() -> Dictionary:
	return _cards_by_uuid


## Every card currently on the board, by uuid, so a right-click can find the
## card's own data (its `menu` array) without re-walking the whole state.
var _cards_by_uuid: Dictionary = {}


## The shape of the movement. EASE_OUT + TRANS_CUBIC means the card leaves
## fast and settles gently, which reads as a hand placing it down. TRANS_BACK
## would make it overshoot slightly; TRANS_LINEAR would look robotic.
const ANIM_EASE := Tween.EASE_OUT


const ANIM_TRANS := Tween.TRANS_CUBIC


## Card nodes that survived the last render, by uuid. These are live nodes,
## not data - the distinction that matters, since _cards_by_uuid above holds
## the wire dictionaries instead.
var _live_cards: Dictionary = {}


## uuids seen so far during the render currently in progress. Anything in
## _live_cards but NOT in here at the end of the render has left the board.
var _claimed: Dictionary = {}


## In-flight movement tweens, by uuid, so a second gamestate arriving mid-slide
## can cancel the first one rather than have two tweens fight over the same
## position property.
var _card_tweens: Dictionary = {}


## Damage per uuid as of the PREVIOUS render, and as of the one in progress.
##
## A gamestate says what is true now, never what just happened - a card simply
## arrives carrying 3 damage, with nothing to say whether it had 3 last turn or
## just took all three. Comparing against the previous render is what turns
## state into an EVENT, and an event is the only thing worth animating.
##
## Deliberately keyed on uuid rather than position: a card that took damage and
## moved in the same update is still the same card, and must flash rather than
## be mistaken for a stranger.
var _prev_damage: Dictionary = {}


var _damage_now: Dictionary = {}


## True only while render() is running. Cards built outside a render - the
## hover zoom, pile popups, the reference pane - must never enter the pool:
## they get reparented into overlay layers and would otherwise be handed back
## later as if they were board cards.
var _pooling: bool = false


## Frees every pooled card the just-finished render did not ask for again -
## i.e. every card that actually left the board (played, discarded, purged,
## destroyed). Called at the end of render(), never during it: mid-render a
## card that has not been reached yet is indistinguishable from one that is
## gone for good.
func _sweep_unclaimed_cards() -> void:
	for uuid: String in _live_cards.keys():
		if _claimed.has(uuid):
			continue
		var card: Node = _live_cards[uuid]
		if is_instance_valid(card):
			card.queue_free()
		_live_cards.erase(uuid)
		_kill_tween(uuid)


## Stops any movement tween still running for this card. Godot tweens are not
## bound to the property they animate, so two live tweens on the same card
## would both keep writing `position` every frame and the card would jitter
## between two destinations.
func _kill_tween(uuid: String) -> void:
	if not _card_tweens.has(uuid):
		return
	var tween: Tween = _card_tweens[uuid]
	if is_instance_valid(tween) and tween.is_valid():
		tween.kill()
	_card_tweens.erase(uuid)


## Sends a card that already exists on the board to its new home, animating
## both the trip and the turn. Falls back to an instant move when animation is
## switched off, or when nothing actually changed - sub-pixel drift is not
## worth a tween.
##
## Rotation has to travel WITH position or the effect falls apart: a card
## leaving the hand is both moving and straightening out of its fan angle, and
## a card exhausting is turning 90 degrees on the spot. Sliding one while
## snapping the other looks broken in a way that neither does alone.
func _move_card_to(card: Node2D, uuid: String, pos: Vector2, rot: float) -> void:
	_kill_tween(uuid)
	var moved: bool = card.position.distance_to(pos) >= 1.0
	var turned: bool = absf(card.rotation - rot) >= 0.01
	if _board.anim_move_time <= 0.0 or not (moved or turned):
		card.position = pos
		card.rotation = rot
		return
	# parallel() so the two properties animate together rather than one after
	# the other - the default is to queue steps sequentially.
	var tween := _board.create_tween().set_parallel(true)
	tween.set_ease(ANIM_EASE)
	tween.set_trans(ANIM_TRANS)
	tween.tween_property(card, "position", pos, _board.anim_move_time)
	tween.tween_property(card, "rotation", rot, _board.anim_move_time)
	# The shadow's offset is derived from the card's rotation, so it has to be
	# recomputed as the card turns, not just once at the end.
	tween.tween_method(func(_t: float) -> void: _sync_shadow(card), 0.0, 1.0, _board.anim_move_time)
	_card_tweens[uuid] = tween


## Gives a card its drop shadow, as a CHILD of the card rather than a sibling.
##
## That parenting is what makes movement animation cheap: a child inherits its
## parent's position, so tweening the card alone drags its shadow along for
## free. As siblings (the old arrangement) every tween would have had to move
## two nodes in lockstep.
##
## z_index -1 puts the shadow behind its own parent, which is the one thing
## child-of-card would otherwise get wrong - children normally draw on top.
## Two shadow layers rather than one, because a single hard silhouette is what
## made cards look pasted onto the table rather than resting on it.
##
## A real shadow has two parts: a tight, dark CONTACT shadow right under the
## object, which is what tells you it is touching the surface at all, and a
## wider, fainter AMBIENT one further out. One offset copy at 30% black gives
## neither - it reads as a duplicate of the card in grey.
##
## Godot cannot blur cheaply here (a blur shader would sample outside the
## sprite's own UV range and clip against its edge), so the softness is faked
## the old way: the ambient layer is offset further, scaled slightly larger and
## made much fainter, which is enough to read as a penumbra at card size.
const SHADOW_LAYERS := [
	# offset in board pixels, extra scale, alpha
	{"offset": Vector2(2, 3), "grow": 1.000, "alpha": 0.38},
	{"offset": Vector2(5, 9), "grow": 1.045, "alpha": 0.20},
]


func _attach_shadow(card: Node2D) -> void:
	# One parent holding both layers, so the rest of the code still has a
	# single node called "Shadow" to find, and adding a third layer later
	# changes nothing outside this file.
	var shadow := Node2D.new()
	shadow.name = "Shadow"
	# show_behind_parent, NOT z_index = -1. This is the difference between a
	# shadow and no shadow, and it was silently costing us the latter.
	#
	# z_index is not "behind my parent", it is "behind everything on this
	# canvas". A shadow at z = -1 sorts below the whole board - including the
	# table surface, which is drawn first at z = 0 and therefore paints straight
	# over it. Every card has been casting a shadow underneath the playmat.
	#
	# show_behind_parent keeps the node in its parent's z-order slot and only
	# flips it behind the parent's own drawing, which is exactly what is wanted.
	# card.gd's selection rings already do it this way.
	shadow.show_behind_parent = true
	card.add_child(shadow)
	for layer: Dictionary in SHADOW_LAYERS:
		var sprite := Sprite2D.new()
		# self_modulate tints only this node; modulate would also tint children.
		sprite.self_modulate = Color(0, 0, 0, layer["alpha"])
		sprite.show_behind_parent = true
		shadow.add_child(sprite)
	_sync_shadow(card)


## Matches the shadow to its card's current texture and orientation. Called on
## creation and again on every reuse, because a reused card may have changed
## texture (revealed), scale (row got crowded) or rotation (just exhausted).
func _sync_shadow(card: Node2D) -> void:
	var shadow := card.get_node_or_null("Shadow") as Node2D
	if shadow == null:
		return
	# Undo the card's own rotation and scale, so the offsets below stay
	# constant in BOARD space whatever the card is doing. The light is fixed
	# above the table: an exhausted card lying sideways still casts its shadow
	# down and to the right, it does not rotate its shadow with itself.
	var s: float = card.scale.x if card.scale.x != 0.0 else 1.0
	for i in mini(shadow.get_child_count(), SHADOW_LAYERS.size()):
		var sprite := shadow.get_child(i) as Sprite2D
		if sprite == null:
			continue
		var layer: Dictionary = SHADOW_LAYERS[i]
		# Reusing the card's own texture means the shadow matches its
		# silhouette exactly, rounded corners and all.
		sprite.texture = card.texture
		sprite.position = (layer["offset"] as Vector2).rotated(-card.rotation) / s
		sprite.scale = Vector2.ONE * float(layer["grow"])


# ---- helpers ---------------------------------------------------------------
# Small factory functions. Everything on screen is created in code, so these
# keep the building functions above readable rather than drowning in
# five-line node setups.


## card_id == null means face-down. `rot_deg` tilts the card (used by the hand
## fan); exhausted cards ignore it and lie flat sideways. `back` picks which
## sleeve colour a face-down card wears. `uuid` (empty by default) wires this
## particular card up to be clickable - see card_clicked. Left empty for
## anything that shouldn't respond to clicks, e.g. the action-resolve demo.
func build(card_id: Variant, pos: Vector2, width: float, exhausted: bool = false,
		rot_deg: float = 0.0, back: String = "blue", uuid: String = "") -> Node2D:
	# Reuse before building. A card already on the board under this uuid is
	# THE SAME CARD, so we keep its node and move it, rather than destroying it
	# and constructing an identical stranger somewhere else. That single choice
	# is what makes every animation in this client possible.
	var pooled: bool = _pooling and not uuid.is_empty()
	var card: Node2D = null
	var reused := false
	# Where the card is coming FROM. Captured before the appearance block
	# below, because set_exhausted() and the fan tilt both overwrite rotation
	# outright - by the time we want to animate it, the old angle is gone.
	var from_rot := 0.0
	if pooled and _live_cards.has(uuid) and is_instance_valid(_live_cards[uuid]):
		card = _live_cards[uuid]
		reused = true
		from_rot = card.rotation
	else:
		# instantiate() makes a fresh copy of the Card scene - the equivalent of
		# constructing an object from a class. The preloaded scene is the template;
		# each call produces an independent node.
		card = CardScene.instantiate()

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

	if reused:
		# Two things to fix up on a returning card. First: draw order is child
		# order, and this node still sits where it was added several renders
		# ago. Moving it to the end here puts it exactly where a freshly-added
		# card would have landed, since _card() is called in back-to-front
		# order - so reuse cannot corrupt the layering.
		_board.move_child(card, -1)
		# Second: the actual animation. Everything else in this function is
		# bookkeeping; this is the line that makes a card travel. The
		# appearance block above has already written the FINAL rotation onto
		# the card, so hand it over as the target and wind the card back to
		# where it started, or it would animate from its destination.
		# A card caught mid-hover carries a lift offset. Drop it BEFORE the
		# movement tween reads the card's position, or the lifted position
		# becomes the point it animates from and the offset bakes in.
		if card.has_method("clear_hover"):
			card.clear_hover()
		var to_rot := card.rotation
		card.rotation = from_rot
		_move_card_to(card, uuid, pos, to_rot)
		_sync_shadow(card)
		# A pooled card can be REVEALED between renders - an opponent's hand
		# card arrives face-down (uuid but no id) and gains an id the moment it
		# is played. It therefore has no hover connection yet, because the
		# face-down guard below refused to make one. Grant it now, once.
		if card_id is String and card.card_id.is_empty():
			card.card_id = card_id
		reset_state(card)
		_claimed[uuid] = true
		return card

	card.position = pos
	if not uuid.is_empty():
		card.card_uuid = uuid
		card.clicked.connect(func(u: String) -> void: _board.card_clicked.emit(u))
		card.right_clicked.connect(func(u: String) -> void:
			# Opening the menu is the board's own business - the signal above
			# is for anything else that wants to know. A card with no `menu`
			# (the normal case outside manual mode) opens nothing.
			if _cards_by_uuid.has(u):
				_board.overlays().show_card_menu(_cards_by_uuid[u], _board.get_global_mouse_position())
			# Right-click is ALSO the zoom gesture, so the two share one
			# button: a card carrying a menu (manual mode only) opens that,
			# and every other card - which is all of them in normal play -
			# zooms instead. Checked by whether a menu actually opened rather
			# than by re-testing the data, so there is one rule, not two.
			if not _board.overlays().menu_is_open():
				_board.overlays().toggle_zoom(card.card_id)
		)
	# Hover is keyed on the card ID, not the uuid, so a face-DOWN card never
	# zooms - it has no id to reveal. That is the whole guard against showing
	# an opponent's hand.
	if card_id is String:
		card.card_id = card_id

	_board.add_child(card)

	# Cleared for every card, every render. Pooled nodes outlive a render, so a
	# card played out of the hand would otherwise keep a stale "draggable" flag
	# for the rest of the game. _build_hand_row sets it back to true for the
	# cards that really are in your hand.
	reset_state(card)

	# Physical cards sit above the mat and cast a shadow - the same sprite in
	# black, nudged. `self_modulate` tints only that node; `modulate` would
	# also tint its children. Reusing the card's own texture means the shadow
	# matches the card's silhouette exactly, rounded corners and all.
	#
	# It used to be a sibling added just BEFORE the card, so it drew
	# underneath. It is now a child of the card with z_index -1 instead, which
	# draws in the same place but rides along with the card when it moves -
	# see _attach_shadow.
	_attach_shadow(card)

	# Enrol in the pool last, so only a fully built card can ever be handed
	# back on a later render.
	if pooled:
		card.set_meta("pooled", true)
		_live_cards[uuid] = card
		_claimed[uuid] = true
	return card


## Fires the card's "damaged" flash when its damage has gone UP since the last
## render, and records the new value for next time.
##
## Three conditions, each load-bearing:
##  - only on an INCREASE, so healing or armor absorbing a hit stays quiet
##  - only when a previous value exists, so a creature that walks onto the
##    board already damaged does not flash on arrival - it did not just get hit
##  - only for cards with a uuid, since that is the identity the comparison
##    is keyed on
func note_damage(card: Node2D, card_data: Dictionary) -> void:
	var uuid := str(card_data.get("uuid", ""))
	if uuid.is_empty():
		return
	var tokens: Dictionary = card_data.get("tokens", {}) if card_data.get("tokens") is Dictionary else {}
	var dmg := int(tokens.get("damage", 0))
	_damage_now[uuid] = dmg
	if _prev_damage.has(uuid) and dmg > int(_prev_damage[uuid]):
		card.play_effect(&"damaged")


## True while a movement tween is still carrying this card to its slot.
func is_moving(card: Node2D) -> bool:
	var uuid := str(card.card_uuid)
	if not _card_tweens.has(uuid):
		return false
	var tween: Tween = _card_tweens[uuid]
	return is_instance_valid(tween) and tween.is_running()


## Clears the per-render facts a card carries, on every card, every render.
##
## Card nodes are POOLED - they outlive the render that built them - so
## anything true of a card only while it sits in a particular place has to be
## wiped and re-established rather than set once. Every bug of the form "a
## played card still behaves as though it were in my hand" came from a fact
## that was set at creation and never cleared.
func reset_state(card: Node2D) -> void:
	card.set_meta("in_hand", false)
	card.reset_hit_area()
