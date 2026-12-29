extends RefCounted
##
## Keeps the game connected while the app is in the background (Android).
##
## Android cuts the network of a backgrounded app (and may freeze or kill
## it), so minimizing used to drop the character out of the world within a
## minute. An app running a FOREGROUND SERVICE counts as in use: it keeps
## its process and its network. The service lives in the APK (0.6+):
## godot/android/build/src/com/godot/game/KeepAlive.java + KeepAliveService
## .java, declared in android/build/AndroidManifest.xml. It shows an ongoing
## notification ("your character stays online"); tapping it reopens the game.
##
## main.gd starts it on entering the world and stops it on leaving (login
## screen, disconnect, quit). An older APK has no KeepAlive class: every call
## is then a no-op, so this ships in core_code without breaking old installs.
## iOS has no equivalent (it suspends background apps); nothing happens there.

const JAVA_CLASS := "com.godot.game.KeepAlive"

static var _cls: Variant = null
static var _looked := false
static var _on := false


static func _java() -> Variant:
	if _looked:
		return _cls
	_looked = true
	if OS.get_name() != "Android":
		return null
	var c: Variant = JavaClassWrapper.wrap(JAVA_CLASS)
	if c == null or not c.has_java_method("start"):
		print("[keepalive] not in this APK (needs 0.6+)")
		return null
	_cls = c
	return _cls


## Show the notification and keep the connection while minimized.
static func start(character: String) -> void:
	var c: Variant = _java()
	if c == null or _on:
		return
	_on = true
	var who := character if character != "" else "Your character"
	c.start("L2 Crossover", "%s stays online while the game is in the background." % who)
	print("[keepalive] started")


## Remove the notification (the app may be closed by Android again).
static func stop() -> void:
	var c: Variant = _java()
	if c == null or not _on:
		return
	_on = false
	c.stop()
	print("[keepalive] stopped")
