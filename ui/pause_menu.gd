extends CanvasLayer
## Pause menu - shows what is left to clean, overall progress, settings and
## actions. ESC always opens it. Once the job is nearly done it also offers
## "Finish job", for the player who cannot find the last specks.

## Overall progress from which the job may be finished by hand.
const WIN_THRESHOLD: float = 0.97
## Above the HUD and every prompt.
const MENU_LAYER: int = 20

var _is_open: bool = false
var _is_finished: bool = false

var _overlay: ColorRect
var _panel: PanelContainer
var _zone_list: VBoxContainer
var _overall_bar: Control
var _overall_label: Label

const BAR_WIDTH: float = 280.0
const BAR_HEIGHT: float = 8.0
const ZONE_ROW_HEIGHT: float = 30.0
const BAR_BG: Color = Color(0.2, 0.2, 0.2, 1.0)
const BAR_FILL: Color = Color(1.0, 1.0, 1.0, 0.9)
const BAR_COMPLETE: Color = Color(0.3, 1.0, 0.3, 1.0)


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	layer = MENU_LAYER
	GameManager.job_completed.connect(_on_job_completed)


func _on_job_completed(_stats: Dictionary) -> void:
	_is_finished = true
	if _is_open:
		_close()


func _input(event: InputEvent) -> void:
	if _is_finished:
		return
	
	if event.is_action_pressed("ui_cancel"):
		if _is_open:
			_close()
		else:
			_open()
		get_viewport().set_input_as_handled()


func _open() -> void:
	_is_open = true
	get_tree().paused = true
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	_build_ui()


func _close() -> void:
	if _is_open:
		GameSettings.save_settings()
	_is_open = false
	get_tree().paused = false
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	
	if _overlay:
		_overlay.queue_free()
		_overlay = null
	if _panel:
		_panel.queue_free()
		_panel = null


func _build_ui() -> void:
	# Dark overlay
	_overlay = ColorRect.new()
	_overlay.color = Color(0.0, 0.0, 0.0, 0.7)
	_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(_overlay)
	
	# Center container
	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	_overlay.add_child(center)
	
	# Panel
	_panel = PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.08, 0.08, 0.95)
	style.corner_radius_top_left = 12
	style.corner_radius_top_right = 12
	style.corner_radius_bottom_left = 12
	style.corner_radius_bottom_right = 12
	style.content_margin_left = 40
	style.content_margin_right = 40
	style.content_margin_top = 32
	style.content_margin_bottom = 32
	_panel.add_theme_stylebox_override("panel", style)
	center.add_child(_panel)
	
	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 16)
	_panel.add_child(vbox)
	
	# Title
	var title := Label.new()
	title.text = "PAUSED"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 28)
	title.add_theme_color_override("font_color", Color(1.0, 1.0, 1.0))
	vbox.add_child(title)
	
	# Separator
	var sep := HSeparator.new()
	sep.add_theme_constant_override("separation", 8)
	vbox.add_child(sep)
	
	# Zone progress list (scrolls when a job has many zones)
	_zone_list = VBoxContainer.new()
	_zone_list.add_theme_constant_override("separation", 10)
	_zone_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	
	var row_count: int = _populate_zones()
	var view_height: float = get_viewport().get_visible_rect().size.y
	var list_height: float = row_count * ZONE_ROW_HEIGHT
	var can_finish: bool = GameManager.get_total_progress() >= WIN_THRESHOLD
	var max_height: float = maxf(view_height - (486.0 if can_finish else 430.0), 90.0)
	if list_height > max_height:
		var scroll := ScrollContainer.new()
		scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		scroll.custom_minimum_size = Vector2(0, max_height)
		scroll.add_child(_zone_list)
		vbox.add_child(scroll)
	else:
		vbox.add_child(_zone_list)
	
	# Separator before overall
	var sep2 := HSeparator.new()
	sep2.add_theme_constant_override("separation", 8)
	vbox.add_child(sep2)
	
	# Overall progress
	var overall_row := _create_progress_row("OVERALL", 0.0, true)
	vbox.add_child(overall_row)
	
	# Settings
	var sep3 := HSeparator.new()
	sep3.add_theme_constant_override("separation", 8)
	vbox.add_child(sep3)

	vbox.add_child(_create_slider_row(
		"SENSITIVITY", GameSettings.SENSITIVITY_MIN, GameSettings.SENSITIVITY_MAX, 0.05,
		GameSettings.mouse_sensitivity, GameSettings.set_mouse_sensitivity,
		func(value: float) -> String: return "%.2fx" % value
	))
	vbox.add_child(_create_slider_row(
		"VOLUME", 0.0, 1.0, 0.01,
		GameSettings.master_volume, GameSettings.set_master_volume,
		func(value: float) -> String: return "%d%%" % int(round(value * 100.0))
	))

	# Spacer
	var spacer := Control.new()
	spacer.custom_minimum_size = Vector2(0, 8)
	vbox.add_child(spacer)
	
	# Nearly done: the job may be finished by hand
	if can_finish:
		var finish: Button = _create_button("FINISH JOB", _on_finish, Color(0.12, 0.34, 0.16))
		finish.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		vbox.add_child(finish)

	# Buttons
	var btn_box := HBoxContainer.new()
	btn_box.add_theme_constant_override("separation", 12)
	btn_box.alignment = BoxContainer.ALIGNMENT_CENTER
	vbox.add_child(btn_box)
	
	btn_box.add_child(_create_button("CONTINUE", _on_continue, Color(0.2, 0.2, 0.2)))
	btn_box.add_child(_create_button("RESTART", _on_restart, Color(0.15, 0.15, 0.15)))
	btn_box.add_child(_create_button("LEVELS", _on_levels, Color(0.15, 0.15, 0.15)))
	btn_box.add_child(_create_button("QUIT", _on_quit, Color(0.15, 0.15, 0.15)))

	# Update bars with real data
	_update_progress()


