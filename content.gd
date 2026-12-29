extends Node






























signal pack_ready(name: String, ok: bool)

const PACK_DIR: = "user://packs"
const PORT: = 8089
const PROD_HOST: = "142.132.139.17"
const PROD_CONTENT: = "https://assets.unkbot.com/l2"


const OLD_LAN_HOST: = "192.168.1.101"


const WEB_CONTENT: = "https://cdn.l2emob.com"
const CODE_PACK: = "core_code"


const LOGIN_CFG: = "user://login.cfg"

var base_url: = ""
var manifest: = {}
var _mounted: = {}
var _failed: = {}
const RETRY_MS: = 15000
var _pending: = {}
var _progress: = {}
var _manifest_state: = 0



func _init() -> void :
	DirAccess.make_dir_recursive_absolute(PACK_DIR)
	_config()

	var cached: = PACK_DIR.path_join("manifest.json")
	if FileAccess.file_exists(cached):
		var d = JSON.parse_string(FileAccess.get_file_as_string(cached))
		if d is Dictionary:
			manifest = d
	if not is_shell():
		return


	if OS.has_feature("web"):
		_web_migrate()
		DirAccess.make_dir_recursive_absolute(WEB_DIR)
		if FileAccess.file_exists(_pck(CODE_PACK)):
			_mount(CODE_PACK, _stamp(CODE_PACK))
		return

	var body = _http_sync(_url() + "/" + _platform() + "/manifest.json", 4.0)
	if body != null:
		var d = JSON.parse_string((body as PackedByteArray).get_string_from_utf8())
		if d is Dictionary:
			manifest = d
			_save_manifest()
			_manifest_state = 2
	var info: Dictionary = manifest.get("packs", {}).get(CODE_PACK, {})
	var want: = str(info.get("md5", ""))
	if want != "" and _stamp(CODE_PACK) != want:
		var data = _http_sync(_url() + "/" + _platform() + "/" + CODE_PACK + ".pck", 30.0)
		if data != null and (data as PackedByteArray).size() == int(info.get("size", -1)):
			var f: = FileAccess.open(_pck(CODE_PACK), FileAccess.WRITE)
			if f != null:
				f.store_buffer(data)
				f.close()
				_set_stamp(CODE_PACK, want)
				print("[content] code updated (%d bytes)" % (data as PackedByteArray).size())

	for name in [CODE_PACK] + core_packs():
		if not _mounted.has(name) and FileAccess.file_exists(_pck(name)):
			_mount(name, _stamp(name))


func _ready() -> void :

	_test_args.call_deferred()
	if OS.has_feature("web") and is_shell():
		var beat: = Timer.new()
		beat.wait_time = 10.0
		beat.autostart = true
		beat.timeout.connect(_web_heartbeat)
		add_child(beat)


func _test_args() -> void :
	var net: = get_node_or_null("/root/Net")
	for a in (net.test_args if net != null else PackedStringArray()):
		if a.begins_with("--content="):
			base_url = a.substr(10)


func _config() -> void :
	var cfg: = ConfigFile.new()
	if cfg.load("user://content.cfg") == OK:
		base_url = str(cfg.get_value("content", "url", ""))
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--content="):
			base_url = a.substr(10)




static func is_shell() -> bool:
	return OS.has_feature("template")


func _url() -> String:
	if base_url != "":
		return base_url.trim_suffix("/")
	if OS.has_feature("web"):
		var q: = web_param("content")
		return q.trim_suffix("/") if q != "" else WEB_CONTENT
	var net: = get_node_or_null("/root/Net") if is_inside_tree() else null
	var host: = ""
	if net != null:
		host = str(net.host)
	if host == "":
		var cfg: = ConfigFile.new()
		if cfg.load(LOGIN_CFG) == OK:
			host = str(cfg.get_value("login", "host", ""))
	if host == OLD_LAN_HOST:
		host = PROD_HOST
	if host == "":

		host = PROD_HOST if OS.has_feature("mobile") else "127.0.0.1"


	if host == PROD_HOST:
		return PROD_CONTENT
	return "http://%s:%d" % [host, PORT]




static func web_param(name: String) -> String:
	if not OS.has_feature("web"):
		return ""
	var v = JavaScriptBridge.eval("new URLSearchParams(window.location.search).get('%s') || ''" % name)
	return str(v) if v != null else ""




func _dir(name: String) -> String:
	return WEB_DIR if OS.has_feature("web") and name != CODE_PACK else PACK_DIR


