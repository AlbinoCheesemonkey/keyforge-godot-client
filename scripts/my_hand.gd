extends Marker2D



# Called every frame. 'delta' is the elapsed time since the previous frame.
func _process(delta: float) -> void:
	if card_being_dragged:
		var mouse_pos = get_global_mouse_position()
		card_being_dragged.position = mouse_pos
	pass


var card_being_dragged
# Where the card sat before the drag started, so releasing puts it back.
# Recorded on press rather than looked up on release, because board.gd works
# out hand positions from the fan and there is nothing to ask afterwards.
var drag_origin: Vector2

func _input(event):
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			var card = check_for_card()
			if card:
				card_being_dragged = card
				drag_origin = card.position
				# Swallow the press so it is ONLY a drag. Godot skips both GUI
				# handling and physics picking once an event is marked handled,
				# and physics picking is what drives card.gd's Area2D - so
				# without this, grabbing a card also emits its `clicked`
				# signal, which in a real game means "play this card".
				get_viewport().set_input_as_handled()
		else:
			if card_being_dragged:
				var dropped = card_being_dragged
				card_being_dragged = null
				# Hand the drop to the board, which owns hand order. It works
				# out the new index from where the card was let go, then
				# re-renders - and the card SLIDES into its slot, because the
				# board matches it by uuid and tweens it there.
				#
				# Only put the card back if the board could not take it (no
				# state to re-render from, for instance), so a failed drop
				# never leaves a card stranded under the cursor.
				if not owner.reorder_hand(dropped.card_uuid, dropped.position.x):
					dropped.position = drag_origin
				# Same reasoning as the press: this release belongs to the drag
				# that is ending, not to whatever is under the cursor.
				get_viewport().set_input_as_handled()

func check_for_card():
	var space_state = get_world_2d().direct_space_state
	var parameters = PhysicsPointQueryParameters2D.new()
	parameters.position = get_global_mouse_position()
	parameters.collide_with_areas = true
	parameters.collision_mask = 1
	var result = space_state.intersect_point(parameters)
	if result.size() > 0:
		var card = result[0].collider.get_parent()
		# Only cards in YOUR hand may be dragged. board.gd tags them as it
		# builds the hand row, and clears the tag on every other card every
		# render - so this stays correct as cards move in and out of the hand.
		if card.get_meta("in_hand", false):
			return card
		return null
	else:
		return null
	
	

# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	pass # Replace with function body.
