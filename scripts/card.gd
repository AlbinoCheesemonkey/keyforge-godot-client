extends Sprite2D


func _ready() -> void:
	set_card("berserker-slam")


func set_card(card_id: String) -> void:
	var path := "res://assets/cards/%s.png" % card_id
	texture = load(path)
