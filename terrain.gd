extends Node3D
## (No class_name: the APK is only the updater and its global class list
## would not know one added here - main.gd preloads this as TerrainTile.)
##
## Builds a map tile's terrain from the converter's output and shades it with
## the splatting shader.
##
## The terrain is deliberately NOT part of the tile .glb. Layer textures repeat
## every 128 world units, 256 times across a tile, so baking them into one
## image at any usable size is what makes converted terrain look blurry beside
## the real client. Here the heightmap and the layers are loaded separately and
## blended at draw time.
##
## Expects a folder written by converter/terrain_export.py:
##   terrain.json, height.r16, L<i>_d.png, L<i>_a.png
##

## 77 of the 204 tiles declare more than 8 layers (up to 14), so 8 silently
## dropped real ground detail; Gludio lost its ninth. Layers live in two
## texture arrays, so the count costs no samplers, only loop iterations.
const MAX_LAYERS := 16

var manifest: Dictionary = {}
var width := 0     # heightmap samples the positions are based on (256)
var height := 0
var samples_w := 0   # samples actually stored: width + 1 when the neighbour
var samples_h := 0   # edge is appended (terrain_export.py), else width
var origin := Vector3.ZERO
var scale3 := Vector3(128.0, 128.0, 76.0)
var height_mid := 32768.0
var heights: PackedFloat32Array = PackedFloat32Array()
var collision_heights: PackedFloat32Array = PackedFloat32Array()   # heights / scale3.x
## The quads the map hides (terrain.json "holes", QuadVisibilityBitmap):
## holes cut where a floor or an entrance goes below the ground - Goddard's
## town, the door of Schuttgart's church. 1 = hidden, index y * width + x.
## Neither drawn nor solid.
var quad_hidden: PackedByteArray = PackedByteArray()
## With holes the collision is built in HOLE_BLOCK x HOLE_BLOCK quad blocks
## (main.gd _terrain_collision): a block with a hole is this triangle list
## of its visible quads (L2 world coordinates), the others stay height
## fields. {block index: PackedVector3Array}
var hole_blocks: Dictionary = {}
const HOLE_BLOCK := 32
var chunks := 0
var triangles := 0
## What each layer is underfoot, for footstep sounds: its kind ("Grass",
## "Dirt", "Stone", "Sand", "Snow") from the diffuse's average colour (the
## client's texture names say nothing reliable), and its mask image.
var surface_kinds: PackedStringArray = PackedStringArray()
var surface_alpha: Array = []


## Set by main.gd so the long loops here can hand a frame back through the
## loader's own time budget: building the layer arrays and 64 chunks in one
## go was a 120 ms frame every time a tile streamed in.
var budget_host: Node = null
var budget_initial := false


func _slice() -> void:
	if budget_host != null:
		await budget_host._budget(budget_initial)


## chunk_div splits the terrain into a grid so frustum culling has something to
## work with. One mesh for a whole tile is always drawn in full.
func load_from(dir_path: String, chunk_div: int = 4) -> bool:
	var jf := dir_path.path_join("terrain.json")
	if not FileAccess.file_exists(jf):
		push_error("no terrain.json in %s" % dir_path)
		return false
	var txt := FileAccess.get_file_as_string(jf)
	var parsed = JSON.parse_string(txt)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("bad terrain.json in %s" % dir_path)
		return false
	manifest = parsed

	width = int(manifest.get("width", 0))
	height = int(manifest.get("height", 0))
	samples_w = int(manifest.get("cols", width))
	samples_h = int(manifest.get("rows", height))
	height_mid = float(manifest.get("heightMid", 32768))
	var o: Array = manifest.get("origin", [0, 0, 0])
	origin = Vector3(o[0], o[1], o[2])
	var s: Array = manifest.get("scale", [128, 128, 76])
	scale3 = Vector3(s[0], s[1], s[2])

	# Everything that is only arithmetic and image work - the heights, the
	# layer images (decode, resize, mipmaps), the light map, every chunk's
	# vertex arrays - runs on a worker thread; on a phone it was over a
	# second of main-thread time per tile, in 100 ms frames. The main
	# thread only turns the results into GPU resources and nodes.
	_mark("terrain (worker)")
	var job := {}
	_task = WorkerThreadPool.add_task(_prepare.bind(dir_path, maxi(chunk_div, 1), job),
		false, "terrain " + dir_path.get_file())
	while not WorkerThreadPool.is_task_completed(_task):
		await get_tree().process_frame
		if not is_inside_tree():
			return false
	WorkerThreadPool.wait_for_task_completion(_task)
	_task = -1
	if not job.get("heights_ok", false):
		return false
	_mark("terrain upload")
	var mat := _make_material(job)
	_mark("terrain chunks")
	await _add_chunks(mat, job.get("chunks", []))
	return true