func _pck(name: String) -> String:
	return _dir(name).path_join(name + ".pck")


func _stamp(name: String) -> String:
	var p: = _dir(name).path_join(name + ".md5")
	return FileAccess.get_file_as_string(p) if FileAccess.file_exists(p) else ""


func _set_stamp(name: String, md5: String) -> void :
	var f: = FileAccess.open(_dir(name).path_join(name + ".md5"), FileAccess.WRITE)
	if f != null:
		f.store_string(md5)


func _save_manifest() -> void :
	var f: = FileAccess.open(PACK_DIR.path_join("manifest.json"), FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(manifest))











const WEB_DIR: = "/tmp/l2packs"
const WEB_STORE_DESKTOP: = 3000000000
const WEB_STORE_PHONE: = 1500000000


static func web_log(line: String) -> void :
	if OS.has_feature("web"):
		JavaScriptBridge.eval("window.l2log && l2log(%s)" % JSON.stringify(line), true)



func _web_heartbeat() -> void :
	var scene: = get_tree().current_scene
	var heap = JavaScriptBridge.eval("window.L2Packs ? L2Packs.heap() : -1", true)
	web_log("alive %s heap=%s MB packs=%d fps=%d" % [scene.name if scene != null else "-", str(heap), 
		_mounted.size(), Engine.get_frames_per_second()])



func _web_migrate() -> void :
	for f in DirAccess.get_files_at(PACK_DIR):
		if (f.ends_with(".pck") or f.ends_with(".md5")) and f.get_basename() != CODE_PACK:
			DirAccess.remove_absolute(PACK_DIR.path_join(f))
	if FileAccess.file_exists(PACK_DIR.path_join("used.json")):
		DirAccess.remove_absolute(PACK_DIR.path_join("used.json"))


static func _web_phone() -> bool:
	return OS.has_feature("web_android") or OS.has_feature("web_ios")






const L2PACKS_JS: = "\n(function () {\n\tif (window.L2Packs) return;\n\tvar CACHE = 'l2emob-packs', KEY = 'l2emob-packs-index';\n\tvar jobs = {}, next = 1, idx = null;\n\tfunction index() {\n\t\tif (idx === null) { try { idx = JSON.parse(localStorage.getItem(KEY) || '{}'); } catch (e) { idx = {}; } }\n\t\treturn idx;\n\t}\n\tfunction save() { try { localStorage.setItem(KEY, JSON.stringify(idx)); } catch (e) {} }\n\tasync function trim(c, cap, keep) {\n\t\tvar d = index(), names = Object.keys(d), total = 0;\n\t\tnames.forEach(function (n) { total += d[n].size || 0; });\n\t\tif (total <= cap) return;\n\t\tnames.sort(function (a, b) { return (d[a].t || 0) - (d[b].t || 0); });\n\t\tfor (var i = 0; i < names.length && total > cap; i++) {\n\t\t\tvar n = names[i];\n\t\t\tif (keep.indexOf(n) >= 0) continue;\n\t\t\ttry { await c.delete(d[n].url); } catch (e) {}\n\t\t\ttotal -= d[n].size || 0;\n\t\t\tdelete d[n];\n\t\t}\n\t}\n\tasync function run(job, name, url, size, cap, keep, path) {\n\t\tvar c = null, r = null;\n\t\ttry { c = await caches.open(CACHE); } catch (e) { c = null; }\n\t\tif (c) { try { r = await c.match(url); } catch (e) { r = null; } }\n\t\tjob.cached = !!r;\n\t\tif (!r) {\n\t\t\tr = await fetch(url);\n\t\t\tif (!r.ok) throw new Error('HTTP ' + r.status);\n\t\t}\n\t\t// One buffer of the pack's size, filled as it arrives (no chunk list,\n\t\t// no second copy), written straight into the game's file system.\n\t\tvar buf = new Uint8Array(size), got = 0, rd = r.body.getReader();\n\t\tfor (;;) {\n\t\t\tvar s = await rd.read();\n\t\t\tif (s.done) break;\n\t\t\tif (got + s.value.length > size) throw new Error('size over ' + size);\n\t\t\tbuf.set(s.value, got);\n\t\t\tgot += s.value.length;\n\t\t\tjob.got = got;\n\t\t}\n\t\trd = null;\n\t\tr = null;\n\t\tif (got !== size) throw new Error('size ' + got + ' of ' + size);\n\t\tif (path && typeof engine !== 'undefined' && engine.copyToFS) {\n\t\t\tengine.copyToFS(path, buf);\n\t\t\tjob.direct = true;\n\t\t} else {\n\t\t\tjob.data = buf;\n\t\t}\n\t\tjob.state = 'ok';\n\t\tif (!c) return;\n\t\tvar d = index();\n\t\ttry {\n\t\t\tif (!job.cached) {\n\t\t\t\tif (d[name] && d[name].url !== url) { try { await c.delete(d[name].url); } catch (e) {} }\n\t\t\t\tawait c.put(url, new Response(buf));\n\t\t\t}\n\t\t\td[name] = { url: url, size: got, t: Date.now() };\n\t\t\tawait trim(c, cap, keep);\n\t\t} catch (e) {\n\t\t\tdelete d[name];\n\t\t}\n\t\tsave();\n\t}\n\twindow.L2Packs = {\n\t\tstart: function (name, url, size, cap, keep, path) {\n\t\t\tvar id = next++, job = { state: 'run', got: 0, data: null, cached: false, direct: false };\n\t\t\tjobs[id] = job;\n\t\t\trun(job, name, url, size, cap, keep, path).catch(function (e) { job.state = 'err ' + e; job.data = null; });\n\t\t\treturn id;\n\t\t},\n\t\tstate: function (id) { var j = jobs[id]; return j ? j.state : 'err gone'; },\n\t\tgot: function (id) { var j = jobs[id]; return j ? j.got : 0; },\n\t\tcached: function (id) { var j = jobs[id]; return j ? j.cached : false; },\n\t\tdirect: function (id) { var j = jobs[id]; return j ? j.direct : false; },\n\t\theap: function () { try { return Math.round(engine.rtenv.HEAP8.length / 1e6); } catch (e) { return -1; } },\n\t\ttake: function (id) { var j = jobs[id]; delete jobs[id]; return j && j.data ? j.data : new Uint8Array(0); }\n\t};\n})();\n"


















































































