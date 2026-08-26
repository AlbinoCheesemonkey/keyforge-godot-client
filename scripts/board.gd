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

## Draws a whole KeyForge table from one gamestate.
##
## Renders the state exactly as the wire format hands it over, including the
## personalization asymmetry: the perspective player's piles arrive fully
## detailed, while the opponent's deck pile is absent entirely (only
## numDeckCards) and their hand is a list of faceless {facedown: true}
## entries. Whoever has a "deck" pile is "me" - see _identify_players.
##
## Two ways to run it. LiveGame.tscn feeds it real states off the bridge; on
## its own (F6, or BOARD_FIXTURE=...) it renders a saved fixture with no
## server at all, which is how nearly all of it was built and checked.
##
## Visual language follows the physical game - a lit table surface, dark
## printed bands holding the pile slots, real forged/unforged key tokens -
## laid out the way The Crucible Online arranges things, so it stays familiar
## to anyone who plays there.
##
## WHERE THINGS ARE lives in Board.tscn, as Marker2D nodes, not in this file -
## see the block below. Everything else on screen is generated from the JSON.

# `preload` loads at parse time (when the script is first compiled), so the
# scene is ready before _ready() runs and costs nothing at instantiation.
# `load` would instead fetch it at the moment the line executes. Preload only
# works with a literal path, which is why it can be a const.
const CardScene := preload("res://scenes/Card.tscn")
## Sizes, proportions and the palette. Positions live in Board.tscn.
const Layout := preload("res://scripts/board/layout.gd")
## Node factories - every rect, label, sprite and button on the board.
const Widgets := preload("res://scripts/ui/widgets.gd")
## Loading and caching the art that lives outside res://.
const Art := preload("res://scripts/ui/art.gd")

## Everything that floats over the table: zoom, log, piles, menus, the big
## resolving-action card. Built in _ready, since it needs the board itself.
const Overlays := preload("res://scripts/board/overlays.gd")
var _overlays: Overlays
## Which captured gamestate to render. Swap for tide/prophecies/token.json to
## see the set-specific zones. Overridable per-run via BOARD_FIXTURE.
@export var fixture_path: String = "res://godot-client-notes/fixtures/standard.json"
## client/assets/img/ inside a local keyteki checkout - house sigils, amber,
## chains, key tokens. EMPTY means "wherever the Paths autoload worked it out"
## (scripts/paths.gd), which is the normal case.
@export var ui_icon_dir: String = ""
## The table surface. Empty = ask Paths for keyteki's own board art.
@export var mat_texture_path: String = ""
## The game log starts hidden and is toggled at runtime with L (see
## _unhandled_input / toggle_log). This client's whole reason for existing is
## to show what happened through animation rather than make you read about
## it, so the log is a fallback for genuinely ambiguous moments - but when you
## do want it, you want it readable, not a translucent sliver. Set true to
## have it up from the first frame.
@export var show_log: bool = false
## Whose point of view the board is drawn from - that player's side goes on
## the bottom of the screen. Set by whatever is driving the board (see
## LiveGame.gd); left empty for saved fixtures, which identify their own
## perspective player instead. See _identify_players for the full rule.
var perspective_username: String = ""
## Fires when a prompt button is actually clicked (currently only the
## icon-style buttons - see _build_prompt). Carries the raw button dict
## straight from the server (command/arg/uuid/method), same shape
## LiveGame.gd's old auto-confirm code already forwards to BridgeClient - the
## board doesn't know or care about the network, it just reports the click.
signal button_pressed(button: Dictionary)
## Fires when a card is clicked (hand, play-area creatures/artifacts,
## upgrades) - see card.gd's `clicked` signal, which this just relays. Carries
## the card's uuid, which is the entirety of keyteki's click protocol: the
## server works out from game state what a click on that uuid should do.
signal card_clicked(uuid: String)
## Fires when a card menu entry is chosen. Carries the card's uuid and the
## raw menu-item dict, which is exactly what keyteki's menuItemClick expects.
signal menu_item_chosen(uuid: String, item: Dictionary)
# Plain `var` (no @export) = internal state, not shown in the Inspector. The
# leading underscore is a convention meaning "private, do not poke from
# outside" - GDScript does not enforce it, it is a message to humans.
var _me: Dictionary = {}
var _opp: Dictionary = {}
var _last_state: Dictionary = {}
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
## The flank answer a drag has already decided. keyteki asks "Left or Right?"
## after a creature is played (PutIntoPlayAction.js:116); dropping the card on
## a side of the battleline has answered that question already, so the prompt
## is filled in rather than shown.
var _pending_flank: String = ""
## Every card currently on the board, by uuid, so a right-click can find the
## card's own data (its `menu` array) without re-walking the whole state.
var _cards_by_uuid: Dictionary = {}
# ---- animation -------------------------------------------------------------
# How a card gets from where it was to where it now belongs.
#
# Until now render() tore the whole board down and rebuilt it, so a card
# moving from hand to play was one node destroyed and a DIFFERENT node born
# somewhere else - nothing that could be animated, because nothing persisted.
# The three dictionaries below are what change that: card nodes now survive
# from one gamestate to the next, identified by uuid, and a card that comes
# back at a new position slides there instead of teleporting.
#
# Keying on uuid is safe because keyteki assigns one per card object in
# GameObject's constructor (server/game/GameObject.js:14) and never reassigns
# it - a card keeps its uuid as it moves hand -> play -> discard.

## Seconds for a card to travel to its new home. This is the single most
## expressive number in the client: raise it for a statelier table, drop it
## toward 0.12 for something snappy. Set it to 0.0 to turn movement animation
## off entirely and get the old teleporting behaviour back.
@export var anim_move_time: float = 0.28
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


## Where a named anchor in Board.tscn sits.
##
## Every fixed position on this board is a Marker2D placed in the scene, so the
## layout is tuned by dragging in the editor rather than by editing numbers -
## see layout.gd's header for what each one means. The modules that draw the
## board ask through here rather than reaching for %Names of their own, so
## there is one place that knows a marker is missing.
func at(marker: String) -> Vector2:
	var node := get_node_or_null("%" + marker) as Node2D
	if node == null:
		push_error("Board: no marker '%s' in Board.tscn" % marker)
		return Vector2.ZERO
	return node.position


