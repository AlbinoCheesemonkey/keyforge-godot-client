# =============================================================================
# art.gd - loading and caching the art that lives OUTSIDE res://.
# =============================================================================
# Almost none of this project's art is committed: card faces, house sigils,
# counter tokens and board backgrounds are all read from a local keyteki
# checkout at runtime (see scripts/paths.gd for where). Godot's own load() only
# handles files it imported from res://, so these have to be read off the disk
# and uploaded to the GPU by hand.
#
# That upload is the expensive part - Image.load_from_file decodes the PNG on
# the CPU, then ImageTexture uploads it - so everything here is cached. board.gd
# and card.gd each used to keep their own icon cache and their own copy of this
# loader; this is that code, once.
extends RefCounted

## Keyed by absolute path, shared by every caller for the life of the run.
## Only SUCCESSFUL loads are cached, so a file that appears later is picked up
## rather than being remembered as missing.
static var _cache: Dictionary[String, Texture2D] = {}


## Any image from anywhere on disk. Null if it is not there - callers decide
## whether that is worth a warning, because it depends entirely on what is
## missing (one absent counter glyph is survivable; an absent playmat is not).
static func external(path: String) -> Texture2D:
	if _cache.has(path):
		return _cache[path]
	if not FileAccess.file_exists(path):
		return null
	# An Image is raw pixels in main memory - readable and editable, but
	# nothing can draw it yet.
	var image := Image.load_from_file(path)
	if image == null:
		return null
	# ImageTexture is the GPU-side object a Sprite2D can actually draw. This is
	# the CPU -> GPU upload, and the reason for the cache.
	var tex := ImageTexture.create_from_image(image)
	_cache[path] = tex
	return tex


## A named icon out of keyteki's client art - "amber", "chains", "house/dis",
## "damage", "modifiedPower". `dir_override` lets one scene point somewhere
## unusual; empty means "wherever Paths resolved it".
##
## Deliberately NOT routed through card.gd's _load_texture, which rounds the
## corners off what it loads: a circular counter disc has no corners to cut and
## rounding one eats its edge.
static func icon(icon_name: String, dir_override: String = "") -> Texture2D:
	return external(Paths.resolve(dir_override, Paths.ui_icon_dir).path_join(icon_name + ".png"))
