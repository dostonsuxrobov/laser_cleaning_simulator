extends CharacterBody3D
## Player controller - handles movement, jump, sit and ladder climbing.

@export var walk_speed: float = 5.0
@export var jump_force: float = 5.0
@export var gravity: float = 15.0
@export var mouse_sensitivity: float = 0.002
@export var climb_speed: float = 2.2
## Where the player looks when the level starts: up (+) or down (-) from level.
## A level uses it to open on the thing to clean first.
@export_range(-80.0, 80.0, 1.0) var start_pitch_degrees: float = 0.0

var is_walking: bool = false
var is_jumping: bool = false
var is_sitting: bool = false
var is_climbing: bool = false
var move_direction: Vector3 = Vector3.ZERO

var _standing_height: float = 1.8
var _sitting_height: float = 0.9

# Capsule centre above the feet.
const FEET_OFFSET: float = 0.9
# After hopping off, the ladder is ignored for a moment so the player falls free.
const REMOUNT_DELAY: float = 0.45
# Speed limit while being pulled onto the ladder's climbing line.
const CLIMB_SNAP_SPEED: float = 4.0
# Speed of the step from the top of the ladder onto its cap.
const MANTLE_SPEED: float = 2.6
# Physics layer of the ladder (see ladder.gd).
const LADDER_LAYER: int = 2

var _ladder: Node3D
var _ladder_side: int = 0
var _remount_timer: float = 0.0
# Stepping onto the cap: 0 = not, 1 = rising past the cap, 2 = moving onto it.
var _mantle_stage: int = 0
var _mantle_time: float = 0.0
# Movement keys are ignored until released (right after stepping onto the cap).
var _hold_until_release: bool = false
var _headroom_probe: CapsuleShape3D

@onready var collision_shape: CollisionShape3D = $CollisionShape3D
@onready var camera_pivot: Node3D = $CameraPivot


func _ready() -> void:
	add_to_group("player")
	camera_pivot.rotation.x = deg_to_rad(start_pitch_degrees)
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)


func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var sensitivity: float = mouse_sensitivity * GameSettings.mouse_sensitivity
		rotate_y(-event.relative.x * sensitivity)
		camera_pivot.rotate_x(-event.relative.y * sensitivity)
		camera_pivot.rotation.x = clamp(camera_pivot.rotation.x, -1.5, 1.5)


func _physics_process(delta: float) -> void:
	_remount_timer = maxf(_remount_timer - delta, 0.0)

	if is_climbing:
		_climb(delta)
	else:
		_try_mount_ladder()

	if not is_climbing:
		_handle_gravity(delta)
		_handle_sit()
		_handle_jump()
		_handle_movement()

	move_and_slide()

	_update_states()


func _handle_gravity(delta: float) -> void:
	if not is_on_floor():
		velocity.y -= gravity * delta


func _handle_sit() -> void:
	var want_sit: bool = Input.is_action_pressed("sit") and is_on_floor()

	if want_sit and not is_sitting:
		var shape: CapsuleShape3D = collision_shape.shape
		shape.height = _sitting_height
		collision_shape.position.y = -0.45
		camera_pivot.position.y = 0.1
		is_sitting = true
	elif not want_sit and is_sitting and _has_headroom():
		_stand_up()


## Room to stand up? Under a low part the player stays crouched until they
## have moved out from under it.
func _has_headroom() -> bool:
	if not _headroom_probe:
		_headroom_probe = CapsuleShape3D.new()
		_headroom_probe.radius = 0.27
		_headroom_probe.height = _standing_height - _sitting_height - 0.04
	# The half of the standing body that the crouched one does not fill.
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = _headroom_probe
	query.transform = Transform3D(Basis.IDENTITY, global_position + Vector3(0.0, (_standing_height - _sitting_height) * 0.5 + 0.02, 0.0))
	query.collision_mask = collision_mask
	query.exclude = [get_rid()]
	return get_world_3d().direct_space_state.intersect_shape(query, 1).is_empty()


func _stand_up() -> void:
	if not is_sitting:
		return
	var shape: CapsuleShape3D = collision_shape.shape
	shape.height = _standing_height
	collision_shape.position.y = 0.0
	camera_pivot.position.y = 0.6
	is_sitting = false


func _handle_jump() -> void:
	if Input.is_action_just_pressed("jump") and is_on_floor() and not is_sitting:
		velocity.y = jump_force


func _handle_movement() -> void:
	var input_dir := Vector2.ZERO
	input_dir.x = Input.get_axis("move_left", "move_right")
	input_dir.y = Input.get_axis("move_forward", "move_backward")
	if _hold_until_release:
		if input_dir == Vector2.ZERO:
			_hold_until_release = false
		input_dir = Vector2.ZERO

	move_direction = (transform.basis * Vector3(input_dir.x, 0, input_dir.y)).normalized()

	var speed: float = walk_speed * (0.5 if is_sitting else 1.0)

	if move_direction:
		velocity.x = move_direction.x * speed
		velocity.z = move_direction.z * speed
	else:
		velocity.x = move_toward(velocity.x, 0, speed)
		velocity.z = move_toward(velocity.z, 0, speed)