## Builds - or reuses - a card node. Everything that puts a card on screen goes
## through here rather than instantiating Card itself, so card pooling (and
## therefore every movement animation) stays in one place.
func card(card_id: Variant, pos: Vector2, width: float, exhausted: bool = false,
		rot_deg: float = 0.0, back: String = "blue", uuid: String = "") -> Node2D:
	return _card(card_id, pos, width, exhausted, rot_deg, back, uuid)


## Which sleeve a face-down card wears - each side sleeves differently, so a
## face-down card always says whose it is without needing a label.
func sleeve(player: Dictionary) -> String:
	return _sleeve(player)


## The last gamestate rendered. Overlays that outlive a render (the log) rebuild
## themselves from it rather than waiting for the next one.
func last_state() -> Dictionary:
	return _last_state


## The wire dictionary for every card currently on the board, by uuid, so a
## right-click can find that card's own `menu` array without re-walking the
## whole state.
func cards_by_uuid() -> Dictionary:
	return _cards_by_uuid


func _clear() -> void:
	for child in get_children():
		# ANYTHING PLACED IN Board.tscn SURVIVES A RE-RENDER. A node that came
		# from the scene file has an `owner` (the scene's root); a node built
		# in code with add_child() does not, unless it is given one. So this
		# single test cleanly separates "the board's furniture, arranged in the
		# editor" from "stuff this script generated and is about to rebuild".
		#
		# Without it, _clear() destroys the Zones markers on the first render.
		# That failure is nastier than it sounds: queue_free() is deferred to
		# the end of the frame, so the markers are still readable during the
		# very render that killed them - the first render looks perfect and
		# only the SECOND one breaks.
		if child.owner != null:
			continue
		# The overlay layers deliberately outlive a re-render: they are driven
		# by the pointer and keyboard rather than by gamestates, and are
		# rebuilt explicitly where that matters. So is the drag's ghost slot.
		if _overlays.owns(child) or child == _drop_layer:
			continue
		# Pooled cards outlive a re-render too - that is the whole point of
		# the pool. _sweep_unclaimed_cards() frees the ones that really have
		# gone, once the render has had its chance to claim them.
		if child.has_meta("pooled"):
			continue
		child.queue_free()
	_cards_by_uuid.clear()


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
	if anim_move_time <= 0.0 or not (moved or turned):
		card.position = pos
		card.rotation = rot
		return
	# parallel() so the two properties animate together rather than one after
	# the other - the default is to queue steps sequentially.
	var tween := create_tween().set_parallel(true)
	tween.set_ease(ANIM_EASE)
	tween.set_trans(ANIM_TRANS)
	tween.tween_property(card, "position", pos, anim_move_time)
	tween.tween_property(card, "rotation", rot, anim_move_time)
	# The shadow's offset is derived from the card's rotation, so it has to be
	# recomputed as the card turns, not just once at the end.
	tween.tween_method(func(_t: float) -> void: _sync_shadow(card), 0.0, 1.0, anim_move_time)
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
func _attach_shadow(card: Node2D) -> void:
	var shadow := Sprite2D.new()
	shadow.name = "Shadow"
	shadow.self_modulate = Color(0, 0, 0, 0.30)
	shadow.z_index = -1
	card.add_child(shadow)
	_sync_shadow(card)


## Matches the shadow to its card's current texture and orientation. Called on
## creation and again on every reuse, because a reused card may have changed
## texture (revealed), scale (row got crowded) or rotation (just exhausted).
func _sync_shadow(card: Node2D) -> void:
	var shadow := card.get_node_or_null("Shadow") as Sprite2D
	if shadow == null:
		return
	shadow.texture = card.texture
	# The light source is fixed above the table, so the shadow offset must NOT
	# turn with the card - an exhausted card's shadow still falls down-right.
	# Undoing the card's own rotation and scale here keeps the offset a
	# constant (3, 5) in board space whatever the card is doing.
	var s: float = card.scale.x if card.scale.x != 0.0 else 1.0
	shadow.position = Vector2(3, 5).rotated(-card.rotation) / s


## L toggles the game log. _unhandled_input only sees events nothing else
## consumed, so this cannot steal a keystroke from a prompt's text field.
func _unhandled_input(event: InputEvent) -> void:
	# A click anywhere else dismisses the zoom.
	#
	# The exception - a RIGHT-click that lands on a card - matters more than it
	# looks. Physics picking runs AFTER _unhandled_input, so without it a
	# right-click on a card would be closed here and then re-opened a moment
	# later by that card's own handler, and right-click-again-to-close would
	# never work. Asking the physics space what is under the cursor is the same
	# technique my_hand.gd uses to decide what it may drag.
	if event is InputEventMouseButton and event.pressed:
		# Any click means you are done reading it and want to get on with the
		# game - so the card stays up long enough to read, but never holds up
		# somebody who has already read it.
		_overlays.dismiss_on_click(
				event.button_index == MOUSE_BUTTON_RIGHT,
				_card_under_mouse() != null)
		return
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	if event.keycode == KEY_L:
		_overlays.toggle_log()
	elif event.keycode == KEY_ESCAPE:
		# One key dismisses whatever is open, which is what every user will
		# try first.
		_overlays.dismiss_all()


