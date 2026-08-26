# =============================================================================
# theme.gd - the client's typography.
# =============================================================================
# Until now there was no font and no Theme anywhere in the project: every label
# rendered in Godot's built-in fallback face, and 21 scattered
# add_theme_font_size_override() calls were the entire type system. That single
# fact did more to make the board look like a prototype than any layout did.
#
# keyteki already ships the right two faces, so we read them the same way we
# read every other piece of art - out of the checkout at runtime, via Paths -
# rather than committing them:
#
#   Bombardier   KeyForge's own display face, the one on the physical cards.
#                Headings only: player names, the deck name, prompt titles,
#                the DECK/DISCARD/ARCHIVE plates. It is a display face, and it
#                gets unreadable fast below about 12px.
#   Poppins      Body. Prompt text, buttons, the log, counters.
#
# THE MECHANISM MATTERS. Our Labels and Buttons are generated as children of a
# Node2D, not of a Control, so a Theme set on some root Control would never
# reach them - Godot propagates a theme down the CONTROL tree. Setting
# ThemeDB.fallback_font instead is global and reaches every Control that has
# not overridden its own font, which is all of them. It also means the existing
# font_size overrides keep working untouched: they override the size, never the
# face.
extends RefCounted

const BODY_FILE := "Poppins-Medium.ttf"
const DISPLAY_FILE := "Bombardier.ttf"

static var _body: Font = null
static var _display: Font = null
static var _loaded := false


## Loads the faces and makes the body face the global default. Call once, early
## - board.gd does it at the top of _ready, before anything is drawn.
##
## Degrades to Godot's built-in font if keyteki's fonts are not where Paths
## expects. That is a cosmetic loss, not a broken board, so it warns rather
## than failing.
static func install() -> void:
	if _loaded:
		return
	_loaded = true
	_body = _load(BODY_FILE)
	_display = _load(DISPLAY_FILE)
	if _body != null:
		ThemeDB.fallback_font = _body


## The body face, or null if it could not be loaded (in which case callers
## simply do not override, and get the engine default).
static func body() -> Font:
	install()
	return _body


## The display face, for headings. Falls back to the body face rather than to
## nothing, so a heading is never left in a different family by accident.
static func display() -> Font:
	install()
	return _display if _display != null else _body


static func _load(file_name: String) -> Font:
	var path := Paths.font_dir.path_join(file_name)
	if not FileAccess.file_exists(path):
		push_warning("Theme: no font at %s - falling back to Godot's built-in face" % path)
		return null
	# FontFile is the resource; load_dynamic_font reads a .ttf/.otf off the disk
	# at runtime, which is what lets these stay outside res:// with the rest of
	# the art we do not ship.
	var font := FontFile.new()
	font.load_dynamic_font(path)
	return font
