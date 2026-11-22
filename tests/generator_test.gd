extends "res://tests/gearworks_test.gd"
## Automated play-test of the Generator level, the game's first level.
##
##   godot --path . res://tests/generator_test.tscn
##   godot --path . res://tests/generator_test.tscn -- --shots=C:/some/folder
##
## Exits with code 0 when every check passes, 1 otherwise. Needs a real
## renderer, so do not run it with --headless. The helpers and the cleaning
## bot come from gearworks_test.gd.
##
## Checks:
##   startup   two parts, every zone named and dirty, no ladder, a dark room,
##             the player starts looking at the control box; first in the
##             level select
##   teaching  best times are kept; working on low rust brings up the Crouch
##             hint, stalling on a nearly clean zone the Dirt Vision hint; a
##             hint nobody acts on gives way; the first ding comes quickly
##   full job  a bot cleans everything with the real laser from places a
##             player can be WITHOUT a ladder: standing or crouching. Every
##             zone has to complete, and each one lights a zone lamp.
##   power-up  the last zone starts the generator: the flywheel turns, the
##             room lamps come on one after the other, the result screen
##             follows

const GENERATOR_LEVEL: String = "res://levels/generator/generator.tscn"
# Physics ticks the measured sweep spends on each spot (a tenth of a second).
const SWEEP_TICKS: int = 6


func _ready() -> void:
	_level = GENERATOR_LEVEL
	_bot_heights = [1.0, 1.5]          # crouching, standing: there is no ladder
	_bot_room = Vector2(4.1, 3.1)
	super._ready()


func _run() -> void:
	if not await _acquire():
		return
	await _test_generator_startup()
	await _test_teaching()
	await _test_generator_job()


func _test_generator_startup() -> void:
	print("startup")
	_check(Levels.ALL[0]["scene"] == GENERATOR_LEVEL, "the Generator is the first level in the level select")
	_check(_parts.size() == 2, "the job has two parts (%d found)" % _parts.size())
	var named: bool = true
	var zone_total: int = 0
	for part: Node3D in _parts:
		var zones: Dictionary = part.get_zones_state()
		zone_total += zones.size()
		for key: String in zones:
			if String(zones[key]["name"]).begins_with("Zone ") or zones[key]["completed"]:
				named = false
	_check(named and zone_total == 12, "every zone has a name and starts dirty (%d zones)" % zone_total)
	_check((_machine.get("_zone_lamp_materials") as Array).size() == zone_total and _machine.zone_lamps_lit() == 0,
		"there is a zone lamp for every zone, all of them off")
	_check(_ladder == null, "the level has no ladder")
	_check(_machine != null and not _machine.is_running(), "the generator stands still")
	var lamps_hidden: bool = true
	for light: Light3D in _machine.get("_room_lights"):
		if light.visible:
			lamps_hidden = false
	_check(lamps_hidden, "the room is dark: its lamps are off until the generator runs")

	# The first thing in front of the player is the smallest zone.
	await _physics_frames(30)
	var camera: Camera3D = get_viewport().get_camera_3d()
	var query := PhysicsRayQueryParameters3D.create(camera.global_position, camera.global_position - camera.global_basis.z * 6.0, 1)
	query.exclude = [_player.get_rid()]
	var hit: Dictionary = get_viewport().get_world_3d().direct_space_state.intersect_ray(query)
	var facing: String = ""
	if not hit.is_empty() and hit.collider.has_method("get_zone_at_position"):
		facing = String(hit.collider.get_zone_at_position(hit.position, hit.normal, hit.get("shape", -1), hit.get("face_index", -1)).get("name", ""))
	_check(facing == "Control Box", "the player starts looking at the control box (\"%s\")" % facing)
	await _shot("g01_spawn")

	_manual(true)
	_aim(Vector3(0.0, 1.5, 2.6), Vector3(0.0, 0.6, 0.0))
	await _shot("g02_front")
	_aim(Vector3(-0.4, 1.5, -2.4), Vector3(-0.2, 0.6, 0.0))
	await _shot("g03_back")
	_aim(Vector3(0.3, 2.3, 1.2), Vector3(0.2, 0.9, 0.0))
	await _shot("g04_from_above")
	_manual(false)


## [eye, target] aims of the bot that land on one zone of a part.
func _zone_jobs(part: Node3D, zone_name: String) -> Array:
	var jobs: Array = []
	for job: Array in _bot_plan(part, 1):
		if String(part.get_zone_at_position(job[1]).get("name", "")) == zone_name:
			jobs.append(job)
	return jobs


