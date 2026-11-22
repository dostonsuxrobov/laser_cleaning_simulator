extends StaticBody3D
## Portable A-frame step ladder - how the player reaches the high spots.
## Both sides have steps.
##
##   E (looking at it)     pick the ladder up. It turns into a see-through
##                         preview on the floor where the player is aiming.
##   Mouse wheel           turn the preview while carrying.
##   Left mouse (or E)     set it down, if the spot is free (green preview).
##
## Climbing needs no instructions: walk into either side and keep walking.
## W climbs toward where the player faces (facing the ladder = up, facing away
## = down), S the other way. At the top, keep going and the player steps onto
## the top cap; walk off a stepped edge of the cap and they take hold of the
## ladder again on that side. Space hops off.
##
## The climbing itself lives in player.gd; this script answers its questions
## (mount_side, climb_point, ...) and handles carrying and placing.
##
## The ladder sits on physics layer 2: the player bumps into it, the laser
## beam (layer 1 only) shines between the rungs.

signal picked_up
signal placed

## Size of the model, in metres (see tools/blender/build_gearworks.py).
@export var height: float = 3.9
## How far the feet of the ladder stand from its centre line.
@export var base_reach: float = 0.72
## How far the rails are from the centre line at the top.
@export var top_reach: float = 0.05
@export var half_width: float = 0.4
## The cap on top, which the player can stand on (x = across, y = along).
@export var cap_size: Vector2 = Vector2(0.62, 0.3)
@export var cap_thickness: float = 0.06
## Highest point the climber's feet reach while still on the steps.
@export var max_feet_height: float = 3.45
## How far the climber's body is held in front of the rails.
@export var climb_offset: float = 0.42

@export_group("Carrying")
@export var pick_range: float = 3.5
@export var place_min_distance: float = 1.3
@export var place_max_distance: float = 4.0
## Turn per mouse wheel notch while carrying, in degrees.
@export var turn_step_degrees: float = 15.0
@export_flags_3d_physics var world_mask: int = 1

const VALID_COLOR := Color(0.35, 1.0, 0.45, 0.4)
const BLOCKED_COLOR := Color(1.0, 0.3, 0.25, 0.4)
# How far above or below the ladder's own floor a spot may be.
const FLOOR_TOLERANCE: float = 0.05

var carried: bool = false

var _meshes: Array[MeshInstance3D] = []
var _materials: Array[Material] = []
var _ghost: StandardMaterial3D
var _shapes: Array[CollisionShape3D] = []
var _footprint: ConvexPolygonShape3D
var _yaw_offset: float = 0.0
var _spot_valid: bool = false
var _aimed_at: bool = false
var _floor_y: float = 0.0   # height of the floor the ladder stands on
var _player: CharacterBody3D
var _prompt: PromptPanel


func _ready() -> void:
	add_to_group("ladder")
	collision_layer = 2
	collision_mask = 0

	for child: Node in get_children():
		if child is MeshInstance3D:
			_meshes.append(child)
			_materials.append((child as MeshInstance3D).material_override)

	_ghost = StandardMaterial3D.new()
	_ghost.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_ghost.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_ghost.albedo_color = VALID_COLOR
	_ghost.cull_mode = BaseMaterial3D.CULL_DISABLED

	_build_collision()
	_build_prompt()

# =============================================================================
# CLIMBING - questions asked by player.gd
# =============================================================================
# A "side" is +1 or -1: which face of the A-frame (local +Z or -Z) the climber
# is on. 0 means none.

## Height of the top of the cap above the floor.
func top_height() -> float:
	return height + cap_thickness


## Distance of the rails from the centre line, `feet` metres above the floor.
func _rail_reach(feet: float) -> float:
	return lerpf(base_reach, top_reach, clampf(feet / height, 0.0, 1.0))


## Where a climber's feet belong when they are `feet` metres up on `side`.
func climb_point(feet: float, side: int) -> Vector3:
	feet = clampf(feet, 0.0, max_feet_height)
	return global_transform * Vector3(0.0, feet, side * (_rail_reach(feet) + climb_offset))


## Where the feet pass on the way from the steps onto the cap: just above the
## cap, out in front of it.
func cap_edge_point(side: int) -> Vector3:
	return global_transform * Vector3(0.0, top_height() + 0.08, side * (cap_size.y * 0.5 + 0.34))


## Where the feet stand on the cap.
func cap_point() -> Vector3:
	return global_transform * Vector3(0.0, top_height() + 0.02, 0.0)


## Height of a world position above the ladder's feet.
func feet_height(world_feet: Vector3) -> float:
	return (global_transform.affine_inverse() * world_feet).y