# _ready() is a Godot lifecycle callback: it fires once, automatically, after
# this node and all its children have entered the scene tree. It is the normal
# place to build things. Crucially it does NOT run while you are just looking
# at the scene in the editor - which is why the editor viewport shows an empty
# Node2D and everything only appears when you actually run the scene (F6).
func _ready() -> void:
	_overlays = Overlays.new(self)

	# Off by default in Godot 4 - without it, Area2D.input_event (which
	# card.gd's click detection relies on) never fires at all, silently.
	get_viewport().physics_object_picking = true

	# Reading config from the environment lets one build render any fixture
	# from the command line, which is how the screenshot checks work.
	var env_fixture := OS.get_environment("BOARD_FIXTURE")
	if not env_fixture.is_empty():
		fixture_path = env_fixture
	# Same idea for the log, so the screenshot check can capture it with the
	# overlay up - otherwise it can only ever be toggled by hand with L.
	if not OS.get_environment("BOARD_SHOW_LOG").is_empty():
		show_log = true
	# Same override for the animation preview's second state, so the pair can
	# be driven from a command line as well as from the Inspector.
	var env_fixture_b := OS.get_environment("BOARD_FIXTURE_B")
	if not env_fixture_b.is_empty():
		fixture_b_path = env_fixture_b

	# An EMPTY fixture_path means "no fixture" rather than "file missing". That
	# is the live-game case: LiveGame.tscn clears it so the board shows a bare
	# table until the first real gamestate arrives, instead of a stale sample
	# game that has nothing to do with the match being set up.
	if fixture_path.is_empty():
		render(empty_state())
		return

	var state := _load_fixture()
	# Bail out quietly if loading failed - _load_fixture already reported why.
	if state.is_empty():
		return

	render(state)

	# Animation preview: if a second fixture is configured, alternate between
	# the two forever so the transitions can actually be watched.
	if not fixture_b_path.is_empty():
		_run_fixture_loop(state)


func render(state: Dictionary) -> void:
	# Open the pooling window: from here until the sweep at the bottom, every
	# card built by _card() is a board card and may be reused across renders.
	_pooling = true
	_claimed.clear()
	_damage_now.clear()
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
	var opp_pile_left := _build_band(_opp, at("OppBand").y)
	var me_pile_left := _build_band(_me, at("MyBand").y)

	_build_play_rows(_opp, at("OppCreature"), at("OppArtifact"), false)
	_build_play_rows(_me, at("MyCreature"), at("MyArtifact"), true)
	# Both return where that hand actually ends, so deck info (below) knows
	# its real left-hand boundary for each player.
	var opp_hand_right := _build_hand_row(_opp, at("OppHand"), false)
	var me_hand_right := _build_hand_row(_me, at("MyHand"), true)

	# Drawn AFTER the hands, deliberately: a hand card's vertical reach
	# overlaps its own band by design (ROW_*_HAND only guarantees clearing
	# the screen edge, not the band behind it - see ROW_MY_HAND's comment).
	# Built into _build_band, deck info would sometimes render then get
	# painted over by a hand card on top of it. As a separate, later pass it
	# always wins that overlap instead.
	_build_deck_info(_opp, at("OppBand").y + Layout.BAND_NAME_Y_OFFSET,
			at("OppBand").y + Layout.BAND_ICON_Y_OFFSET, not hide_decks,
			opp_hand_right, opp_pile_left)
	_build_deck_info(_me, at("MyBand").y + Layout.BAND_NAME_Y_OFFSET,
			at("MyBand").y + Layout.BAND_ICON_Y_OFFSET, not hide_decks,
			me_hand_right, me_pile_left)

	_overlays.detect_played_action(state)

	# TCO's right column carries the token card, prophecies and tide card at
	# the top and the prompt at the bottom (ReferenceCardPane.jsx + the
	# prompt's `justify-end`). Freeing the column of the old fixed preview box
	# is what made room for it - the zoom now floats over the table instead.
	_build_reference_pane(_me)
	_build_prompt(_me)

	# Kept so the overlay can be rebuilt on toggle without waiting for the
	# next gamestate.
	_last_state = state
	# The log is an OVERLAY, not part of the board, so it is re-raised after
	# the board is rebuilt rather than drawn inline. show_log only seeds the
	# first frame; after that the L key owns it.
	if show_log:
		_overlays.rebuild_log()

	# Close the pooling window before the sweep, so anything the overlays
	# above built is already excluded, and free the cards that really left.
	_pooling = false
	_sweep_unclaimed_cards()
	# This render's damage becomes the baseline the NEXT one compares against.
	# Done after the sweep so a card that left the board takes its entry with
	# it, and cannot flash on some later render if the same uuid reappears.
	_prev_damage = _damage_now.duplicate()

	_maybe_screenshot()
# ---- data ------------------------------------------------------------------


func _load_fixture(path: String = "") -> Dictionary:
	# Defaults to this Board's own fixture_path; the animation preview passes
	# its second fixture in explicitly.
	var fixture_path := path if not path.is_empty() else self.fixture_path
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


## The table surface texture. This node's override if it has one, else the
## marbled playmat from local-assets.
func _mat_path() -> String:
	return Paths.resolve(mat_texture_path, Paths.local_assets.path_join("playmat_marble.png"))


