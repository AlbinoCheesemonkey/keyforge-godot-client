# =============================================================================
# card.gd - one KeyForge card on screen.
# =============================================================================
# Heavily commented on purpose: this file doubles as a worked example of the
# Godot/GDScript ideas the rest of the client uses.
#
# "extends Sprite2D" means: this script IS a Sprite2D, plus whatever we add
# below. Sprite2D is Godot's built-in node for "draw a texture at a position",
# and it hands us `texture`, `position`, `scale`, `rotation_degrees` and
# `modulate` for free - notice we never declare those anywhere. Think of it
# like subclassing in Python: `class Card(Sprite2D)`.
extends Sprite2D

## A single KeyForge card. Tell it which card to be with set_card(), or make
## it face-down with set_facedown().
##
## Art is never shipped with this project - card faces belong to Ghost
## Galaxy/FFG and the cardback is derived from official sleeve art. Both are
## read from local folders at runtime, so nothing proprietary is committed.
##
## (A `##` comment is a *documentation* comment: Godot shows it in the editor's
## help panel and on hover. A plain `#` is just a note to a human reader.)


# `@export` makes a variable editable in the editor's Inspector panel when you
# select a node using this script. The value saved in the scene file wins over
# the default written here - so a path can be changed without touching code.
# The `: String` is a type hint; GDScript is optionally typed, and typing things
# gets you editor autocomplete plus errors at parse time instead of at runtime.

## public/img/cards/ inside a local keyteki checkout (populated by keyteki's
## `npm run fetchdata`).
@export var card_art_dir: String = "/home/mikey/dev/keyforge/keyteki/public/img/cards/"

## Folder holding cardback_<variant>.png, generated from KeyForge sleeve art.
@export var cardback_dir: String = "/home/mikey/dev/keyforge/local-assets/"

## Physical cards have rounded corners; the scanned faces are square-cut, so
## the corners get masked out on load to stop them reading as flat rectangles.
# `const` = fixed at parse time, can never change while running. `:=` is type
# *inference*: "work out the type from the value" - so this is an int, and
# writing `CORNER_RADIUS = "16"` anywhere would be a parse error.
const CORNER_RADIUS := 16

# `static var` belongs to the *script*, not to any one card - every Card
# instance shares this single dictionary. That is exactly what we want for a
# cache: 40 cards showing the same art should decode that PNG once, not 40
# times. `Dictionary[String, Texture2D]` is a typed dictionary (Godot 4.4+):
# keys must be String, values Texture2D. Typing it also means indexing it
# returns a real Texture2D rather than an untyped Variant.
static var _tex_cache: Dictionary[String, Texture2D] = {}


## Loads this card's face by its keyteki card id (e.g. "ancient-bear").
func set_card(card_id: String) -> void:
	# `path_join` glues path segments with the right separator, and tolerates a
	# trailing slash on the folder - safer than "dir + "/" + name".
	# `-> void` on the function means it returns nothing.
	var tex := _load_texture(card_art_dir.path_join(card_id + ".png"))
	if tex == null:
		# push_warning prints to Godot's Output panel in yellow and does NOT
		# stop the game - right for "this one card is missing art". Use
		# push_error for genuine faults. `%` formats like Python's old-style
		# `"%s" % value`; multiple values go in an array.
		push_warning("Card: no art for '%s' in %s" % [card_id, card_art_dir])
		# Degrade to a face-down card rather than an invisible one, so a typo'd
		# id shows up as an obviously wrong card instead of a hole in the board.
		set_facedown()
		return
	# `texture` is inherited from Sprite2D. Assigning it is all it takes to
	# change what is drawn - no manual redraw call needed.
	texture = tex


## Shows a card back. Each player gets their own sleeve colour so it is
## obvious at a glance whose face-down cards you are looking at.
# `variant: String = "blue"` is a default argument: set_facedown() and
# set_facedown("red") are both valid calls.
func set_facedown(variant: String = "blue") -> void:
	var tex := _load_texture(cardback_dir.path_join("cardback_%s.png" % variant))
	if tex == null:
		push_warning("Card: no cardback '%s' in %s" % [variant, cardback_dir])
		return
	texture = tex