func _update_states() -> void:
	is_walking = move_direction.length() > 0.1 and is_on_floor() and not is_climbing
	is_jumping = not is_on_floor() and not is_climbing

# =============================================================================
# LADDER
# =============================================================================

## True when this player stands in front of a stepped side of `ladder`,
## facing it, and could start climbing.
func can_mount_ladder(ladder: Node3D) -> bool:
	if is_climbing or _remount_timer > 0.0 or not ladder.has_method("mount_side"):
		return false
	return ladder.mount_side(_feet(), -global_basis.z) != 0


func _feet() -> Vector3:
	return global_position - Vector3(0.0, FEET_OFFSET, 0.0)


## Walking into a stepped side starts the climb; walking off a stepped edge of
## the cap takes hold of the ladder again.
func _try_mount_ladder() -> void:
	if _remount_timer > 0.0:
		return
	var walking_in: bool = Input.get_action_strength("move_forward") > 0.0
	for node: Node in get_tree().get_nodes_in_group("ladder"):
		var ladder := node as Node3D
		if not ladder or not ladder.has_method("mount_side"):
			continue
		var side: int = ladder.top_grab_side(_feet(), velocity)
		if side == 0 and walking_in:
			side = ladder.mount_side(_feet(), -global_basis.z)
		if side != 0:
			_ladder = ladder
			_ladder_side = side
			is_climbing = true
			_mantle_stage = 0
			_stand_up()
			return


## +1 while the player faces the ladder (W climbs up), -1 while they look away
## from it (W climbs down - like walking down the steps).
func _climb_sign() -> float:
	var facing: Vector3 = -global_basis.z
	facing.y = 0.0
	if facing.length() < 0.01:
		return 1.0
	var toward: Vector3 = -_ladder.side_direction(_ladder_side)
	return 1.0 if facing.normalized().dot(toward) >= -0.3 else -1.0


## On the ladder: W climbs (see _climb_sign), S the other way, Space hops off.
## Mouse look stays free, so the player can stop at any height and work with
## the laser. Climbing on past the top steps onto the cap.
func _climb(delta: float) -> void:
	if not is_instance_valid(_ladder) or _ladder.get("carried") == true:
		_leave_ladder()
		return

	if _mantle_stage > 0:
		_mantle(delta)
		return

	if Input.is_action_just_pressed("jump"):
		var away: Vector3 = _ladder.side_direction(_ladder_side)
		_leave_ladder()
		velocity = away * 2.5 + Vector3.UP * 2.0
		_remount_timer = REMOUNT_DELAY
		return

	var feet: float = _ladder.feet_height(_feet())
	var vertical: float = Input.get_axis("move_backward", "move_forward") * _climb_sign()

	# Back on the floor and heading down or sideways: step off and walk away.
	var sideways: bool = absf(Input.get_axis("move_left", "move_right")) > 0.0
	if feet <= 0.05 and (vertical < 0.0 or (sideways and vertical <= 0.0)):
		_leave_ladder()
		_remount_timer = 0.25
		return

	# At the top and still going up: step onto the cap.
	if vertical > 0.0 and feet >= _ladder.max_feet_height - 0.03:
		_mantle_stage = 1
		_mantle_time = 0.0
		collision_mask &= ~LADDER_LAYER
		return

	var target_feet: float = clampf(feet + vertical * climb_speed * delta, 0.0, _ladder.max_feet_height)
	var target: Vector3 = _ladder.climb_point(target_feet, _ladder_side) + Vector3(0.0, FEET_OFFSET, 0.0)
	velocity = ((target - global_position) / maxf(delta, 0.0001)).limit_length(CLIMB_SNAP_SPEED)
	move_direction = Vector3.ZERO


## Up past the cap, then onto it. The ladder does not collide meanwhile, so
## its rails cannot snag the body on the way.
func _mantle(delta: float) -> void:
	_mantle_time += delta
	var goal: Vector3 = _ladder.cap_edge_point(_ladder_side) if _mantle_stage == 1 else _ladder.cap_point()
	goal += Vector3(0.0, FEET_OFFSET, 0.0)
	var to_goal: Vector3 = goal - global_position
	if to_goal.length() < 0.04 or _mantle_time > 1.2:
		if _mantle_stage == 1:
			_mantle_stage = 2
			_mantle_time = 0.0
		else:
			_leave_ladder()
			# Standing on the cap now; don't grab the ladder again right away,
			# and don't walk on (off the far edge) with the W still held from
			# the climb - wait until the keys are let go.
			_remount_timer = 0.3
			_hold_until_release = true
		return
	velocity = (to_goal / maxf(delta, 0.0001)).limit_length(MANTLE_SPEED)
	move_direction = Vector3.ZERO


func _leave_ladder() -> void:
	is_climbing = false
	_ladder = null
	_ladder_side = 0
	_mantle_stage = 0
	collision_mask |= LADDER_LAYER
	velocity = Vector3.ZERO
