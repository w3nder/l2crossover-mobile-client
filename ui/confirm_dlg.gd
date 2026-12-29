extends RefCounted
##
## The desktop's Yes / No dialog (the shared DialogBox, DIALOG_OKCancel) for
## the server's questions: ConfirmDlg 0xF3 (resurrection offers, summon to a
## friend, wedding, door and teleport prompts...) answered with DlgAnswer
## 0xC6, and the party loot-change vote (ExAskModifyPartyLooting, answered
## with D0:79). Questions queue: one shows at a time, the next after it is
## answered or its time runs out (a bar counts it down; the server gives up
## at that time on its own, so an unanswered one just goes).

const CT := "L2UI_CT1/"
const TEXT := Color8(220, 220, 220)
const CAPTION := Color8(230, 220, 190)

var hw = null
var queue: Array = []            # [{"text", "until", "total", "kind", "data"}]
var on_expire: Callable          # main.gd: a trade / duel question left unanswered is a "no"
var _hits: Array = []


## A question: `seconds` 0 = no time limit shown (15 s kept); below 0 =
## our own question (destroy, crystallize): no time limit, no bar.
func push(text: String, seconds: float, kind: String, data := {}) -> void:
	var s := seconds if seconds > 0.0 else 15.0
	var until := Time.get_ticks_msec() + int(s * 1000.0) if seconds >= 0.0 else -1
	queue.append({"text": text, "until": until, "total": s,
		"kind": kind, "data": data})


func active() -> bool:
	_expire()
	return not queue.is_empty()


func _expire() -> void:
	while not queue.is_empty() and int(queue[0]["until"]) >= 0 			and Time.get_ticks_msec() > int(queue[0]["until"]):
		var q: Dictionary = queue.pop_front()
		if on_expire.is_valid():
			q["yes"] = false
			on_expire.call(q)


## The answer to the question up now: returns it (with "yes") and moves on.
func answer(yes: bool) -> Dictionary:
	_expire()
	if queue.is_empty():
		return {}
	var q: Dictionary = queue.pop_front()
	q["yes"] = yes
	return q


func hits(_screen: Vector2) -> Array:
	return _hits


func draw(screen: Vector2) -> void:
	_hits = []
	if not active():
		return
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var q: Dictionary = queue[0]
	var lines := _wrap(str(q["text"]), 280.0)
	var n := mini(lines.size(), 5)
	var h := 30.0 + n * 15.0 + 44.0
	var s: Vector2 = Vector2(300, h) * u
	var r := Rect2(((screen - s) * 0.5 - Vector2(0, 40) * u).floor(), s)
	var o := r.position
	_hits.append([Rect2(Vector2.ZERO, screen), {"kind": "cf", "id": "swallow"}])
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	for k in n:
		hw.label_c(o, 150, 12 + k * 15, str(lines[k]), TEXT)
	var by := 16.0 + n * 15.0
	if int(q["until"]) >= 0:
		var left := clampf(float(int(q["until"]) - Time.get_ticks_msec()) / (float(q["total"]) * 1000.0), 0.0, 1.0)
		ci.draw_rect(Rect2(o + Vector2(20, by) * u, Vector2(260, 3) * u), Color(1, 1, 1, 0.1))
		ci.draw_rect(Rect2(o + Vector2(20, by) * u, Vector2(260 * left, 3) * u), Color8(176, 146, 92))
	for pair in [[Vector2(55, by + 10), "Yes", "yes"], [Vector2(165, by + 10), "No", "no"]]:
		var b := Rect2(o + pair[0] * u, Vector2(80, 26) * u)
		hw.split9(CT + "Button_DF", b, [4, 24, 28], [5, 21, 26])
		hw.label_c(o, pair[0].x + 40, pair[0].y + 6, str(pair[1]), CAPTION)
		_hits.append([b.grow(4.0 * u), {"kind": "cf", "id": str(pair[2])}])
	if queue.size() > 1:
		hw.label_r(o, 294, h - 14, "+%d" % (queue.size() - 1), Color8(150, 150, 150))


func _wrap(s: String, width: float) -> Array:
	var fs: int = hw.font.px(hw.u)
	var out := []
	var line := ""
	for word in s.split(" ", false):
		var tryl := word if line == "" else line + " " + word
		if hw.font.width(tryl, fs) / hw.u > width and line != "":
			out.append(line)
			line = word
		else:
			line = tryl
	if line != "":
		out.append(line)
	return out