## Lists what is left to do: per part a line "name   done / all", and under it
## only the zones that are not finished yet. (A job with a single part and
## nothing finished yet simply lists its zones.) Returns the number of rows.
func _populate_zones() -> int:
	var rows: int = 0
	var parts: Array[Node3D] = GameManager.get_parts()
	
	for part: Node3D in parts:
		if not part.has_method("get_zones_state"):
			continue
		var zones: Dictionary = part.get_zones_state()
		var done: int = 0
		for zone_key: String in zones:
			if zones[zone_key]["completed"]:
				done += 1

		if parts.size() > 1 or done > 0:
			var part_name: String = part.get_part_label() if part.has_method("get_part_label") else String(part.name)
			_zone_list.add_child(_create_part_header(part_name.to_upper(), done, zones.size()))
			rows += 1
		
		for zone_key: String in zones:
			var zone: Dictionary = zones[zone_key]
			if zone["completed"]:
				continue
			var row: Control = _create_progress_row(zone["name"], zone["progress"], false, false)
			_zone_list.add_child(row)
			rows += 1
	return rows


## "BIG GEAR                3 / 16", green once the whole part is done.
func _create_part_header(part_name: String, done: int, total: int) -> HBoxContainer:
	var color: Color = BAR_COMPLETE if done >= total else Color(1.0, 0.75, 0.35)
	var row := HBoxContainer.new()

	var header := Label.new()
	header.text = part_name
	header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_theme_font_size_override("font_size", 12)
	header.add_theme_color_override("font_color", color)
	row.add_child(header)

	var count := Label.new()
	count.text = "%d / %d" % [done, total]
	count.add_theme_font_size_override("font_size", 12)
	count.add_theme_color_override("font_color", color)
	row.add_child(count)
	# Keeps the count clear of the list's scroll bar.
	var gap := Control.new()
	gap.custom_minimum_size = Vector2(14, 0)
	row.add_child(gap)
	return row