## Which side a body whose feet are at `world_feet`, looking along `facing`,
## can start climbing from the floor (0 = none). It has to stand in front of
## one of the stepped faces and look at the ladder.
func mount_side(world_feet: Vector3, facing: Vector3) -> int:
	if carried:
		return 0
	var inv: Transform3D = global_transform.affine_inverse()
	var local: Vector3 = inv * world_feet
	if local.y < -0.3 or local.y > max_feet_height:
		return 0
	if absf(local.x) > half_width + 0.15:
		return 0
	var side: int = 1 if local.z >= 0.0 else -1
	var reach: float = _rail_reach(local.y)
	var out: float = absf(local.z)
	if out < reach - 0.05 or out > reach + climb_offset + 0.5:
		return 0
	var local_facing: Vector3 = inv.basis * facing
	local_facing.y = 0.0
	if local_facing.length() < 0.01 or local_facing.normalized().z * side > -0.25:
		return 0
	return side


## Someone standing on the cap who walks off one of its stepped edges takes
## hold of the ladder on that side (0 = not now).
func top_grab_side(world_feet: Vector3, world_velocity: Vector3) -> int:
	if carried:
		return 0
	var inv: Transform3D = global_transform.affine_inverse()
	var local: Vector3 = inv * world_feet
	if local.y < top_height() - 0.3 or local.y > top_height() + 0.35:
		return 0
	if absf(local.x) > cap_size.x * 0.5 + 0.1:
		return 0
	var out: float = absf(local.z)
	if out < cap_size.y * 0.5 + 0.02 or out > cap_size.y * 0.5 + 0.6:
		return 0
	var side: int = 1 if local.z >= 0.0 else -1
	var local_velocity: Vector3 = inv.basis * world_velocity
	if local_velocity.z * side < 0.3:
		return 0
	return side


## Outward direction of `side` (away from the ladder, for hopping off).
func side_direction(side: int) -> Vector3:
	return global_transform.basis.z.normalized() * float(side)

# =============================================================================
# CARRYING
# =============================================================================

## _input, not _unhandled_input: with the mouse captured, clicks are sent to
## the UI at the screen centre first, and any control there would swallow them.
func _input(event: InputEvent) -> void:
	if GameManager.current_state != GameManager.State.PLAYING:
		return
	if carried:
		var place: bool = event.is_action_pressed("interact")
		var used: bool = place
		if event is InputEventMouseButton and event.pressed:
			match event.button_index:
				MOUSE_BUTTON_LEFT:
					place = true
					used = true
				MOUSE_BUTTON_WHEEL_UP:
					_turn(1.0)
					used = true
				MOUSE_BUTTON_WHEEL_DOWN:
					_turn(-1.0)
					used = true
		if place:
			_try_place()
		if used:
			get_viewport().set_input_as_handled()
	elif event.is_action_pressed("interact") and _aimed_at and not _player_is_climbing():
		_pick_up()
		get_viewport().set_input_as_handled()


func _turn(direction: float) -> void:
	_yaw_offset = wrapf(_yaw_offset + deg_to_rad(turn_step_degrees) * direction, 0.0, TAU)


func _physics_process(_delta: float) -> void:
	if not is_instance_valid(_player):
		_player = get_tree().get_first_node_in_group("player") as CharacterBody3D
		if not _player:
			return
	var camera: Camera3D = get_viewport().get_camera_3d()
	if not camera:
		return

	if carried:
		_update_preview(camera)
	else:
		_aimed_at = _is_aimed_at(camera)
	_update_prompt()


func _is_aimed_at(camera: Camera3D) -> bool:
	var from: Vector3 = camera.global_position
	var to: Vector3 = from - camera.global_basis.z * pick_range
	# Something solid in the way (layer 1) blocks the pick-up.
	var query := PhysicsRayQueryParameters3D.create(from, to, world_mask | collision_layer)
	query.exclude = [_player.get_rid()]
	var hit: Dictionary = get_world_3d().direct_space_state.intersect_ray(query)
	return not hit.is_empty() and hit.collider == self


func _pick_up() -> void:
	# Not while somebody stands on it.
	if _player_on_top():
		return
	carried = true
	_floor_y = global_position.y
	_aimed_at = false
	_yaw_offset = 0.0
	for shape: CollisionShape3D in _shapes:
		shape.disabled = true
	for mesh: MeshInstance3D in _meshes:
		mesh.material_override = _ghost
		mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	picked_up.emit()


func _try_place() -> void:
	if not _spot_valid:
		return
	carried = false
	for shape: CollisionShape3D in _shapes:
		shape.disabled = false
	for i: int in range(_meshes.size()):
		_meshes[i].material_override = _materials[i]
		_meshes[i].cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	placed.emit()


