extends Node
##
## Tells the social windows when the app goes to the background and comes
## back (the server decides live delivery vs notice from whether the
## Messenger / Discord / AI window is "open": a window left open while the
## phone sleeps would swallow every message unread). One node under the
## main node, made by social_wnd.gd the first time a social window shows.

var windows: Array = []


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_PAUSED:
		for w in windows:
			w.app_paused()
	elif what == NOTIFICATION_APPLICATION_RESUMED:
		for w in windows:
			w.app_resumed()