var _task := -1


## A tile dropped (or the game quit) while its worker still runs: wait for
## it, or it goes on calling into a freed node.
func _exit_tree() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


## Worker thread: no scene tree, no GPU; results go into `job`.
func _prepare(dir_path: String, div: int, job: Dictionary) -> void:
	job["heights_ok"] = _read_heights(dir_path.path_join(
		str(manifest.get("heightFile", "height.r16"))))
	if not job["heights_ok"]:
		return
	# main.gd's HeightMapShape3D wants the heights in units of the sample
	# spacing (it scales the shape by it, uniformly).
	var k := scale3.x
	var hc := PackedFloat32Array()
	hc.resize(heights.size())
	for i in heights.size():
		hc[i] = heights[i] / k
	_holes()
	collision_heights = hc
	_prepare_layers(dir_path, job)
	var step := maxi(width / div, 1)
	var out: Array = []
	for cy in range(0, samples_h - 1, step):
		for cx in range(0, samples_w - 1, step):
			var arrays := _chunk_arrays(cx, cy, mini(cx + step, samples_w - 1),
				mini(cy + step, samples_h - 1))
			if not arrays.is_empty():
				out.append(["terrain_%d_%d" % [cx, cy], arrays])
	job["chunks"] = out


func _mark(name: String) -> void:
	if budget_host != null and budget_host.has_method("_mark"):
		budget_host._mark(name)


func _read_heights(path: String) -> bool:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_error("cannot open %s" % path)
		return false
	var n := samples_w * samples_h
	var raw := f.get_buffer(n * 2)
	if raw.size() < n * 2:
		push_error("heightmap short: %d bytes" % raw.size())
		return false
	heights = PackedFloat32Array()
	heights.resize(n)
	# worldZ = origin.z + (h - heightMid) * scale.z / 256
	var k := scale3.z / 256.0
	for i in n:
		var v := raw.decode_u16(i * 2)
		heights[i] = origin.z + (float(v) - height_mid) * k
	_fix_edges(raw, k)
	return true


## Tiles exported before terrain_export.py converted the borrowed edges: the
## east column / north row are the neighbour's raw samples, relative to ITS
## origin and scale - a step along the border (22_13 / 23_13: 177 units).
## ui/terrain_edges.json (converter/terrain_edges.py) has each edge's
## conversion, own = mid + (raw - mid) * a + b.
static var _edges := {}

func _fix_edges(raw: PackedByteArray, k: float) -> void:
	if manifest.get("edgesFixed", false):
		return
	if _edges.is_empty():
		var path := "res://ui/terrain_edges.json"
		if FileAccess.file_exists(path):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
			if d is Dictionary:
				_edges = d
		if _edges.is_empty():
			_edges = {"": {}}
	var rec: Dictionary = _edges.get(str(manifest.get("tile", "")), {})
	if rec.is_empty():
		return
	var last_x := samples_w - 1
	var last_y := samples_h - 1
	var spots := []
	if rec.has("e"):
		for y in last_y:
			spots.append([y * samples_w + last_x, rec["e"]])
	if rec.has("n"):
		for x in last_x:
			spots.append([last_y * samples_w + x, rec["n"]])
	if rec.has("c"):
		spots.append([last_y * samples_w + last_x, rec["c"]])
	for sp in spots:
		var i: int = sp[0]
		var ab: Array = sp[1]
		var v := float(raw.decode_u16(i * 2))
		heights[i] = origin.z + ((v - height_mid) * float(ab[0]) + float(ab[1])) * k


