extends Node
## Automated play-test of the Gearworks level: several parts in one job, the
## machine waking up, and the ladder.
##
##   godot --path . res://tests/gearworks_test.tscn
##   godot --path . res://tests/gearworks_test.tscn -- --shots=C:/some/folder
##
## Exits with code 0 when every check passes, 1 otherwise. Needs a real
## renderer (the dirt mask lives on the GPU), so do not run it with --headless.
##
## Checks:
##   startup   every part bakes its surface, has named zones, starts dirty
##   laser     firing at a part cleans that part and only that part
##   menu      the pause menu lists the zones of all parts
##   ladder    E picks up, the wheel turns, LMB sets down; only two prompts;
##             both sides climbable; climbing up, stopping, stepping onto the
##             top cap, walking off it back onto the steps, climbing down,
##             hopping off; the laser shines through the rungs
##   full job  a bot cleans everything with the real laser, only from places
##             a player can be: standing, crouching, or on the ladder with
##             room for the body. Every zone of every part has to complete.
##   wake-up   a cleaned part lights its status lamp; the last one starts the
##             machine, the gears turn in mesh, and the result screen follows

const TICK: float = 1.0 / 60.0
const LEVEL: String = "res://levels/gearworks/gearworks.tscn"

var _parts: Array[Node3D] = []
var _player: CharacterBody3D
var _pivot: Node3D
var _sprayer: Node3D
var _ladder: Node3D
var _machine: Node3D
var _shots: String = ""
# What a test of another level (tests/generator_test.gd extends this script)
# changes: the level, the eye heights the bot may use, the walkable area.
var _level: String = LEVEL
var _bot_heights: Array[float] = BOT_HEIGHTS
var _bot_room: Vector2 = Vector2(6.5, 4.5)
var _checks: int = 0
var _fails: int = 0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	GameSettings.track_best_times = false  # a bot's time is not the player's record
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--shots="):
			_shots = arg.trim_prefix("--shots=")
			DirAccess.make_dir_recursive_absolute(_shots)
	_boot.call_deferred()


func _process(_delta: float) -> void:
	# Never hold the mouse hostage while the test runs.
	if Input.mouse_mode != Input.MOUSE_MODE_VISIBLE:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _boot() -> void:
	var tree := get_tree()
	tree.current_scene = null
	var level: Node = load(_level).instantiate()
	tree.root.add_child(level)
	tree.current_scene = level

	await _run()

	print("")
	print("RESULT: %d checks, %d failed" % [_checks, _fails])
	tree.paused = false
	tree.quit(1 if _fails > 0 else 0)


func _run() -> void:
	if not await _acquire():
		return
	await _test_startup()
	await _test_laser()
	await _test_pause_menu()
	await _test_crouch()
	await _test_ladder()
	await _test_wake_up()

# =============================================================================
# HELPERS
# =============================================================================

func _check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("  PASS  " + what)
	else:
		_fails += 1
		print("  FAIL  " + what)


func _frames(n: int) -> void:
	for i: int in range(n):
		await get_tree().process_frame


func _physics_frames(n: int) -> void:
	for i: int in range(n):
		await get_tree().physics_frame


func _acquire() -> bool:
	var tree := get_tree()
	var deadline: int = Time.get_ticks_msec() + 90000
	var ready: bool = false
	while Time.get_ticks_msec() < deadline and not ready:
		await tree.process_frame
		_player = tree.get_first_node_in_group("player")
		_sprayer = tree.get_first_node_in_group("sprayer")
		_ladder = tree.get_first_node_in_group("ladder")
		_parts = GameManager.get_parts()
		ready = _player != null and _sprayer != null and _parts.size() > 0 and GameManager.is_surface_ready()
	_check(ready, "level loads and every surface bake finishes")
	if not ready:
		return false
	_pivot = _player.get_node("CameraPivot")
	_machine = tree.current_scene.get_node_or_null("Machine")
	return true


## Takes over the camera: the test places the player and ticks the sprayer.
func _manual(on: bool) -> void:
	_player.set_physics_process(not on)
	_player.set_process_input(not on)
	_sprayer.set_physics_process(not on)
	_sprayer.set_process_input(not on)


func _aim(eye: Vector3, target: Vector3) -> void:
	var d: Vector3 = (target - eye).normalized()
	_player.global_position = eye - _pivot.position
	_player.rotation = Vector3(0, atan2(-d.x, -d.z), 0)
	_pivot.rotation = Vector3(asin(clampf(d.y, -1.0, 1.0)), 0, 0)
	_player.force_update_transform()
	_pivot.force_update_transform()


