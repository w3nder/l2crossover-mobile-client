extends RefCounted
##
## Automatic resolution: when the picture gets too slow the 3D resolution
## goes down a step, and up again when there is room (the browser client's
## pace.js). `apply` is called when the factor has changed.

const STEPS := [1.0, 0.85, 0.7, 0.55]
const SLOW := 27.0

var apply: Callable
var _k := 0
var _slow := 0
var _fine := 0
var _rest := 0
var _again := 20
var _trial := {}


func factor() -> float:
	return STEPS[_k]


func _go(k: int) -> void:
	_k = clampi(k, 0, STEPS.size() - 1)
	_slow = 0
	_fine = 0
	if apply.is_valid():
		apply.call()


func off() -> void:
	_trial = {}
	_again = 20
	_rest = 0
	if _k != 0:
		_go(0)


## Twice a second; busy: the world is still being loaded, the numbers say
## nothing.
func tick(fps: float, busy: bool) -> void:
	if busy:
		_slow = 0
		_fine = 0
		return
	if _rest > 0:
		_rest -= 1
	if not _trial.is_empty():
		var l: Array = _trial["list"]
		l.append(fps)
		if l.size() < 6:
			return
		var got := 0.0
		for i in range(2, 6):
			got += float(l[i]) * 0.25
		var t := _trial
		_trial = {}
		if bool(t["down"]) and got < float(t["fps"]) * 1.08:
			# The picture's size is not what makes it slow.
			_rest = 120
			_go(_k - 1)
			return
		if not bool(t["down"]) and got < SLOW:
			# Too early: wait longer before the next try.
			_again = mini(160, _again * 2)
			_go(_k + 1)
			return
	if fps < SLOW:
		_fine = 0
		_slow += 1
		if _slow >= 4 and _rest == 0 and _k < STEPS.size() - 1:
			_trial = {"down": true, "fps": maxf(fps, 1.0), "list": []}
			_go(_k + 1)
	else:
		_slow = 0
		if _k > 0:
			_fine += 1
			if _fine >= _again * 2:
				_trial = {"down": false, "fps": fps, "list": []}
				_go(_k - 1)
