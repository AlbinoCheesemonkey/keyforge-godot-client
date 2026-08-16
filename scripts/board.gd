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

## DEMO ONLY - not driven by any fixture. Set to a card id (e.g. "urchin") to
## preview how a played action card should look: large, centred on the table,
## in view of both players, before it moves to discard. There is no real data
## to drive this from yet - keyteki's wire format has no "being played" pile
## (server/game/player.js), that location only exists as a diff mid-game - so
## this exists purely to judge the size/position now, ahead of animation work
## actually spawning one when a real "play" diff arrives.
@export var demo_resolving_action_id: String = ""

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

## Right-click on a card, for its ability menu (keyteki's `menuItemClick`).
signal card_right_clicked(uuid: String)

## Fires when a card menu entry is chosen. Carries the card's uuid and the
## raw menu-item dict, which is exactly what keyteki's menuItemClick expects.
signal menu_item_chosen(uuid: String, item: Dictionary)

# ---- layout ---------------------------------------------------------------
# Every magic number the layout depends on lives here rather than being buried
# in the drawing code, so the board can be re-proportioned by editing this
# block alone. Godot's 2D origin (0,0) is the TOP-LEFT and y grows DOWNWARD -
# so a bigger y is further down the screen, which is the opposite of graph
# paper and a very common early trip-up.
const VIEW := Vector2(1600, 900)      # must match project.godot's viewport
const BAND_H := 104.0                 # height of each player's dark band


# ---- POSITIONS LIVE IN Board.tscn, NOT HERE ---------------------------------
# Every fixed anchor on this board is a Marker2D in Board.tscn, so the layout
# is tuned by dragging in the editor instead of editing a number and re-running.
# Sizes stay constants below: a Marker2D is a point, so it can express "where
# the prompt's bottom-left corner is" but not "how wide the column is".
#
# Under Zones - where CARDS go:
#   %OppHand %OppArtifact %OppCreature %MyCreature %MyArtifact %MyHand
#     A row's ANCHOR. That means its CENTRE for creature and hand rows, and its
#     LEFT EDGE for the left-aligned artifact rows (see _build_play_row).
#   %ActionResolve  centre of the big resolving-action card.
#
# Under Layout - the table furniture and UI panels:
#   %PlayLeft %PlayRight   x only: the horizontal bounds a row may shrink into.
#                          Rows no longer POSITION against these (their markers
#                          do that), but the width budget is still measured
#                          between them.
#   %Divider               y only: the mat's centre seam. Also decides which
#                          side of the table a card is on, for taunt nudges.
#   %OppBand %MyBand       y only: the top edge of each player's dark band.
#   %ReferencePane         top-left of the reference pane (token/prophecy).
#   %PromptAnchor          BOTTOM-left of the prompt panel - it grows upward.
#   %ZoomPanel             top-left of the hover card zoom.
#   %LogPanel              left edge and vertical CENTRE of the log overlay.
#   %PilePopup             centre of the pile popup.
#
# All of them survive a re-render because _clear() keeps anything with an
# `owner` - i.e. anything placed in the scene rather than generated in code.


# These six rows are now Marker2D nodes in Board.tscn, draggable in the editor.
# A marker means "where the row ANCHORS" - which is its CENTRE for creature and
# hand rows, but its LEFT EDGE for artifact rows, because those are left-
# aligned. Same node type, two meanings, decided by the `centred` flag below.
# The notes that follow are why the default positions are what they are - drag
# against that reasoning knowingly, not accidentally.
# ROW_OPP_HAND and ROW_MY_HAND (below, past the other rows) are chosen by a
# calculation, not eyeballed - see the comment above ROW_MY_HAND for why that
# matters and what the numbers are.

# Creatures always sit NEAREST the centre divider, so the two battlelines face
# each other across it, with artifacts behind their owner's line. That is how
# the cards sit on a physical table and what keyteki's own client does.
# Spacing leaves headroom for a ready creature carrying upgrades, which grows
# its group past the normal row height.
#
# The two battlelines are deliberately kept 10px further from the seam than
# they first were. At the original 372/528 they sat 156px apart centre to
# centre, and a board card is CARD_W_BOARD * CARD_RATIO = 151.2px tall - so
# the two lines were only ~4.8px from actually touching, which read as one
# crowded block rather than two armies facing each other.

# The opponent's artifact row moves up with their creature row. Upgrades
# stack UPWARD from their host, so an opponent creature carrying two of them
# reaches ~48px above its own row - shifting the creatures up without
# shifting the artifacts would have pushed that stack into the artifact row.
# Our own side needs no such nudge: our creatures moved DOWN, away from our
# artifacts, and our upgrades grow toward the seam instead.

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
# The floor for row-fit shrinking (see _build_play_row). Below roughly this
# the art stops being readable, so a row this crowded goes back to overlapping
# instead of shrinking further.
const CARD_W_BOARD_MIN := 68.0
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

# How far a taunt creature steps forward, toward the centre line. keyteki uses
# a flat 15px against a 65px-wide card; scaling that by our card width keeps
# the nudge reading as the same gesture rather than shrinking to a twitch.
const TAUNT_NUDGE := 15.0 * (CARD_W_BOARD / 65.0)

# The right-hand UI column. Narrowed from 280 to match TCO's own prompt
# column, which is Tailwind's `w-64` = 256px (GameBoard.jsx:396).
const RIGHT_COL_W := 256.0

# The prompt sits at the BOTTOM of the column and GROWS UPWARD as it gains
# buttons. That direction is the whole fix for a bug that stood since Step 11:
# the panel used to be a fixed 170px tall with buttons marching downward out
# of it, so a three-button prompt (house choice is the first) put its last
# button 58px below the panel's own floor. Anchoring the bottom edge and
# recomputing the height per render means the panel can never be too short,
# whatever a prompt throws at it. Hence these are functions, not consts.
const PROMPT_HEADER_H := 30.0     # title bar
const PROMPT_TEXT_H := 60.0       # MINIMUM room for the wrapped menuTitle
const PROMPT_TEXT_SIZE := 13      # font size it is drawn at, and measured at
const PROMPT_BTN_H := 30.0
const PROMPT_BTN_GAP := 6.0
const PROMPT_PAD := 14.0

