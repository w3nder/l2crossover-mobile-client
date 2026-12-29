extends SceneTree
## Standalone check of l2font.gd: draw the alphabet with the client's bitmap
## font at 1x and 3x and save a PNG to $FONT_TEST_OUT, drawing $FONT_TEST_TEXT.
## Run: godot --path . --resolution 900x200 -s font_test.gd
const L2Font := preload("res://l2font.gd")
func _initialize() -> void:
	var f = L2Font.build("SmallFont-e")
	print("loaded ", f.loaded, " size ", f.size)
	var bg := ColorRect.new()
	bg.color = Color(0.15, 0.2, 0.3)
	bg.size = Vector2(900, 200)
	root.add_child(bg)
	var y := 10
	for scale in [1, 3]:
		var l := Label.new()
		l.text = OS.get_environment("FONT_TEST_TEXT")
		if l.text == "":
			l.text = "Bathis Captain ABCDEFGHIJKLM abcdefghij 0123456789 !?()[]"
		var ls := LabelSettings.new()
		ls.font = f.font
		ls.font_size = f.size * scale
		l.label_settings = ls
		l.position = Vector2(10, y)
		l.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		root.add_child(l)
		y += 20 + 14 * scale * 2
	await process_frame
	await process_frame
	await process_frame
	await RenderingServer.frame_post_draw
	var img := root.get_viewport().get_texture().get_image()
	img.crop(900, 160)
	img.save_png(OS.get_environment("FONT_TEST_OUT"))
	print("saved")
	quit()