var _web_js_ready: = false

func _web_download(name: String, path: String, size: int) -> bool:
	if not _web_js_ready:
		JavaScriptBridge.eval(L2PACKS_JS, true)
		_web_js_ready = true
	var md5: = str(manifest.get("packs", {}).get(name, {}).get("md5", ""))
	var url: = "%s/%s/%s.pck?v=%s" % [_url(), _platform(), name, md5]
	var cap: = WEB_STORE_PHONE if _web_phone() else WEB_STORE_DESKTOP
	if size <= 0:
		return false
	var id: = int(JavaScriptBridge.eval("L2Packs.start(%s, %s, %d, %d, %s, %s)" % [JSON.stringify(name), 
		JSON.stringify(url), size, cap, JSON.stringify([CODE_PACK] + manifest.get("core", [])), 


		JSON.stringify(path if path.begins_with(WEB_DIR) else "")], true))
	_pending[name] = id
	_progress[name] = 0.0
	var t0: = Time.get_ticks_msec()
	var state: = "run"
	while state == "run":
		await get_tree().process_frame
		state = str(JavaScriptBridge.eval("L2Packs.state(%d)" % id, true))
		if size > 0:
			_progress[name] = clampf(float(JavaScriptBridge.eval("L2Packs.got(%d)" % id, true)) / size, 0.0, 1.0)
	var cached: = bool(JavaScriptBridge.eval("L2Packs.cached(%d)" % id, true))
	var ok: = state == "ok"
	if ok and not bool(JavaScriptBridge.eval("L2Packs.direct(%d)" % id, true)):

		var data = JavaScriptBridge.eval("L2Packs.take(%d)" % id, true)
		ok = data is PackedByteArray and (data as PackedByteArray).size() == size
		if ok:
			var f: = FileAccess.open(path, FileAccess.WRITE)
			ok = f != null
			if ok:
				f.store_buffer(data)
				f.close()
	else:
		JavaScriptBridge.eval("L2Packs.take(%d)" % id, true)
	ok = ok and FileAccess.file_exists(path)
	var line: = "%s %.1f MB in %.1f s%s" % [name, size / 1000000.0, (Time.get_ticks_msec() - t0) / 1000.0, 
		" (browser cache)" if cached else ""]
	if ok:
		print("[content] " + line)
	else:
		line = "download of %s failed (%s)" % [name, state]
		print("[content] " + line)
	web_log(line)
	_pending.erase(name)
	_progress.erase(name)
	return ok