# The reference pane at the TOP of the column, holding the things TCO keeps
# there and this client had nowhere for: the token creature card, the
# prophecy grid, and the tide card (ReferenceCardPane.jsx).
const REF_CARD_W := 108.0

# Card zoom. TCO floats this over everything at the top-right rather than
# reserving column space for it (tailwind.css:1061 - position fixed, z 9999),
# which is what frees the column for the reference pane above. Its normal
# size there is 338x473; ours is sized from the card art's own ratio instead
# so it cannot distort.
const ZOOM_W := 300.0

# House-choice buttons, drawn as a bare row of sigils rather than text.
const ICON_BTN_SIZE := 48.0
const ICON_BTN_GAP := 16.0

# Prompt "controls" - the non-button widgets keyteki attaches to a prompt
# (ActivePlayerPrompt.jsx:249-296). Only two need real UI here: `targeting`,
# which is display-only, and the card-name/trait-name lookups, which need a
# text field. `house-select` and `options-select` arrive as ordinary buttons
# as well, so the button path above already covers them.
const CONTROL_TARGETING_H := 34.0
const CONTROL_LOOKUP_H := 62.0

# A resolving action card reads bigger than anything else on the table - it
# is the one moment everyone's attention should be on a single card - so it
# is sized above even the hand cards, not just above the board ones. 280 is
# roughly what the card looked like it should be BEFORE this fix - the glow
# behind it (see _build_resolving_action) was only ever meant to be a subtle
# ~15% halo, but at the old 210 width that halo margin worked out to ~37px
# per side, prominent enough that it read as "the actual target size," with
# the real card sitting small inside it.
const ACTION_RESOLVE_W := 280.0

## Draw layer for the floating overlays (zoom, log, piles, menus, the resolving
## action card). Well above the board's own content so nothing on the table can
## cover them - a hovered hand card sits at z_index 1.
const OVERLAY_Z := 100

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

## The floating card-zoom node. Held outside the normal render tree so
## _clear() leaves it alone: hover fires far more often than gamestates
## arrive, and rebuilding the board on every mouse move would be absurd.
var _zoom_layer: Node2D = null

## The log overlay's node, and whether it is currently up. Also outside the
## render cycle, so toggling it does not require a new gamestate - but it is
## rebuilt from the last state so its contents stay current.
var _log_layer: Node2D = null
var _last_state: Dictionary = {}

## The player's preferred order for their own hand, as a list of card uuids.
##
## Purely a VIEW preference. The server owns the real hand array and will keep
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

## Pile popup and card-menu overlays. Same reasoning as the two above: driven
## by clicks rather than gamestates, so they must survive a re-render.
var _pile_layer: Node2D = null
var _menu_layer: Node2D = null
var _action_layer: Node2D = null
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
		# The zoom and log layers deliberately outlive a re-render: both are
		# driven by the pointer/keyboard rather than by gamestates, and both
		# are rebuilt explicitly where that matters.
		if child == _zoom_layer or child == _log_layer \
				or child == _pile_layer or child == _menu_layer \
				or child == _action_layer or child == _drop_layer:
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
		hide_resolving_action()
		if _zoom_layer != null:
			var on_card: bool = _card_under_mouse() != null
			var is_right: bool = event.button_index == MOUSE_BUTTON_RIGHT
			if not (is_right and on_card):
				hide_zoom()
		return
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	if event.keycode == KEY_L:
		toggle_log()
	elif event.keycode == KEY_ESCAPE:
		# One key dismisses whatever is open, which is what every user will
		# try first.
		hide_card_menu()
		hide_pile()
		hide_zoom()


