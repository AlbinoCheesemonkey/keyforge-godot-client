# =============================================================================
# overlays.gd - everything that floats OVER the table.
# =============================================================================
# The card zoom, the game log, pile popups, a card's ability menu and the big
# resolving-action card. They have one thing in common that sets them apart
# from the rest of the board: they are driven by CLICKS AND KEYS, not by
# gamestates.
#
# That is why each lives in its own layer node rather than being drawn inline.
# board.gd's _clear() wipes and rebuilds the table on every state that arrives,
# and hovering a card fires far more often than a gamestate does - so an
# overlay drawn as part of the board would either be destroyed the moment
# anything happened, or force a full re-render every time the pointer moved.
#
# Every layer sits at Layout.OVERLAY_Z, far above the board's own content
# (a hovered hand card only reaches z_index 1), so nothing on the table can
# ever cover one.
extends RefCounted

const Layout := preload("res://scripts/board/layout.gd")
const Widgets := preload("res://scripts/ui/widgets.gd")
const CardScene := preload("res://scenes/Card.tscn")

## The board these draw over. Overlays add their layers as its children and
## reach back through it for cards, markers and signals.
var _board: Node2D


func _init(board: Node2D) -> void:
	_board = board


## True if this node is one of our layers, so board.gd's _clear() knows to
## leave it alone. Asking here beats board.gd keeping its own list of layer
## variables, which is what it did before and which went stale every time an
## overlay was added.
func owns(node: Node) -> bool:
	return node == _zoom_layer or node == _log_layer or node == _pile_layer \
			or node == _menu_layer or node == _action_layer


## Closes everything that is open. What Escape does, and what a new game wants.
func dismiss_all() -> void:
	hide_card_menu()
	hide_pile()
	hide_zoom()


## The zoom is dismissed by a click anywhere - but NOT by a right-click that
## landed on a card, which is the gesture that opens it. Physics picking runs
## after _unhandled_input, so without that exception a right-click would close
## the zoom here and re-open it a moment later from the card's own handler, and
## right-click-again-to-close could never work.
func dismiss_on_click(right_button: bool, on_card: bool) -> void:
	hide_resolving_action()
	if _zoom_layer != null and not (right_button and on_card):
		hide_zoom()


## The floating card-zoom node. Held outside the normal render tree so
## _clear() leaves it alone: hover fires far more often than gamestates
## arrive, and rebuilding the board on every mouse move would be absurd.
var _zoom_layer: Node2D = null


## The log overlay's node, and whether it is currently up. Also outside the
## render cycle, so toggling it does not require a new gamestate - but it is
## rebuilt from the last state so its contents stay current.
var _log_layer: Node2D = null


## Pile popup and card-menu overlays. Same reasoning as the two above: driven
## by clicks rather than gamestates, so they must survive a re-render.
var _pile_layer: Node2D = null


var _menu_layer: Node2D = null


var _action_layer: Node2D = null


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
	_zoom_layer.z_index = Layout.OVERLAY_Z
	_board.add_child(_zoom_layer)

	var card := CardScene.instantiate()
	# MUST be set before the node enters the tree - card.gd checks it in
	# _ready(). Without it the zoom card builds its own hit area, sits under
	# the pointer, and flickers between showing and hiding forever.
	card.interactive = false
	card.set_card(card_id)
	card.set_display_width(Layout.ZOOM_W)
	# Positioned by its CENTRE, like every other card here.
	card.position = _board.at("ZoomPanel") + Vector2(Layout.ZOOM_W, Layout.ZOOM_W * Layout.CARD_RATIO) / 2.0
	_zoom_layer.add_child(card)


func hide_zoom() -> void:
	_zoom_card_id = ""
	if _zoom_layer != null:
		_zoom_layer.queue_free()
		_zoom_layer = null


