extends Marker2D

# Dragging your own hand: lift a card onto the table to play it, or slide it
# sideways within the fan to rearrange.
#
# Both gestures start identically - press on a card and move - so which one you
# meant is decided at RELEASE, by where the card ended up. That is why nothing
# here commits to anything on the way down.

## How far above the hand's own row a card must be released to count as
## "played" rather than "rearranged". Roughly half a card height: far enough
## that an untidy sideways drag never fires a game action by accident, close
## enough that you do not have to haul the card to the middle of the table.
@export var play_lift_threshold: float = 60.0

## Movement below this is a click, not a drag. Without it a click always
## travels a pixel or two and would be judged as a (very short) rearrange,
## making a plain click on a hand card do nothing at all.
@export var click_slop: float = 8.0

var card_being_dragged
# Where the card sat before the drag started, so releasing can put it back.
# Recorded on press rather than looked up on release, because board.gd works
# out hand positions from the fan and there is nothing to ask afterwards.
var drag_origin: Vector2


# Called every frame. 'delta' is the elapsed time since the previous frame.
func _process(_delta: float) -> void:
	if not card_being_dragged:
		return
	card_being_dragged.position = get_global_mouse_position()
	# Show where it would land, but only once it has been lifted far enough to
	# count as a play - otherwise a sideways rearrange would flash a battleline
	# slot the whole time it is being dragged.
	if _is_play_drop(card_being_dragged) \
			and str(card_being_dragged.get_meta("card_type", "")) == "creature":
		owner.show_drop_preview(card_being_dragged.position.x)
	else:
		owner.hide_drop_preview()


func _input(event):
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			var card = check_for_card()
			if card:
				card_being_dragged = card
				drag_origin = card.position
				# Bring it to the front for the duration of the drag, and stop
				# any hover tween fighting the pointer for its position.
				card.set_dragging(true)
				# Swallow the press so it is only a drag FOR NOW. _input runs
				# before physics picking, so leaving it unhandled would also
				# fire the card's own clicked signal - and a click on a hand
				# card is how keyteki plays it, so the card would be played the
				# instant you picked it up. The release below decides whether
				# that click was actually wanted.
				get_viewport().set_input_as_handled()
		else:
			if card_being_dragged:
				var dropped = card_being_dragged
				card_being_dragged = null
				_finish_drag(dropped)
				get_viewport().set_input_as_handled()


## Decides what the finished gesture meant, in the order a player would expect.
func _finish_drag(card) -> void:
	# Back to the normal layer first, whatever the drop turns out to mean -
	# every branch below either puts the card home or triggers a re-render.
	card.set_dragging(false)
	owner.hide_drop_preview()
	var travelled: float = card.position.distance_to(drag_origin)
	var lifted: bool = _is_play_drop(card)

	# Snap back FIRST in both play cases. The card is only played if the server
	# agrees, and it answers with a new gamestate - so leaving the card under
	# the cursor in the meantime would strand it there on a refusal. Putting it
	# home means a rejected play just looks like the card returning to hand,
	# and an accepted one animates from the fan to wherever it belongs.
	if travelled < click_slop:
		# Barely moved: an ordinary click, which for a hand card means play.
		# No drop position, so keyteki asks about the flank as usual.
		card.position = drag_origin
		owner.play_card(card.card_uuid)
		return

	if lifted:
		# Dropped on the table: where it landed also answers "which flank?",
		# so the prompt is filled in rather than shown.
		var drop_x: float = card.position.x
		card.position = drag_origin
		owner.play_card_at(card.card_uuid, drop_x, str(card.get_meta("card_type", "")))
		return

	# Dropped inside the hand: a rearrange, which is a view preference and
	# never reaches the server. Only put the card back if the board could not
	# take it, so a failed drop does not leave it stranded.
	if not owner.reorder_hand(card.card_uuid, card.position.x):
		card.position = drag_origin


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


## True when the card has been lifted clear of the hand, which is what turns a
## rearrange into a play.
func _is_play_drop(card) -> bool:
	return card.position.y < position.y - play_lift_threshold
