extends Sprite2D
## A single KeyForge card. Tell it which card to be with set_card().

## Card art is not shipped with this project - it belongs to Ghost Galaxy/FFG.
## Point this at the public/img/cards/ folder of a local keyteki checkout
## (populated by keyteki's `npm run fetchdata`).
@export var card_art_dir: String = "/home/mikey/dev/keyforge/keyteki/public/img/cards/"


## Loads this card's art by its keyteki card id (e.g. "ancient-bear").
func set_card(card_id: String) -> void:
	var path := card_art_dir.path_join(card_id + ".png")
	# load() only works on files Godot imported from res://. Card art lives
	# outside the project, so it has to be read from disk at runtime instead
	# and turned into a texture by hand.
	var image := Image.load_from_file(path)
	if image == null:
		push_warning("Card: no art found for '%s' at %s" % [card_id, path])
		return
	texture = ImageTexture.create_from_image(image)
