extends RefCounted
##
## Live streaming, native side (ui/stream_wnd.gd drives it). One API for both phones:
##   Android: com.godot.game.LiveStream (APK 0.7+, android/build/src/.../LiveStream.java) via
##            JavaClassWrapper - MediaProjection screen capture + MediaCodec H.264 / Opus.
##   iPhone:  the LiveStreamIOS GDExtension class (mobile_ios/livestream, built by the iOS CI) -
##            ReplayKit in-app capture (video + the app's own sound) + VideoToolbox / AudioToolbox.
## Both send plain RTP to the stream server exactly like the PC client.
##
## An app build without the native part (older APK / .ipa) reports supported() == false: the
## window then asks for the new app version. This file ships in core_code, so it must never call
## into a native class that is missing.

const JAVA_CLASS := "com.godot.game.LiveStream"
const IOS_CLASS := "LiveStreamIOS"

static var _java: Variant = null
static var _ios: Object = null
static var _looked := false


static func _find() -> void:
	if _looked:
		return
	_looked = true
	match OS.get_name():
		"Android":
			var c: Variant = JavaClassWrapper.wrap(JAVA_CLASS)
			if c != null and c.has_java_method("start"):
				_java = c
			else:
				print("[stream] not in this APK (needs 0.7+)")
		"iOS":
			if ClassDB.class_exists(IOS_CLASS):
				_ios = ClassDB.instantiate(IOS_CLASS)
			else:
				print("[stream] not in this app build")


static func supported() -> bool:
	_find()
	if _java != null:
		return bool(_java.isSupported())
	return _ios != null


## Game sound goes in the stream (Android 10+; always on iPhone).
static func audio_supported() -> bool:
	_find()
	if _java != null:
		return bool(_java.audioSupported())
	return _ios != null


## Android pushes the game's own mix from GDScript (AudioEffectCapture); iPhone captures it natively.
static func wants_pushed_audio() -> bool:
	_find()
	return _java != null and bool(_java.audioSupported())


## The system "allow screen recording" prompt. iPhone asks inside start() instead.
static func request_permission() -> void:
	_find()
	if _java != null:
		_java.requestPermission()


static func start(p: Dictionary) -> void:
	_find()
	var args := [str(p.get("ip", "")), int(p.get("port", 0)), int(p.get("rtcpPort", 0)), int(p.get("ssrc", 0)), int(p.get("pt", 96)),
		int(p.get("audioSsrc", 0)), int(p.get("audioPt", 111)), int(p.get("fps", 30)), int(p.get("kbps", 3000))]
	if _java != null:
		_java.start(args[0], args[1], args[2], args[3], args[4], args[5], args[6], args[7], args[8])
	elif _ios != null:
		_ios.call("start", args[0], args[1], args[2], args[3], args[4], args[5], args[6], args[7], args[8])


static func push_audio(frames: PackedVector2Array, mix_rate: int) -> void:
	if _java != null and frames.size() > 0:
		_java.pushAudio(frames.to_byte_array(), mix_rate)


static func stop() -> void:
	_find()
	if _java != null:
		_java.stop()
	elif _ios != null:
		_ios.call("stop")


## {"state": idle|asking|granted|denied|starting|live|error, "err", "frames", "audio", "packets", ...}
static func status() -> Dictionary:
	_find()
	var raw := ""
	if _java != null:
		raw = str(_java.status())
	elif _ios != null:
		raw = str(_ios.call("status"))
	if raw == "":
		return {"state": "idle"}
	var d = JSON.parse_string(raw)
	return d if d is Dictionary else {"state": "idle"}