## Moves the preview to where the player is aiming and checks the spot.
func _update_preview(camera: Camera3D) -> void:
	var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	var eye: Vector3 = camera.global_position
	var forward: Vector3 = -camera.global_basis.z
	var feet: Vector3 = _player.global_position
	var flat: Vector3 = Vector3(forward.x, 0.0, forward.z)
	flat = flat.normalized() if flat.length() > 0.001 else -_player.global_basis.z

	# Where the view ray meets the floor, kept within arm's reach.
	var distance: float = place_max_distance
	var aim := PhysicsRayQueryParameters3D.create(eye, eye + forward * 12.0, world_mask)
	aim.exclude = [_player.get_rid()]
	var hit: Dictionary = space.intersect_ray(aim)
	if not hit.is_empty():
		var offset: Vector3 = hit.position - feet
		offset.y = 0.0
		distance = offset.length()
		# Aiming at a wall or the machine: stand the ladder just in front of it.
		if hit.normal.y < 0.7:
			distance -= base_reach + 0.15
	distance = clampf(distance, place_min_distance, place_max_distance)

	# Drop onto the floor below that point.
	var above: Vector3 = Vector3(feet.x, eye.y, feet.z) + flat * distance
	var down := PhysicsRayQueryParameters3D.create(above, above + Vector3.DOWN * 6.0, world_mask)
	down.exclude = [_player.get_rid()]
	var ground: Dictionary = space.intersect_ray(down)

	var spot: Vector3 = above + Vector3.DOWN * (eye.y - feet.y + 0.9)
	var on_floor: bool = false
	if not ground.is_empty():
		spot = ground.position
		# The floor only: level ground at the height the ladder stands on now,
		# never the top of a machine part.
		on_floor = ground.normal.y > 0.95 \
				and absf(ground.position.y - _floor_y) < FLOOR_TOLERANCE \
				and not (ground.collider as Node).has_method("clean_at")

	# A stepped side faces the player; the mouse wheel turns it.
	var yaw: float = atan2(-flat.x, -flat.z) + _yaw_offset
	global_transform = Transform3D(Basis(Vector3.UP, yaw), spot)

	_spot_valid = on_floor and _footprint_free(space)
	_ghost.albedo_color = VALID_COLOR if _spot_valid else BLOCKED_COLOR


func _footprint_free(space: PhysicsDirectSpaceState3D) -> bool:
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = _footprint
	query.transform = global_transform
	query.collision_mask = world_mask
	query.exclude = [_player.get_rid(), get_rid()]
	return space.intersect_shape(query, 1).is_empty()


func _player_is_climbing() -> bool:
	return is_instance_valid(_player) and _player.get("is_climbing") == true


func _player_on_top() -> bool:
	if not is_instance_valid(_player):
		return false
	var local: Vector3 = global_transform.affine_inverse() * (_player.global_position - Vector3(0.0, 0.9, 0.0))
	return local.y > height - 0.3 and absf(local.x) < cap_size.x and absf(local.z) < cap_size.y + 0.4

# =============================================================================
# SETUP
# =============================================================================

## The wedge the player bumps into (the whole A-frame, so nobody walks in
## between the legs), the cap they can stand on, and a slightly larger wedge
## used to test whether a spot is free.
func _build_collision() -> void:
	var body := ConvexPolygonShape3D.new()
	body.points = _wedge(0.0, 0.0, 0.0)
	var node := CollisionShape3D.new()
	node.shape = body
	add_child(node)
	_shapes.append(node)

	var cap := BoxShape3D.new()
	cap.size = Vector3(cap_size.x, cap_thickness, cap_size.y)
	var cap_node := CollisionShape3D.new()
	cap_node.shape = cap
	cap_node.position = Vector3(0.0, height + cap_thickness * 0.5, 0.0)
	add_child(cap_node)
	_shapes.append(cap_node)

	# Lifted off the floor a little so the floor itself never counts as a hit.
	_footprint = ConvexPolygonShape3D.new()
	_footprint.points = _wedge(0.12, 0.04, 0.06)


## Corner points of the A-frame: wide at the feet, narrow at the top.
func _wedge(bottom: float, grow: float, extra_height: float) -> PackedVector3Array:
	var points := PackedVector3Array()
	for x: float in [-1.0, 1.0]:
		for z: float in [-1.0, 1.0]:
			points.append(Vector3(x * (half_width + grow), bottom, z * (base_reach + grow)))
			points.append(Vector3(x * (half_width - 0.1 + grow), height + extra_height, z * (top_reach + 0.05 + grow)))
	return points


## The prompt is the game's standard prompt box (PromptPanel), in the one spot
## all prompts and hints share.
func _build_prompt() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 5
	add_child(layer)
	_prompt = PromptPanel.add_to(layer)


## Only two prompts: what picks the ladder up, and what sets it down.
func _update_prompt() -> void:
	if GameManager.current_state != GameManager.State.PLAYING:
		_prompt.hide_prompt()
	elif carried:
		if _spot_valid:
			_prompt.show_prompt(PromptPanel.LMB, "Place")
		else:
			_prompt.hide_prompt()
	elif _aimed_at and not _player_is_climbing() and not _player_on_top():
		_prompt.show_prompt(PromptPanel.KEY_E, "Pick up")
	else:
		_prompt.hide_prompt()
	# One prompt at a time: tutorial hints wait while this one matters.
	PromptPanel.set_claim(self, _prompt.is_showing() or carried)


func _exit_tree() -> void:
	PromptPanel.set_claim(self, false)