func release(name: String) -> void :
	if not OS.has_feature("web") or name == "" or name == CODE_PACK or not _mounted.has(name)\
	or _pending.has(name) or core_packs().has(name):
		return
	_mounted.erase(name)
	DirAccess.remove_absolute(_pck(name))
	DirAccess.remove_absolute(_dir(name).path_join(name + ".md5"))


func _mount(name: String, md5: String) -> bool:


	var path: = _pck(name) if OS.has_feature("web") else ProjectSettings.globalize_path(_pck(name))
	var ok: = ProjectSettings.load_resource_pack(path, true)
	if ok:
		_mounted[name] = md5
	else:
		print("[content] could not mount %s" % name)
	return ok





func core_packs() -> Array:
	var out: = (manifest.get("core", []) as Array).duplicate()
	if OS.has_feature("web"):
		out = out.filter( func(n) -> bool: return not str(n).begins_with(BODY_PACK))
	return out


const BODY_PACK: = "core_chars_"
const CHARS_DIR: = "res://tiles/chars/"


static func body_pack(path: String) -> String:
	if not path.begins_with(CHARS_DIR):
		return ""
	var rest: = path.substr(CHARS_DIR.length())
	var slash: = rest.find("/")
	return BODY_PACK + rest.substr(0, slash) if slash > 0 else ""



func outdated(names: Array) -> Array:
	var out: = []
	for n in names:
		var want: = str(manifest.get("packs", {}).get(n, {}).get("md5", ""))
		if not _mounted.has(n) or (want != "" and str(_mounted[n]) != want):
			out.append(n)
	return out


func pack_size(name: String) -> int:
	return int(manifest.get("packs", {}).get(name, {}).get("size", 0))




func has_code() -> bool:
	return ResourceLoader.exists("res://login.tscn")



func _http_sync(url: String, timeout_s: float):
	var rest: = url.trim_prefix("http://")
	var slash: = rest.find("/")
	var hostport: = rest.substr(0, slash)
	var path: = rest.substr(slash)
	var host: = hostport.get_slice(":", 0)
	var port: = int(hostport.get_slice(":", 1)) if hostport.contains(":") else 80
	var deadline: = Time.get_ticks_msec() + int(timeout_s * 1000.0)
	var c: = HTTPClient.new()
	if c.connect_to_host(host, port) != OK:
		return null
	while c.get_status() == HTTPClient.STATUS_CONNECTING or c.get_status() == HTTPClient.STATUS_RESOLVING:
		c.poll()
		if Time.get_ticks_msec() > deadline:
			return null
		OS.delay_msec(5)
	if c.get_status() != HTTPClient.STATUS_CONNECTED:
		return null
	if c.request(HTTPClient.METHOD_GET, path, []) != OK:
		return null
	while c.get_status() == HTTPClient.STATUS_REQUESTING:
		c.poll()
		if Time.get_ticks_msec() > deadline:
			return null
		OS.delay_msec(5)
	if not c.has_response() or c.get_response_code() != 200:
		return null
	var out: = PackedByteArray()
	while c.get_status() == HTTPClient.STATUS_BODY:
		c.poll()
		var chunk: = c.read_response_body_chunk()
		if chunk.is_empty():
			if Time.get_ticks_msec() > deadline:
				return null
			OS.delay_msec(2)
		else:
			out.append_array(chunk)
	return out



func refresh_manifest() -> void :
	if _manifest_state == 2:
		return
	if _manifest_state == 1:
		while _manifest_state == 1:
			await get_tree().process_frame
		return
	_manifest_state = 1
	var req: = HTTPRequest.new()

	req.timeout = 30.0
	req.download_chunk_size = 1 << 20
	add_child(req)
	var err: = req.request(_url() + "/" + _platform() + "/manifest.json")
	if err == OK:
		var r: Array = await req.request_completed
		if r[0] == HTTPRequest.RESULT_SUCCESS and r[1] == 200:
			var d = JSON.parse_string((r[3] as PackedByteArray).get_string_from_utf8())
			if d is Dictionary:
				manifest = d
				var f: = FileAccess.open(PACK_DIR.path_join("manifest.json"), FileAccess.WRITE)
				if f != null:
					f.store_string(JSON.stringify(d))
		else:
			print("[content] no manifest from %s (%s %s)" % [_url(), r[0], r[1]])
	req.queue_free()
	_manifest_state = 2


