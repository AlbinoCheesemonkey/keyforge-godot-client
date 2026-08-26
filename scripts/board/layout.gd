# =============================================================================
# layout.gd - every number and colour the board's proportions depend on.
# =============================================================================
# Pulled out of board.gd so the table can be re-proportioned or re-themed by
# editing one file, and so the modules that draw the board (table, zones,
# prompt, overlays) can all agree on the same numbers without one of them
# owning them.
#
# WHERE things are is NOT here - see the block below. This file is only HOW BIG
# and WHAT COLOUR.
# Consumers pull this in with
#     const Layout := preload("res://scripts/board/layout.gd")
# rather than a `class_name`. Same to read, but it does not depend on Godot
# having rescanned the project to register a global class - which matters when
# the board is rendered from a script rather than from the editor.
extends RefCounted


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
# These were all picked against a pale marble surface. The table is dark now,
# so the bands and panels go DARKER rather than lighter: on a dark ground a
# lighter panel floats in front of the table, while a darker one reads as sunk
# into it, which is what a printed mat actually looks like.
const C_BAND := Color(0.045, 0.048, 0.060, 0.93)
const C_BAND_EDGE := Color(0.82, 0.72, 0.42, 0.55)
const C_TEXT := Color(0.94, 0.94, 0.92)
const C_DIM := Color(0.62, 0.64, 0.68)
const C_SLOT := Color(0, 0, 0, 0.42)
const C_SLOT_EDGE := Color(1, 1, 1, 0.08)
const C_AMBER := Color(0.98, 0.78, 0.28)
const C_ACTIVE := Color(0.99, 0.87, 0.48)
const C_PANEL := Color(0.055, 0.060, 0.075, 0.95)

# ---- the zone plates -------------------------------------------------------
# The marks printed on a playmat that say "cards go here". Without them the
# empty half of a table is just dark nothing, and a board with two creatures on
# it reads as broken rather than as early. They are DARKER than the surface
# with a faint light rim, so they sit in it like a recess rather than floating.
const C_PLATE := Color(0, 0, 0, 0.26)
const C_PLATE_RIM := Color(1, 1, 1, 0.045)
const PLATE_RADIUS := 10
## Breathing room around the cards a plate is sized to hold.
const PLATE_PAD := 9.0

# ---- the table surface -----------------------------------------------------
## How hard the corners darken, and how far out the clear middle reaches.
const VIGNETTE_STRENGTH := 0.72
const VIGNETTE_RADIUS := 0.92

## What the board art is multiplied by before anything is drawn on it.
##
## keyteki's backgrounds are HERO images - a hooded figure with a glowing
## crystal ball, dead centre - designed to sit behind a UI made mostly of
## opaque panels. Dropped in at full strength behind a board made mostly of
## empty space, that face lands in the middle of the table and competes with
## every card on it. Multiplied down to roughly a quarter it stops being a
## picture and becomes what a playmat actually is: texture, depth, and a hint
## of colour. Slightly cooler than neutral, so the warm card art separates.
const C_MAT_TINT := Color(0.26, 0.27, 0.33)
