# =============================================================================
# widgets.gd - the small node factories the board is built out of.
# =============================================================================
# Everything on screen is created in code, and a bare Godot node needs four or
# five lines of setup before it is usable. These keep the drawing code readable
# rather than drowning in that setup, and keep the answers to "what colour is a
# panel" and "does this swallow the mouse" in one place.
#
# Each takes the node to parent to, because the board is now drawn by several
# modules (table, zones, prompt, overlays) rather than one script adding
# everything to itself.
extends RefCounted

const Layout := preload("res://scripts/board/layout.gd")


static func sprite(parent: Node, tex: Texture2D, pos: Vector2, display_size: float) -> Sprite2D:
	# Sprite2D.new() creates a node that is NOT in the scene tree yet - nothing
	# renders until add_child puts it there.
	var s := Sprite2D.new()
	s.texture = tex
	s.position = pos
	s.scale = Vector2.ONE * (display_size / float(tex.get_width()))
	parent.add_child(s)
	return s


static func label(parent: Node, text: String, font_size: int, color: Color, pos: Vector2) -> Label:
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
	parent.add_child(label)
	return label


static func rect(parent: Node, pos: Vector2, size: Vector2, color: Color) -> ColorRect:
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
	parent.add_child(rect)
	return rect


## An unparented panel rectangle. Unlike rect() above this does NOT add itself
## anywhere: the overlay layers build their chrome and then add it, in order.
static func panel_rect(pos: Vector2, size: Vector2, colour: Color) -> ColorRect:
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


## A real clickable Button, styled with StyleBoxFlat overrides to look exactly
## like the plain rect-plus-label the prompt panel drew before clicking
## worked - a dark box with a lit top edge, centred text. The caller connects
## `pressed` itself (see _build_prompt) since which button dict to emit is a
## per-call decision, not something this generic helper should know.
static func prompt_button(parent: Node, text: String, pos: Vector2, size: Vector2) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.position = pos
	btn.size = size
	btn.add_theme_font_size_override("font_size", 13)
	btn.add_theme_color_override("font_color", Layout.C_TEXT)
	btn.add_theme_color_override("font_hover_color", Layout.C_ACTIVE)
	btn.add_theme_color_override("font_pressed_color", Layout.C_ACTIVE)

	var normal := StyleBoxFlat.new()
	normal.bg_color = Color(0.20, 0.22, 0.27)
	normal.border_width_top = 1
	normal.border_color = Layout.C_BAND_EDGE
	btn.add_theme_stylebox_override("normal", normal)

	# Same box, just lighter - the only feedback a static rect never gave.
	var hover := normal.duplicate()
	hover.bg_color = Color(0.27, 0.29, 0.35)
	btn.add_theme_stylebox_override("hover", hover)

	var pressed := normal.duplicate()
	pressed.bg_color = Color(0.15, 0.16, 0.20)
	btn.add_theme_stylebox_override("pressed", pressed)
	btn.add_theme_stylebox_override("focus", StyleBoxEmpty.new())

	parent.add_child(btn)
	return btn
