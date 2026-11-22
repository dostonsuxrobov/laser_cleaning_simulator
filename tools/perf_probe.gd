extends Node
## Measures what the Gearworks level costs to render, feature by feature.
##
##   godot --path . res://tools/perf_probe.tscn
##   godot --path . res://tools/perf_probe.tscn -- --size=1920x1080
##
## Needs a real renderer, so do not run it with --headless. Prints one line per
## variant: GPU and CPU milliseconds per frame for the main view, and the frame
## rate with the cap and vsync off.

const LEVEL: String = "res://levels/gearworks/gearworks.tscn"
const SETTLE_FRAMES: int = 40
const SAMPLE_FRAMES: int = 240

var _player: CharacterBody3D
var _pivot: Node3D
var _sprayer: Node3D
var _env: Environment
var _viewport_rid: RID
var _dark_lights: Array[Light3D] = []
var _window_light: Light3D
var _gun_meshes: Array[GeometryInstance3D] = []
var _view_set: bool = false
var _view_yaw: float = 0.0
var _view_pitch: float = 0.0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_boot.call_deferred()


func _process(_delta: float) -> void:
	if Input.mouse_mode != Input.MOUSE_MODE_VISIBLE:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	# Look around a little, as a player does: a moving gun keeps the shadow
	# maps busy, a frozen camera would hide that cost.
	if _player and _pivot and _view_set:
		var sway: float = sin(Time.get_ticks_msec() / 1000.0 * 1.3) * 0.08
		_player.rotation.y = _view_yaw + sway
		_pivot.rotation.x = _view_pitch + sway * 0.5


func _boot() -> void:
	var tree := get_tree()
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--size="):
			var parts: PackedStringArray = arg.trim_prefix("--size=").split("x")
			get_window().size = Vector2i(int(parts[0]), int(parts[1]))

	tree.current_scene = null
	var level: Node = load(LEVEL).instantiate()
	tree.root.add_child(level)
	tree.current_scene = level

	var deadline: int = Time.get_ticks_msec() + 90000
	while Time.get_ticks_msec() < deadline:
		await tree.process_frame
		_player = tree.get_first_node_in_group("player")
		_sprayer = tree.get_first_node_in_group("sprayer")
		if _player and _sprayer and GameManager.is_surface_ready():
			break
	_pivot = _player.get_node("CameraPivot")
	_player.set_physics_process(false)
	_player.set_process_input(false)
	_sprayer.set_process_input(false)

	_env = (level.get_node("WorldEnvironment") as WorldEnvironment).environment
	_window_light = level.get_node("WindowLight") as Light3D
	for light: Node in level.find_children("*", "Light3D", true, false):
		if (light as Light3D).light_energy <= 0.0:
			_dark_lights.append(light as Light3D)

	for mesh: Node in _player.find_children("*", "GeometryInstance3D", true, false):
		_gun_meshes.append(mesh as GeometryInstance3D)

	var viewport: Viewport = get_viewport()
	_viewport_rid = viewport.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(_viewport_rid, true)

	print("")
	print("GPU: %s   window: %s   dark lights: %d   max_fps: %d   vsync: %d" % [
		RenderingServer.get_video_adapter_name(), get_window().size, _dark_lights.size(),
		Engine.max_fps, DisplayServer.window_get_vsync_mode()])

	# First as the game ships (its own frame cap and vsync), then uncapped.
	_aim(Vector3(-4.6, 1.6, 3.4), Vector3(0.6, 2.3, -1.5))
	print("  %-34s %8s %8s %8s" % ["variant", "gpu ms", "cpu ms", "fps"])
	await _measure("as shipped")
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0

	var views: Dictionary = {
		"room": [Vector3(-4.6, 1.6, 3.4), Vector3(0.6, 2.3, -1.5)],
		"close": [Vector3(-2.6, 1.7, -0.2), Vector3(-1.2, 2.6, -1.5)],
	}
	for view_name: String in views:
		_aim(views[view_name][0], views[view_name][1])
		print("")
		print("VIEW %s" % view_name)
		print("  %-34s %8s %8s %8s" % ["variant", "gpu ms", "cpu ms", "fps"])
		await _run_variants(viewport)

	tree.quit(0)


func _run_variants(viewport: Viewport) -> void:
	await _measure("baseline")

	_sprayer.set("_laser_active", true)
	await _measure("baseline, laser firing")
	_sprayer.set("_laser_active", false)

	viewport.msaa_3d = Viewport.MSAA_2X
	await _measure("msaa 2x")
	viewport.msaa_3d = Viewport.MSAA_DISABLED
	await _measure("msaa off")
	viewport.msaa_3d = Viewport.MSAA_4X

	_env.ssao_enabled = false
	await _measure("ssao off")
	_env.ssao_enabled = true

	_env.volumetric_fog_enabled = false
	await _measure("volumetric fog off")
	_env.volumetric_fog_enabled = true

	_env.glow_enabled = false
	await _measure("glow off")
	_env.glow_enabled = true

	# The room lamps are hidden until the machine starts (machine.gd). This is
	# what they would cost if they were merely set to zero energy instead.
	for light: Light3D in _dark_lights:
		light.visible = true
	await _measure("unlit lamps left visible")
	for light: Light3D in _dark_lights:
		light.visible = false

	_window_light.shadow_enabled = false
	await _measure("window light shadow off")
	_window_light.shadow_enabled = true

	for mesh: GeometryInstance3D in _gun_meshes:
		mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	await _measure("gun casts no shadow")
	for mesh: GeometryInstance3D in _gun_meshes:
		mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON

	viewport.msaa_3d = Viewport.MSAA_DISABLED
	_env.ssao_enabled = false
	_env.volumetric_fog_enabled = false
	_env.glow_enabled = false
	await _measure("msaa, ssao, fog, glow off (floor)")
	viewport.msaa_3d = Viewport.MSAA_4X
	_env.ssao_enabled = true
	_env.volumetric_fog_enabled = true
	_env.glow_enabled = true


func _measure(label: String) -> void:
	var tree := get_tree()
	for i: int in range(SETTLE_FRAMES):
		await tree.process_frame
	var gpu: float = 0.0
	var cpu: float = 0.0
	var start: int = Time.get_ticks_usec()
	for i: int in range(SAMPLE_FRAMES):
		await tree.process_frame
		gpu += RenderingServer.viewport_get_measured_render_time_gpu(_viewport_rid)
		cpu += RenderingServer.viewport_get_measured_render_time_cpu(_viewport_rid)
	var seconds: float = (Time.get_ticks_usec() - start) / 1000000.0
	print("  %-34s %8.2f %8.2f %8.0f" % [label, gpu / SAMPLE_FRAMES, cpu / SAMPLE_FRAMES, SAMPLE_FRAMES / seconds])


func _aim(eye: Vector3, target: Vector3) -> void:
	var d: Vector3 = (target - eye).normalized()
	_player.global_position = eye - _pivot.position
	_view_yaw = atan2(-d.x, -d.z)
	_view_pitch = asin(clampf(d.y, -1.0, 1.0))
	_player.rotation = Vector3(0, _view_yaw, 0)
	_pivot.rotation = Vector3(_view_pitch, 0, 0)
	_view_set = true