## A layer's kind from its average colour: green is grass, grey (little
## colour) stone, bright pale yellow sand, near white snow, the rest dirt.
static func _classify(img: Image) -> String:
	var small := img.duplicate() as Image
	small.resize(8, 8, Image.INTERPOLATE_BILINEAR)
	var c := Color(0, 0, 0)
	for y in 8:
		for x in 8:
			c += small.get_pixel(x, y)
	c = Color(c.r / 64.0, c.g / 64.0, c.b / 64.0)
	var h := c.h * 360.0
	if c.v > 0.72 and c.s < 0.15:
		return "Snow"
	if c.s > 0.18 and h >= 55.0 and h <= 170.0:
		return "Grass"
	if c.s < 0.16:
		return "Stone"
	if h >= 30.0 and h < 55.0 and c.v > 0.55:
		return "Sand"
	return "Dirt"


## The kind of ground at an L2 position (x, y): the topmost layer whose
## mask covers it, else the base layer.
func surface_at(x: float, y: float) -> String:
	if surface_kinds.is_empty():
		return ""
	var x0 := world_x(0)
	var y0 := world_y(0)
	var u := (x - x0) / maxf(world_x(samples_w - 1) - x0, 1.0)
	var v := (y - y0) / maxf(world_y(samples_h - 1) - y0, 1.0)
	if u < 0.0 or u > 1.0 or v < 0.0 or v > 1.0:
		return ""
	for i in range(surface_kinds.size() - 1, 0, -1):
		var img: Image = surface_alpha[i] if i < surface_alpha.size() else null
		if img == null:
			continue
		var px := clampi(int(u * img.get_width()), 0, img.get_width() - 1)
		var py := clampi(int(v * img.get_height()), 0, img.get_height() - 1)
		if img.get_pixel(px, py).r > 0.5:
			return surface_kinds[i]
	return surface_kinds[0]


## Ground height at an L2 position (nearest sample), or INF outside and
## over a hole.
func height_at(x: float, y: float) -> float:
	var fx := (x - origin.x) / scale3.x + width * 0.5
	var fy := (y - origin.y) / scale3.y + height * 0.5
	var gx := roundi(fx)
	var gy := roundi(fy)
	if gx < 0 or gy < 0 or gx >= samples_w or gy >= samples_h:
		return INF
	if hidden(floori(fx), floori(fy)):
		return INF
	return height_at_grid(gx, gy)


func hidden(qx: int, qy: int) -> bool:
	if quad_hidden.is_empty() or qx < 0 or qy < 0 or qx >= width or qy >= height:
		return false
	return quad_hidden[qy * width + qx] != 0


## Worker thread: quad_hidden from the manifest and the triangles of the
## blocks that hold a hole.
func _holes() -> void:
	var list: Array = manifest.get("holes", [])
	if list.is_empty() or width <= 0:
		return
	quad_hidden = PackedByteArray()
	quad_hidden.resize(width * height)
	var blocks := {}
	var per_row := ceili(float(samples_w - 1) / HOLE_BLOCK)
	for q in list:
		var qi := int(q)
		if qi < 0 or qi >= quad_hidden.size():
			continue
		quad_hidden[qi] = 1
		blocks[(qi / width) / HOLE_BLOCK * per_row + (qi % width) / HOLE_BLOCK] = true
	for bi in blocks:
		var bx: int = int(bi) % per_row * HOLE_BLOCK
		var by: int = int(bi) / per_row * HOLE_BLOCK
		var tri := PackedVector3Array()
		for qy in range(by, mini(by + HOLE_BLOCK, samples_h - 1)):
			for qx in range(bx, mini(bx + HOLE_BLOCK, samples_w - 1)):
				if hidden(qx, qy):
					continue
				var a := Vector3(world_x(qx), height_at_grid(qx, qy), world_y(qy))
				var b := Vector3(world_x(qx + 1), height_at_grid(qx + 1, qy), world_y(qy))
				var c := Vector3(world_x(qx), height_at_grid(qx, qy + 1), world_y(qy + 1))
				var d := Vector3(world_x(qx + 1), height_at_grid(qx + 1, qy + 1), world_y(qy + 1))
				# The drawn chunks' order: front face up, so like the height
				# field the ground holds from above and not from under it
				# (the churches of Goddard and Schuttgart are inside a hill).
				tri.append_array([a, b, c, b, d, c])
		hole_blocks[bi] = tri