func _tick(firing: bool, n: int = 1) -> void:
	_sprayer.set("_laser_active", firing)
	for i: int in range(n):
		_sprayer.call("_physics_process", TICK)


func _shot(label: String) -> void:
	if _shots == "":
		return
	await _frames(3)
	get_viewport().get_texture().get_image().save_png(_shots.path_join(label + ".png"))


## Presses and releases an action the way a key press does (with an event,
## so _input / _unhandled_input handlers see it).
func _tap(action: String) -> void:
	for pressed: bool in [true, false]:
		var event := InputEventAction.new()
		event.action = action
		event.pressed = pressed
		Input.parse_input_event(event)
		await _physics_frames(2)


func _wait(seconds: float) -> void:
	await get_tree().create_timer(seconds).timeout


# -- cleaning bot -------------------------------------------------------------
# Eye heights a player can take: crouching, standing, then up the ladder.
const BOT_HEIGHTS: Array[float] = [1.0, 1.5, 1.85, 2.2, 2.55, 2.9, 3.25, 3.6, 3.95, 4.3, 4.65, 4.95]
const BOT_DISTANCES: Array[float] = [0.7, 1.2, 1.8, 2.4]
const BOT_DIRECTIONS: int = 12
const BOT_MAX_DISTANCE: float = 2.6

var _bot_spots: Dictionary = {}
var _bot_stand: CapsuleShape3D
var _bot_crouch: CapsuleShape3D


## Cleans one part the way a player has to: with the sprayer, from eye
## positions where a body fits (on the floor, crouched, or up the ladder).
## Returns the number of aims it took. Up to three passes over what is left.
func _bot_clean(part: Node3D) -> int:
	var normal_intensity: float = _sprayer.laser_intensity
	_sprayer.laser_intensity = normal_intensity * 5.0  # only shortens the run
	_sprayer.set("_brush_radius", 0.1)
	var total: int = 0
	for attempt: int in range(3):
		if part.is_clean():
			break
		var jobs: Array = _bot_plan(part, 2 + attempt)
		var count: int = 0
		for job: Array in jobs:
			part.end_stroke()
			_aim(job[0], job[1])
			_tick(true, 3)
			count += 1
			if count % 12 == 0:
				await get_tree().process_frame
		_tick(false)
		total += jobs.size()
		await _wait(1.0)
	_sprayer.laser_intensity = normal_intensity
	if not part.is_clean():
		var zones: Dictionary = part.get_zones_state()
		for key: String in zones:
			if not zones[key]["completed"]:
				print("        zone %s stuck at %.1f%%" % [zones[key]["name"], zones[key]["progress"] * 100.0])
	return total


## [eye, target] pairs covering every 8 cm of the part's remaining dirt.
func _bot_plan(part: Node3D, eyes_per_target: int) -> Array:
	var space := get_viewport().get_world_3d().direct_space_state
	var pos_img: Image = part.get("_position_image")
	var nrm_img: Image = part.get("_normal_image")
	var size: int = pos_img.get_width()
	var pos: PackedFloat32Array = pos_img.get_data().to_float32_array()
	var nrm: PackedFloat32Array = nrm_img.get_data().to_float32_array()
	var dirt_img: Image = part.get_dirt_image()
	dirt_img.convert(Image.FORMAT_RF)
	var dirt: PackedFloat32Array = dirt_img.get_data().to_float32_array()
	var xform: Transform3D = part.global_transform

	var seen: Dictionary = {}
	var jobs: Array = []
	for i: int in range(size * size):
		if dirt[i] < 0.5 or pos[i * 4 + 3] < 0.5:
			continue
		var target: Vector3 = xform * Vector3(pos[i * 4], pos[i * 4 + 1], pos[i * 4 + 2])
		var voxel := Vector3i((target / 0.08).floor())
		if seen.has(voxel):
			continue
		seen[voxel] = true
		var normal: Vector3 = (xform.basis * Vector3(nrm[i * 4], nrm[i * 4 + 1], nrm[i * 4 + 2])).normalized()

		var candidates: Array = []
		for h: float in _bot_heights:
			var dy: float = h - target.y
			if absf(dy) > BOT_MAX_DISTANCE:
				continue
			for d: int in range(-1, BOT_DISTANCES.size()):
				var dist: float = 0.0 if d < 0 else BOT_DISTANCES[d]
				var steps: int = 1 if d < 0 else BOT_DIRECTIONS
				for k: int in range(steps):
					var a: float = TAU * k / BOT_DIRECTIONS
					var eye := Vector3(snappedf(target.x + cos(a) * dist, 0.1), h, snappedf(target.z + sin(a) * dist, 0.1))
					var to_eye: Vector3 = eye - target
					var length: float = to_eye.length()
					if length < 0.35 or length > BOT_MAX_DISTANCE:
						continue
					var facing: float = normal.dot(to_eye / length)
					if facing >= 0.2:
						candidates.append([facing - length * 0.05, eye])
		candidates.sort_custom(func(p: Array, q: Array) -> bool: return p[0] > q[0])

		var used: int = 0
		var tried: int = 0
		for candidate: Array in candidates:
			var eye: Vector3 = candidate[1]
			if absf(eye.x) > _bot_room.x or absf(eye.z) > _bot_room.y or not _bot_spot_free(space, eye):
				continue
			tried += 1
			if tried > 24:
				break
			var query := PhysicsRayQueryParameters3D.create(eye, eye + (target - eye) * 1.05, 1)
			query.exclude = [_player.get_rid()]
			var hit: Dictionary = space.intersect_ray(query)
			if hit.is_empty() or hit.collider != part or (hit.position as Vector3).distance_to(target) > 0.03:
				continue
			jobs.append([eye, target])
			used += 1
			if used >= eyes_per_target:
				break
	return jobs