## True when the server actually sent us the cards in this pile, rather than
## just a count.
##
## The wire format does the permission work for us: an opponent's `deck` key
## is absent entirely, and cards you may not see arrive as `{facedown: true}`
## with no `id`. So rather than reimplementing visibility rules, this just
## asks whether there is anything real to show - which also means it stays
## correct if keyteki's rules change.
static func pile_is_viewable(pile_name: String, contents: Array) -> bool:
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
	_pile_layer.z_index = Layout.OVERLAY_Z
	_board.add_child(_pile_layer)

	# The grid widens and its tiles shrink as the pile grows, so that what has
	# to be shown actually fits in one panel. At a fixed 6-across-by-92px a
	# 36-card decklist ran to six rows, overflowed the height clamp below, and
	# was silently cut off at row four - you cannot read a decklist that is
	# missing a third of the deck. Never wider than the pile itself, though: a
	# one-card discard should not open a ten-column panel.
	var cols := 6
	var cw := 92.0
	if cards.size() > 30:
		cols = 10
		cw = 62.0
	elif cards.size() > 18:
		cols = 8
		cw = 74.0
	cols = clampi(cards.size(), 1, cols)
	var ch: float = cw * Layout.CARD_RATIO
	var gap: float = 10.0
	var rows: int = ceili(float(cards.size()) / float(cols))
	var size := Vector2(
		float(cols) * cw + float(cols + 1) * gap,
		34.0 + float(rows) * (ch + gap) + gap
	)
	# Clamped so a big discard pile cannot grow off the screen; the grid is
	# capped to what fits rather than scrolling, which would need a Container.
	size.y = minf(size.y, Layout.VIEW.y - 2.0 * Layout.BAND_H - 40.0)
	var pos: Vector2 = _board.at("PilePopup") - size / 2.0

	_pile_layer.add_child(Widgets.panel_rect(pos + Vector2(5, 6), size, Color(0, 0, 0, 0.45)))
	_pile_layer.add_child(Widgets.panel_rect(pos, size, Color(Layout.C_PANEL.r, Layout.C_PANEL.g, Layout.C_PANEL.b, 0.98)))
	_pile_layer.add_child(Widgets.panel_rect(pos, Vector2(size.x, 28.0), Color(1, 1, 1, 0.06)))
	_pile_layer.add_child(Widgets.panel_rect(pos + Vector2(0, 28.0), Vector2(size.x, 1), Layout.C_BAND_EDGE))

	var heading := Widgets.label(_board, "%s (%d)" % [title, cards.size()], 13, Layout.C_ACTIVE,
			pos + Vector2(12, 7), true)
	heading.size = Vector2(size.x - 24.0, 18)
	_reparent(heading, _pile_layer)

	var close := Widgets.prompt_button(_board, "Close", pos + Vector2(size.x - 84.0, 3.0), Vector2(72.0, 22.0))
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
		# Explicitly typed, not inferred: _board is a plain Node2D as far as the
		# parser is concerned, so anything it hands back is a Variant and := has
		# nothing to infer from. Same trap as reading a property off a %Marker.
		var node: Node2D = _board.card(card_data.get("id"),
				Vector2(pos.x + gap + float(col) * (cw + gap) + cw / 2.0, cy), cw)
		_reparent(node, _pile_layer)
		# Cards in a pile are clickable: several prompts ask you to choose a
		# card out of a discard or archive, and the click protocol is the same
		# uuid message as anywhere else.
		var uuid := str(card_data.get("uuid", ""))
		if not uuid.is_empty():
			node.card_uuid = uuid
			node.clicked.connect(func(u: String) -> void:
				_board.card_clicked.emit(u)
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
	_menu_layer.z_index = Layout.OVERLAY_Z
	_board.add_child(_menu_layer)

	var w: float = 200.0            # matches TCO's .menu width
	var item_h: float = 24.0
	var size := Vector2(w, 6.0 + float(items.size()) * item_h + 6.0)
	# Keep the whole menu on screen even when the card is near an edge.
	var pos := Vector2(
		clampf(at.x, 4.0, Layout.VIEW.x - w - 4.0),
		clampf(at.y, 4.0, Layout.VIEW.y - size.y - 4.0)
	)
	_menu_layer.add_child(Widgets.panel_rect(pos + Vector2(3, 4), size, Color(0, 0, 0, 0.45)))
	_menu_layer.add_child(Widgets.panel_rect(pos, size, Color(Layout.C_PANEL.r, Layout.C_PANEL.g, Layout.C_PANEL.b, 0.98)))

	var uuid := str(card_data.get("uuid", ""))
	for i in items.size():
		var item: Dictionary = items[i]
		var btn := Widgets.prompt_button(_board, str(item.get("text", "")),
				pos + Vector2(4.0, 6.0 + float(i) * item_h), Vector2(w - 8.0, item_h - 2.0))
		btn.pressed.connect(func() -> void:
			_board.menu_item_chosen.emit(uuid, item)
			hide_card_menu()
		)
		_reparent(btn, _menu_layer)


## Whether a card's ability menu is currently up. Right-click is shared between
## the menu and the zoom: a card carrying a menu (manual mode only) opens that,
## and every other card zooms. board.gd decides by asking whether a menu
## actually opened, so there is one rule rather than two.
func menu_is_open() -> bool:
	return _menu_layer != null


func hide_card_menu() -> void:
	if _menu_layer != null:
		_menu_layer.queue_free()
		_menu_layer = null


## Moves an already-added node into one of the overlay layers, so _clear()
## (which only frees the board's own children) leaves it alone. The small
## factories all _board.add_child() to the board, which keeps them simple - this is
## the one-line correction for the overlay cases.
func _reparent(node: Node, layer: Node2D) -> void:
	_board.remove_child(node)
	layer.add_child(node)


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
	# _board.show_log is the SINGLE source of truth for whether the log is open, not
	# just a starting value. It used to seed only the first frame, so once
	# anything set it true - LiveGame does - every subsequent render rebuilt
	# the overlay and closing it with L lasted exactly until the next gamestate.
	_board.show_log = not _board.show_log
	if _log_layer != null:
		_log_layer.queue_free()
		_log_layer = null
	if _board.show_log:
		rebuild_log()


func rebuild_log() -> void:
	if _log_layer != null:
		_log_layer.queue_free()
	_log_layer = Node2D.new()
	# Above everything the board draws, including a hovered hand card
	# (z_index 1). Overlays must never be sat on top of by a card.
	_log_layer.z_index = Layout.OVERLAY_Z
	_board.add_child(_log_layer)

	var messages: Array = _board.last_state().get("messages", []) if _board.last_state().get("messages") is Array else []
	var size := Vector2(430.0, 430.0)
	var pos := Vector2(_board.at("LogPanel").x, _board.at("LogPanel").y - size.y / 2.0)

	_log_layer.add_child(Widgets.panel_rect(pos + Vector2(4, 5), size, Color(0, 0, 0, 0.35)))
	_log_layer.add_child(Widgets.panel_rect(pos, size, Color(Layout.C_PANEL.r, Layout.C_PANEL.g, Layout.C_PANEL.b, 0.95)))
	_log_layer.add_child(Widgets.panel_rect(pos, Vector2(size.x, 26.0), Color(1, 1, 1, 0.05)))
	_log_layer.add_child(Widgets.panel_rect(pos + Vector2(0, 26.0), Vector2(size.x, 1), Layout.C_BAND_EDGE))

	var title := Widgets.label(_board, "GAME LOG   (L to hide)", 12, Layout.C_ACTIVE, pos + Vector2(0, 6))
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
		_board.remove_child(line)
		line.custom_minimum_size = Vector2(size.x - 34.0, 0)
		list.add_child(line)

	# Jump to the newest message. Deferred by two frames because the scroll
	# range does not exist until the container has laid its children out -
	# setting it immediately scrolls to the bottom of an empty box.
	await _board.get_tree().process_frame
	await _board.get_tree().process_frame
	if is_instance_valid(scroll):
		scroll.scroll_vertical = int(scroll.get_v_scroll_bar().max_value)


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
	_board.add_child(rt)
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


func detect_played_action(state: Dictionary) -> void:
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
	_action_layer.z_index = Layout.OVERLAY_Z
	_board.add_child(_action_layer)
	var card := CardScene.instantiate()
	# Not interactive: it is an announcement, not something to click, and a hit
	# area here would sit over the middle of the board swallowing clicks.
	card.interactive = false
	card.set_card(card_id)
	card.set_display_width(Layout.ACTION_RESOLVE_W)
	card.position = _board.at("ActionResolve")
	_action_layer.add_child(card)

	# Generation counter rather than a timer handle. Several displays can be in
	# flight at once - each await outlives its own call - and without this an
	# OLD timer firing would tear down a newer card that had only just gone up,
	# which is the other half of why display times looked random.
	_action_gen += 1
	var gen := _action_gen
	await _board.get_tree().create_timer(maxf(0.5, action_display_seconds)).timeout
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
