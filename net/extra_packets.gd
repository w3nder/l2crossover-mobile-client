extends RefCounted
##
## Sieges, the Olympiad, party matching and the command channel: their
## server packets read into [kind, what, data] (game_client.gd emits them as
## world events; main.gd hands them to ui/siege_wnd.gd, ui/olympiad_wnd.gd,
## ui/match_wnd.gd, ui/channel_wnd.gd). Layouts as the browser client reads
## them (browser_client/src/net.js).
##
## Vehicles (boats: VehicleInfo .. ValidateLocationInVehicle; airships: the
## Ex 0x60-0x6F ones) come out as ["vehicle", what, d], main.gd's vehicles:
##   info {oid, kind "boat"|"airship", x,y,z, h}        a vehicle seen / its place
##   go   {oid, x,y,z (where to), speed, [fx,fy,fz]}    it sails / flies there
##   at   {oid, x,y,z, h}                               it stopped / was checked
##   on   {oid (player), vid, x,y,z (on deck)}          a player got on
##   off  {oid, vid, x,y,z (world)}                     a player got off
##   walk {oid, vid, x,y,z (on deck)}                   a passenger walks on deck
##   stand{oid, vid, x,y,z, h}                          a passenger stands there
## Deck places are in the vehicle's own frame (VehicleMath in main.gd).

const OPS := [0x9C, 0x9D, 0xC9, 0xCA, 0xCB, 0x60, 0x6C, 0x6D, 0x6E, 0x6F, 0x7E, 0x7F, 0x80, 0xC0]
const EX := [0x08, 0x09, 0x0A, 0x12, 0x13, 0x14, 0x1A, 0x2D, 0x31, 0x35, 0x36, 0x4B, 0x5B, 0x7A, 0x7C, 0xD4,
	0x60, 0x63, 0x64, 0x65, 0x66, 0x6D, 0x6E, 0x6F]


static func read(op: int, p: RefCounted) -> Array:
	match op:
		0x60:  # VehicleInfo: a boat seen
			return ["vehicle", "info", {"oid": p.i32(), "kind": "boat", "x": p.i32(), "y": p.i32(), "z": p.i32(), "h": p.i32()}]
		0x6C:  # VehicleDeparture: it sails to a point
			var dep := {"oid": p.i32(), "speed": p.i32()}
			p.i32()  # rotation speed
			dep["x"] = p.i32()
			dep["y"] = p.i32()
			dep["z"] = p.i32()
			return ["vehicle", "go", dep]
		0x6D:  # VehicleCheckLocation
			return ["vehicle", "at", {"oid": p.i32(), "x": p.i32(), "y": p.i32(), "z": p.i32(), "h": p.i32()}]
		0xC0:  # VehicleStarted (state): nothing to draw
			return []
		0x6E:  # GetOnVehicle
			return ["vehicle", "on", {"oid": p.i32(), "vid": p.i32(), "x": p.i32(), "y": p.i32(), "z": p.i32()}]
		0x6F:  # GetOffVehicle
			return ["vehicle", "off", {"oid": p.i32(), "vid": p.i32(), "x": p.i32(), "y": p.i32(), "z": p.i32()}]
		0x7E:  # MoveToLocationInVehicle: to (deck), from (deck)
			return ["vehicle", "walk", {"oid": p.i32(), "vid": p.i32(), "x": p.i32(), "y": p.i32(), "z": p.i32()}]
		0x7F, 0x80:  # StopMoveInVehicle, ValidateLocationInVehicle
			return ["vehicle", "stand", {"oid": p.i32(), "vid": p.i32(), "x": p.i32(), "y": p.i32(), "z": p.i32(), "h": p.i32()}]
		0xC9:  # SiegeInfo: one castle's (or clan hall's) siege
			var d := {"id": p.i32(), "mine": p.i32() != 0, "owner_id": p.i32(), "owner": p.text(), "leader": p.text()}
			p.i32()
			d["ally"] = p.text()
			d["now"] = p.i32()
			d["date"] = p.i32()
			var times := []
			for i in p.i32():
				if p.left() < 4:
					break
				times.append(p.i32())
			d["times"] = times
			return ["siege", "info", d]
		0xCA:  # SiegeAttackerList
			return ["siege", "attackers", _besiegers(p, false)]
		0xCB:  # SiegeDefenderList
			return ["siege", "defenders", _besiegers(p, true)]
		0x9C:  # ListPartyWating: the party rooms
			p.i32()
			var rooms := []
			for i in p.i32():
				if p.left() < 20:
					break
				var r := {"id": p.i32(), "title": p.text(), "at": p.i32(), "min": p.i32(), "max": p.i32(),
					"most": p.i32(), "owner": p.text(), "n": p.i32()}
				for k in int(r["n"]):
					if p.left() < 6:
						break
					p.i32()
					p.text()
				rooms.append(r)
			return ["match", "rooms", {"list": rooms}]
		0x9D:  # PartyMatchDetail: the room we are in
			return ["match", "room", {"id": p.i32(), "most": p.i32(), "min": p.i32(), "max": p.i32(),
				"loot": p.i32(), "at": p.i32(), "title": p.text()}]
	return []