## Room for the player's body with the eyes at `eye`? (Same rule as tools/reach_tool.gd.)
func _bot_spot_free(space: PhysicsDirectSpaceState3D, eye: Vector3) -> bool:
	var key := Vector3i(roundi(eye.x * 10.0), roundi(eye.y * 100.0), roundi(eye.z * 10.0))
	if _bot_spots.has(key):
		return _bot_spots[key]
	if not _bot_stand:
		_bot_stand = CapsuleShape3D.new()
		_bot_stand.radius = 0.3
		_bot_stand.height = 1.7
		_bot_crouch = CapsuleShape3D.new()
		_bot_crouch.radius = 0.3
		_bot_crouch.height = 0.8
	var free: bool
	if eye.y < 1.4:
		free = _bot_capsule_free(space, _bot_crouch, Vector3(eye.x, 0.5, eye.z))
	else:
		free = _bot_capsule_free(space, _bot_stand, Vector3(eye.x, eye.y - 0.6, eye.z))
		if free and eye.y > 1.6:
			free = _bot_capsule_free(space, _bot_stand, Vector3(eye.x, 0.95, eye.z))
	_bot_spots[key] = free
	return free


func _bot_capsule_free(space: PhysicsDirectSpaceState3D, shape: Shape3D, center: Vector3) -> bool:
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = shape
	query.transform = Transform3D(Basis.IDENTITY, center)
	query.collision_mask = 1
	query.exclude = [_player.get_rid()]
	return space.intersect_shape(query, 1).is_empty()


func _zone_progress(part: Node3D, zone_name: String) -> float:
	var zones: Dictionary = part.get_zones_state()
	for key: String in zones:
		if zones[key]["name"] == zone_name:
			return zones[key]["progress"]
	return -1.0


func _part(part_name: String) -> Node3D:
	for part: Node3D in _parts:
		if String(part.name) == part_name:
			return part
	return null

# =============================================================================
# TESTS
# =============================================================================

func _test_startup() -> void:
	print("startup")
	_check(_parts.size() == 4, "the job has four parts (%d found)" % _parts.size())
	var named: bool = true
	var zone_total: int = 0
	for part: Node3D in _parts:
		var zones: Dictionary = part.get_zones_state()
		zone_total += zones.size()
		for key: String in zones:
			if String(zones[key]["name"]).begins_with("Zone ") or zones[key]["completed"]:
				named = false
		if part.get_surface_area() < 1.0:
			named = false
	_check(named and zone_total >= 40, "every zone has a name and starts dirty (%d zones)" % zone_total)
	_check(GameManager.get_total_progress() < 0.001, "job progress starts at 0%")
	_check(_machine != null and not _machine.is_running(), "the machine stands still")
	var lamps_hidden: bool = true
	for light: Light3D in _machine.get("_room_lights"):
		if light.visible:
			lamps_hidden = false
	_check(lamps_hidden, "the unlit room lamps cost nothing: they are hidden until the machine runs")
	await _shot("01_spawn")

	_manual(true)
	_aim(Vector3(-1.4, 1.6, 4.2), Vector3(0.6, 2.4, -1.5))
	await _shot("02_front")
	_aim(Vector3(-5.2, 2.4, -1.4), Vector3(-1.2, 2.9, -1.5))
	await _shot("03_gear_face")
	_aim(Vector3(1.2, 1.6, 1.6), Vector3(3.7, 1.6, -0.6))
	await _shot("04_boiler")
	_aim(Vector3(0.2, 1.5, 1.4), Vector3(-1.2, 1.7, -0.2))
	await _shot("05_drive_gear")
	_manual(false)


