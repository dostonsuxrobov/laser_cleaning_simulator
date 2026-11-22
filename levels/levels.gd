class_name Levels
## The list of levels, in the order the level select shows them.
## A level's scene path is also its key for the best time (GameSettings).

const MENU: String = "res://ui/level_select.tscn"

const ALL: Array[Dictionary] = [
	{
		"name": "Generator",
		"about": "A dead generator in a dark garage. Get the power back on.",
		"scene": "res://levels/generator/generator.tscn",
	},
	{
		"name": "Gearworks",
		"about": "A seized-up machine room. Free the gears and fire up the boiler.",
		"scene": "res://levels/gearworks/gearworks.tscn",
	},
	{
		"name": "Robot Arm",
		"about": "One rusty factory robot.",
		"scene": "res://levels/robot_arm.tscn",
	},
]


## "4:07" for 247.3 seconds.
static func format_time(seconds: float) -> String:
	var whole: int = floori(maxf(seconds, 0.0))
	@warning_ignore("integer_division")
	return "%d:%02d" % [whole / 60, whole % 60]
