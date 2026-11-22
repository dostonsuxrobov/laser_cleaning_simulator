extends StaticBody3D
## Static scenery. Gives every MeshInstance3D child a triangle-mesh collision
## shape, so walls, beams and props need no hand-made colliders.

func _ready() -> void:
	for child: Node in get_children():
		var mesh_instance := child as MeshInstance3D
		if not mesh_instance or not mesh_instance.mesh:
			continue
		var shape: ConcavePolygonShape3D = mesh_instance.mesh.create_trimesh_shape()
		if not shape:
			continue
		var node := CollisionShape3D.new()
		node.name = String(mesh_instance.name) + "Collision"
		node.shape = shape
		node.transform = mesh_instance.transform
		add_child(node)
