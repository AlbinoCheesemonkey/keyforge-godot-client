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

## Typography - loads keyteki's fonts and makes the body face the default.
const UITheme := preload("res://scripts/ui/theme.gd")
## Everything that floats over the table: zoom, log, piles, menus, the big
## resolving-action card. Built in _ready, since it needs the board itself.
const Overlays := preload("res://scripts/board/overlays.gd")
var _overlays: Overlays
## Card nodes that survive from one gamestate to the next, which is what makes
## every movement animation possible. See its header for claim-then-sweep.
const CardPool := preload("res://scripts/board/card_pool.gd")
var _pool: CardPool

## The table itself and the furniture printed on it: surface, bands, pile
## slots, deck name, reference pane.
const Table := preload("res://scripts/board/table.gd")
var _table: Table

## Where the cards go: hands, battlelines, artifact rows, upgrades, and the
## drag gestures that move between them.
const Zones := preload("res://scripts/board/zones.gd")
var _zones: Zones

## The panel keyteki asks its questions through.
const Prompt := preload("res://scripts/board/prompt.gd")
var _prompt: Prompt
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
	return _pool.build(card_id, pos, width, exhausted, rot_deg, back, uuid)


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
	return _pool.cards_by_uuid()


## The overlay layers, so the pool's right-click handler can open a card menu
## or the zoom without knowing which.
func overlays() -> Overlays:
	return _overlays


## The card pool, for the modules that need to mark damage or ask whether a
## card is still travelling.
func pool() -> CardPool:
	return _pool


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
		if _overlays.owns(child) or _zones.owns(child):
			continue
		# Pooled cards outlive a re-render too - that is the whole point of
		# the pool. The sweep at the end of render() frees the ones that really
		# have gone, once the render has had its chance to claim them.
		if CardPool.is_pooled(child):
			continue
		child.queue_free()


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
	# Before anything is drawn: this sets ThemeDB.fallback_font, so every label
	# built from here on picks up the real face rather than Godot's built-in.
	UITheme.install()

	# Order matters only in that every module needs the board itself; none of
	# them reach for each other, they all go back through here.
	_pool = CardPool.new(self)
	_overlays = Overlays.new(self)
	_table = Table.new(self)
	_zones = Zones.new(self)
	_prompt = Prompt.new(self)

	# Off by default in Godot 4 - without it, Area2D.input_event (which
	# card.gd's click detection relies on) never fires at all, silently.
	#
	# Deliberately NOT enabled for a screenshot run. The harness renders into a
	# real window on a real desktop, so wherever the mouse happens to be sitting
	# is over the board - and a hand card under it would hover, lift 28px and
	# grow 12%, making that run differ from every other for no reason at all.
	# A static screenshot has nothing to click, so picking buys nothing and
	# costs reproducibility.
	get_viewport().physics_object_picking = OS.get_environment("BOARD_SCREENSHOT").is_empty()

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
	# Open the pooling window: from here until finish() at the bottom, every
	# card built is a board card and may be reused across renders.
	_pool.begin()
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

	_table.build_mat()
	# Both return where their pile slots begin, so deck info (below) knows
	# its real right-hand boundary for each player.
	var opp_pile_left := _table.build_band(_opp, at("OppBand").y)
	var me_pile_left := _table.build_band(_me, at("MyBand").y)

	_zones.build_play_rows(_opp, at("OppCreature"), at("OppArtifact"), false)
	_zones.build_play_rows(_me, at("MyCreature"), at("MyArtifact"), true)
	# Both return where that hand actually ends, so deck info (below) knows
	# its real left-hand boundary for each player.
	var opp_hand_right := _zones.build_hand_row(_opp, at("OppHand"), false)
	var me_hand_right := _zones.build_hand_row(_me, at("MyHand"), true)

	# Drawn AFTER the hands, deliberately: a hand card's vertical reach
	# overlaps its own band by design (ROW_*_HAND only guarantees clearing
	# the screen edge, not the band behind it - see ROW_MY_HAND's comment).
	# Built into _build_band, deck info would sometimes render then get
	# painted over by a hand card on top of it. As a separate, later pass it
	# always wins that overlap instead.
	_table.build_deck_info(_opp, at("OppBand").y + Layout.BAND_NAME_Y_OFFSET,
			at("OppBand").y + Layout.BAND_ICON_Y_OFFSET, not hide_decks,
			opp_hand_right, opp_pile_left)
	_table.build_deck_info(_me, at("MyBand").y + Layout.BAND_NAME_Y_OFFSET,
			at("MyBand").y + Layout.BAND_ICON_Y_OFFSET, not hide_decks,
			me_hand_right, me_pile_left)

	_overlays.detect_played_action(state)

	# TCO's right column carries the token card, prophecies and tide card at
	# the top and the prompt at the bottom (ReferenceCardPane.jsx + the
	# prompt's `justify-end`). Freeing the column of the old fixed preview box
	# is what made room for it - the zoom now floats over the table instead.
	_table.build_reference_pane(_me)
	_prompt.build(_me)

	# Kept so the overlay can be rebuilt on toggle without waiting for the
	# next gamestate.
	_last_state = state
	# The log is an OVERLAY, not part of the board, so it is re-raised after
	# the board is rebuilt rather than drawn inline. show_log only seeds the
	# first frame; after that the L key owns it.
	if show_log:
		_overlays.rebuild_log()
	# Same idea as BOARD_SHOW_LOG: the harness renders one frame and quits, so
	# anything reached by clicking can only be captured if something opens it.
	if not OS.get_environment("BOARD_OPEN_DECKLIST").is_empty():
		_table.open_decklist(_me)

	# Close the pooling window before the sweep, so anything the overlays above
	# built is already excluded, and free the cards that really left.
	_pool.finish()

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


## Each side sleeves their deck differently, so a face-down card always says
## whose it is without needing a label.
func _sleeve(player: Dictionary) -> String:
	# Dictionaries compare by reference here: _me holds the same object we
	# stored in _identify_players, so this is an identity test.
	return "blue" if player == _me else "red"


## A named icon from keyteki's client art, warning rather than failing if it
## is missing - one absent glyph costs a glyph, not the board.
func icon(icon_name: String) -> Texture2D:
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


## Plays a card dropped at `x`, remembering which flank that implies so the
## prompt keyteki is about to send can be answered without showing it.
## Where a creature dropped at `x` would join the battleline. my_hand.gd asks
## while dragging; zones works out the answer.
func flank_for(x: float) -> String:
	return _zones.flank_for(x)


## The ghost slot under a dragged creature. Called every frame of a drag.
func show_drop_preview(x: float) -> void:
	_zones.show_drop_preview(x)


func hide_drop_preview() -> void:
	_zones.hide_drop_preview()


## Applies a new hand order and re-renders so the cards slide into it. False if
## it could not be applied, so the caller puts the dragged card back rather
## than leaving it stranded under the cursor.
func reorder_hand(uuid: String, to_x: float) -> bool:
	return _zones.reorder_hand(uuid, to_x)


func play_card_at(uuid: String, x: float, card_type: String) -> void:
	hide_drop_preview()
	if card_type == "creature":
		_prompt.set_pending_flank(_zones.flank_for(x))
	play_card(uuid)