func world_x(gx: int) -> float:
	return origin.x + (float(gx) - width * 0.5) * scale3.x


func world_y(gy: int) -> float:
	return origin.y + (float(gy) - height * 0.5) * scale3.y


func height_at_grid(gx: int, gy: int) -> float:
	gx = clampi(gx, 0, samples_w - 1)
	gy = clampi(gy, 0, samples_h - 1)
	return heights[gy * samples_w + gx]


## Worker thread: the layers' images, ready to become texture arrays.
func _prepare_layers(dir_path: String, job: Dictionary) -> void:
	var layers: Array = manifest.get("layers", [])
	if layers.is_empty():
		return
	var count: int = mini(layers.size(), MAX_LAYERS)

	var diffuse_imgs: Array[Image] = []
	var alpha_imgs: Array[Image] = []
	var uv := PackedVector4Array()
	var d_size := int(manifest.get("diffuseSize", 256))
	var a_size := int(manifest.get("alphaSize", 512))

	for i in count:
		var rec: Dictionary = layers[i]
		var d := _load_image(dir_path.path_join(str(rec.get("diffuse", ""))),
			d_size, Image.FORMAT_RGB8)
		if d == null:
			break
		diffuse_imgs.append(d)
		surface_kinds.append(_classify(d))

		var a: Image = null
		if rec.get("alpha") != null:
			a = _load_image(dir_path.path_join(str(rec["alpha"])), a_size,
				Image.FORMAT_R8)
		if a == null:
			# Layer 0 has no mask, and a fully transparent stand-in keeps the
			# array layer counts aligned for every later layer. It still needs
			# mipmaps: every image in a Texture2DArray must agree about them.
			a = Image.create(a_size, a_size, true, Image.FORMAT_R8)
			a.fill(Color(0, 0, 0, 1))
			a.generate_mipmaps()
		alpha_imgs.append(a)
		surface_alpha.append(a if rec.get("alpha") != null else null)

		uv.append(Vector4(float(rec.get("uScale", 1.0 / 128.0)),
			float(rec.get("vScale", 1.0 / 128.0)),
			float(rec.get("uOffset", 0.0)), float(rec.get("vOffset", 0.0))))

	if diffuse_imgs.is_empty():
		return
	job["diffuse"] = diffuse_imgs
	job["alpha"] = alpha_imgs
	job["uv"] = uv
	var lm_name = manifest.get("lightMap")
	if lm_name != null and str(lm_name) != "":
		var lm := Image.new()
		if lm.load(dir_path.path_join(str(lm_name))) == OK:
			lm.convert(Image.FORMAT_RGB8)
			job["light_map"] = lm


## Main thread: the texture arrays and the material from _prepare's images.
func _make_material(job: Dictionary) -> ShaderMaterial:
	if not job.has("diffuse"):
		return null
	var diffuse_imgs: Array[Image] = []
	diffuse_imgs.assign(job["diffuse"])
	var alpha_imgs: Array[Image] = []
	alpha_imgs.assign(job["alpha"])
	var uv: PackedVector4Array = job["uv"]
	var count := diffuse_imgs.size()
	var d_arr := Texture2DArray.new()
	var e1 := d_arr.create_from_images(diffuse_imgs)
	if e1 != OK:
		push_error("diffuse texture array failed: %d" % e1)
	var a_arr := Texture2DArray.new()
	var e2 := a_arr.create_from_images(alpha_imgs)
	if e2 != OK:
		push_error("alpha texture array failed: %d" % e2)

	var mat := ShaderMaterial.new()
	mat.shader = load("res://terrain.gdshader")
	_material = mat
	mat.set_shader_parameter("layer_diffuse", d_arr)
	if job.has("light_map"):
		mat.set_shader_parameter("light_map", ImageTexture.create_from_image(job["light_map"]))
		light_gain = float(manifest.get("lightGain", 0.0))
		mat.set_shader_parameter("bake_gain", light_gain)
	mat.set_shader_parameter("layer_alpha", a_arr)
	mat.set_shader_parameter("layer_count", count)
	# The uniform is a fixed-size array; pad so unread slots are still valid.
	while uv.size() < MAX_LAYERS:
		uv.append(Vector4(1.0 / 128.0, 1.0 / 128.0, 0.0, 0.0))
	mat.set_shader_parameter("layer_uv", uv)

	var x0 := world_x(0)
	var y0 := world_y(0)
	mat.set_shader_parameter("tile_rect", Vector4(x0, y0,
		world_x(samples_w - 1) - x0, world_y(samples_h - 1) - y0))
	return mat