func _build_mat() -> void:
	var mat_tex := Art.external(_mat_path())
	if mat_tex != null:
		# TextureRect is a Control (UI) node rather than a Sprite2D, chosen
		# purely for STRETCH_TILE: it repeats a small texture to fill a large
		# area, so a ~900px marble tile covers the whole 1600x900 table.
		var mat := TextureRect.new()
		mat.texture = mat_tex
		mat.stretch_mode = TextureRect.STRETCH_TILE
		mat.size = Layout.VIEW
		add_child(mat)
	else:
		# Fallback so a missing texture gives a plain neutral table instead of
		# a black void that looks like a crash.
		Widgets.rect(self, Vector2.ZERO, Layout.VIEW, Color(0.80, 0.79, 0.76))

	# Soft vignette so the mat reads as a lit surface rather than flat paper.
	# These are just translucent black bars over the top and bottom strips.
	Widgets.rect(self, Vector2.ZERO, Vector2(Layout.VIEW.x, 90), Color(0, 0, 0, 0.10))
	Widgets.rect(self, Vector2(0, Layout.VIEW.y - 90), Vector2(Layout.VIEW.x, 90), Color(0, 0, 0, 0.10))

	# Centre line, like the printed seam between the two halves of the mat.
	Widgets.rect(self, Vector2(0, at("Divider").y - 1), Vector2(Layout.VIEW.x, 2), Color(0.25, 0.22, 0.18, 0.35))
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
	Widgets.rect(self, Vector2(0, top), Vector2(Layout.VIEW.x, Layout.BAND_H), Layout.C_BAND)
	# The gold trim goes on whichever side faces the play area: the bottom edge
	# for the top band, the top edge for the bottom band.
	var edge_y: float = top + Layout.BAND_H - 2.0 if top == 0.0 else top
	Widgets.rect(self, Vector2(0, edge_y), Vector2(Layout.VIEW.x, 2), Layout.C_BAND_EDGE)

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
		Widgets.rect(self, Vector2(0, top), Vector2(5, Layout.BAND_H), Layout.C_ACTIVE)

	Widgets.label(self, str(player.get("name", "?")), 19, Layout.C_ACTIVE if is_active else Layout.C_TEXT,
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
			var s := Widgets.sprite(self, tex, Vector2(hx, name_y + 15), 34.0 if is_active_house else 26.0)
			# `modulate` multiplies the node's colour; alpha < 1 fades it.
			s.modulate = Color(1, 1, 1, 1.0 if is_active_house else 0.40)
		hx += 32.0

	# Dark Tidings only. Absent from every other set's state, so it is only
	# drawn when the value is something other than the "neutral" default.
	var tide := str(stats.get("tide", "neutral"))
	if tide != "neutral":
		var tide_color := Color(0.42, 0.88, 0.84) if tide == "high" else Color(0.46, 0.60, 0.88)
		Widgets.label(self, "TIDE %s" % tide.to_upper(), 13, tide_color, Vector2(hx + 14, name_y + 4))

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
		var tex := _icon("%skey%s" % ["forged" if forged else "unforged", key_name])
		if tex != null:
			var s := Widgets.sprite(self, tex, Vector2(x + 16, icon_y), 32.0)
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
		Widgets.rect(self, Vector2(cx - Layout.CARD_W_PILE / 2.0 - 3, mid - pile_h / 2.0 - 3),
				Vector2(Layout.CARD_W_PILE + 6, pile_h + 6),
				Layout.C_ACTIVE * Color(1, 1, 1, 0.35) if highlight else Layout.C_SLOT)
		# 1px lighter line along the top edge = a shallow bevel.
		Widgets.rect(self, Vector2(cx - Layout.CARD_W_PILE / 2.0 - 3, mid - pile_h / 2.0 - 3), Vector2(Layout.CARD_W_PILE + 6, 1), Layout.C_SLOT_EDGE)

		var count: int = slot["count"]
		var back: String = _sleeve(player)
		if count > 0:
			if slot["stack"]:
				# Three offset backs suggest depth without drawing 23 cards.
				for i in range(mini(3, count)):
					_card(null, Vector2(cx + i * 2 - 2, mid + i * 2 - 2), Layout.CARD_W_PILE, false, 0.0, back)
			else:
				# top_id null here means face-down (e.g. archives are hidden).
				_card(slot["top_id"], Vector2(cx, mid), Layout.CARD_W_PILE, false, 0.0, back)

		# Single-card zones read better without a redundant "1".
		var text: String = slot["label"] if count <= 1 else "%s %d" % [slot["label"], count]
		# Labels are positioned by their top-left corner, so to centre text
		# under a slot we start it half its width to the left and let the
		# label's own alignment do the centring.
		var label := Widgets.label(self, text, 10, Layout.C_DIM, Vector2(cx - 45, mid + pile_h / 2.0 + 6))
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
			hit.pressed.connect(func() -> void: _overlays.show_pile(title, contents))
			add_child(hit)
		x += Layout.CARD_W_PILE + 14.0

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
## the fan's spread is capped independent of count (see Layout.FAN_DEG_MAX below),
## so neither extreme is safe to assume from a constant.
func _build_hand_row(player: Dictionary, at: Vector2, face_up: bool) -> float:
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
		var hand_card := _card(id, pos, w, false, rad_to_deg(angle) * dir, _sleeve(player), str(cards[i].get("uuid", "")))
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
		# Connected here rather than in _card() because this is the only place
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
func _build_play_rows(player: Dictionary, creature_at: Vector2, artifact_at: Vector2,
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
	var available: float = at("PlayRight").x - at("PlayLeft").x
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
			if at.y >= at("Divider").y:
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
		var solo := _card(card_data.get("id"), pos, width, exhausted, 0.0, "blue", str(card_data.get("uuid", "")))
		# Counters/badges are drawn BY the card, in its own art coordinates -
		# see card.gd's set_overlays. Passing the whole dict rather than just
		# the tokens because the badges also need type/modifiedPower/armor.
		solo.set_overlays(card_data)
		solo.set_status(card_data, mine)
		_note_damage(solo, card_data)
		_cards_by_uuid[str(card_data.get("uuid", ""))] = card_data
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
		_card(upgrades[i].get("id"), Vector2(base.x, up_y), width, false, 0.0, "blue", str(upgrades[i].get("uuid", "")))

	var host := _card(card_data.get("id"), base, width, exhausted, 0.0, "blue", str(card_data.get("uuid", "")))
	# The host draws its upgrades' counters too - card.gd's _counters_for
	# recurses into `upgrades`, matching keyteki, which rolls them up rather
	# than drawing them on a sub-card that is mostly hidden anyway.
	host.set_overlays(card_data)
	host.set_status(card_data, mine)
	_note_damage(host, card_data)
	_cards_by_uuid[str(card_data.get("uuid", ""))] = card_data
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

	var name_label := Widgets.label(self, deck_name, 15, Layout.C_TEXT, Vector2(x, name_y))
	name_label.size = Vector2(w, 22)
	name_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART

	if not show_button:
		return

	var bw := minf(118.0, w)
	var bh := 26.0
	var by := icon_y - bh / 2.0
	Widgets.rect(self, Vector2(x, by), Vector2(bw, bh), Color(0.20, 0.22, 0.27))
	Widgets.rect(self, Vector2(x, by), Vector2(bw, 1), Layout.C_BAND_EDGE)
	var bt := Widgets.label(self, "Decklist", 12, Layout.C_TEXT, Vector2(x, by + 6))
	bt.size = Vector2(bw, 16)
	bt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER


## Prompt data is real wire content - promptTitle/menuTitle/buttons appear on
## whichever player's copy of the state currently has a prompt.
##
## The panel is measured BEFORE it is drawn and anchored by its BOTTOM edge,
## so it grows upward as buttons are added. That is what finally fixes the
## overflow recorded back in Step 11: the old panel was a fixed 170px with
## `by += 36.0` marching buttons DOWNWARD (y grows down in Godot), so the
## second button hung 22px below the panel and the third 58px. Deriving the
## height from the real button count means it cannot be too short.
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

	# House-choice buttons carry an "icon" (the house's lowercase name - see
	# HousePhase.js's `{text: house, icon: house}`) and are drawn as a bare
	# row of sigils. Splitting them out first is what lets the height be
	# worked out before anything is drawn.
	var icon_buttons: Array = []
	var text_buttons: Array = []
	var buttons: Variant = player.get("buttons")
	if buttons is Array:
		for button: Dictionary in buttons:
			if button.get("icon") != null:
				icon_buttons.append(button)
			else:
				text_buttons.append(button)

	# A drag has already answered the flank question, so answer it and draw
	# nothing. Only exact button matches count: the prompt also carries Deploy
	# variants and a Cancel, and picking one of those by accident would put the
	# creature somewhere the player did not ask for.
	if not _pending_flank.is_empty():
		for button: Dictionary in text_buttons:
			if str(button.get("text", "")) == _pending_flank:
				_pending_flank = ""
				button_pressed.emit(button)
				return
		# A prompt arrived that is NOT the flank question - the play was
		# refused, or something else needs answering first. Forget the intent
		# rather than let it fire at some unrelated prompt later.
		if not text_buttons.is_empty():
			_pending_flank = ""

	# --- measure ----------------------------------------------------------
	var body_h: float = 0.0
	if menu_title != null:
		body_h += _prompt_text_height(str(menu_title))
	if not text_buttons.is_empty():
		body_h += text_buttons.size() * (Layout.PROMPT_BTN_H + Layout.PROMPT_BTN_GAP)
	if not icon_buttons.is_empty():
		# As many ROWS as the icons need. A house prompt is usually three
		# sigils and fits on one line, but nothing guarantees that - some
		# prompts offer every house - and a single row simply ran off both
		# sides of the panel once it outgrew the width.
		body_h += _icon_rows(icon_buttons.size()) * (Layout.ICON_BTN_SIZE + Layout.PROMPT_BTN_GAP)
	# Controls (targeting readouts, lookups, pickers) sit above the buttons.
	var controls: Array = player.get("controls", []) if player.get("controls") is Array else []
	var control_h: float = _measure_controls(controls)
	body_h += control_h

	var size := Vector2(Layout.RIGHT_COL_W, Layout.PROMPT_HEADER_H + body_h + Layout.PROMPT_PAD)
	var pos := Vector2(at("PromptAnchor").x, at("PromptAnchor").y - size.y)

	# --- chrome -----------------------------------------------------------
	# Drop shadow first (offset, translucent black), then the panel over it.
	Widgets.rect(self, pos + Vector2(3, 4), size, Color(0, 0, 0, 0.30))
	Widgets.rect(self, pos, size, Layout.C_PANEL)
	Widgets.rect(self, pos, Vector2(size.x, Layout.PROMPT_HEADER_H), Color(1, 1, 1, 0.05))
	Widgets.rect(self, pos + Vector2(0, Layout.PROMPT_HEADER_H), Vector2(size.x, 1), Layout.C_BAND_EDGE)

	if prompt_title != null:
		var t := Widgets.label(self, str(prompt_title).to_upper(), 14, Layout.C_ACTIVE, pos + Vector2(0, 7))
		# Give the label the panel's full width so centring works against it.
		t.size = Vector2(size.x, 20)
		t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER

	# --- body, top-down now that the panel is the right size --------------
	var y: float = pos.y + Layout.PROMPT_HEADER_H + 8.0
	if menu_title != null:
		var text_h := _prompt_text_height(str(menu_title))
		var m := Widgets.label(self, str(menu_title), Layout.PROMPT_TEXT_SIZE, Layout.C_DIM, Vector2(pos.x + Layout.PROMPT_PAD, y))
		m.size = Vector2(size.x - 2.0 * Layout.PROMPT_PAD, text_h)
		# Prompts can be long sentences, so wrap instead of overflowing.
		m.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		y += text_h

	if control_h > 0.0:
		y = _build_controls(controls, pos, size, y)

	for button: Dictionary in text_buttons:
		var btn := Widgets.prompt_button(self, str(button.get("text", "")),
				Vector2(pos.x + Layout.PROMPT_PAD, y),
				Vector2(size.x - 2.0 * Layout.PROMPT_PAD, Layout.PROMPT_BTN_H))
		# `button` is captured by the lambda, so each button's own dict
		# (its own command/arg/uuid) is what gets emitted, not whichever
		# one the loop lands on last.
		btn.pressed.connect(func() -> void: button_pressed.emit(button))
		y += Layout.PROMPT_BTN_H + Layout.PROMPT_BTN_GAP

	if not icon_buttons.is_empty():
		var per_row: int = _icons_per_row()
		var placed := 0
		# Each row is centred on its own contents, so a final short row sits
		# under the middle of the one above rather than hugging the left edge.
		var row_count: int = mini(per_row, icon_buttons.size())
		var row_w: float = row_count * Layout.ICON_BTN_SIZE + (row_count - 1) * Layout.ICON_BTN_GAP
		var ix: float = pos.x + (size.x - row_w) / 2.0
		for button: Dictionary in icon_buttons:
			if placed > 0 and placed % per_row == 0:
				# Start the next row, re-centred for however many icons are
				# left to place on it.
				y += Layout.ICON_BTN_SIZE + Layout.PROMPT_BTN_GAP
				row_count = mini(per_row, icon_buttons.size() - placed)
				row_w = row_count * Layout.ICON_BTN_SIZE + (row_count - 1) * Layout.ICON_BTN_GAP
				ix = pos.x + (size.x - row_w) / 2.0
			placed += 1
			var tex := _icon("house/%s" % button.get("icon"))
			if tex == null:
				# Rare (missing art for a house), so fall back to plain text
				# rather than leaving a dead click target.
				var fb := Widgets.prompt_button(self, str(button.get("text", "")), Vector2(ix, y), Vector2(Layout.ICON_BTN_SIZE, Layout.ICON_BTN_SIZE))
				fb.pressed.connect(func() -> void: button_pressed.emit(button))
				ix += Layout.ICON_BTN_SIZE + Layout.ICON_BTN_GAP
				continue
			# TextureButton rather than Sprite2D + a separate click area: it is
			# a Control, so it gets real mouse input for free, and stretch_mode
			# fits the sigil into its box without distortion. No background
			# rect - the icon itself IS the clickable button.
			var tb := TextureButton.new()
			tb.texture_normal = tex
			tb.ignore_texture_size = true
			tb.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
			tb.position = Vector2(ix, y)
			tb.size = Vector2(Layout.ICON_BTN_SIZE, Layout.ICON_BTN_SIZE)
			tb.pressed.connect(func() -> void: button_pressed.emit(button))
			add_child(tb)
			ix += Layout.ICON_BTN_SIZE + Layout.ICON_BTN_GAP


## How much vertical room the prompt's controls need, worked out before
## anything is drawn so the panel can be sized to hold them.
func _measure_controls(controls: Array) -> float:
	var h: float = 0.0
	for control: Dictionary in controls:
		match str(control.get("type", "")):
			"targeting":
				h += Layout.CONTROL_TARGETING_H
			"card-name", "trait-name":
				h += Layout.CONTROL_LOOKUP_H
			_:
				# house-select and options-select also arrive as ordinary
				# buttons, which are measured separately - counting them here
				# would reserve room twice.
				pass
	return h


## Draws the prompt's controls, returning the y to carry on from.
##
## The emit protocol is identical to a button's: keyteki's own handler is
## `onControlSelected(command, uuid, method, value)` forwarding to
## `onButtonClick(command, value, uuid, method)` (ActivePlayerPrompt.jsx:234),
## i.e. the typed value simply takes the `arg` slot.
func _build_controls(controls: Array, pos: Vector2, size: Vector2, y: float) -> float:
	for control: Dictionary in controls:
		var kind := str(control.get("type", ""))
		if kind == "targeting":
			# Display only - it tells you what the pending ability is aimed
			# at. The names come pre-summarised (GameObject.getShortSummary).
			var source: Variant = control.get("source")
			var names: Array = []
			for t: Variant in (control.get("targets", []) if control.get("targets") is Array else []):
				if t is Dictionary:
					names.append(str((t as Dictionary).get("name", "")))
			var text := ""
			if source is Dictionary:
				text = str((source as Dictionary).get("name", ""))
			if not names.is_empty():
				text += " → " + ", ".join(names)
			var l := Widgets.label(self, text, 12, Layout.C_ACTIVE, Vector2(pos.x + Layout.PROMPT_PAD, y))
			l.size = Vector2(size.x - 2.0 * Layout.PROMPT_PAD, Layout.CONTROL_TARGETING_H)
			l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			y += Layout.CONTROL_TARGETING_H
		elif kind == "card-name" or kind == "trait-name":
			# keyteki uses a typeahead over the whole card pool; a plain text
			# field sends the same thing, and the server validates the name
			# either way, so this is a smaller honest version rather than a
			# worse one.
			var hint := "card name" if kind == "card-name" else "trait"
			var edit := LineEdit.new()
			edit.placeholder_text = hint
			edit.position = Vector2(pos.x + Layout.PROMPT_PAD, y)
			edit.size = Vector2(size.x - 2.0 * Layout.PROMPT_PAD, 26.0)
			edit.add_theme_font_size_override("font_size", 12)
			add_child(edit)
			var submit := Widgets.prompt_button(self, "OK",
					Vector2(pos.x + Layout.PROMPT_PAD, y + 30.0),
					Vector2(size.x - 2.0 * Layout.PROMPT_PAD, Layout.PROMPT_BTN_H))
			# `control` and `edit` are both captured, so each lookup submits
			# its own field to its own command.
			var send := func() -> void:
				button_pressed.emit({
					"command": control.get("command", "menuButton"),
					"arg": edit.text,
					"uuid": control.get("uuid"),
					"method": control.get("method")
				})
			submit.pressed.connect(send)
			# Enter submits too - typing a name then reaching for the mouse is
			# needless friction.
			edit.text_submitted.connect(func(_t: String) -> void: send.call())
			y += Layout.CONTROL_LOOKUP_H
	return y


## The top of the right column: the pieces of state that belong to a player
## but are not cards in play - the token creature card, the prophecy cards,
## and the tide card. TCO gives these their own pane (ReferenceCardPane.jsx);
## this client previously had nowhere to put them, so `tokenCard` and
## `prophecyCards` only ever showed up as extra pile slots.
func _build_reference_pane(player: Dictionary) -> void:
	var y: float = at("ReferencePane").y
	var x: float = at("ReferencePane").x

	var token_card: Variant = player.get("tokenCard")
	if token_card is Dictionary:
		var label := Widgets.label(self, "TOKEN", 10, Layout.C_DIM, Vector2(x, y))
		label.size = Vector2(Layout.RIGHT_COL_W, 12)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		y += 14.0
		_card(str((token_card as Dictionary).get("id", "")),
				Vector2(x + Layout.RIGHT_COL_W / 2.0, y + Layout.REF_CARD_W * Layout.CARD_RATIO / 2.0), Layout.REF_CARD_W)
		y += Layout.REF_CARD_W * Layout.CARD_RATIO + 12.0

	var prophecies: Array = player.get("prophecyCards", []) if player.get("prophecyCards") is Array else []
	if not prophecies.is_empty():
		var label := Widgets.label(self, "PROPHECIES", 10, Layout.C_DIM, Vector2(x, y))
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
			var node := _card(str(p.get("id", "")),
					Vector2(x + 6.0 + pw / 2.0 + float(col) * (pw + 6.0),
							y + ph / 2.0 + float(row) * (ph + 6.0)), pw)
			# An active prophecy is the one that can actually fire, so it is
			# the only one shown at full strength.
			if not bool(p.get("activeProphecy", false)):
				node.modulate = Color(1, 1, 1, 0.55)
# ---- helpers ---------------------------------------------------------------
# Small factory functions. Everything on screen is created in code, so these
# keep the building functions above readable rather than drowning in
# five-line node setups.


## card_id == null means face-down. `rot_deg` tilts the card (used by the hand
## fan); exhausted cards ignore it and lie flat sideways. `back` picks which
## sleeve colour a face-down card wears. `uuid` (empty by default) wires this
## particular card up to be clickable - see card_clicked. Left empty for
## anything that shouldn't respond to clicks, e.g. the action-resolve demo.
func _card(card_id: Variant, pos: Vector2, width: float, exhausted: bool = false,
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
		move_child(card, -1)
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
		_reset_card_state(card)
		_claimed[uuid] = true
		return card

	card.position = pos
	if not uuid.is_empty():
		card.card_uuid = uuid
		card.clicked.connect(func(u: String) -> void: card_clicked.emit(u))
		card.right_clicked.connect(func(u: String) -> void:
			# Opening the menu is the board's own business - the signal above
			# is for anything else that wants to know. A card with no `menu`
			# (the normal case outside manual mode) opens nothing.
			if _cards_by_uuid.has(u):
				_overlays.show_card_menu(_cards_by_uuid[u], get_global_mouse_position())
			# Right-click is ALSO the zoom gesture, so the two share one
			# button: a card carrying a menu (manual mode only) opens that,
			# and every other card - which is all of them in normal play -
			# zooms instead. Checked by whether a menu actually opened rather
			# than by re-testing the data, so there is one rule, not two.
			if not _overlays.menu_is_open():
				_overlays.toggle_zoom(card.card_id)
		)
	# Hover is keyed on the card ID, not the uuid, so a face-DOWN card never
	# zooms - it has no id to reveal. That is the whole guard against showing
	# an opponent's hand.
	if card_id is String:
		card.card_id = card_id

	add_child(card)

	# Cleared for every card, every render. Pooled nodes outlive a render, so a
	# card played out of the hand would otherwise keep a stale "draggable" flag
	# for the rest of the game. _build_hand_row sets it back to true for the
	# cards that really are in your hand.
	_reset_card_state(card)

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


## Draws an icon with its value beside it, and returns the x to carry on from.
func _stat_icon(icon_name: String, value: String, x: float, mid: float, color: Color, size: float) -> float:
	var tex := _icon(icon_name)
	if tex != null:
		# Sprites are centred on their position; the +size/2 converts the
		# left-edge cursor `x` into a centre point.
		Widgets.sprite(self, tex, Vector2(x + size / 2.0, mid), size)
	# Labels anchor top-left, so shift up by roughly half the text height.
	Widgets.label(self, value, 18, color, Vector2(x + size + 4, mid - 13))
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
	var tex := Art.icon(icon_name, ui_icon_dir)
	if tex == null:
		# Warn rather than error: a missing icon costs one glyph, not the board.
		push_warning("Board: missing icon '%s' in %s"
				% [icon_name, Paths.resolve(ui_icon_dir, Paths.ui_icon_dir)])
	return tex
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


## Fires the card's "damaged" flash when its damage has gone UP since the last
## render, and records the new value for next time.
##
## Three conditions, each load-bearing:
##  - only on an INCREASE, so healing or armor absorbing a hit stays quiet
##  - only when a previous value exists, so a creature that walks onto the
##    board already damaged does not flash on arrival - it did not just get hit
##  - only for cards with a uuid, since that is the identity the comparison
##    is keyed on
func _note_damage(card: Node2D, card_data: Dictionary) -> void:
	var uuid := str(card_data.get("uuid", ""))
	if uuid.is_empty():
		return
	var tokens: Dictionary = card_data.get("tokens", {}) if card_data.get("tokens") is Dictionary else {}
	var dmg := int(tokens.get("damage", 0))
	_damage_now[uuid] = dmg
	if _prev_damage.has(uuid) and dmg > int(_prev_damage[uuid]):
		card.play_effect(&"damaged")
# ---- animation preview -------------------------------------------------------
# A fixture is ONE state, and animation is entirely about the transition
# between two - so no single fixture can exercise any of it. Every fixture in
# this project could render perfectly with the animation path fully broken.
#
# Setting fixture_b_path makes the board alternate between its normal fixture
# and that second one, forever, which turns "does this animate?" into something
# you can simply look at. Generate a matching pair with
# godot-client-notes/make-anim-fixtures.py - the uuids have to be shared
# between the two states or nothing is reused and nothing animates.

## Second state to alternate with. Empty disables the preview entirely, which
## is why an ordinary single-fixture run is unaffected.
@export_file("*.json") var fixture_b_path: String = ""
## How long each state is held before swapping. Wants to be comfortably longer
## than anim_move_time or the next swap interrupts the slide it is meant to show.
@export var fixture_swap_seconds: float = 1.5


func _run_fixture_loop(state_a: Dictionary) -> void:
	var state_b := _load_fixture(fixture_b_path)
	if state_b.is_empty():
		return
	var states: Array[Dictionary] = [state_a, state_b]
	var i := 0
	# A SceneTreeTimer rather than a Timer node: a Timer would be a child of
	# this board, and _clear() frees every child it did not get from the scene
	# file - so the loop would destroy its own clock on the first swap.
	# is_inside_tree() ends the loop when the scene goes away, instead of
	# awaiting against a tree that no longer exists.
	while is_inside_tree():
		await get_tree().create_timer(maxf(0.2, fixture_swap_seconds)).timeout
		if not is_inside_tree():
			return
		i = (i + 1) % states.size()
		render(states[i])


## The card under the mouse right now, or null. Point-queries the physics space
## for the Area2D card.gd builds as a child of each card, so the answer comes
## from the same hit shapes clicking already uses rather than from re-deriving
## card rectangles here.
func _card_under_mouse() -> Node:
	var params := PhysicsPointQueryParameters2D.new()
	params.position = get_global_mouse_position()
	params.collide_with_areas = true
	var hits := get_world_2d().direct_space_state.intersect_point(params)
	if hits.is_empty():
		return null
	return (hits[0]["collider"] as Node).get_parent()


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
## Rebuilding from _last_state rather than nudging nodes around is what makes
## the card slide into its new slot: the pool matches it by uuid and tweens it
## there, and every other card shuffles along the fan for free.
func reorder_hand(uuid: String, to_x: float) -> bool:
	if uuid.is_empty() or _hand_slots.is_empty() or _last_state.is_empty():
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
	render(_last_state)
	return true


## Plays a card by clicking it, which is what "play" means on the wire: the
## stock client sends cardClicked with the uuid and lets the server decide
## (GameBoard.jsx:222 -> game.cardClicked, game.js:410). There is no separate
## "play card" command, so dropping a card onto the table and clicking it are
## the same request - the drag is a gesture over the top of it.
func play_card(uuid: String) -> void:
	if uuid.is_empty():
		return
	card_clicked.emit(uuid)


## A gamestate with two players and nothing in play: the mat, both bands, the
## empty pile slots. Shaped exactly like a real state so render() needs no
## special case - an empty board is just a board whose piles happen to be
## empty, which is also what the table looks like before a match is dealt.
##
## `deck` on our side is not decoration: _identify_players uses the presence of
## a deck pile to work out which player is the viewer, so without it the two
## seats could come out swapped.
func empty_state() -> Dictionary:
	return {
		"players": {
			"you": _empty_player("you", true),
			"opponent": _empty_player("opponent", false),
		}
	}


func _empty_player(who: String, mine: bool) -> Dictionary:
	var piles := {"hand": [], "cardsInPlay": [], "discard": [], "archives": [], "purged": []}
	if mine:
		piles["deck"] = []
	return {
		"name": who,
		"user": {"username": who},
		"cardPiles": piles,
		# keys is an OBJECT ({red: bool, ...}), never a count - a number here
		# does not just render wrong, it fails the cast in _build_band.
		"stats": {"amber": 0, "keys": {}, "chains": 0, "keyCost": 6},
		"houses": [],
	}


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
	if _card_is_moving(card):
		return
	card.set_hovered(true)


func _on_hand_hover_end(card: Node2D) -> void:
	# No in_hand check: a card that left the hand mid-hover must still be
	# allowed to drop back, or it would keep the lift permanently.
	card.set_hovered(false)


## True while a movement tween is still carrying this card to its slot.
func _card_is_moving(card: Node2D) -> bool:
	var uuid := str(card.card_uuid)
	if not _card_tweens.has(uuid):
		return false
	var tween: Tween = _card_tweens[uuid]
	return is_instance_valid(tween) and tween.is_running()


## How many icon buttons fit across the prompt panel, and how many rows that
## many icons therefore need. Both the height calculation and the layout have
## to agree on this, so it lives in one place rather than being worked out
## twice - a mismatch would size the panel for a different shape than the one
## drawn into it.
func _icons_per_row() -> int:
	var available: float = Layout.RIGHT_COL_W - 2.0 * Layout.PROMPT_PAD
	# Solve n * SIZE + (n-1) * GAP <= available for n.
	var n := int(floor((available + Layout.ICON_BTN_GAP) / (Layout.ICON_BTN_SIZE + Layout.ICON_BTN_GAP)))
	return maxi(1, n)


func _icon_rows(count: int) -> int:
	if count <= 0:
		return 0
	return int(ceil(float(count) / float(_icons_per_row())))


## How tall the prompt's menuTitle will actually be once wrapped.
##
## It used to be a flat 60px, which is fine for "Choose a house" and not fine
## for the many prompts that are a full sentence: the text wrapped correctly
## but the panel only ever reserved three lines for it, so the rest spilled out
## of the bottom of the box.
##
## Measured with the same font size it is drawn at, against the same width it
## is given, so the number the panel is sized by and the text that lands in it
## cannot disagree. The measurement happens BEFORE anything is drawn, which is
## what the whole grows-upward prompt panel depends on.
func _prompt_text_height(text: String) -> float:
	if text.is_empty():
		return 0.0
	var font := ThemeDB.fallback_font
	if font == null:
		return Layout.PROMPT_TEXT_H
	var wrapped := font.get_multiline_string_size(
			text,
			HORIZONTAL_ALIGNMENT_LEFT,
			Layout.RIGHT_COL_W - 2.0 * Layout.PROMPT_PAD,
			Layout.PROMPT_TEXT_SIZE)
	# A little breathing room under the last line, and never less than the old
	# fixed height - short prompts looked right at that size.
	return maxf(Layout.PROMPT_TEXT_H, wrapped.y + 10.0)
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
	var y: float = float(_my_line.get("y", at("MyCreature").y)) if not _my_line.is_empty() \
			else at("MyCreature").y
	if _my_line.is_empty() or float(_my_line.get("left", INF)) == INF:
		# Empty battleline: the card would be the whole line, so the slot is
		# the row's own anchor.
		return Vector2(at("MyCreature").x, y)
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
		add_child(_drop_layer)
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


## Plays a card dropped at `x`, remembering which flank that implies so the
## prompt keyteki is about to send can be answered without showing it.
func play_card_at(uuid: String, x: float, card_type: String) -> void:
	hide_drop_preview()
	if card_type == "creature":
		_pending_flank = flank_for(x)
	play_card(uuid)


## Clears the per-render facts a card carries, on every card, every render.
##
## Card nodes are POOLED - they outlive the render that built them - so
## anything true of a card only while it sits in a particular place has to be
## wiped and re-established rather than set once. Every bug of the form "a
## played card still behaves as though it were in my hand" came from a fact
## that was set at creation and never cleared.
func _reset_card_state(card: Node2D) -> void:
	card.set_meta("in_hand", false)
	card.reset_hit_area()