static func _platform() -> String:

	if OS.has_feature("web"):
		var q: = web_param("platform")
		if q != "":
			return q


		if _web_phone():
			return "etc2lite"
		return "s3tc" if OS.has_feature("s3tc") else "etc2"
	return "etc2" if OS.has_feature("mobile") else "s3tc"


func tile_pack(key: String) -> String:
	return str(manifest.get("tiles", {}).get(key, ""))


func npc_pack(glb: String) -> String:
	return str(manifest.get("npcs", {}).get(glb, ""))



func has_tile(key: String) -> bool:
	return tile_pack(key) != ""


func ensure_tile(key: String) -> bool:


	if ResourceLoader.exists("res://tiles/world/%s.glb" % key) and not OS.has_feature("web"):
		return true
	await refresh_manifest()
	var name: = tile_pack(key)
	if name == "":
		return false
	return await ensure(name)


func ensure_npc(glb: String) -> bool:
	if ResourceLoader.exists(glb):
		return true
	await refresh_manifest()
	var name: = npc_pack(glb)
	if name == "":
		return false
	return await ensure(name)





func ensure_files(paths: Array) -> bool:
	var missing: = []
	for p in paths:
		if not ResourceLoader.exists(p) and not FileAccess.file_exists(p):
			missing.append(p)
	if missing.is_empty():
		return true
	await refresh_manifest()
	var ok: = true
	var files: Dictionary = manifest.get("files", {})
	for p in missing:
		var name: = str(files.get(p, ""))
		if name == "":
			name = body_pack(p)
		if name == "" or not await ensure(name):
			ok = false
	return ok





func ensure(name: String) -> bool:
	var info: Dictionary = manifest.get("packs", {}).get(name, {})
	var want: = str(info.get("md5", ""))
	if _mounted.has(name) and (want == "" or str(_mounted[name]) == want):
		return true
	if info.is_empty() and not manifest.get("packs", {}).is_empty():
		return false


	if _failed.has(name):
		if Time.get_ticks_msec() - int(_failed[name]) < RETRY_MS:
			return false
		_failed.erase(name)
	if _pending.has(name):
		while _pending.has(name):
			await get_tree().process_frame
		return _mounted.has(name)
	var path: = _pck(name)
	if not FileAccess.file_exists(path) or (want != "" and _stamp(name) != want):
		if not await _download(name, path, int(info.get("size", 0))):
			_failed[name] = Time.get_ticks_msec()
			pack_ready.emit(name, false)
			return false
		_set_stamp(name, want)
	var ok: = _mount(name, _stamp(name))
	if not ok:
		_failed[name] = Time.get_ticks_msec()
	pack_ready.emit(name, ok)
	return ok



func forget_failures() -> void :
	_failed.clear()


func _download(name: String, path: String, size: int) -> bool:
	if OS.has_feature("web"):
		return await _web_download(name, path, size)
	var req: = HTTPRequest.new()
	req.download_file = path + ".part"
	req.use_threads = true
	req.timeout = 300.0
	add_child(req)
	_pending[name] = req
	_progress[name] = 0.0
	var t0: = Time.get_ticks_msec()
	var err: = req.request(_url() + "/" + _platform() + "/" + name + ".pck")
	var ok: = false
	if err == OK:
		var done: = [false, 0, 0]
		req.request_completed.connect( func(result: int, code: int, _h, _body) -> void :
			done[0] = true
			done[1] = result
			done[2] = code)
		while not done[0]:
			if size > 0:
				_progress[name] = clampf(float(req.get_downloaded_bytes()) / size, 0.0, 1.0)
			await get_tree().process_frame
		ok = done[1] == HTTPRequest.RESULT_SUCCESS and done[2] == 200
	if ok:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
		DirAccess.rename_absolute(ProjectSettings.globalize_path(path + ".part"), 
			ProjectSettings.globalize_path(path))
		print("[content] %s %.1f MB in %.1f s" % [name, size / 1000000.0, (Time.get_ticks_msec() - t0) / 1000.0])
	else:
		print("[content] download of %s failed" % name)
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path + ".part"))
	req.queue_free()
	_pending.erase(name)
	_progress.erase(name)
	return ok



func progress(name: String) -> float:
	return float(_progress.get(name, -1.0))



func busy() -> Array:
	if _pending.is_empty():
		return [0, 1.0]
	var s: = 0.0
	for n in _progress:
		s += float(_progress[n])
	return [_pending.size(), s / maxf(_progress.size(), 1)]