func _load_image(path: String, size: int, fmt: int) -> Image:
	if not FileAccess.file_exists(path):
		return null
	var img := Image.new()
	if img.load(path) != OK:
		return null
	if img.get_width() != size or img.get_height() != size:
		img.resize(size, size, Image.INTERPOLATE_LANCZOS)
	img.convert(fmt)
	img.generate_mipmaps()
	return img


func _normal_at(gx: int, gy: int) -> Vector3:
	var l := height_at_grid(gx - 1, gy)
	var r := height_at_grid(gx + 1, gy)
	var d := height_at_grid(gx, gy - 1)
	var u := height_at_grid(gx, gy + 1)
	return Vector3((l - r) / (2.0 * scale3.x), 1.0,
		(d - u) / (2.0 * scale3.y)).normalized()


var _material: ShaderMaterial = null
var light_gain := 0.0

## The placed lights baked over the terrain by terrain_export.py, as a light
## map the shader adds as emission (see main.gd _bake_lights). Returns the
## material so the runtime can switch the gain, or null when the tile has
## no light map.
func bake_material() -> ShaderMaterial:
	if _material == null or light_gain <= 0.0:
		return null
	return _material


## Main thread: one mesh and node per prepared chunk, a few per frame. The
## last quad of each row reaches the appended neighbour row/column, so the
## terrain spans the whole 32768-unit tile with no seam.
func _add_chunks(mat: ShaderMaterial, prepared: Array) -> void:
	chunks = 0
	triangles = 0
	for c in prepared:
		await _slice()
		var arrays: Array = c[1]
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		triangles += (arrays[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.material_override = mat
		mi.name = str(c[0])
		add_child(mi)
		chunks += 1


## Worker thread: one chunk's surface arrays (empty when degenerate).
func _chunk_arrays(x0: int, y0: int, x1: int, y1: int) -> Array:
	var cols := x1 - x0 + 1
	var rows := y1 - y0 + 1
	if cols < 2 or rows < 2:
		return []

	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	verts.resize(cols * rows)
	norms.resize(cols * rows)
	uvs.resize(cols * rows)

	for j in rows:
		for i in cols:
			var gx := x0 + i
			var gy := y0 + j
			var k := j * cols + i
			# Y up, matching the converter's axis swap.
			verts[k] = Vector3(world_x(gx), height_at_grid(gx, gy),
				world_y(gy))
			norms[k] = _normal_at(gx, gy)
			uvs[k] = Vector2(float(gx) / float(width - 1),
				float(gy) / float(height - 1))

	var idx := PackedInt32Array()
	idx.resize((cols - 1) * (rows - 1) * 6)
	var n := 0
	for j in rows - 1:
		for i in cols - 1:
			if hidden(x0 + i, y0 + j):
				continue
			var a := j * cols + i
			var b := a + 1
			var c := a + cols
			var d := c + 1
			# Godot's ArrayMesh treats CLOCKWISE winding as front-facing, which
			# is the opposite of glTF. Using the glTF order here culls almost
			# the whole terrain and leaves scattered slivers plus sky.
			idx[n] = a; idx[n + 1] = b; idx[n + 2] = c
			idx[n + 3] = b; idx[n + 4] = d; idx[n + 5] = c
			n += 6
	if n == 0:
		return []
	idx.resize(n)

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = idx
	return arrays