func _test_teaching() -> void:
	print("teaching")
	var generator: Node3D = _part("Generator")

	# Best times: only a faster run replaces the record.
	GameSettings.track_best_times = true
	var key: String = "test://not-a-level"
	var first: bool = GameSettings.record_time(key, 100.0)
	var slower: bool = GameSettings.record_time(key, 120.0)
	var faster: bool = GameSettings.record_time(key, 90.0)
	_check(first and not slower and faster and is_equal_approx(GameSettings.get_best_time(key), 90.0),
		"a best time is kept per level, and only a faster run replaces it")
	(GameSettings.get("_best_times") as Dictionary).erase(key)
	GameSettings.save_settings()
	GameSettings.track_best_times = false

	# Crouch: offered while the player works, standing, on rust near the floor.
	_player.set_physics_process(false)
	_player.set_process_input(false)
	_aim(Vector3(0.3, 1.5, 1.7), Vector3(0.3, 0.15, 0.45))
	await _wait(3.0)
	_check("Crouch" in _prompts_on_screen(), "looking at rust near the floor brings up the Crouch hint %s" % str(_prompts_on_screen()))
	await _shot("g04b_crouch_hint")
	await _tap("sit")
	await _wait(0.5)
	_check(not ("Crouch" in _prompts_on_screen()), "crouching puts it away")

	# The first ding. The control box is swept once, steadily, with the laser
	# at its real power: every 8 cm, a tenth of a second each. Up to two more
	# sweeps if something is left. The laser-on time is what a careful player
	# needs at the least.
	_manual(true)
	_sprayer.set("_brush_radius", 0.1)
	var lamps_before: int = _machine.zone_lamps_lit()
	var sweep: Array = _zone_jobs(generator, "Control Box")
	var ticks: int = 0
	var progress: float = 0.0
	var stall_tested: bool = false
	for attempt: int in range(3):
		for job: Array in sweep:
			generator.end_stroke()
			_aim(job[0], job[1])
			_tick(true, SWEEP_TICKS)
			_tick(false)
			ticks += SWEEP_TICKS
			await _wait(0.25)
			progress = _zone_progress(generator, "Control Box")
			if progress >= 1.0:
				break
			if not stall_tested and progress >= 0.82:
				stall_tested = true
				await _test_dirt_vision_hint(progress)
				_manual(true)
		if progress >= 1.0:
			break
	await _wait(0.6)
	var seconds: float = ticks * TICK
	_check(stall_tested, "the control box passed through 'nearly clean' on the way")
	_check(_zone_progress(generator, "Control Box") >= 1.0 and seconds <= 15.0,
		"the first ding takes about %.0f s of laser time in a steady sweep" % seconds)
	_check(_machine.zone_lamps_lit() == lamps_before + 1, "it lights the first zone lamp")

	# A hint nobody acts on gives way to the next one.
	_manual(false)
	_player.set_physics_process(false)
	_player.set_process_input(false)
	_aim(Vector3(0.0, 1.6, 2.6), Vector3(0.0, 1.6, 6.0))  # away from the machine
	var shown: Array[String] = []
	var deadline: int = Time.get_ticks_msec() + 50000
	while Time.get_ticks_msec() < deadline and shown.size() < 2:
		await _wait(0.5)
		for text: String in _prompts_on_screen():
			if not shown.has(text):
				shown.append(text)
	_check(shown.size() >= 2, "a hint nobody acts on gives way to the next one %s" % str(shown))
	_manual(false)


## Dirt Vision: offered when the player stalls on a nearly clean zone.
func _test_dirt_vision_hint(progress: float) -> void:
	_check(progress < 1.0, "the control box is nearly clean (%.0f%%)" % (progress * 100.0))
	_sprayer.set_physics_process(true)
	_aim(Vector3(0.84, 1.5, 1.5), Vector3(0.84, 1.0, 0.3))
	await _wait(6.5)
	_check("Dirt Vision" in _prompts_on_screen(), "stalling on a nearly clean zone brings up the Dirt Vision hint %s" % str(_prompts_on_screen()))
	await _tap("dirt_vision")
	DirtVision.set_enabled(false)
	await _wait(0.5)
	_check(not ("Dirt Vision" in _prompts_on_screen()), "using dirt vision puts it away")

func _test_generator_job() -> void:
	print("full job")
	var generator: Node3D = _part("Generator")
	var flywheel: Node3D = _part("Flywheel")
	var rest: Basis = flywheel.global_basis

	_manual(true)
	var lamps_before: int = _machine.zone_lamps_lit()
	var aims: int = await _bot_clean(flywheel)
	_check(flywheel.is_clean(), "full job: the bot finishes the flywheel standing or crouching (%d aims)" % aims)
	_check(_machine.zone_lamps_lit() == lamps_before + 1 and not _machine.is_running(), "its zone lamp turns green; the generator waits for the rest")
	await _wait(1.5)

	aims = await _bot_clean(generator)
	_check(generator.is_clean(), "full job: the bot finishes the generator standing or crouching (%d aims)" % aims)
	_check(GameManager.get_total_progress() > 0.999, "job progress reaches 100%")
	await _frames(10)

	print("power-up")
	_check(_machine.is_running(), "the last zone starts the generator")
	_check(_machine.zone_lamps_lit() == 12, "every zone lamp is green")
	_check(GameManager.current_state == GameManager.State.PLAYING, "the finale plays before the result screen")
	_aim(Vector3(-3.6, 2.2, 3.0), Vector3(0.6, 1.0, -0.8))
	await _wait(1.2)
	var lights: Array = _machine.get("_room_lights")
	var first: float = (lights[0] as Light3D).light_energy
	var last: float = (lights[lights.size() - 1] as Light3D).light_energy
	_check(lights.size() == 7 and first > 0.5 and last < 0.05, "the room lamps come on one after the other (first %.2f, last %.2f)" % [first, last])
	await _wait(1.0)
	var turn: float = rest.x.dot(flywheel.global_basis.x)
	_check(turn > 0.999 and not flywheel.global_basis.is_equal_approx(rest), "the flywheel turns on its shaft")
	await _wait(2.2)
	_check((lights[lights.size() - 1] as Light3D).light_energy > 0.5, "the lit door to the Gearworks comes on last")
	await _shot("g05_power_on")

	var deadline: int = Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < deadline and GameManager.current_state != GameManager.State.COMPLETED:
		await _frames(1)
	_check(GameManager.current_state == GameManager.State.COMPLETED, "the job completes after the finale")
	_check(get_node("/root/Generator/GameFlow").finale_time <= 6.0, "the finale is short")
	await _frames(30)
	_check(get_tree().paused, "the result screen is up")
	await _shot("g06_result")
