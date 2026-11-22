extends CanvasLayer
## Job complete screen - time, best time, timelapse.
## The game is paused while it is up. "LOOK AROUND" puts the screen away so
## the player can walk through the finished level; ESC brings it back.

const REPLAY_SPEED_MULTIPLIER: float = 3.0
## Above the HUD and every prompt.
const SCREEN_LAYER: int = 20
const GREEN := Color(0.3, 1.0, 0.3)

var _overlay: ColorRect
var _replay_rect: TextureRect
var _time_label: Label
var _title_label: Label
var _replay_progress: ProgressBar
var _replay_time_label: Label
var _prompt: PromptPanel

var _replay_frame_count: int = 0
var _replay_index: int = 0
var _replay_speed: float = 1.0
var _replay_timer: float = 0.0
var _is_replaying: bool = false
var _replay_texture: ImageTexture
var _replay_duration: float = 0.0
var _actual_time: float = 0.0
var _loop_tween: Tween
var _roaming: bool = false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	layer = SCREEN_LAYER


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_cleanup()


func _exit_tree() -> void:
	PromptPanel.set_claim(self, false)


func _cleanup() -> void:
	_is_replaying = false
	if _loop_tween and _loop_tween.is_valid():
		_loop_tween.kill()
		_loop_tween = null


func show_results(stats: Dictionary) -> void:
	_replay_frame_count = ReplayRecorder.get_frame_count()
	_actual_time = stats.get("time", 0.0)

	_replay_duration = _actual_time / REPLAY_SPEED_MULTIPLIER
	_replay_duration = max(_replay_duration, 1.0)

	if _replay_frame_count > 0:
		_replay_speed = float(_replay_frame_count) / _replay_duration
		_replay_speed = max(_replay_speed, 1.0)

	get_tree().paused = true
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

	_setup_ui(stats)
	_prompt = PromptPanel.add_to(self)

	# Use tween instead of SceneTreeTimer — auto-freed with this node
	var start_tween := create_tween()
	start_tween.set_pause_mode(Tween.TWEEN_PAUSE_PROCESS)
	start_tween.tween_callback(_start_replay).set_delay(0.5)


## ESC while looking around brings the screen back.
func _input(event: InputEvent) -> void:
	if _roaming and event.is_action_pressed("ui_cancel"):
		_show_screen()
		get_viewport().set_input_as_handled()


func _setup_ui(stats: Dictionary) -> void:
	_overlay = ColorRect.new()
	_overlay.color = Color(0.0, 0.0, 0.0, 0.72)
	_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(_overlay)

	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 40)
	margin.add_theme_constant_override("margin_right", 40)
	margin.add_theme_constant_override("margin_top", 30)
	margin.add_theme_constant_override("margin_bottom", 30)
	_overlay.add_child(margin)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 12)
	vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	margin.add_child(vbox)

	_title_label = Label.new()
	_title_label.text = "JOB COMPLETE"
	_title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_title_label.add_theme_font_size_override("font_size", 42)
	_title_label.add_theme_color_override("font_color", GREEN)
	vbox.add_child(_title_label)

	var job_label := Label.new()
	job_label.text = stats.get("job_name", "Unknown")
	job_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	job_label.add_theme_font_size_override("font_size", 20)
	job_label.add_theme_color_override("font_color", Color(0.7, 0.7, 0.7))
	vbox.add_child(job_label)

	var replay_container := CenterContainer.new()
	replay_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vbox.add_child(replay_container)

	var replay_vbox := VBoxContainer.new()
	replay_vbox.add_theme_constant_override("separation", 8)
	replay_container.add_child(replay_vbox)

	var replay_label := Label.new()
	replay_label.text = "TIMELAPSE (%.0fx SPEED)" % REPLAY_SPEED_MULTIPLIER
	replay_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	replay_label.add_theme_font_size_override("font_size", 14)
	replay_label.add_theme_color_override("font_color", Color(0.5, 0.5, 0.5))
	replay_vbox.add_child(replay_label)

	var replay_panel := PanelContainer.new()
	var panel_style := StyleBoxFlat.new()
	panel_style.bg_color = Color(0.1, 0.1, 0.1, 1.0)
	panel_style.border_color = Color(0.3, 0.3, 0.3)
	panel_style.border_width_left = 2
	panel_style.border_width_right = 2
	panel_style.border_width_top = 2
	panel_style.border_width_bottom = 2
	panel_style.corner_radius_top_left = 8
	panel_style.corner_radius_top_right = 8
	panel_style.corner_radius_bottom_left = 8
	panel_style.corner_radius_bottom_right = 8
	replay_panel.add_theme_stylebox_override("panel", panel_style)
	replay_vbox.add_child(replay_panel)

	# As large as the screen allows next to the title, the time and the buttons.
	var best_text: String = _best_text(stats)
	var room: float = get_viewport().get_visible_rect().size.y - (368.0 if best_text != "" else 340.0)
	var replay_height: float = clampf(room, 180.0, 360.0)
	_replay_rect = TextureRect.new()
	_replay_rect.custom_minimum_size = Vector2(replay_height * 16.0 / 9.0, replay_height)
	_replay_rect.expand_mode = TextureRect.EXPAND_FIT_WIDTH_PROPORTIONAL
	_replay_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	replay_panel.add_child(_replay_rect)

	if _replay_frame_count > 0:
		var first_frame := ReplayRecorder.get_frame(0)
		if first_frame:
			_replay_texture = ImageTexture.create_from_image(first_frame)
			_replay_rect.texture = _replay_texture

	var progress_hbox := HBoxContainer.new()
	progress_hbox.add_theme_constant_override("separation", 10)
	replay_vbox.add_child(progress_hbox)

	_replay_progress = ProgressBar.new()
	_replay_progress.custom_minimum_size = Vector2(200, 6)
	_replay_progress.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_replay_progress.min_value = 0.0
	_replay_progress.max_value = 1.0
	_replay_progress.value = 0.0
	_replay_progress.show_percentage = false
	progress_hbox.add_child(_replay_progress)

	_replay_time_label = Label.new()
	_replay_time_label.text = "0:00 / " + Levels.format_time(_replay_duration)
	_replay_time_label.add_theme_font_size_override("font_size", 12)
	_replay_time_label.add_theme_color_override("font_color", Color(0.5, 0.5, 0.5))
	_replay_time_label.custom_minimum_size = Vector2(80, 0)
	progress_hbox.add_child(_replay_time_label)

	_time_label = Label.new()
	_time_label.text = "Time: " + Levels.format_time(stats.get("time", 0.0))
	_time_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_time_label.add_theme_font_size_override("font_size", 24)
	_time_label.add_theme_color_override("font_color", Color(1.0, 1.0, 1.0))
	vbox.add_child(_time_label)

	if best_text != "":
		var best_label := Label.new()
		best_label.text = best_text
		best_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		best_label.add_theme_font_size_override("font_size", 14)
		best_label.add_theme_color_override("font_color", GREEN if stats.get("new_best", false) else Color(0.6, 0.6, 0.6))
		vbox.add_child(best_label)

	var buttons_hbox := HBoxContainer.new()
	buttons_hbox.add_theme_constant_override("separation", 16)
	buttons_hbox.alignment = BoxContainer.ALIGNMENT_CENTER
	vbox.add_child(buttons_hbox)

	_add_button(buttons_hbox, "REPLAY", _on_replay_pressed)
	_add_button(buttons_hbox, "LOOK AROUND", _on_look_pressed)
	var restart_button: Button = _add_button(buttons_hbox, "PLAY AGAIN", _on_restart_pressed)
	_add_button(buttons_hbox, "LEVELS", _on_levels_pressed)
	_add_button(buttons_hbox, "QUIT", _on_quit_pressed)

	restart_button.focus_mode = Control.FOCUS_ALL
	restart_button.grab_focus()


