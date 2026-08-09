extends Sprite2D
## A single KeyForge card. Tell it which card to be with set_card(), or make
## it face-down with set_facedown().
##
## Art is never shipped with this project - card faces belong to Ghost
## Galaxy/FFG and the cardback is derived from official sleeve art. Both are
## read from local folders at runtime, so nothing proprietary is committed.

## public/img/cards/ inside a local keyteki checkout (populated by keyteki's
## `npm run fetchdata`).
@export var card_art_dir: String = "/home/mikey/dev/keyforge/keyteki/public/img/cards/"

## Folder holding cardback_<variant>.png, generated from KeyForge sleeve art.
@export var cardback_dir: String = "/home/mikey/dev/keyforge/local-assets/"

## Physical cards have rounded corners; the scanned faces are square-cut, so
## the corners get masked out on load to stop them reading as flat rectangles.
const CORNER_RADIUS := 16

static var _tex_cache: Dictionary[String, Texture2D] = {}


## Loads this card's face by its keyteki card id (e.g. "ancient-bear").
func set_card(card_id: String) -> void:
	var tex := _load_texture(card_art_dir.path_join(card_id + ".png"))
	if tex == null:
		push_warning("Card: no art for '%s' in %s" % [card_id, card_art_dir])
		set_facedown()
		return
	texture = tex


## Shows a card back. Each player gets their own sleeve colour so it is
## obvious at a glance whose face-down cards you are looking at.
func set_facedown(variant: String = "blue") -> void:
	var tex := _load_texture(cardback_dir.path_join("cardback_%s.png" % variant))
	if tex == null:
		push_warning("Card: no cardback '%s' in %s" % [variant, cardback_dir])
		return
	texture = tex


## Exhausted cards lie sideways, the same convention the web client uses.
func set_exhausted(exhausted: bool = true) -> void:
	rotation_degrees = 90.0 if exhausted else 0.0


## Scales the sprite so the card renders `w` pixels wide whatever the source
## resolution is. Call after set_card()/set_facedown().
func set_display_width(w: float) -> void:
	if texture != null:
		scale = Vector2.ONE * (w / float(texture.get_width()))


static func _load_texture(path: String) -> Texture2D:
	if _tex_cache.has(path):
		return _tex_cache[path]
	# load() only handles files Godot imported from res://. This art lives
	# outside the project, so it is read from disk and converted by hand.
	if not FileAccess.file_exists(path):
		return null
	var image := Image.load_from_file(path)
	if image == null:
		return null
	_round_corners(image, CORNER_RADIUS)
	var tex := ImageTexture.create_from_image(image)
	_tex_cache[path] = tex
	return tex


## Punches transparent corners into an image, in place. Only the four corner
## squares are touched, so this stays cheap regardless of image size.
static func _round_corners(image: Image, radius: int) -> void:
	image.convert(Image.FORMAT_RGBA8)
	var w := image.get_width()
	var h := image.get_height()
	var r := mini(radius, mini(w, h) / 2)
	for cx in [0, 1]:
		for cy in [0, 1]:
			# Centre of the rounding arc for this corner.
			var ox := r if cx == 0 else w - r
			var oy := r if cy == 0 else h - r
			for px in range(r):
				for py in range(r):
					var x := px if cx == 0 else w - 1 - px
					var y := py if cy == 0 else h - 1 - py
					var dist := Vector2(x - ox, y - oy).length()
					if dist > float(r):
						var c := image.get_pixel(x, y)
						c.a = 0.0
						image.set_pixel(x, y, c)
					elif dist > float(r) - 1.0:
						var c2 := image.get_pixel(x, y)
						c2.a = float(r) - dist  # 1px feather
						image.set_pixel(x, y, c2)
