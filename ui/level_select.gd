extends Control
## Level select - the game's first screen. One button per level (Levels.ALL)
## with the player's best time on it.

const BACKGROUND := Color(0.055, 0.06, 0.065)
const ACCENT := Color(1.0, 0.75, 0.35)
const DIM := Color(0.6, 0.6, 0.6)
const CARD_SIZE := Vector2(620, 84)


func _ready() -> void:
	get_tree().paused = false
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	_build_ui()


func _build_ui() -> void:
	var background := ColorRect.new()
	background.color = BACKGROUND
	background.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(background)

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 14)
	center.add_child(column)

	var title := Label.new()
	title.text = "LASER CLEANING SIMULATOR"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 34)
	column.add_child(title)

	var subtitle := Label.new()
	subtitle.text = "CHOOSE A JOB"
	subtitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	subtitle.add_theme_font_size_override("font_size", 13)
	subtitle.add_theme_color_override("font_color", DIM)
	column.add_child(subtitle)

	var gap := Control.new()
	gap.custom_minimum_size = Vector2(0, 10)
	column.add_child(gap)

	var first: Button = null
	for level: Dictionary in Levels.ALL:
		if not ResourceLoader.exists(level["scene"]):
			continue
		var card: Button = _create_card(level)
		column.add_child(card)
		if not first:
			first = card

	var gap2 := Control.new()
	gap2.custom_minimum_size = Vector2(0, 10)
	column.add_child(gap2)

	var quit := Button.new()
	quit.text = "QUIT"
	quit.custom_minimum_size = Vector2(140, 40)
	quit.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	quit.add_theme_font_size_override("font_size", 14)
	_style(quit, Color(0.15, 0.15, 0.15))
	quit.pressed.connect(func() -> void: get_tree().quit())
	column.add_child(quit)

	if first:
		first.grab_focus()


## A level's button: name and a line about it on the left, best time on the right.
func _create_card(level: Dictionary) -> Button:
	var card := Button.new()
	card.custom_minimum_size = CARD_SIZE
	_style(card, Color(0.13, 0.14, 0.15))
	card.pressed.connect(_play.bind(String(level["scene"])))

	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.set_anchors_preset(Control.PRESET_FULL_RECT)
	row.offset_left = 22
	row.offset_right = -22
	row.add_theme_constant_override("separation", 16)
	card.add_child(row)

	var names := VBoxContainer.new()
	names.mouse_filter = Control.MOUSE_FILTER_IGNORE
	names.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	names.alignment = BoxContainer.ALIGNMENT_CENTER
	names.add_theme_constant_override("separation", 2)
	row.add_child(names)

	var name_label := Label.new()
	name_label.text = String(level["name"]).to_upper()
	name_label.add_theme_font_size_override("font_size", 20)
	names.add_child(name_label)

	var about := Label.new()
	about.text = String(level.get("about", ""))
	about.add_theme_font_size_override("font_size", 12)
	about.add_theme_color_override("font_color", DIM)
	# A long line is cut short rather than pushing the best time off the card.
	about.clip_text = true
	about.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	names.add_child(about)

	var best: float = GameSettings.get_best_time(String(level["scene"]))
	var record := Label.new()
	record.text = ("BEST  " + Levels.format_time(best)) if best > 0.0 else "NOT FINISHED"
	record.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	record.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	record.add_theme_font_size_override("font_size", 13)
	record.add_theme_color_override("font_color", ACCENT if best > 0.0 else DIM)
	row.add_child(record)
	return card


func _style(button: Button, color: Color) -> void:
	var normal := StyleBoxFlat.new()
	normal.bg_color = color
	normal.set_corner_radius_all(8)
	button.add_theme_stylebox_override("normal", normal)

	var hover := normal.duplicate() as StyleBoxFlat
	hover.bg_color = color.lightened(0.12)
	button.add_theme_stylebox_override("hover", hover)
	button.add_theme_stylebox_override("focus", hover)

	var pressed := normal.duplicate() as StyleBoxFlat
	pressed.bg_color = color.darkened(0.15)
	button.add_theme_stylebox_override("pressed", pressed)


func _play(scene_path: String) -> void:
	get_tree().change_scene_to_file(scene_path)