func _add_button(parent: Container, text: String, callback: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size = Vector2(140, 45)
	button.add_theme_font_size_override("font_size", 16)
	button.pressed.connect(callback)
	parent.add_child(button)
	return button


## The line under the time: a new record, or the record to beat.
func _best_text(stats: Dictionary) -> String:
	var previous: float = stats.get("previous_best", 0.0)
	if stats.get("new_best", false):
		return "NEW BEST TIME" if previous <= 0.0 else "NEW BEST TIME  (was %s)" % Levels.format_time(previous)
	var best: float = stats.get("best_time", 0.0)
	return ("Best: " + Levels.format_time(best)) if best > 0.0 else ""


func _start_replay() -> void:
	if _replay_frame_count == 0 or _roaming:
		return

	_replay_index = 0
	_replay_timer = 0.0
	_is_replaying = true


func _process(delta: float) -> void:
	if not _is_replaying:
		return

	if _replay_frame_count == 0:
		return

	_replay_timer += delta

	var frame_duration: float = 1.0 / _replay_speed

	if _replay_timer >= frame_duration:
		_replay_timer = 0.0
		_replay_index += 1

		if _replay_index >= _replay_frame_count:
			_replay_index = _replay_frame_count - 1
			_is_replaying = false
			_loop_replay()

		_update_replay_display()


func _loop_replay() -> void:
	if _loop_tween and _loop_tween.is_valid():
		_loop_tween.kill()
	_loop_tween = create_tween()
	_loop_tween.set_pause_mode(Tween.TWEEN_PAUSE_PROCESS)
	_loop_tween.tween_callback(_start_replay).set_delay(2.0)


func _update_replay_display() -> void:
	if _replay_index < 0 or _replay_index >= _replay_frame_count:
		return

	var frame: Image = ReplayRecorder.get_frame(_replay_index)
	if not frame:
		return

	if _replay_texture:
		_replay_texture.update(frame)

	var progress: float = float(_replay_index) / float(max(_replay_frame_count - 1, 1))
	_replay_progress.value = progress
	_replay_time_label.text = "%s / %s" % [Levels.format_time(progress * _replay_duration), Levels.format_time(_replay_duration)]

# =============================================================================
# LOOKING AROUND - the screen steps aside, the finished level is the player's
# =============================================================================

func _on_look_pressed() -> void:
	_roaming = true
	_cleanup()
	_overlay.visible = false
	get_tree().paused = false
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	# The one prompt on screen: how to get back.
	PromptPanel.set_claim(self, true)
	_prompt.show_prompt(PromptPanel.KEY_ESC, "Results")


func _show_screen() -> void:
	_roaming = false
	_prompt.hide_prompt(0.0)
	PromptPanel.set_claim(self, false)
	_overlay.visible = true
	get_tree().paused = true
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	_start_replay()


## True while the player walks around the finished level.
func is_roaming() -> bool:
	return _roaming


func _on_replay_pressed() -> void:
	_start_replay()


func _on_restart_pressed() -> void:
	_cleanup()
	get_tree().paused = false
	GameManager.restart_job()


func _on_levels_pressed() -> void:
	_cleanup()
	GameManager.leave_job(Levels.MENU)


func _on_quit_pressed() -> void:
	get_tree().quit()
