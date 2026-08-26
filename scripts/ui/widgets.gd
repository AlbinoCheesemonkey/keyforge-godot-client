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
const UITheme := preload("res://scripts/ui/theme.gd")


static func sprite(parent: Node, tex: Texture2D, pos: Vector2, display_size: float) -> Sprite2D:
	# Sprite2D.new() creates a node that is NOT in the scene tree yet - nothing
	# renders until add_child puts it there.
	var s := Sprite2D.new()
	s.texture = tex
	s.position = pos
	s.scale = Vector2.ONE * (display_size / float(tex.get_width()))
	parent.add_child(s)
	return s


## `display` switches this label to Bombardier, KeyForge's own face. Headings
## only - it is a display face and stops being readable below about 12px.
static func label(parent: Node, text: String, font_size: int, color: Color, pos: Vector2,
		display: bool = false) -> Label:
	var label := Label.new()
	label.text = text
	label.position = pos
	# Theme overrides change this one node's appearance without defining a
	# whole Theme resource. The override *name* must match Godot's internal
	# property name exactly ("font_size", "font_color"), or it silently does
	# nothing - a common and confusing gotcha.
	label.add_theme_font_size_override("font_size", font_size)
	if display:
		var face := UITheme.display()
		if face != null:
			label.add_theme_font_override("font", face)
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


## A rounded, recessed plate - the marks printed on a playmat that say "cards
## go here". ColorRect cannot round its corners, so this is a Panel carrying a
## StyleBoxFlat, which can.
##
## MOUSE_FILTER_IGNORE for the same reason every decorative rect needs it:
## Control defaults to STOP, Godot resolves GUI input before physics picking,
## and a plate lying under the battleline would silently swallow every click
## and hover meant for the cards on top of it.
static func plate(parent: Node, pos: Vector2, size: Vector2, fill: Color, rim: Color,
		radius: int) -> Panel:
	var panel := Panel.new()
	var style := StyleBoxFlat.new()
	style.bg_color = fill
	style.set_corner_radius_all(radius)
	style.border_color = rim
	style.set_border_width_all(1)
	panel.add_theme_stylebox_override("panel", style)
	panel.position = pos
	panel.size = size
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(panel)
	return panel


## The lit-table falloff: dark at the corners, open in the middle, so the
## surface reads as a lit thing rather than a flat image.
##
## This replaced two flat 90px translucent bars across the top and bottom,
## which is not a vignette - it is banding, and it showed as two hard
## horizontal edges. A radial falloff needs a real gradient, which needs a
## shader; the alternative is shipping a 1600x900 PNG that does the same job
## and cannot be re-tuned.
static func vignette(parent: Node, size: Vector2, strength: float, radius: float) -> ColorRect:
	var shader := Shader.new()
	shader.code = VIGNETTE_SHADER
	var mat := ShaderMaterial.new()
	# Attach the material BEFORE setting parameters. A freshly compiled shader
	# has not published its uniform list yet, so a write made first lands
	# nowhere and the uniform silently keeps its declared default - a trap this
	# project has already paid for once in card.gd's greyscale filter.
	var rect := ColorRect.new()
	rect.color = Color.WHITE
	rect.position = Vector2.ZERO
	rect.size = size
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.material = mat
	mat.shader = shader
	mat.set_shader_parameter("strength", strength)
	mat.set_shader_parameter("radius", radius)
	mat.set_shader_parameter("aspect", size.x / size.y)
	parent.add_child(rect)
	return rect


const VIGNETTE_SHADER := "
shader_type canvas_item;
uniform float strength = 1.0;
uniform float radius = 0.85;
uniform float aspect = 1.7777;
void fragment() {
	// Centre the coordinates and undo the viewport's aspect, so the falloff is
	// a circle on screen rather than an ellipse stretched with the window.
	vec2 p = (UV - vec2(0.5)) * vec2(aspect, 1.0);
	float d = clamp(length(p) / radius, 0.0, 1.0);
	// Squared, so the middle of the table stays genuinely clear and the
	// darkening gathers towards the corners instead of hazing everything.
	COLOR = vec4(0.0, 0.0, 0.0, d * d * strength);
}
"