func _test_laser() -> void:
	print("laser")
	_manual(true)
	var boiler: Node3D = _part("Boiler")
	var others_before: float = 0.0
	for part: Node3D in _parts:
		if part != boiler:
			others_before += part.get_total_progress()

	# Sweep the laser over the boiler's front wall.
	var eye := Vector3(3.7, 1.5, 1.0)
	for i: int in range(240):
		var sweep: float = float(i) / 240.0
		_aim(eye, Vector3(3.0 + 1.4 * sweep, 2.0 + 0.25 * sin(sweep * 40.0), -0.6))
		_tick(true)
		if i % 4 == 0:
			await _frames(1)
	await _shot("06_boiler_cleaning")
	_tick(false)
	await _wait(0.8)

	var others_after: float = 0.0
	for part: Node3D in _parts:
		if part != boiler:
			others_after += part.get_total_progress()
	_check(boiler.get_total_progress() > 0.002, "the laser cleans the part it hits (boiler at %.1f%%)" % (boiler.get_total_progress() * 100.0))
	_check(absf(others_after - others_before) < 0.0005, "the other parts stay untouched")
	_check(GameManager.get_total_progress() > 0.0005, "job progress moves")

	# Dirt vision covers every part at once.
	_aim(Vector3(-4.6, 1.6, 3.4), Vector3(0.3, 2.4, -1.5))
	DirtVision.set_enabled(true)
	await _frames(3)
	var all_on: bool = true
	for part: Node3D in _parts:
		if not part.is_dirt_vision_on():
			all_on = false
	_check(all_on, "dirt vision shows the dirt of every part")
	await _shot("06a_dirt_vision")
	DirtVision.set_enabled(false)
	await _frames(2)
	_manual(false)


func _test_pause_menu() -> void:
	print("pause menu")
	await _escape()
	var paused: bool = get_tree().paused
	var rows: int = 0
	var headers: int = 0
	for label: Node in get_tree().current_scene.find_children("*", "Label", true, false):
		var text: String = (label as Label).text
		if text in ["Upper Teeth", "Drive Shaft", "Stand Front", "Smoke Stack", "Plinth"]:
			rows += 1
		if text in ["BIG GEAR", "DRIVE GEAR", "SUPPORTS", "BOILER"]:
			headers += 1
	_check(paused, "ESC opens the pause menu")
	_check(rows == 5 and headers == 4, "it lists the zones of every part under the part's name")
	_check(_prompts_visible().is_empty(), "no hint or prompt shows through the pause menu %s" % str(_prompts_visible()))
	var clock: float = GameManager.play_time
	await _wait(0.6)
	_check(clock > 0.0 and is_equal_approx(GameManager.play_time, clock), "the job clock runs, and stands still in the pause menu (%.2f s)" % clock)
	await _shot("06b_pause_menu")
	await _escape()
	_check(not get_tree().paused, "ESC closes it again")


## Standing up needs headroom: under a low part the player stays crouched.
func _test_crouch() -> void:
	print("crouch")
	_manual(true)
	_aim(Vector3(-4.6, 1.5, 3.4), Vector3(-4.6, 1.5, 0.0))
	_manual(false)
	Input.action_press("sit")
	await _physics_frames(6)
	_check(_player.is_sitting, "C crouches")
	# A beam just above the crouched player's head.
	var beam := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1.2, 0.2, 1.2)
	shape.shape = box
	beam.add_child(shape)
	get_tree().current_scene.add_child(beam)
	beam.global_position = _player.global_position + Vector3(0.0, 0.25, 0.0)
	await _physics_frames(3)
	Input.action_release("sit")
	await _physics_frames(6)
	_check(_player.is_sitting, "under a low part the player stays crouched after letting go")
	beam.queue_free()
	await _physics_frames(6)
	_check(not _player.is_sitting, "with room above, the player stands up again")


## A mouse button click (press + release), as the player would do it.
func _click(button: MouseButton) -> void:
	for pressed: bool in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = button
		event.pressed = pressed
		event.position = get_viewport().get_visible_rect().size * 0.5
		Input.parse_input_event(event)
		await _physics_frames(3)


