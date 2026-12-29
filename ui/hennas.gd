extends RefCounted
## The dyes' symbols (converter/henna_export.py -> ui/hennas.json:
## {symbol_id: [name, add_name, icon, dye_item_id]}), shared by the Symbol
## Maker windows (henna_wnd.gd) and the inventory's dye column.

static var _data := {}
static var _icons := {}


static func symbol(id: int) -> Array:
	if _data.is_empty():
		var f := FileAccess.open("res://ui/hennas.json", FileAccess.READ)
		if f != null:
			var d: Variant = JSON.parse_string(f.get_as_text())
			if d is Dictionary:
				_data = d
	var v: Variant = _data.get(str(id))
	return v if v is Array else ["Symbol %d" % id, "", "", 0]


static func icon(id: int) -> Texture2D:
	var file := str(symbol(id)[2])
	if file == "":
		return null
	if _icons.has(file):
		return _icons[file]
	var t: Texture2D = null
	var path := "res://ui/icons/%s.png" % file
	if FileAccess.file_exists(path):
		var img := Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) == OK:
			t = ImageTexture.create_from_image(img)
	_icons[file] = t
	return t