static func read_ex(ex: int, p: RefCounted) -> Array:
	match ex:
		0x60:  # ExAirShipInfo: an airship seen (captain, speeds, helm and fuel follow)
			var a := {"oid": p.i32(), "kind": "airship", "x": p.i32(), "y": p.i32(), "z": p.i32(), "h": p.i32()}
			p.i32()
			a["speed"] = p.i32()
			return ["vehicle", "info", a]
		0x63:  # ExGetOnAirShip
			return ["vehicle", "on", {"oid": p.i32(), "vid": p.i32(), "x": p.i32(), "y": p.i32(), "z": p.i32()}]
		0x64:  # ExGetOffAirShip
			return ["vehicle", "off", {"oid": p.i32(), "vid": p.i32(), "x": p.i32(), "y": p.i32(), "z": p.i32()}]
		0x65:  # ExMoveToLocationAirShip: to, from
			return ["vehicle", "go", {"oid": p.i32(), "x": p.i32(), "y": p.i32(), "z": p.i32(), "fx": p.i32(), "fy": p.i32(), "fz": p.i32()}]
		0x66:  # ExStopMoveAirShip
			return ["vehicle", "at", {"oid": p.i32(), "x": p.i32(), "y": p.i32(), "z": p.i32(), "h": p.i32()}]
		0x6D:  # ExMoveToLocationInAirShip: to (deck), heading
			return ["vehicle", "walk", {"oid": p.i32(), "vid": p.i32(), "x": p.i32(), "y": p.i32(), "z": p.i32()}]
		0x6E, 0x6F:  # ExStopMoveInAirShip, ExValidateLocationInAirShip
			return ["vehicle", "stand", {"oid": p.i32(), "vid": p.i32(), "x": p.i32(), "y": p.i32(), "z": p.i32(), "h": p.i32()}]
		0x14:  # ExShowCastleInfo: every castle, its owner, tax and siege date
			var list := []
			for i in p.i32():
				if p.left() < 14:
					break
				list.append({"id": p.i32(), "owner": p.text(), "tax": p.i32(), "date": p.i32()})
			return ["siege", "castles", {"list": list}]
		0x7A:  # ExOlympiadUserInfo: a fighter's gauges (no MP in it)
			p.u8()
			return ["olympiad", "user", {"oid": p.i32(), "name": p.text(), "class_id": p.i32(), "hp": p.i32(),
				"max_hp": p.i32(), "cp": p.i32(), "max_cp": p.i32(), "mp": 0, "max_mp": 0}]
		0x7C:  # ExOlympiadMode: 0 over, 2 fighting, 3 watching
			return ["olympiad", "mode", {"mode": p.u8()}]
		0x2D:  # ExOlympiadMatchEnd
			return ["olympiad", "end", {}]
		0xD4:  # ExReceiveOlympiad: 0 the matches, 1 a match's result
			if p.i32() == 0:
				var n: int = p.i32()
				p.i32()
				var games := []
				for i in n:
					if p.left() < 16:
						break
					games.append({"at": p.i32(), "kind": p.i32(), "state": p.i32(), "a": p.text(), "b": p.text()})
				return ["olympiad", "list", {"list": games}]
			var d := {"tie": p.i32() != 0, "winner": p.text()}
			p.i32()
			d["win"] = _fighters(p)
			p.i32()
			d["lose"] = _fighters(p)
			return ["olympiad", "result", d]
		0x08:  # ExPartyRoomMember: the room's members
			p.i32()
			var ms := []
			for i in p.i32():
				if p.left() < 26:
					break
				ms.append(_roomie(p))
				p.i32()
			return ["match", "members", {"list": ms}]
		0x0A:  # ExManagePartyRoomMember: one came, changed or went (2)
			var mode: int = p.i32()
			var m := _roomie(p)
			m["mode"] = mode
			return ["match", "member", m]
		0x09:  # ExClosePartyRoom
			return ["match", "close", {}]
		0x35:  # ExAskJoinPartyRoom
			return ["match", "ask", {"name": p.text()}]
		0x36:  # ExListPartyMatchingWaitingRoom
			p.i32()
			var w := []
			for i in p.i32():
				if p.left() < 10:
					break
				w.append({"name": p.text(), "class_id": p.i32(), "level": p.i32()})
			return ["match", "waiting", {"list": w}]
		0x12:  # ExOpenMPCC
			return ["channel", "open", {}]
		0x13:  # ExCloseMPCC
			return ["channel", "close", {}]
		0x1A:  # ExAskJoinMPCC
			return ["channel", "ask", {"name": p.text()}]
		0x31:  # ExMultiPartyCommandChannelInfo
			var c := {"leader": p.text()}
			p.i32()
			c["count"] = p.i32()
			var parties := []
			for i in p.i32():
				if p.left() < 10:
					break
				parties.append({"name": p.text(), "oid": p.i32(), "n": p.i32()})
			c["parties"] = parties
			return ["channel", "info", c]
		0x5B:  # ExMPCCPartyInfoUpdate: a party came (1) or went
			return ["channel", "party", {"name": p.text(), "oid": p.i32(), "n": p.i32(), "mode": p.i32()}]
		0x4B:  # ExMPCCShowPartyMemberInfo
			var cm := []
			for i in p.i32():
				if p.left() < 10:
					break
				cm.append({"name": p.text(), "oid": p.i32(), "class_id": p.i32()})
			return ["channel", "members", {"list": cm}]
	return []


static func _besiegers(p: RefCounted, defenders: bool) -> Dictionary:
	var d := {"id": p.i32(), "list": []}
	p.bytes(16)
	for i in p.i32():
		if p.left() < 20:
			break
		var c := {"id": p.i32(), "name": p.text(), "leader": p.text(), "crest": p.i32(), "kind": 0}
		p.i32()
		if defenders:
			c["kind"] = p.i32()
		p.i32()
		c["ally"] = p.text()
		p.text()
		c["ally_crest"] = p.i32()
		(d["list"] as Array).append(c)
	return d


static func _fighters(p: RefCounted) -> Array:
	var out := []
	for i in p.i32():
		if p.left() < 24:
			break
		var x := {"name": p.text(), "clan": p.text()}
		p.i32()
		x["class_id"] = p.i32()
		x["damage"] = p.i32()
		x["points"] = p.i32()
		x["diff"] = p.i32()
		out.append(x)
	return out


static func _roomie(p: RefCounted) -> Dictionary:
	return {"oid": p.i32(), "name": p.text(), "class_id": p.i32(), "level": p.i32(), "at": p.i32(), "kind": p.i32()}
