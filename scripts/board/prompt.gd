# =============================================================================
# prompt.gd - the panel that asks you things.
# =============================================================================
# keyteki drives the whole game through prompts: promptTitle, menuTitle, a list
# of buttons, and sometimes "controls" (a targeting readout, a card-name
# lookup). This draws them and reports the click back.
#
# THE PANEL IS MEASURED BEFORE IT IS DRAWN, and anchored by its BOTTOM edge so
# it grows UPWARD as it gains buttons. That direction is the whole fix for a
# bug that stood for two sessions: the panel used to be a fixed 170px with
# buttons marching downward out of it, so a three-button prompt put its last
# button 58px below the panel floor. Deriving the height from the real content
# means it cannot be too short, whatever a prompt sends.
extends RefCounted

const Layout := preload("res://scripts/board/layout.gd")
const Widgets := preload("res://scripts/ui/widgets.gd")

## The board this draws onto.
var _board: Node2D


func _init(board: Node2D) -> void:
	_board = board


## The flank answer a drag has already decided. keyteki asks "Left or Right?"
## after a creature is played (PutIntoPlayAction.js:116); dropping the card on
## a side of the battleline has answered that question already, so the prompt
## is filled in rather than shown.
var _pending_flank: String = ""


## Prompt data is real wire content - promptTitle/menuTitle/buttons appear on
## whichever player's copy of the state currently has a prompt.
##
## The panel is measured BEFORE it is drawn and anchored by its BOTTOM edge,
## so it grows upward as buttons are added. That is what finally fixes the
## overflow recorded back in Step 11: the old panel was a fixed 170px with
## `by += 36.0` marching buttons DOWNWARD (y grows down in Godot), so the
## second button hung 22px below the panel and the third 58px. Deriving the
## height from the real button count means it cannot be too short.
## Records the flank a drag has already chosen, so the prompt keyteki is about
## to send can be answered without being shown. Set by board.gd when a creature
## is dropped on one side of the battleline.
func set_pending_flank(flank: String) -> void:
	_pending_flank = flank


func build(player: Dictionary) -> void:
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
				_board.button_pressed.emit(button)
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
	var pos := Vector2(_board.at("PromptAnchor").x, _board.at("PromptAnchor").y - size.y)

	# --- chrome -----------------------------------------------------------
	# Drop shadow first (offset, translucent black), then the panel over it.
	Widgets.rect(_board, pos + Vector2(3, 4), size, Color(0, 0, 0, 0.30))
	Widgets.rect(_board, pos, size, Layout.C_PANEL)
	Widgets.rect(_board, pos, Vector2(size.x, Layout.PROMPT_HEADER_H), Color(1, 1, 1, 0.05))
	Widgets.rect(_board, pos + Vector2(0, Layout.PROMPT_HEADER_H), Vector2(size.x, 1), Layout.C_BAND_EDGE)

	if prompt_title != null:
		var t := Widgets.label(_board, str(prompt_title).to_upper(), 14, Layout.C_ACTIVE,
				pos + Vector2(0, 7), true)
		# Give the label the panel's full width so centring works against it.
		t.size = Vector2(size.x, 20)
		t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER

	# --- body, top-down now that the panel is the right size --------------
	var y: float = pos.y + Layout.PROMPT_HEADER_H + 8.0
	if menu_title != null:
		var text_h := _prompt_text_height(str(menu_title))
		var m := Widgets.label(_board, str(menu_title), Layout.PROMPT_TEXT_SIZE, Layout.C_DIM, Vector2(pos.x + Layout.PROMPT_PAD, y))
		m.size = Vector2(size.x - 2.0 * Layout.PROMPT_PAD, text_h)
		# Prompts can be long sentences, so wrap instead of overflowing.
		m.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		y += text_h

	if control_h > 0.0:
		y = _build_controls(controls, pos, size, y)

	for button: Dictionary in text_buttons:
		var btn := Widgets.prompt_button(_board, str(button.get("text", "")),
				Vector2(pos.x + Layout.PROMPT_PAD, y),
				Vector2(size.x - 2.0 * Layout.PROMPT_PAD, Layout.PROMPT_BTN_H))
		# `button` is captured by the lambda, so each button's own dict
		# (its own command/arg/uuid) is what gets emitted, not whichever
		# one the loop lands on last.
		btn.pressed.connect(func() -> void: _board.button_pressed.emit(button))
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
			var tex: Texture2D = _board.icon("house/%s" % button.get("icon"))
			if tex == null:
				# Rare (missing art for a house), so fall back to plain text
				# rather than leaving a dead click target.
				var fb := Widgets.prompt_button(_board, str(button.get("text", "")), Vector2(ix, y), Vector2(Layout.ICON_BTN_SIZE, Layout.ICON_BTN_SIZE))
				fb.pressed.connect(func() -> void: _board.button_pressed.emit(button))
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
			tb.pressed.connect(func() -> void: _board.button_pressed.emit(button))
			_board.add_child(tb)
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
			var l := Widgets.label(_board, text, 12, Layout.C_ACTIVE, Vector2(pos.x + Layout.PROMPT_PAD, y))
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
			_board.add_child(edit)
			var submit := Widgets.prompt_button(_board, "OK",
					Vector2(pos.x + Layout.PROMPT_PAD, y + 30.0),
					Vector2(size.x - 2.0 * Layout.PROMPT_PAD, Layout.PROMPT_BTN_H))
			# `control` and `edit` are both captured, so each lookup submits
			# its own field to its own command.
			var send := func() -> void:
				_board.button_pressed.emit({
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