func _create_progress_row(label_text: String, progress: float, is_overall: bool, completed: bool = false) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	
	# Label
	var label := Label.new()
	label.text = label_text
	label.custom_minimum_size = Vector2(100, 0)
	label.add_theme_font_size_override("font_size", 14 if is_overall else 13)
	
	if completed or (is_overall and progress >= 0.99):
		label.add_theme_color_override("font_color", BAR_COMPLETE)
	else:
		label.add_theme_color_override("font_color", Color(0.7, 0.7, 0.7) if not is_overall else Color(1.0, 1.0, 1.0))
	
	row.add_child(label)
	
	# Progress bar (custom drawn)
	var bar := Control.new()
	bar.custom_minimum_size = Vector2(BAR_WIDTH, BAR_HEIGHT + 4)
	bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	
	var bar_progress: float = progress
	var bar_completed: bool = completed
	var bar_is_overall: bool = is_overall
	
	bar.draw.connect(func() -> void:
		var rect := Rect2(0, 2, BAR_WIDTH, BAR_HEIGHT)
		bar.draw_rect(rect, BAR_BG)
		
		if bar_progress > 0.001:
			var fill_rect := Rect2(0, 2, BAR_WIDTH * bar_progress, BAR_HEIGHT)
			var fill_color: Color = BAR_COMPLETE if (bar_completed or (bar_is_overall and bar_progress >= 0.99)) else BAR_FILL
			bar.draw_rect(fill_rect, fill_color)
	)
	
	row.add_child(bar)
	
	# Percent text
	var pct := Label.new()
	var pct_val: int = 100 if (completed or (is_overall and progress >= 0.99)) else int(progress * 100.0)
	pct.text = "%d%%" % pct_val
	pct.custom_minimum_size = Vector2(40, 0)
	pct.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	pct.add_theme_font_size_override("font_size", 13)
	
	if completed or (is_overall and progress >= 0.99):
		pct.add_theme_color_override("font_color", BAR_COMPLETE)
	else:
		pct.add_theme_color_override("font_color", Color(0.8, 0.8, 0.8))
	
	row.add_child(pct)
	
	if is_overall:
		_overall_label = pct
		_overall_bar = bar
	
	return row


## One settings line: name, slider, current value. `apply` receives the new
## value on every change; `format` turns it into the text on the right.
func _create_slider_row(label_text: String, min_value: float, max_value: float, step: float, value: float, apply: Callable, format: Callable) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)

	var label := Label.new()
	label.text = label_text
	label.custom_minimum_size = Vector2(100, 0)
	label.add_theme_font_size_override("font_size", 13)
	label.add_theme_color_override("font_color", Color(0.7, 0.7, 0.7))
	row.add_child(label)

	var value_label := Label.new()
	value_label.text = format.call(value)
	value_label.custom_minimum_size = Vector2(40, 0)
	value_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	value_label.add_theme_font_size_override("font_size", 13)
	value_label.add_theme_color_override("font_color", Color(0.8, 0.8, 0.8))

	var slider := HSlider.new()
	slider.min_value = min_value
	slider.max_value = max_value
	slider.step = step
	slider.value = value
	slider.custom_minimum_size = Vector2(BAR_WIDTH, 20)
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slider.focus_mode = Control.FOCUS_NONE
	slider.value_changed.connect(func(new_value: float) -> void:
		apply.call(new_value)
		value_label.text = format.call(new_value)
	)
	row.add_child(slider)
	row.add_child(value_label)
	return row


func _update_progress() -> void:
	var total: float = GameManager.get_total_progress()
	var pct_val: int = 100 if total >= 0.99 else int(total * 100.0)
	
	if _overall_label:
		_overall_label.text = "%d%%" % pct_val
	if _overall_bar:
		_overall_bar.queue_redraw()


func _create_button(text: String, callback: Callable, bg_color: Color) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.custom_minimum_size = Vector2(102, 40)
	btn.add_theme_font_size_override("font_size", 14)
	btn.pressed.connect(callback)
	
	var style := StyleBoxFlat.new()
	style.bg_color = bg_color
	style.corner_radius_top_left = 6
	style.corner_radius_top_right = 6
	style.corner_radius_bottom_left = 6
	style.corner_radius_bottom_right = 6
	style.content_margin_left = 12
	style.content_margin_right = 12
	style.content_margin_top = 6
	style.content_margin_bottom = 6
	btn.add_theme_stylebox_override("normal", style)
	
	var hover := style.duplicate() as StyleBoxFlat
	hover.bg_color = bg_color.lightened(0.15)
	btn.add_theme_stylebox_override("hover", hover)
	
	var pressed := style.duplicate() as StyleBoxFlat
	pressed.bg_color = bg_color.darkened(0.1)
	btn.add_theme_stylebox_override("pressed", pressed)
	
	btn.add_theme_color_override("font_color", Color(0.9, 0.9, 0.9))
	btn.add_theme_color_override("font_hover_color", Color(1.0, 1.0, 1.0))
	
	return btn
	
	
func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		if _overlay:
			_overlay.queue_free()
			_overlay = null
		if _panel:
			_panel.queue_free()
			_panel = null


func _on_continue() -> void:
	_close()


func _on_restart() -> void:
	_close()
	GameManager.restart_job()


func _on_finish() -> void:
	GameManager.complete_job()


func _on_levels() -> void:
	_close()
	GameManager.leave_job(Levels.MENU)


func _on_quit() -> void:
	GameSettings.save_settings()
	get_tree().quit()