## The ladder's prompt as "[icon] text", e.g. "[E] Pick up" ("" when hidden).
func _prompt_text() -> String:
	var panel: PromptPanel = _ladder.get("_prompt")
	if not panel or not panel.is_showing():
		return ""
	var icons: Dictionary = {PromptPanel.KEY_E: "[E] ", PromptPanel.LMB: "[LMB] ", "": ""}
	return str(icons.get(panel.get_icon_path(), "[?] ")) + panel.get_text()


## Where the prompt boxes currently on screen sit: the centre of each.
func _prompt_spots() -> Array[Vector2]:
	var spots: Array[Vector2] = []
	var stack: Array[Node] = [get_tree().root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		stack.append_array(node.get_children())
		if node is PromptPanel and (node as PromptPanel).is_showing():
			spots.append((node as PromptPanel).get_global_rect().get_center())
	return spots


## Prompt boxes that are actually drawn right now, as their text.
func _prompts_visible() -> Array[String]:
	var shown: Array[String] = []
	var stack: Array[Node] = [get_tree().root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		stack.append_array(node.get_children())
		var panel := node as PromptPanel
		if panel and panel.is_visible_in_tree() and panel.modulate.a > 0.01:
			shown.append(panel.get_text())
	return shown


## Every prompt box currently on screen, as its text.
func _prompts_on_screen() -> Array[String]:
	var shown: Array[String] = []
	var stack: Array[Node] = [get_tree().root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		stack.append_array(node.get_children())
		if node is PromptPanel and (node as PromptPanel).is_showing():
			shown.append((node as PromptPanel).get_text())
	return shown


## UI controls that would catch a click at the screen centre - where the mouse
## sits while it is captured - before the game sees it.
func _controls_catching_centre_clicks() -> Array[String]:
	var centre: Vector2 = get_viewport().get_visible_rect().size * 0.5
	var found: Array[String] = []
	var stack: Array[Node] = [get_tree().root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		stack.append_array(node.get_children())
		var control := node as Control
		if control and control.is_visible_in_tree() and control.mouse_filter != Control.MOUSE_FILTER_IGNORE 				and control.get_global_rect().has_point(centre):
			found.append(str(control.get_path()))
	return found


func _feet_on_ladder() -> float:
	return _ladder.feet_height(_player.global_position - Vector3(0.0, 0.9, 0.0))


func _face(direction: Vector3) -> void:
	_player.rotation = Vector3(0, atan2(-direction.x, -direction.z), 0)
	_pivot.rotation = Vector3.ZERO


func _escape() -> void:
	for pressed: bool in [true, false]:
		var event := InputEventAction.new()
		event.action = "ui_cancel"
		event.pressed = pressed
		Input.parse_input_event(event)
		await _frames(3)


func _test_ladder() -> void:
	print("ladder")
	_check(_ladder != null, "the level has a ladder")
	if not _ladder:
		return
	var start: Vector3 = _ladder.global_position

	# One prompt at a time: start the tutorial hints afresh, look away from
	# the ladder until a hint is up, then look at the ladder.
	var hint_script: GDScript = load("res://ui/hint_system.gd")
	for node: Node in get_tree().current_scene.find_children("*", "CanvasLayer", true, false):
		if node.get_script() == hint_script:
			node.queue_free()
	await _frames(2)
	hint_script.set("_known", {})
	var hints := CanvasLayer.new()
	hints.set_script(hint_script)
	get_tree().current_scene.add_child(hints)
	_manual(true)
	_aim(start + Vector3(2.2, 1.5, 0.0), start + Vector3(2.2, 1.5, 3.0))
	_manual(false)
	await _wait(2.5)
	var before_look: Array[String] = _prompts_on_screen()
	_check(before_look.size() == 1, "a tutorial hint is up (%s)" % str(before_look))
	var hint_spots: Array[Vector2] = _prompt_spots()

	# Pick up: stand in front of the ladder and press E.
	_manual(true)
	_aim(start + Vector3(2.2, 1.5, 0.0), start + Vector3(0.3, 1.4, 0.0))
	_manual(false)
	await _physics_frames(4)
	_check(_ladder.get("_aimed_at") == true, "looking at the ladder offers to pick it up")
	_check(_prompt_text() == "[E] Pick up", "the prompt says just that (\"%s\")" % _prompt_text())
	var on_look: Array[String] = _prompts_on_screen()
	_check(on_look == ["Pick up"], "only one prompt at a time: the hint steps aside (%s)" % str(on_look))
	var ladder_spots: Array[Vector2] = _prompt_spots()
	var same_spot: bool = hint_spots.size() == 1 and ladder_spots.size() == 1 \
			and hint_spots[0].distance_to(ladder_spots[0]) < 2.0
	_check(same_spot, "every prompt sits in the one spot (hint %s, ladder %s)" % [str(hint_spots), str(ladder_spots)])
	await _shot("07a_one_prompt")
	_manual(true)
	_aim(start + Vector3(2.2, 1.5, 0.0), start + Vector3(2.2, 1.5, 3.0))
	_manual(false)
	await _wait(1.0)
	_check(_prompts_on_screen() == before_look, "looking away, the hint comes back (%s)" % str(_prompts_on_screen()))
	hints.queue_free()
	_manual(true)
	_aim(start + Vector3(2.2, 1.5, 0.0), start + Vector3(0.3, 1.4, 0.0))
	_manual(false)
	await _physics_frames(4)
	await _tap("interact")
	_check(_ladder.carried, "E picks the ladder up")

	# Carry it to the boiler's front wall; the mouse wheel turns it.
	_manual(true)
	_aim(Vector3(3.7, 1.5, 3.2), Vector3(3.7, 0.0, 1.0))
	_manual(false)
	await _physics_frames(6)
	var yaw_before: float = _ladder.global_rotation.y
	var brush_before: float = _sprayer.get("_brush_radius")
	await _click(MOUSE_BUTTON_WHEEL_UP)
	await _physics_frames(2)
	var turned: float = rad_to_deg(angle_difference(yaw_before, _ladder.global_rotation.y))
	_check(absf(turned - 15.0) < 0.5, "the mouse wheel turns the ladder (%.1f degrees per notch)" % turned)
	_check(is_equal_approx(brush_before, _sprayer.get("_brush_radius")), "...and leaves the laser's brush size alone")
	await _click(MOUSE_BUTTON_WHEEL_DOWN)
	await _physics_frames(2)
	await _shot("07_ladder_preview")
	_check(_ladder.get("_spot_valid") == true, "a free spot on the floor is accepted")
	_check(_prompt_text() == "[LMB] Place", "the prompt says how to place it (\"%s\")" % _prompt_text())
	var preview: Vector3 = _ladder.global_position

	# Left click sets it down - and does not fire the laser. The click comes
	# at the screen centre, where a captured mouse is.
	var catching: Array[String] = _controls_catching_centre_clicks()
	_check(catching.is_empty(), "no UI at the screen centre swallows clicks %s" % str(catching))
	var progress_before: float = GameManager.get_total_progress()
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	press.position = get_viewport().get_visible_rect().size * 0.5
	press.global_position = press.position
	Input.parse_input_event(press)
	await _physics_frames(20)
	_check(not _ladder.carried and _ladder.global_position.distance_to(start) > 2.0, "left click sets the ladder down at the new spot")
	_check(_ladder.global_position.distance_to(preview) < 0.05, "it stands where the preview showed")
	_check(_sprayer.get("_left_blocked") == true, "the click that places the ladder does not fire the laser")
	var release := InputEventMouseButton.new()
	release.button_index = MOUSE_BUTTON_LEFT
	release.pressed = false
	release.position = press.position
	release.global_position = press.position
	Input.parse_input_event(release)
	await _physics_frames(3)
	_check(_sprayer.get("_left_blocked") == false, "once the button is let go, it fires again")
	await _wait(0.4)
	_check(absf(GameManager.get_total_progress() - progress_before) < 0.0005, "nothing was cleaned by that click")

	# A spot under the main axle is refused: the ladder would stand in it.
	await _physics_frames(6)
	await _tap("interact")
	_manual(true)
	_aim(Vector3(0.8, 1.5, 1.5), Vector3(0.8, 0.0, -1.5))
	_manual(false)
	await _physics_frames(6)
	_check(_ladder.carried and _ladder.get("_spot_valid") == false, "a spot blocked by the machine is refused")
	_check(_prompt_text() == "", "a blocked spot shows no prompt, only the red preview")
	await _shot("07b_ladder_blocked")
	_manual(true)
	_aim(Vector3(3.7, 1.5, 3.2), Vector3(3.7, 0.0, 1.0))
	_manual(false)
	await _physics_frames(6)
	await _tap("interact")
	_check(not _ladder.carried, "and it can be set down again on free floor (E works too)")

	# Both sides have steps.
	var back_foot: Vector3 = _ladder.climb_point(0.0, -1) + _ladder.side_direction(-1) * 0.2
	_check(_ladder.mount_side(back_foot, -_ladder.side_direction(-1)) == -1
			and _ladder.mount_side(_ladder.climb_point(0.0, 1) + _ladder.side_direction(1) * 0.2, -_ladder.side_direction(1)) == 1,
			"either side of the ladder can be climbed")

	# Climb: walk to a side, face the ladder, hold W.
	var side: int = 1
	_player.global_position = _ladder.climb_point(0.0, side) + Vector3(0.0, 0.9, 0.0) + _ladder.side_direction(side) * 0.2
	_face(-_ladder.side_direction(side))
	_player.velocity = Vector3.ZERO
	await _physics_frames(10)
	var floor_y: float = _player.global_position.y
	Input.action_press("move_forward")
	await _physics_frames(60)
	_check(_player.is_climbing, "holding W at the foot of the ladder starts the climb")
	var mid_y: float = _player.global_position.y
	_check(mid_y > floor_y + 1.0, "the player rises (%.2f m in one second)" % (mid_y - floor_y))
	Input.action_release("move_forward")
	await _physics_frames(30)
	_check(_player.is_climbing and absf(_player.global_position.y - mid_y) < 0.08, "letting go holds the height")
	_check(_prompt_text() == "", "no prompts while climbing")

	# Up to the top step.
	Input.action_press("move_forward")
	for i: int in range(200):
		await _physics_frames(1)
		if _feet_on_ladder() >= _ladder.max_feet_height - 0.12:
			break
	Input.action_release("move_forward")
	await _physics_frames(10)
	var top_y: float = _player.global_position.y
	_check(_player.is_climbing and top_y - floor_y > 3.2, "the climb reaches the top step (%.2f m up)" % (top_y - floor_y))

	# From up here the laser reaches the dome through the rungs.
	var boiler: Node3D = _part("Boiler")
	var before: float = _zone_progress(boiler, "Dome Front")
	_sprayer.set_physics_process(false)
	_player.set_process_input(false)
	for i: int in range(120):
		_pivot.rotation = Vector3(-0.62 - 0.3 * i / 120.0, 0.12 * sin(i * 0.4), 0)
		_pivot.force_update_transform()
		_tick(true)
		if i % 4 == 0:
			await _frames(1)
	await _shot("08_ladder_laser")
	_tick(false)
	await _wait(0.8)
	_pivot.rotation = Vector3.ZERO
	_sprayer.set_physics_process(true)
	_player.set_process_input(true)
	var after: float = _zone_progress(boiler, "Dome Front")
	_check(after > before + 0.003, "the laser works from the ladder, through the rungs (dome %.1f%% -> %.1f%%)" % [before * 100.0, after * 100.0])

	# Keep climbing: the player steps onto the top cap.
	Input.action_press("move_forward")
	await _physics_frames(90)
	Input.action_release("move_forward")
	await _physics_frames(30)
	var cap_feet: float = _feet_on_ladder()
	_check(not _player.is_climbing and _player.is_on_floor() and absf(cap_feet - _ladder.top_height()) < 0.08,
			"climbing on past the top puts the player on the top cap, and holding W does not walk them off it (feet %.2f m up)" % cap_feet)
	await _shot("09_ladder_cap")

	# Turn around and walk off the edge: the player takes hold of the steps
	# again, facing away from the ladder, and W now takes them down.
	_face(_ladder.side_direction(side))
	Input.action_press("move_forward")
	var grabbed: bool = false
	for i: int in range(60):
		await _physics_frames(1)
		if _player.is_climbing:
			grabbed = true
			break
	_check(grabbed, "walking off the cap's stepped edge takes hold of the ladder")
	await _physics_frames(40)
	Input.action_release("move_forward")
	var down_feet: float = _feet_on_ladder()
	_check(_player.is_climbing and down_feet < _ladder.max_feet_height - 0.5,
			"facing away, W climbs down (feet %.2f m up)" % down_feet)

	# Facing the ladder again, S goes down too.
	_face(-_ladder.side_direction(side))
	var s_from: float = _feet_on_ladder()
	Input.action_press("move_backward")
	await _physics_frames(20)
	Input.action_release("move_backward")
	_check(_feet_on_ladder() < s_from - 0.3, "S climbs down")

	Input.action_press("jump")
	await _physics_frames(2)
	Input.action_release("jump")
	await _physics_frames(90)
	_check(not _player.is_climbing and _player.is_on_floor(), "Space hops off and the player lands on the floor")


func _test_wake_up() -> void:
	print("wake-up")
	var big: Node3D = _part("BigGear")
	var drive: Node3D = _part("DriveGear")
	var big_rest: Basis = big.global_basis
	var drive_rest: Basis = drive.global_basis

	# Clean one part: its lamp turns green, the machine waits.
	_manual(true)
	var aims: int = await _bot_clean(drive)
	_check(drive.is_clean(), "full job: the bot finishes the drive gear from reachable positions (%d aims)" % aims)
	_check(drive.is_clean() and not _machine.is_running(), "one clean part does not start the machine")
	DirtVision.set_enabled(true)
	await _frames(3)
	_check(not drive.is_dirt_vision_on() and _part("BigGear").is_dirt_vision_on(), "in dirt vision a finished part shows as it is, the rest see-through")
	_aim(Vector3(-0.2, 1.6, 2.6), Vector3(-1.2, 2.2, -0.8))
	await _shot("09b_one_part_done")
	DirtVision.set_enabled(false)
	_check(GameManager.current_state == GameManager.State.PLAYING, "the job goes on")
	var lamps: Array = _machine.get("_lamp_materials")
	_check(lamps.size() == 4 and (lamps[1] as StandardMaterial3D).emission.g > 0.8 and (lamps[0] as StandardMaterial3D).emission.g < 0.5,
		"its status lamp turns green, the others stay red")
	await _wait(1.5)
	_check(drive.global_basis.is_equal_approx(drive_rest), "after its jolt the gear rests in mesh again")

	for part: Node3D in _parts:
		if part == drive:
			continue
		aims = await _bot_clean(part)
		_check(part.is_clean(), "full job: the bot finishes %s from reachable positions (%d aims)" % [part.get_part_label(), aims])
	_check(GameManager.get_total_progress() > 0.999, "job progress reaches 100%")
	await _frames(10)
	_check(_machine.is_running(), "the last clean part starts the machine")
	var lamps_lit: bool = true
	for light: Light3D in _machine.get("_room_lights"):
		if not light.visible:
			lamps_lit = false
	_check(lamps_lit and (_machine.get("_room_lights") as Array).size() == 5, "the room lamps switch on with the machine")
	_check(GameManager.current_state == GameManager.State.PLAYING, "the finale plays before the result screen")
	_manual(true)
	_aim(Vector3(-4.6, 1.6, 3.4), Vector3(0.3, 2.4, -1.5))
	await _wait(4.0)
	await _shot("10_running")

	var big_turn: float = big_rest.x.dot(big.global_basis.x)
	var big_angle: float = big_rest.y.signed_angle_to(big.global_basis.y, big_rest.x)
	var drive_angle: float = drive_rest.y.signed_angle_to(drive.global_basis.y, drive_rest.x)
	_check(absf(big_angle) > 0.02 and big_turn > 0.999, "the big gear turns on its axle (%.1f degrees so far)" % rad_to_deg(big_angle))
	_check(absf(wrapf(drive_angle + big_angle * 2.5, -PI, PI)) < 0.01, "the drive gear turns the other way, 2.5 times as fast")

	var deadline: int = Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < deadline and GameManager.current_state != GameManager.State.COMPLETED:
		await _frames(1)
	_check(GameManager.current_state == GameManager.State.COMPLETED, "the job completes after the finale")
	await _frames(30)
	_check(get_tree().paused or Input.mouse_mode == Input.MOUSE_MODE_VISIBLE, "the result screen is up")
	await _shot("11_result")

	# The machine is the reward: it keeps turning behind the result screen.
	var result_ui: Node = null
	for node: Node in get_tree().current_scene.get_node("GameFlow").get_children():
		if node.has_method("show_results"):
			result_ui = node
	var before: Basis = big.global_basis
	await _wait(1.0)
	_check(get_tree().paused and not big.global_basis.is_equal_approx(before), "the machine keeps turning behind the result screen")
	_check(GameManager.play_time > 1.0, "the result shows time spent cleaning (%.0f s)" % GameManager.play_time)
	if not result_ui:
		_check(false, "the result screen can be found")
		return

	# Look around: the screen steps aside, ESC brings it back.
	result_ui.call("_on_look_pressed")
	await _frames(20)
	_check(not get_tree().paused and result_ui.call("is_roaming"), "LOOK AROUND puts the result screen away and the game runs on")
	_check(_prompts_visible() == ["Results"], "the one prompt says how to get back %s" % str(_prompts_visible()))
	await _shot("12_look_around")
	await _escape()
	_check(get_tree().paused and not result_ui.call("is_roaming"), "ESC brings the result screen back")
