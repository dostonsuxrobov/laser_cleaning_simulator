extends Node
## Game Flow - manages game start and complete screen.
## The job is every node in the "cleanable" group of the level.

@export var job_name: String = "The Cube"
## Seconds the level's finale plays between the last part coming clean and
## the result screen.
@export var finale_time: float = 0.0
## What the replay cameras look at. Empty = the first cleanable part.
@export var replay_focus_path: NodePath

var _parts: Array[Node3D] = []
var _complete_ui: CanvasLayer
var _pause_menu: CanvasLayer
var _initialized: bool = false

const MAX_POLL_TIME: float = 30.0
var _poll_elapsed: float = 0.0


func _ready() -> void:
	_setup_pause_menu()
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	set_process(true)


func _process(delta: float) -> void:
	if _initialized:
		set_process(false)
		return

	_poll_elapsed += delta

	_parts = _find_cleanables()

	if not _parts.is_empty():
		_initialize()
		set_process(false)
		return

	if _poll_elapsed >= MAX_POLL_TIME:
		push_warning("No cleanable found after %.0fs — running without one." % MAX_POLL_TIME)
		_initialize()
		set_process(false)


func _initialize() -> void:
	if _initialized:
		return
	_initialized = true

	if not _parts.is_empty():
		var focus: Node3D = get_node_or_null(replay_focus_path) as Node3D
		if not focus:
			focus = _parts[0]
		ReplayRecorder.setup(focus, _find_player(), _find_camera_markers())

	GameManager.set_job(_parts, job_name, finale_time)
	GameManager.job_completed.connect(_on_job_completed)
	GameManager.start_job()
	if not _parts.is_empty():
		_setup_hint_system()


func _setup_pause_menu() -> void:
	var pause_script := preload("res://ui/pause_menu.gd")
	_pause_menu = CanvasLayer.new()
	_pause_menu.set_script(pause_script)
	add_child(_pause_menu)


func _find_cleanables() -> Array[Node3D]:
	var found: Array[Node3D] = []
	for node: Node in get_tree().get_nodes_in_group("cleanable"):
		if node is Node3D:
			found.append(node)
	return found


func _find_player() -> Node3D:
	var players := get_tree().get_nodes_in_group("player")
	if players.size() > 0:
		return players[0] as Node3D
	return null


func _find_camera_markers() -> Array[Marker3D]:
	var markers: Array[Marker3D] = []
	for node: Node in get_tree().get_nodes_in_group("replay_camera_point"):
		if node is Marker3D:
			markers.append(node)
	return markers


func _on_job_completed(stats: Dictionary) -> void:
	# Clean remaining dirt (matters for ESC shortcut path where zones aren't all individually done)
	var wiped: bool = false
	for part: Node3D in _parts:
		if is_instance_valid(part) and part.has_method("clean_all"):
			part.clean_all()
			wiped = true
	if wiped:
		await RenderingServer.frame_post_draw
	_show_complete(stats)


func _show_complete(stats: Dictionary) -> void:
	var complete_script := preload("res://ui/job_complete_ui.gd")
	_complete_ui = CanvasLayer.new()
	_complete_ui.set_script(complete_script)
	add_child(_complete_ui)
	_complete_ui.show_results(stats)


func _setup_hint_system() -> void:
	var hint_script := preload("res://ui/hint_system.gd")
	var hints := CanvasLayer.new()
	hints.set_script(hint_script)
	add_child(hints)