## Exhausted cards lie sideways, the same convention the web client uses.
func set_exhausted(exhausted: bool = true) -> void:
	# GDScript has a ternary like Python's: `A if cond else B`.
	# Sprite2D rotates around its own centre by default, which is what we want
	# here - the card pivots in place rather than swinging around a corner.
	rotation_degrees = 90.0 if exhausted else 0.0


## Scales the sprite so the card renders `w` pixels wide whatever the source
## resolution is. Call after set_card()/set_facedown().
func set_display_width(w: float) -> void:
	# Guard: if no texture loaded, get_width() below would crash on null.
	if texture != null:
		# `scale` is a multiplier, not a pixel size - 1.0 means "native size".
		# So the factor is target_width / actual_width. Vector2.ONE is (1,1),
		# and multiplying it scales x and y together, preserving aspect ratio.
		# float() avoids integer division truncating the result to 0.
		scale = Vector2.ONE * (w / float(texture.get_width()))


# `static func` can be called without an instance, and can only touch other
# static members (like _tex_cache above). Loading a PNG has nothing to do with
# any particular card, so static is the honest signature.
static func _load_texture(path: String) -> Texture2D:
	# Cache hit: hand back the already-decoded texture. This is the whole
	# reason the cache exists - Image.load_from_file below decodes the PNG on
	# the CPU and uploads it to the GPU, which is far too slow to repeat.
	if _tex_cache.has(path):
		return _tex_cache[path]
	# load() only handles files Godot imported from res://. This art lives
	# outside the project, so it is read from disk and converted by hand.
	if not FileAccess.file_exists(path):
		return null
	# An Image is raw pixels in main memory - you can read and edit them, but
	# nothing can draw it yet.
	var image := Image.load_from_file(path)
	if image == null:
		return null
	_round_corners(image, CORNER_RADIUS)
	# ImageTexture is the GPU-side object a Sprite2D can actually draw. This is
	# the CPU -> GPU upload, hence caching the result.
	var tex := ImageTexture.create_from_image(image)
	_tex_cache[path] = tex
	return tex


## Punches transparent corners into an image, in place. Only the four corner
## squares are touched, so this stays cheap regardless of image size.
static func _round_corners(image: Image, radius: int) -> void:
	# Guarantee an alpha channel exists - a JPEG-sourced image may be RGB only,
	# and you cannot write transparency into a format that has no alpha.
	image.convert(Image.FORMAT_RGBA8)
	var w := image.get_width()
	var h := image.get_height()
	# Clamp so a silly radius on a tiny image cannot overlap itself.
	# `mini` is integer min (there is `minf` for floats).
	var r := mini(radius, mini(w, h) / 2)
	# Two nested 0/1 loops = the four corners: (0,0) (0,1) (1,0) (1,1).
	for cx in [0, 1]:
		for cy in [0, 1]:
			# Centre of the rounding arc for this corner.
			# For the left corners the arc centre sits `r` in from the left
			# edge; for the right corners, `r` in from the right edge.
			var ox := r if cx == 0 else w - r
			var oy := r if cy == 0 else h - r
			# Walk only the r x r square in this corner - for a 300x420 card
			# with r=16 that is 4 x 256 = ~1k pixels, versus 126k for the whole
			# image. This is why the function is cheap.
			for px in range(r):
				for py in range(r):
					# Mirror the local px/py into real image coordinates.
					var x := px if cx == 0 else w - 1 - px
					var y := py if cy == 0 else h - 1 - py
					# Distance from this pixel to the arc centre decides
					# whether it is inside the rounded corner or outside it.
					var dist := Vector2(x - ox, y - oy).length()
					if dist > float(r):
						# Outside the arc: fully transparent.
						# Colour is read, modified, written back - get_pixel
						# returns a copy, so editing it alone changes nothing.
						var c := image.get_pixel(x, y)
						c.a = 0.0
						image.set_pixel(x, y, c)
					elif dist > float(r) - 1.0:
						# Within 1px of the edge: fade alpha from 1 down to 0
						# across that band. Without this the corner is a hard
						# stair-stepped curve; this is cheap anti-aliasing.
						var c2 := image.get_pixel(x, y)
						c2.a = float(r) - dist  # 1px feather
						image.set_pixel(x, y, c2)
