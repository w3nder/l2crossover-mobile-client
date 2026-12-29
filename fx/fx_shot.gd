extends SceneTree
##
## Renders fx/hit_fx.gd alone on a dark ground, at a few moments of its
## life, for tuning:  godot --path . --resolution 640x480 -s fx/fx_shot.gd
## Writes $FX_OUT/fx_<ms>.png (FX_OUT defaults to user://).

const HitFx := preload("res://fx/hit_fx.gd")


func _initialize() -> void:
	var root := Node3D.new()
	get_root().add_child(root)
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.position = Vector3(0, 40, 90)
	cam.look_at_from_position(Vector3(0, 40, 90), Vector3(0, 25, 0))
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color(0.12, 0.12, 0.14)
	root.add_child(env)
	var ground := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(400, 400)
	ground.mesh = pm
	var gm := StandardMaterial3D.new()
	gm.albedo_color = Color(0.35, 0.33, 0.3)
	gm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	ground.material_override = gm
	root.add_child(ground)
	var out := OS.get_environment("FX_OUT")
	if out == "":
		out = "user://"
	for ms in [30, 80, 150, 300]:
		for n in root.get_children():
			if n.get_script() == HitFx:
				n.queue_free()
		await process_frame
		HitFx.spawn(root, Vector3(0, 25, 0), Vector3(0.5, 0, 1), false)
		var fx: Node = root.get_child(root.get_child_count() - 1)
		fx.set_process(false)
		fx._t = ms / 1000.0
		fx._step(fx._t)
		for i in 3:
			await process_frame
		await RenderingServer.frame_post_draw
		get_root().get_texture().get_image().save_png(out.path_join("fx_%d.png" % ms))
	quit()
