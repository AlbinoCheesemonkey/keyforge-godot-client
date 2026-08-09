extends Sprite2D
## A single KeyForge card. Tell it which card to be with set_card(), or make
## it a face-down card with set_facedown().

## Card art is not shipped with this project - it belongs to Ghost Galaxy/FFG.
## Point this at the public/img/cards/ folder of a local keyteki checkout
## (populated by keyteki's `npm run fetchdata`).
@export var card_art_dir: String = "/home/mikey/dev/keyforge/keyteki/public/img/cards/"

## Textures loaded from disk are cached so many cards sharing art (or the
## cardback) don't re-read and re-upload the same pixels.
static var _tex_cache: Dictionary = {}
static var _cardback_tex: ImageTexture


## Loads this card's art by its keyteki card id (e.g. "ancient-bear").
func set_card(card_id: String) -> void:
	var path := card_art_dir.path_join(card_id + ".png")
	var tex := _load_texture(path)
	if tex == null:
		push_warning("Card: no art found for '%s' at %s" % [card_id, path])
		set_facedown()
		return
	texture = tex


## Shows the card back instead of a face.
func set_facedown() -> void:
	texture = _get_cardback()


## Exhausted cards lie sideways, same convention as the web client.
func set_exhausted(exhausted: bool = true) -> void:
	rotation_degrees = 90.0 if exhausted else 0.0


## Scales the sprite so the card face renders w pixels wide, whatever the
## source art resolution is. Call after set_card()/set_facedown().
func set_display_width(w: float) -> void:
	if texture == null:
		return
	var s := w / float(texture.get_width())
	scale = Vector2(s, s)


static func _load_texture(path: String) -> ImageTexture:
	if _tex_cache.has(path):
		return _tex_cache[path]
	# load() only works on files Godot imported from res://. Card art lives
	# outside the project, so it has to be read from disk at runtime instead
	# and turned into a texture by hand.
	if not FileAccess.file_exists(path):
		return null
	var image := Image.load_from_file(path)
	if image == null:
		return null
	var tex := ImageTexture.create_from_image(image)
	_tex_cache[path] = tex
	return tex


## keyteki ships no cardback image either (art arrives via fetchdata, and
## backs aren't part of it), so draw a plain one: dark field, light border.
static func _get_cardback() -> ImageTexture:
	if _cardback_tex != null:
		return _cardback_tex
	var img := Image.create(300, 420, false, Image.FORMAT_RGB8)
	img.fill(Color(0.42, 0.36, 0.20))
	img.fill_rect(Rect2i(6, 6, 288, 408), Color(0.10, 0.12, 0.18))
	img.fill_rect(Rect2i(24, 24, 252, 372), Color(0.13, 0.16, 0.25))
	_cardback_tex = ImageTexture.create_from_image(img)
	return _cardback_tex