# _ready() is a Godot lifecycle callback: it fires once, automatically, after
# this node and all its children have entered the scene tree. It is the normal
# place to build things. Crucially it does NOT run while you are just looking
# at the scene in the editor - which is why the editor viewport shows an empty
# Node2D and everything only appears when you actually run the scene (F6).
func _ready() -> void:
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
	var opp_pile_left := _build_band(_opp, %OppBand.position.y)
	var me_pile_left := _build_band(_me, %MyBand.position.y)

	_build_play_rows(_opp, %OppCreature.position, %OppArtifact.position, false)
	_build_play_rows(_me, %MyCreature.position, %MyArtifact.position, true)
	# Both return where that hand actually ends, so deck info (below) knows
	# its real left-hand boundary for each player.
	var opp_hand_right := _build_hand_row(_opp, %OppHand.position, false)
	var me_hand_right := _build_hand_row(_me, %MyHand.position, true)

	# Drawn AFTER the hands, deliberately: a hand card's vertical reach
	# overlaps its own band by design (ROW_*_HAND only guarantees clearing
	# the screen edge, not the band behind it - see ROW_MY_HAND's comment).
	# Built into _build_band, deck info would sometimes render then get
	# painted over by a hand card on top of it. As a separate, later pass it
	# always wins that overlap instead.
	_build_deck_info(_opp, %OppBand.position.y + BAND_NAME_Y_OFFSET,
			%OppBand.position.y + BAND_ICON_Y_OFFSET, not hide_decks,
			opp_hand_right, opp_pile_left)
	_build_deck_info(_me, %MyBand.position.y + BAND_NAME_Y_OFFSET,
			%MyBand.position.y + BAND_ICON_Y_OFFSET, not hide_decks,
			me_hand_right, me_pile_left)

	if not demo_resolving_action_id.is_empty():
		_build_resolving_action(demo_resolving_action_id)
	_detect_played_action(state)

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
		_build_log_overlay()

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
	_rect(Vector2(0, %Divider.position.y - 1), Vector2(VIEW.x, 2), Color(0.25, 0.22, 0.18, 0.35))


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

		# An invisible button over the whole slot makes the pile openable.
		# Only piles whose contents this player is actually allowed to see get
		# one: the wire format already enforces that (the opponent's deck is
		# absent entirely, their archives arrive as facedown entries), so the
		# test is simply "did the server send us real cards for this pile?".
		var pile_name := str(slot.get("pile", ""))
		var contents: Array = piles.get(pile_name, []) if piles.get(pile_name) is Array else []
		if not contents.is_empty() and _pile_is_viewable(pile_name, contents):
			var hit := Button.new()
			hit.flat = true
			hit.position = Vector2(cx - CARD_W_PILE / 2.0 - 3, mid - pile_h / 2.0 - 3)
			hit.size = Vector2(CARD_W_PILE + 6, pile_h + 6)
			hit.tooltip_text = "View %s" % slot["label"]
			var title: String = "%s - %s" % [str(player.get("name", "")), slot["label"]]
			hit.pressed.connect(func() -> void: show_pile(title, contents))
			add_child(hit)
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
func _build_hand_row(player: Dictionary, at: Vector2, face_up: bool) -> float:
	var cards: Array = (player.get("cardPiles", {}) as Dictionary).get("hand", [])
	if cards.is_empty():
		return at.x
	var house_chosen: bool = player.get("activeHouse") != null
	# Only YOUR hand reorders - the opponent's is theirs, and face-down anyway.
	if face_up:
		cards = _sorted_hand(cards)
		_hand_slots.clear()
	var w: float = CARD_W_HAND if face_up else CARD_W_OPP_HAND
	var count: int = cards.size()
	# Total arc grows with the card count but is capped, so a big hand gets
	# denser rather than wider. `minf` is the float version of min.
	var spread: float = minf(FAN_DEG_PER_CARD * count, FAN_DEG_MAX)
	var centre_x: float = at.x
	# `dir` flips the whole construction for the opponent: +1 puts the pivot
	# below the hand (arc bows up), -1 puts it above (arc bows down).
	var dir: float = 1.0 if face_up else -1.0
	# THE KEY IDEA: imagine a huge wheel whose rim passes through the hand.
	# Its centre is FAN_RADIUS away, far off-screen. Each card sits on the rim
	# and is rotated to match, which is exactly how a real fanned hand behaves.
	var pivot := Vector2(centre_x, at.y + FAN_RADIUS * dir)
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
		# Standard polar-to-cartesian: step out from the pivot by FAN_RADIUS at
		# this angle. sin drives horizontal spread, cos vertical; `-cos * dir`
		# points back toward the screen from wherever the pivot sits.
		var pos := pivot + Vector2(sin(angle), -cos(angle) * dir) * FAN_RADIUS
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
	# never grown past CARD_W_BOARD, so an ordinary board stays rock-steady at
	# the normal size and only a genuinely crowded row compresses. Without the
	# upper clamp, cards would swell and shrink between turns as creatures come
	# and go, which reads as the board twitching.
	#
	# A sideways (exhausted) card eats its own HEIGHT in horizontal space, so
	# it costs CARD_RATIO times as much room as an upright one. Counting the
	# row in those units is what lets one division solve for the width.
	var available: float = %PlayRight.position.x - %PlayLeft.position.x
	var span_units: float = 0.0
	for card_data: Dictionary in cards:
		span_units += CARD_RATIO if card_data.get("exhausted", false) else 1.0
	var fit_w: float = (available - float(cards.size() - 1) * CARD_GAP) / span_units
	var card_w: float = clampf(fit_w, CARD_W_BOARD_MIN, CARD_W_BOARD)

	var widths: Array[float] = []
	for card_data: Dictionary in cards:
		widths.append(card_w * CARD_RATIO if card_data.get("exhausted", false) else card_w)
	var cards_width: float = 0.0
	for w: float in widths:
		cards_width += w

	# Fallback for the genuinely extreme case: if even CARD_W_BOARD_MIN cannot
	# fit the row, stop shrinking (they would become unreadable) and fall back
	# to the old behaviour of closing the gap until the cards overlap, exactly
	# as a real player fans a crowded row. Solving for the gap that makes the
	# row fit yields a negative number, which IS the overlap.
	var gap: float = CARD_GAP
	if cards.size() > 1 and cards_width + (cards.size() - 1) * CARD_GAP > available:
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
			nudge = TAUNT_NUDGE * (card_w / CARD_W_BOARD)
			if at.y >= %Divider.position.y:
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
func _card_with_upgrades(card_data: Dictionary, pos: Vector2, width: float = CARD_W_BOARD,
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
	var peek: float = UPGRADE_PEEK * (width / CARD_W_BOARD)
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
	var center: Vector2 = %ActionResolve.position
	_card(card_id, center, ACTION_RESOLVE_W)


## Shows one card large, floating over the top-right of the table, while the
## pointer is on it. Kept OUTSIDE the normal render cycle: it is driven by
## hover, which fires far more often than gamestates arrive, so rebuilding
## the whole board for it would be absurd. It lives in its own node that
## render()'s _clear() does not touch.
## Right-clicking a card opens the zoom; right-clicking the SAME card again
## closes it, and right-clicking a different one swaps to it.
func toggle_zoom(card_id: String) -> void:
	if card_id.is_empty():
		return
	if _zoom_layer != null and _zoom_card_id == card_id:
		hide_zoom()
		return
	show_zoom(card_id)


## Which card the zoom is currently showing, so toggle_zoom can tell "close
## this" from "swap to that". Empty whenever nothing is zoomed.
var _zoom_card_id: String = ""

func show_zoom(card_id: String) -> void:
	hide_zoom()
	if card_id.is_empty():
		return
	_zoom_card_id = card_id
	_zoom_layer = Node2D.new()
	# Above everything the board draws, including a hovered hand card
	# (z_index 1). Overlays must never be sat on top of by a card.
	_zoom_layer.z_index = OVERLAY_Z
	add_child(_zoom_layer)

	var card := CardScene.instantiate()
	# MUST be set before the node enters the tree - card.gd checks it in
	# _ready(). Without it the zoom card builds its own hit area, sits under
	# the pointer, and flickers between showing and hiding forever.
	card.interactive = false
	card.set_card(card_id)
	card.set_display_width(ZOOM_W)
	# Positioned by its CENTRE, like every other card here.
	card.position = %ZoomPanel.position + Vector2(ZOOM_W, ZOOM_W * CARD_RATIO) / 2.0
	_zoom_layer.add_child(card)


func hide_zoom() -> void:
	_zoom_card_id = ""
	if _zoom_layer != null:
		_zoom_layer.queue_free()
		_zoom_layer = null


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
		body_h += text_buttons.size() * (PROMPT_BTN_H + PROMPT_BTN_GAP)
	if not icon_buttons.is_empty():
		# As many ROWS as the icons need. A house prompt is usually three
		# sigils and fits on one line, but nothing guarantees that - some
		# prompts offer every house - and a single row simply ran off both
		# sides of the panel once it outgrew the width.
		body_h += _icon_rows(icon_buttons.size()) * (ICON_BTN_SIZE + PROMPT_BTN_GAP)
	# Controls (targeting readouts, lookups, pickers) sit above the buttons.
	var controls: Array = player.get("controls", []) if player.get("controls") is Array else []
	var control_h: float = _measure_controls(controls)
	body_h += control_h

	var size := Vector2(RIGHT_COL_W, PROMPT_HEADER_H + body_h + PROMPT_PAD)
	var pos := Vector2(%PromptAnchor.position.x, %PromptAnchor.position.y - size.y)

	# --- chrome -----------------------------------------------------------
	# Drop shadow first (offset, translucent black), then the panel over it.
	_rect(pos + Vector2(3, 4), size, Color(0, 0, 0, 0.30))
	_rect(pos, size, C_PANEL)
	_rect(pos, Vector2(size.x, PROMPT_HEADER_H), Color(1, 1, 1, 0.05))
	_rect(pos + Vector2(0, PROMPT_HEADER_H), Vector2(size.x, 1), C_BAND_EDGE)

	if prompt_title != null:
		var t := _label(str(prompt_title).to_upper(), 14, C_ACTIVE, pos + Vector2(0, 7))
		# Give the label the panel's full width so centring works against it.
		t.size = Vector2(size.x, 20)
		t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER

	# --- body, top-down now that the panel is the right size --------------
	var y: float = pos.y + PROMPT_HEADER_H + 8.0
	if menu_title != null:
		var text_h := _prompt_text_height(str(menu_title))
		var m := _label(str(menu_title), PROMPT_TEXT_SIZE, C_DIM, Vector2(pos.x + PROMPT_PAD, y))
		m.size = Vector2(size.x - 2.0 * PROMPT_PAD, text_h)
		# Prompts can be long sentences, so wrap instead of overflowing.
		m.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		y += text_h

	if control_h > 0.0:
		y = _build_controls(controls, pos, size, y)

	for button: Dictionary in text_buttons:
		var btn := _prompt_button(str(button.get("text", "")),
				Vector2(pos.x + PROMPT_PAD, y),
				Vector2(size.x - 2.0 * PROMPT_PAD, PROMPT_BTN_H))
		# `button` is captured by the lambda, so each button's own dict
		# (its own command/arg/uuid) is what gets emitted, not whichever
		# one the loop lands on last.
		btn.pressed.connect(func() -> void: button_pressed.emit(button))
		y += PROMPT_BTN_H + PROMPT_BTN_GAP

	if not icon_buttons.is_empty():
		var per_row: int = _icons_per_row()
		var placed := 0
		# Each row is centred on its own contents, so a final short row sits
		# under the middle of the one above rather than hugging the left edge.
		var row_count: int = mini(per_row, icon_buttons.size())
		var row_w: float = row_count * ICON_BTN_SIZE + (row_count - 1) * ICON_BTN_GAP
		var ix: float = pos.x + (size.x - row_w) / 2.0
		for button: Dictionary in icon_buttons:
			if placed > 0 and placed % per_row == 0:
				# Start the next row, re-centred for however many icons are
				# left to place on it.
				y += ICON_BTN_SIZE + PROMPT_BTN_GAP
				row_count = mini(per_row, icon_buttons.size() - placed)
				row_w = row_count * ICON_BTN_SIZE + (row_count - 1) * ICON_BTN_GAP
				ix = pos.x + (size.x - row_w) / 2.0
			placed += 1
			var tex := _icon("house/%s" % button.get("icon"))
			if tex == null:
				# Rare (missing art for a house), so fall back to plain text
				# rather than leaving a dead click target.
				var fb := _prompt_button(str(button.get("text", "")), Vector2(ix, y), Vector2(ICON_BTN_SIZE, ICON_BTN_SIZE))
				fb.pressed.connect(func() -> void: button_pressed.emit(button))
				ix += ICON_BTN_SIZE + ICON_BTN_GAP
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
			tb.size = Vector2(ICON_BTN_SIZE, ICON_BTN_SIZE)
			tb.pressed.connect(func() -> void: button_pressed.emit(button))
			add_child(tb)
			ix += ICON_BTN_SIZE + ICON_BTN_GAP


## How much vertical room the prompt's controls need, worked out before
## anything is drawn so the panel can be sized to hold them.
func _measure_controls(controls: Array) -> float:
	var h: float = 0.0
	for control: Dictionary in controls:
		match str(control.get("type", "")):
			"targeting":
				h += CONTROL_TARGETING_H
			"card-name", "trait-name":
				h += CONTROL_LOOKUP_H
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
			var l := _label(text, 12, C_ACTIVE, Vector2(pos.x + PROMPT_PAD, y))
			l.size = Vector2(size.x - 2.0 * PROMPT_PAD, CONTROL_TARGETING_H)
			l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			y += CONTROL_TARGETING_H
		elif kind == "card-name" or kind == "trait-name":
			# keyteki uses a typeahead over the whole card pool; a plain text
			# field sends the same thing, and the server validates the name
			# either way, so this is a smaller honest version rather than a
			# worse one.
			var hint := "card name" if kind == "card-name" else "trait"
			var edit := LineEdit.new()
			edit.placeholder_text = hint
			edit.position = Vector2(pos.x + PROMPT_PAD, y)
			edit.size = Vector2(size.x - 2.0 * PROMPT_PAD, 26.0)
			edit.add_theme_font_size_override("font_size", 12)
			add_child(edit)
			var submit := _prompt_button("OK",
					Vector2(pos.x + PROMPT_PAD, y + 30.0),
					Vector2(size.x - 2.0 * PROMPT_PAD, PROMPT_BTN_H))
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
			y += CONTROL_LOOKUP_H
	return y


## True when the server actually sent us the cards in this pile, rather than
## just a count.
##
## The wire format does the permission work for us: an opponent's `deck` key
## is absent entirely, and cards you may not see arrive as `{facedown: true}`
## with no `id`. So rather than reimplementing visibility rules, this just
## asks whether there is anything real to show - which also means it stays
## correct if keyteki's rules change.
func _pile_is_viewable(pile_name: String, contents: Array) -> bool:
	if pile_name.is_empty():
		return false
	for card: Variant in contents:
		if card is Dictionary and (card as Dictionary).get("id") != null:
			return true
	return false


## A pile's contents, tiled in a panel over the middle of the table.
## Dismissed by clicking its close button or pressing Escape.
func show_pile(title: String, cards: Array) -> void:
	hide_pile()
	_pile_layer = Node2D.new()
	# Above everything the board draws, including a hovered hand card
	# (z_index 1). Overlays must never be sat on top of by a card.
	_pile_layer.z_index = OVERLAY_Z
	add_child(_pile_layer)

	# Six across at most, but never wider than the pile actually is - a
	# one-card discard should not open a six-column panel.
	var cols: int = clampi(cards.size(), 1, 6)
	var cw: float = 92.0
	var ch: float = cw * CARD_RATIO
	var gap: float = 10.0
	var rows: int = ceili(float(cards.size()) / float(cols))
	var size := Vector2(
		float(cols) * cw + float(cols + 1) * gap,
		34.0 + float(rows) * (ch + gap) + gap
	)
	# Clamped so a big discard pile cannot grow off the screen; the grid is
	# capped to what fits rather than scrolling, which would need a Container.
	size.y = minf(size.y, VIEW.y - 2.0 * BAND_H - 40.0)
	var pos: Vector2 = %PilePopup.position - size / 2.0

	_pile_layer.add_child(_panel_rect(pos + Vector2(5, 6), size, Color(0, 0, 0, 0.45)))
	_pile_layer.add_child(_panel_rect(pos, size, Color(C_PANEL.r, C_PANEL.g, C_PANEL.b, 0.98)))
	_pile_layer.add_child(_panel_rect(pos, Vector2(size.x, 28.0), Color(1, 1, 1, 0.06)))
	_pile_layer.add_child(_panel_rect(pos + Vector2(0, 28.0), Vector2(size.x, 1), C_BAND_EDGE))

	var heading := _label("%s (%d)" % [title, cards.size()], 13, C_ACTIVE, pos + Vector2(12, 7))
	heading.size = Vector2(size.x - 24.0, 18)
	_reparent(heading, _pile_layer)

	var close := _prompt_button("Close", pos + Vector2(size.x - 84.0, 3.0), Vector2(72.0, 22.0))
	close.pressed.connect(hide_pile)
	_reparent(close, _pile_layer)

	for i in cards.size():
		@warning_ignore("integer_division")
		var row: int = i / cols
		var col: int = i % cols
		var cy: float = pos.y + 34.0 + float(row) * (ch + gap) + ch / 2.0
		# Stop before spilling out of the clamped panel.
		if cy + ch / 2.0 > pos.y + size.y:
			break
		var card_data: Dictionary = cards[i]
		var node := _card(card_data.get("id"),
				Vector2(pos.x + gap + float(col) * (cw + gap) + cw / 2.0, cy), cw)
		_reparent(node, _pile_layer)
		# Cards in a pile are clickable: several prompts ask you to choose a
		# card out of a discard or archive, and the click protocol is the same
		# uuid message as anywhere else.
		var uuid := str(card_data.get("uuid", ""))
		if not uuid.is_empty():
			node.card_uuid = uuid
			node.clicked.connect(func(u: String) -> void:
				card_clicked.emit(u)
				hide_pile()
			)


func hide_pile() -> void:
	if _pile_layer != null:
		_pile_layer.queue_free()
		_pile_layer = null


## The ability menu keyteki shows for a card in play (Card.js's getMenu, sent
## as the card's `menu` array). Choosing an entry sends `menuItemClick` with
## the card's uuid and the raw item - see LiveGame.gd's forwarder.
func show_card_menu(card_data: Dictionary, at: Vector2) -> void:
	hide_card_menu()
	var items: Array = card_data.get("menu", []) if card_data.get("menu") is Array else []
	if items.is_empty():
		return
	_menu_layer = Node2D.new()
	# Above everything the board draws, including a hovered hand card
	# (z_index 1). Overlays must never be sat on top of by a card.
	_menu_layer.z_index = OVERLAY_Z
	add_child(_menu_layer)

	var w: float = 200.0            # matches TCO's .menu width
	var item_h: float = 24.0
	var size := Vector2(w, 6.0 + float(items.size()) * item_h + 6.0)
	# Keep the whole menu on screen even when the card is near an edge.
	var pos := Vector2(
		clampf(at.x, 4.0, VIEW.x - w - 4.0),
		clampf(at.y, 4.0, VIEW.y - size.y - 4.0)
	)
	_menu_layer.add_child(_panel_rect(pos + Vector2(3, 4), size, Color(0, 0, 0, 0.45)))
	_menu_layer.add_child(_panel_rect(pos, size, Color(C_PANEL.r, C_PANEL.g, C_PANEL.b, 0.98)))

	var uuid := str(card_data.get("uuid", ""))
	for i in items.size():
		var item: Dictionary = items[i]
		var btn := _prompt_button(str(item.get("text", "")),
				pos + Vector2(4.0, 6.0 + float(i) * item_h), Vector2(w - 8.0, item_h - 2.0))
		btn.pressed.connect(func() -> void:
			menu_item_chosen.emit(uuid, item)
			hide_card_menu()
		)
		_reparent(btn, _menu_layer)


func hide_card_menu() -> void:
	if _menu_layer != null:
		_menu_layer.queue_free()
		_menu_layer = null


## Moves an already-added node into one of the overlay layers, so _clear()
## (which only frees the board's own children) leaves it alone. The small
## factories all add_child() to the board, which keeps them simple - this is
## the one-line correction for the overlay cases.
func _reparent(node: Node, layer: Node2D) -> void:
	remove_child(node)
	layer.add_child(node)


## The top of the right column: the pieces of state that belong to a player
## but are not cards in play - the token creature card, the prophecy cards,
## and the tide card. TCO gives these their own pane (ReferenceCardPane.jsx);
## this client previously had nowhere to put them, so `tokenCard` and
## `prophecyCards` only ever showed up as extra pile slots.
func _build_reference_pane(player: Dictionary) -> void:
	var y: float = %ReferencePane.position.y
	var x: float = %ReferencePane.position.x

	var token_card: Variant = player.get("tokenCard")
	if token_card is Dictionary:
		var label := _label("TOKEN", 10, C_DIM, Vector2(x, y))
		label.size = Vector2(RIGHT_COL_W, 12)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		y += 14.0
		_card(str((token_card as Dictionary).get("id", "")),
				Vector2(x + RIGHT_COL_W / 2.0, y + REF_CARD_W * CARD_RATIO / 2.0), REF_CARD_W)
		y += REF_CARD_W * CARD_RATIO + 12.0

	var prophecies: Array = player.get("prophecyCards", []) if player.get("prophecyCards") is Array else []
	if not prophecies.is_empty():
		var label := _label("PROPHECIES", 10, C_DIM, Vector2(x, y))
		label.size = Vector2(RIGHT_COL_W, 12)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		y += 14.0
		# Two columns, as TCO lays them out (.prophecy-grid).
		var pw: float = (RIGHT_COL_W - 18.0) / 2.0
		var ph: float = pw * CARD_RATIO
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


## The message log, as a TOGGLEABLE OVERLAY over the play area rather than a
## permanent column.
##
## This is the resolution of a question left open since Step 11: at 1600x900
## there is no genuinely free space for a log, and the previous attempt (a
## translucent panel pinned to the left edge) was explicitly a patch - long
## artifact rows passed behind it. TCO answers this by giving the log a
## permanent column of its own, but that costs ~300px of play area, which is
## a bad trade here where the whole point is that ANIMATION carries the story
## and the log is a fallback for genuinely ambiguous moments.
##
## So: full play width when it is off, a proper readable panel when it is on.
func toggle_log() -> void:
	# show_log is the SINGLE source of truth for whether the log is open, not
	# just a starting value. It used to seed only the first frame, so once
	# anything set it true - LiveGame does - every subsequent render rebuilt
	# the overlay and closing it with L lasted exactly until the next gamestate.
	show_log = not show_log
	if _log_layer != null:
		_log_layer.queue_free()
		_log_layer = null
	if show_log:
		_build_log_overlay()


func _build_log_overlay() -> void:
	if _log_layer != null:
		_log_layer.queue_free()
	_log_layer = Node2D.new()
	# Above everything the board draws, including a hovered hand card
	# (z_index 1). Overlays must never be sat on top of by a card.
	_log_layer.z_index = OVERLAY_Z
	add_child(_log_layer)

	var messages: Array = _last_state.get("messages", []) if _last_state.get("messages") is Array else []
	var size := Vector2(430.0, 430.0)
	var pos := Vector2(%LogPanel.position.x, %LogPanel.position.y - size.y / 2.0)

	_log_layer.add_child(_panel_rect(pos + Vector2(4, 5), size, Color(0, 0, 0, 0.35)))
	_log_layer.add_child(_panel_rect(pos, size, Color(C_PANEL.r, C_PANEL.g, C_PANEL.b, 0.95)))
	_log_layer.add_child(_panel_rect(pos, Vector2(size.x, 26.0), Color(1, 1, 1, 0.05)))
	_log_layer.add_child(_panel_rect(pos + Vector2(0, 26.0), Vector2(size.x, 1), C_BAND_EDGE))

	var title := _label("GAME LOG   (L to hide)", 12, C_ACTIVE, pos + Vector2(0, 6))
	title.size = Vector2(size.x, 16)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_reparent(title, _log_layer)

	# A VBoxContainer rather than a manual y cursor, because log lines have
	# genuinely variable height: a long message wraps to two or three lines,
	# and stepping by a fixed amount made those overlap the line below. The
	# container measures each child and stacks them, which is exactly the job.
	# A real ScrollContainer, so a long game can be read back rather than just
	# clipped. clip_contents alone kept the panel tidy but threw the overflow
	# away - and a KeyForge turn can easily produce more lines than fit.
	var scroll := ScrollContainer.new()
	scroll.position = pos + Vector2(10.0, 32.0)
	scroll.size = Vector2(size.x - 20.0, size.y - 42.0)
	# The wheel and the scrollbar need to reach it, so this one Control must
	# NOT ignore the mouse - unlike the panel chrome behind it.
	scroll.mouse_filter = Control.MOUSE_FILTER_STOP
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_log_layer.add_child(scroll)

	var list := VBoxContainer.new()
	# Fill the scroll viewport's width so wrapped lines measure correctly;
	# height is driven by the content, which is what makes it scrollable.
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.custom_minimum_size = Vector2(size.x - 20.0, 0)
	list.add_theme_constant_override("separation", 3)
	list.mouse_filter = Control.MOUSE_FILTER_IGNORE
	scroll.add_child(list)

	# Newest at the bottom, as a chat log reads. The tail is capped generously
	# and then clipped, rather than computed - the exact number that fits
	# depends on how many of them wrapped.
	# The whole log now, not a 24-line tail: scrolling means there is somewhere
	# for the history to live.
	for entry: Dictionary in messages:
		var line := _rich_message(entry.get("message", []))
		remove_child(line)
		line.custom_minimum_size = Vector2(size.x - 34.0, 0)
		list.add_child(line)

	# Jump to the newest message. Deferred by two frames because the scroll
	# range does not exist until the container has laid its children out -
	# setting it immediately scrolls to the bottom of an empty box.
	await get_tree().process_frame
	await get_tree().process_frame
	if is_instance_valid(scroll):
		scroll.scroll_vertical = int(scroll.get_v_scroll_bar().max_value)


func _panel_rect(pos: Vector2, size: Vector2, colour: Color) -> ColorRect:
	var r := ColorRect.new()
	r.position = pos
	r.size = size
	r.color = colour
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return r


## Builds one log line as a RichTextLabel so fragments can be coloured by
## their own `argType`.
##
## keyteki tags every fragment it sends - `card`, `player`, `nonAvatarPlayer`,
## `link` - and the old log threw all of that away by flattening the whole
## message into one dim string. Colouring by tag is the difference between a
## wall of grey text and a line you can actually skim for "who did what to
## which card".
func _rich_message(parts: Variant) -> RichTextLabel:
	var rt := RichTextLabel.new()
	rt.bbcode_enabled = true
	rt.fit_content = true
	rt.scroll_active = false
	rt.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rt.add_theme_font_size_override("normal_font_size", 12)
	rt.text = _bbcode_message(parts)
	add_child(rt)
	return rt


func _bbcode_message(parts: Variant) -> String:
	if parts is String:
		return parts
	if parts is Dictionary:
		return _bbcode_fragment(parts as Dictionary)
	if not (parts is Array):
		return str(parts)
	var out := ""
	for part: Variant in parts:
		if part is Dictionary:
			out += _bbcode_fragment(part as Dictionary)
		else:
			out += str(part)
	return out


func _bbcode_fragment(d: Dictionary) -> String:
	# Nested {message: [...]} must be recursed into BEFORE the name/label
	# fallbacks, since a wrapper carries no name of its own.
	if d.has("message"):
		return _bbcode_message(d["message"])
	var text := ""
	if d.has("name"):
		text = str(d["name"])
	elif d.has("label"):
		text = str(d["label"])
	else:
		return ""
	match str(d.get("argType", "")):
		"card":
			return "[color=#f0c44d]%s[/color]" % text     # brand gold, as TCO
		"player", "nonAvatarPlayer":
			return "[color=#7fc7ff]%s[/color]" % text
		"link":
			return "[color=#3ec87d]%s[/color]" % text
		_:
			return text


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
		card.set_meta("in_hand", false)
		card.reset_hit_area()
		_claimed[uuid] = true
		return card

	card.position = pos
	if not uuid.is_empty():
		card.card_uuid = uuid
		card.clicked.connect(func(u: String) -> void: card_clicked.emit(u))
		card.right_clicked.connect(func(u: String) -> void:
			card_right_clicked.emit(u)
			# Opening the menu is the board's own business - the signal above
			# is for anything else that wants to know. A card with no `menu`
			# (the normal case outside manual mode) opens nothing.
			if _cards_by_uuid.has(u):
				show_card_menu(_cards_by_uuid[u], get_global_mouse_position())
			# Right-click is ALSO the zoom gesture, so the two share one
			# button: a card carrying a menu (manual mode only) opens that,
			# and every other card - which is all of them in normal play -
			# zooms instead. Checked by whether a menu actually opened rather
			# than by re-testing the data, so there is one rule, not two.
			if _menu_layer == null:
				toggle_zoom(card.card_id)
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
	card.set_meta("in_hand", false)
	card.reset_hit_area()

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
	# ColorRect is a Control, and Control defaults to MOUSE_FILTER_STOP - so
	# without this line every decorative rectangle here SWALLOWS THE MOUSE.
	# Godot processes GUI input before physics picking and skips picking
	# entirely once a Control has handled the event, so a band or vignette
	# sitting over a card silently kills that card's Area2D clicks and hover.
	# Nothing drawn by this helper is ever meant to be clicked (the pile slots
	# have their own real Buttons), so IGNORE is right for all of them.
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(rect)
	return rect


## A real clickable Button, styled with StyleBoxFlat overrides to look exactly
## like the plain rect-plus-label the prompt panel drew before clicking
## worked - a dark box with a lit top edge, centred text. The caller connects
## `pressed` itself (see _build_prompt) since which button dict to emit is a
## per-call decision, not something this generic helper should know.
func _prompt_button(text: String, pos: Vector2, size: Vector2) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.position = pos
	btn.size = size
	btn.add_theme_font_size_override("font_size", 13)
	btn.add_theme_color_override("font_color", C_TEXT)
	btn.add_theme_color_override("font_hover_color", C_ACTIVE)
	btn.add_theme_color_override("font_pressed_color", C_ACTIVE)

	var normal := StyleBoxFlat.new()
	normal.bg_color = Color(0.20, 0.22, 0.27)
	normal.border_width_top = 1
	normal.border_color = C_BAND_EDGE
	btn.add_theme_stylebox_override("normal", normal)

	# Same box, just lighter - the only feedback a static rect never gave.
	var hover := normal.duplicate()
	hover.bg_color = Color(0.27, 0.29, 0.35)
	btn.add_theme_stylebox_override("hover", hover)

	var pressed := normal.duplicate()
	pressed.bg_color = Color(0.15, 0.16, 0.20)
	btn.add_theme_stylebox_override("pressed", pressed)
	btn.add_theme_stylebox_override("focus", StyleBoxEmpty.new())

	add_child(btn)
	return btn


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


# ---- the resolving action card ----------------------------------------------
# A card mid-resolution is in location 'being played' (Card.js:456), which is
# in NONE of the five piles a gamestate sends - so it cannot be read out of the
# state directly. It has to be spotted as an EVENT: an action card that was in
# somebody's hand last render and is in their discard now was just played.
#
# This is the same technique as the damage flash, and the same principle the
# whole animation layer rests on: a state says what is true, a comparison
# between two states says what happened.

## How many log messages have been accounted for. Negative until the first
## state arrives, which is how "adopt the history" is distinguished from
## "nothing new has happened".
var _seen_messages: int = -1

## How long the played card stays up. Long enough to read the text on it.
@export var action_display_seconds: float = 4.0

## Bumped every time the display changes. A pending timeout only acts if its
## generation is still current.
var _action_gen: int = 0


func _detect_played_action(state: Dictionary) -> void:
	var messages: Array = state.get("messages", []) if state.get("messages") is Array else []

	# First state seen: adopt the history without replaying it, or joining a
	# game in progress would flash every action played so far.
	if _seen_messages < 0:
		_seen_messages = messages.size()
		return
	# The log only ever grows; if it shrank, this is a different game.
	if messages.size() < _seen_messages:
		_seen_messages = messages.size()
		return
	if messages.size() == _seen_messages:
		return

	var played_id := ""
	for i in range(_seen_messages, messages.size()):
		var parts: Variant = (messages[i] as Dictionary).get("message")
		if not (parts is Array):
			continue
		# keyteki writes "{0} plays {1}" (BasePlayAction.js:19), so the verb
		# arrives as a plain-text fragment between two argument fragments.
		# Reading it is how we tell a card being PLAYED from one being
		# discarded, returned or purged - which all move a card into the same
		# pile and are indistinguishable from the piles alone.
		var says_plays := false
		for part: Variant in parts:
			if part is String and (part as String).contains("plays"):
				says_plays = true
				break
		if not says_plays:
			continue
		for part: Variant in parts:
			if not (part is Dictionary):
				continue
			var frag: Dictionary = part
			if str(frag.get("argType", "")) != "card":
				continue
			# Only actions get the centre-stage treatment. Creatures, artifacts
			# and upgrades are already visible where they landed.
			if str(frag.get("type", "")) != "action":
				continue
			played_id = str(frag.get("image", frag.get("id", "")))
	_seen_messages = messages.size()
	if not played_id.is_empty():
		show_resolving_action(played_id)


## Shows a played action card large and centred, then clears it. Lives outside
## the render cycle in its own layer, like the zoom, because it is driven by an
## event rather than by the state - a re-render must not wipe it mid-display.
func show_resolving_action(card_id: String) -> void:
	if card_id.is_empty():
		return
	hide_resolving_action()
	_action_layer = Node2D.new()
	# Above everything the board draws, including a hovered hand card
	# (z_index 1). Overlays must never be sat on top of by a card.
	_action_layer.z_index = OVERLAY_Z
	add_child(_action_layer)
	var card := CardScene.instantiate()
	# Not interactive: it is an announcement, not something to click, and a hit
	# area here would sit over the middle of the board swallowing clicks.
	card.interactive = false
	card.set_card(card_id)
	card.set_display_width(ACTION_RESOLVE_W)
	card.position = %ActionResolve.position
	_action_layer.add_child(card)

	# Generation counter rather than a timer handle. Several displays can be in
	# flight at once - each await outlives its own call - and without this an
	# OLD timer firing would tear down a newer card that had only just gone up,
	# which is the other half of why display times looked random.
	_action_gen += 1
	var gen := _action_gen
	await get_tree().create_timer(maxf(0.5, action_display_seconds)).timeout
	if gen == _action_gen:
		hide_resolving_action()


func hide_resolving_action() -> void:
	# Bump the generation so any timer still counting is spent - otherwise a
	# card dismissed early by a click would be "hidden" again later, freeing
	# whatever had replaced it in the meantime.
	_action_gen += 1
	if _action_layer != null:
		_action_layer.queue_free()
		_action_layer = null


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
	var available: float = RIGHT_COL_W - 2.0 * PROMPT_PAD
	# Solve n * SIZE + (n-1) * GAP <= available for n.
	var n := int(floor((available + ICON_BTN_GAP) / (ICON_BTN_SIZE + ICON_BTN_GAP)))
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
		return PROMPT_TEXT_H
	var wrapped := font.get_multiline_string_size(
			text,
			HORIZONTAL_ALIGNMENT_LEFT,
			RIGHT_COL_W - 2.0 * PROMPT_PAD,
			PROMPT_TEXT_SIZE)
	# A little breathing room under the last line, and never less than the old
	# fixed height - short prompts looked right at that size.
	return maxf(PROMPT_TEXT_H, wrapped.y + 10.0)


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
	var y: float = float(_my_line.get("y", %MyCreature.position.y)) if not _my_line.is_empty() \
			else %MyCreature.position.y
	if _my_line.is_empty() or float(_my_line.get("left", INF)) == INF:
		# Empty battleline: the card would be the whole line, so the slot is
		# the row's own anchor.
		return Vector2(%MyCreature.position.x, y)
	var w: float = float(_my_line.get("w", CARD_W_BOARD))
	if flank_for(x) == "Left":
		return Vector2(float(_my_line["left"]) - w - CARD_GAP, y)
	return Vector2(float(_my_line["right"]) + w + CARD_GAP, y)


## Draws a ghost slot where a dragged creature would land. Called every frame
## of a drag, so it moves the existing marker rather than rebuilding it.
func show_drop_preview(x: float) -> void:
	var at := _flank_slot(x)
	var w: float = float(_my_line.get("w", CARD_W_BOARD))
	var h: float = w * CARD_RATIO
	if _drop_layer == null:
		_drop_layer = Node2D.new()
		# Above the table so it is not hidden behind a creature, below the
		# overlays and below the dragged card itself.
		_drop_layer.z_index = 1
		add_child(_drop_layer)
		var fill := _panel_rect(Vector2.ZERO, Vector2(w, h), Color(1.0, 0.83, 0.35, 0.16))
		fill.name = "Fill"
		_drop_layer.add_child(fill)
		var edge := _panel_rect(Vector2.ZERO, Vector2(w, 3.0), C_ACTIVE)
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
