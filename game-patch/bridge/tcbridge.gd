extends Node
# Turing Complete external control bridge.
# Polls <bridge dir>/cmd.json for a request, executes it inside the running game
# and writes <bridge dir>/res.json with the result.
#
# The bridge dir defaults to "<user data dir>/tcbridge" so no absolute path is
# baked into the build; a TC_BRIDGE environment variable overrides it (used by
# the development launcher for isolated copies).

var BDIR = ""
var CMD = ""
var RES = ""
var LOG = ""
const POLL = 0.05

var _acc = 0.0
var _seq = 0

func _ready():
	BDIR = OS.get_environment("TC_BRIDGE")
	if BDIR == "":
		BDIR = OS.get_user_data_dir() + "/tcbridge"
	CMD = BDIR + "/cmd.json"
	RES = BDIR + "/res.json"
	LOG = BDIR + "/tcbridge.log"
	pause_mode = Node.PAUSE_MODE_PROCESS
	if get_parent() != null and get_parent() != get_tree().get_root():
		get_parent().remove_child(self)
		get_tree().get_root().add_child(self)
	var d = Directory.new()
	d.make_dir_recursive(BDIR)
	_log("ready pid=%d engine=%s" % [OS.get_process_id(), Engine.get_version_info().string])
	# Two marker files so external tools never have to guess the bridge folder or
	# when the bridge is usable:
	#   WHERE  -> absolute bridge directory
	#   ready  -> "<pid> <unix_seconds>", written only once _process runs
	_atomic_write(BDIR + "/WHERE", BDIR)
	# The markers must not claim "ready" here: at this point the game scene is
	# still building and a command arriving now can crash the backend.  `ready`
	# is published from _process once the level/backend nodes exist.
	for stale in ["ready", "busy", "cmd.json", "res.json"]:
		var sp = BDIR + "/" + stale
		if Directory.new().file_exists(sp):
			Directory.new().remove(sp)
	_started_ms = OS.get_ticks_msec()
	set_process(true)

var cam_pos = null
var cam_zoom = null

func _apply_cam():
	if cam_pos == null:
		return
	var c = get_node_or_null("/root/level/camera")
	if c == null:
		return
	c.position = cam_pos
	if cam_zoom != null:
		c.zoom = cam_zoom

func _process(delta):
	_publish_ready()
	_apply_cam()
	_acc += delta
	if _acc < POLL:
		return
	_acc = 0.0
	_poll()

var _last_id = ""

func _atomic_write(path, text):
	# Plain write: on Windows rename-over-existing fails often enough (file
	# still mapped by a reader) that the marker files would silently go stale.
	# These files are tiny and rewritten once per request, so a direct write is
	# good enough; readers retry on parse errors.
	var f = File.new()
	if f.open(path, File.WRITE) != OK:
		return false
	f.store_string(text)
	f.close()
	return true

var _started_ms = 0
var _ready_done = false

func _publish_ready():
	if _ready_done:
		return
	# Wait until the scene tree is usable: the backend singleton and the current
	# level must both exist, and the engine must have run for a while.
	if OS.get_ticks_msec() - _started_ms < 4000:
		return
	var backend = _o("backend")
	var g = _o("g")
	if backend == null or g == null:
		return
	if g.get("level") == null:
		return
	_ready_done = true
	_atomic_write(BDIR + "/ready", "%d %d" % [OS.get_process_id(), OS.get_unix_time()])
	_log("published ready pid=%d" % OS.get_process_id())

func _poll():
	var f = File.new()
	if not f.file_exists(CMD):
		return
	if f.open(CMD, File.READ) != OK:
		return
	var txt = f.get_as_text()
	f.close()
	# On Windows the client may still hold the file for a few milliseconds, so
	# removal can fail and the very same request would be executed again.  Every
	# request carries a unique id, which makes de-duplication safe.
	var parsed = JSON.parse(txt)
	var rid = ""
	if parsed.error == OK and typeof(parsed.result) == TYPE_DICTIONARY:
		rid = str(parsed.result.get("_rid", ""))
	if rid != "" and rid == _last_id:
		Directory.new().remove(CMD)
		return
	_last_id = rid
	Directory.new().remove(CMD)
	_log("cmd bytes=%d id=%s" % [txt.length(), rid])
	# busy.json lets a client distinguish "the game is stuck inside one command"
	# from "the game is dead" when a request times out.
	_atomic_write(BDIR + "/busy", JSON.print({"pid": OS.get_process_id(), "_rid": rid, "cmd": txt.strip_edges().substr(0, 120), "msec": OS.get_ticks_msec()}, ""))
	var res = _handle(txt)
	_write(res)
	Directory.new().remove(BDIR + "/busy")

func _write(data):
	var tmp = RES + ".tmp"
	var f = File.new()
	if f.open(tmp, File.WRITE) != OK:
		_log("cannot write result")
		return
	f.store_string(JSON.print(data, ""))
	f.close()
	var dd = Directory.new()
	for _i in range(6):
		if not dd.file_exists(RES):
			break
		if dd.remove(RES) == OK:
			break
		OS.delay_msec(5)
	for _i in range(6):
		if dd.rename(tmp, RES) == OK:
			return
		OS.delay_msec(5)
	_log("cannot rename result")

func _log(msg):
	_seq += 1
	var f = File.new()
	if f.open(LOG, File.READ_WRITE) != OK:
		f.open(LOG, File.WRITE)
	else:
		f.seek_end()
	f.store_line("%d %s" % [OS.get_ticks_msec(), msg])
	f.close()

func _handle(txt):
	var p = JSON.parse(txt)
	if p.error != OK:
		return {"ok": false, "error": "bad json: " + str(p.error) + " at " + str(p.error_line), "raw": txt}
	var req = p.result
	if typeof(req) != TYPE_DICTIONARY:
		return {"ok": false, "error": "request must be an object"}
	var ops = []
	if req.has("ops"):
		ops = req["ops"]
	else:
		ops = [req]
	var out = []
	for op in ops:
		out.append(_run_op(op))
	return {"ok": true, "_rid": req.get("_rid", ""), "results": out}

func _run_op(op):
	var kind = str(op.get("op", "eval"))
	if kind == "eval":
		return _eval(str(op.get("expr", "")), op)
	elif kind == "call":
		return _call(op)
	elif kind == "cmd":
		return _cmd(op)
	elif kind == "quit":
		get_tree().quit()
		return {"ok": true, "exited": true}
	else:
		return {"ok": false, "error": "unknown op " + kind}

func _objects():
	var o = {}
	o["backend"] = get_node_or_null("/root/backend")
	o["g"] = get_node_or_null("/root/g")
	o["f"] = get_node_or_null("/root/f")
	o["arch"] = get_node_or_null("/root/arch")
	o["tree"] = get_tree()
	o["root"] = get_tree().get_root()
	o["tcb"] = self
	return o

func _eval(expr, op):
	var objs = _objects()
	var names = []
	var vals = []
	for k in objs.keys():
		if objs[k] == null:
			continue
		names.append(k)
		vals.append(objs[k])
	if op.has("inputs") and typeof(op["inputs"]) == TYPE_DICTIONARY:
		for k in op["inputs"].keys():
			names.append(str(k))
			vals.append(_decode(op["inputs"][k]))
	# NOTE: never call e.free() on an Expression - it is a Reference and freeing
	# it crashes the engine with "Condition !_p is true (Dictionary::_unref)".
	var e = Expression.new()
	var err = e.parse(expr, PoolStringArray(names))
	if err != OK:
		var msg = e.get_error_text()
		return {"ok": false, "error": "parse %d: %s" % [err, msg], "expr": expr}
	var t0 = OS.get_ticks_msec()
	var r = e.execute(vals, self, true)
	var dt = OS.get_ticks_msec() - t0
	var failed = e.has_execute_failed()
	var msg2 = e.get_error_text()
	if failed:
		return {"ok": false, "error": "exec: " + msg2, "expr": expr, "ms": dt}
	return {"ok": true, "expr": expr, "ms": dt, "value": _jsonify(r), "type": typeof(r)}

func _call(op):
	var objs = _objects()
	var target = str(op.get("target", "backend"))
	if not objs.has(target) or objs[target] == null:
		return {"ok": false, "error": "no target " + target}
	var obj = objs[target]
	var method = str(op.get("method", ""))
	var args = []
	if op.has("args"):
		args = _decode(op["args"])
	if not obj.has_method(method):
		return {"ok": false, "error": "no method %s.%s" % [target, method]}
	var t0 = OS.get_ticks_msec()
	var r = obj.callv(method, args)
	var dt = OS.get_ticks_msec() - t0
	return {"ok": true, "target": target, "method": method, "ms": dt, "value": _jsonify(r), "type": typeof(r)}

# ---- helpers callable from expressions ----

func _resolve(t):
	if typeof(t) == TYPE_OBJECT:
		return t
	var s = str(t)
	if s.begins_with("/"):
		return get_node_or_null(s)
	return get_node_or_null("/root/" + s)

func prop(target, name):
	var n = _resolve(target)
	if n == null:
		return null
	return _jsonify(n.get(name))

func setprop(target, name, value):
	var n = _resolve(target)
	if n == null:
		return false
	n.set(name, _decode(value))
	return true

func props(target, filter):
	var n = _resolve(target)
	if n == null:
		return {}
	var out = {}
	for p in n.get_property_list():
		var nm = str(p.get("name"))
		if str(filter) != "" and nm.find(str(filter)) < 0:
			continue
		out[nm] = _jsonify(n.get(nm))
	return out

func methods(target, filter):
	var n = _resolve(target)
	if n == null:
		return []
	var out = []
	for m in n.get_method_list():
		var nm = str(m.get("name"))
		if str(filter) != "" and nm.find(str(filter)) < 0:
			continue
		out.append(nm)
	return out

func ping():
	return {"pong": OS.get_ticks_msec(), "pid": OS.get_process_id()}

func info():
	var o = _objects()
	var d = {}
	for k in o.keys():
		if o[k] == null:
			d[k] = null
		elif typeof(o[k]) == TYPE_OBJECT:
			d[k] = str(o[k]) if not (o[k] is Node) else str(o[k].get_path())
		else:
			d[k] = str(o[k])
	d["scene"] = str(get_tree().get_current_scene())
	return d

func has_methods(target, text):
	var o = _objects()
	if not o.has(target) or o[target] == null:
		return []
	var res = []
	for m in o[target].get_method_list():
		if str(m["name"]).find(text) >= 0:
			res.append(m["name"])
	return res

func args_for(target, method):
	var o = _objects()
	if not o.has(target) or o[target] == null:
		return {}
	for m in o[target].get_method_list():
		if str(m["name"]) == method:
			return m
	return {}

func stringify(v):
	return str(v)

func _decode(v):
	if typeof(v) == TYPE_ARRAY:
		var a = []
		for x in v:
			a.append(_decode(x))
		return a
	if typeof(v) == TYPE_DICTIONARY:
		if v.has("__int"):
			return int(v["__int"])
		if v.has("__float"):
			return float(v["__float"])
		if v.has("__str"):
			return str(v["__str"])
		if v.has("__vec2"):
			return Vector2(float(v["__vec2"][0]), float(v["__vec2"][1]))
		if v.has("__null"):
			return null
		var d = {}
		for k in v.keys():
			d[str(k)] = _decode(v[k])
		return d
	return v

func _jsonify(v):
	var t = typeof(v)
	if t == TYPE_NIL or t == TYPE_BOOL or t == TYPE_INT or t == TYPE_REAL or t == TYPE_STRING:
		return v
	if t == 19 or t == 20 or t == 21 or t == 22 or t == 23 or t == 24 or t == 25 or t == 26:
		var a = []
		for x in v:
			a.append(_jsonify(x))
		return a
	if t == TYPE_DICTIONARY:
		var d = {}
		for k in v.keys():
			d[str(k)] = _jsonify(v[k])
		return d
	if t == TYPE_VECTOR2:
		return {"__vec2": [v.x, v.y]}
	if t == TYPE_VECTOR3:
		return {"__vec3": [v.x, v.y, v.z]}
	if t == TYPE_RECT2:
		return {"__rect2": [v.position.x, v.position.y, v.size.x, v.size.y]}
	if t == TYPE_COLOR:
		return {"__color": [v.r, v.g, v.b, v.a]}
	if t == 24:
		var a2 = []
		for x in v:
			a2.append({"__vec2": [x.x, x.y]})
		return a2
	if t == 20:
		var s = ""
		for b in v:
			s += char(b)
		return {"__bytes_len": v.size(), "__str": s}
	if v is Node:
		return {"__node": str(v.get_path()), "class": v.get_class()}
	return {"__obj": str(v), "class": v.get_class() if v is Object else "?"}

# ================= high level game commands =================
#
# NOTE on calling into the Nim backend from GDScript: Vector2 arguments crash
# the game ("Index p_index = 0 is out of bounds") when passed as Vector2
# Variants; pass [x, y] arrays instead. GDScript-side game APIs
# (f.*, input.*) still want real Vector2.

func _o(n):
	return get_node_or_null("/root/" + n)

func _nd(p):
	return get_node_or_null(p)

func _np(p, pn, dflt = null):
	var n = get_node_or_null(p)
	if n == null:
		return dflt
	var v = n.get(pn)
	if v == null:
		return dflt
	return v

func _pa(a):
	# any point-ish value -> [x, y] integer array (for backend.* calls)
	if typeof(a) == TYPE_VECTOR2:
		return [int(a.x), int(a.y)]
	if (typeof(a) == TYPE_ARRAY) and a.size() >= 2:
		return [int(a[0]), int(a[1])]
	return [0, 0]

func _v2(a):
	if typeof(a) == TYPE_VECTOR2:
		return a
	if typeof(a) == TYPE_ARRAY and a.size() >= 2:
		return Vector2(int(a[0]), int(a[1]))
	return Vector2(0, 0)

func _path(a):
	# point list -> PoolVector2Array (for f.* / input.* GDScript calls)
	var p = PoolVector2Array()
	if typeof(a) == TYPE_ARRAY:
		for x in a:
			p.append(_v2(x))
	return p

func _parr(a):
	# point list -> Array of [x,y] (for backend.* calls)
	var p = []
	if typeof(a) == TYPE_ARRAY:
		for x in a:
			p.append(_pa(x))
	return p

func _txt(v):
	if v == null:
		return ""
	return str(v)

func _input_node():
	return _nd("/root/level/camera/input")

func _ui_node():
	return _nd("/root/level/camera/ui")

func _levels_node():
	return _nd("/root/level/levels")

func _errors():
	var out = []
	var em = _np("/root/level/levels", "error_messages")
	if typeof(em) == TYPE_DICTIONARY:
		for k in em.keys():
			out.append(str(k) + "=" + _txt(em[k]))
	return out

func _status():
	var g = _o("g")
	var backend = _o("backend")
	var st = {}
	var id = ""
	var lv = g.get("level") if g != null else null
	if lv != null:
		id = str(lv.name)
	st["level"] = id
	st["title"] = _txt(backend.get_level_title(id))
	st["complete"] = backend.is_complete(id)
	st["unlocked"] = backend.is_unlocked(id)
	st["playground"] = backend.level_is_playground(id)
	st["tick"] = g.get("tick")
	var ins = g.get("inputs")
	st["input_count"] = ins.size() if typeof(ins) == TYPE_ARRAY else 0
	if typeof(ins) == TYPE_ARRAY:
		st["inputs"] = _jsonify(ins.slice(0, min(24, ins.size())))
	st["outputs"] = _jsonify(g.get("outputs"))
	st["code_level"] = backend.get_loaded_level_code()
	st["schematic"] = _txt(backend.get_current_schematic_name())
	st["trials"] = backend.get_level_trials(id)
	var sc = backend.get_current_schematic()
	if typeof(sc) == TYPE_ARRAY and sc.size() >= 3:
		st["components"] = sc[0].size()
		st["wires"] = sc[1].size()
	st["bounds"] = _bounds()
	st["objective"] = _txt(_np("/root/level/dialogue/program_edit/ide/level_objective", "bbcode_text"))
	st["info"] = _txt(_np("/root/level/level_info", "text"))
	st["errors"] = _errors()
	var lnode = _levels_node()
	if lnode != null:
		var act = []
		for c in lnode.get_children():
			if c.get("visible") == true:
				act.append(str(c.name))
		st["visible"] = act
	return st

func _bounds():
	# Each canvas (sandbox / architecture / component factory) has its own hard
	# coded rectangle; the level node carries it in `size` = [x0, y0, x1, y1].
	var g = _o("g")
	if g == null:
		return {}
	var lv = g.get("level")
	if lv == null:
		return {}
	var sz = lv.get("size")
	if typeof(sz) != TYPE_ARRAY or sz.size() < 4:
		return {}
	return {"x0": int(sz[0]), "y0": int(sz[1]), "x1": int(sz[2]), "y1": int(sz[3])}

func _levels():
	var backend = _o("backend")
	var data = backend.get_level_data()
	var out = []
	var ids = []
	if typeof(data) == TYPE_DICTIONARY:
		ids = data.keys()
	ids.sort()
	for k in ids:
		var id = str(k)
		var e = {}
		e["id"] = id
		e["title"] = _txt(backend.get_level_title(id))
		e["complete"] = backend.is_complete(id)
		e["unlocked"] = backend.is_unlocked(id)
		var meta = data[k]
		if typeof(meta) == TYPE_DICTIONARY and meta.has("unlocks_components"):
			e["unlocks"] = _jsonify(meta["unlocks_components"])
		out.append(e)
	return out

func _budget():
	var backend = _o("backend")
	var g = _o("g")
	var b = backend.get_component_budget(g.get("LEVEL_DEV_MODE") == true, g.get("is_campaign") == true)
	return _jsonify(b)

func _board():
	var backend = _o("backend")
	var sc = backend.get_current_schematic()
	var comps = []
	var wires = []
	if typeof(sc) == TYPE_ARRAY and sc.size() >= 2:
		for k in sc[0].keys():
			var c = sc[0][k]
			var e = {}
			e["id"] = int(k)
			e["kind"] = str(c[0])
			e["pos"] = _pa(c[1])
			e["rot"] = int(c[2])
			e["comment"] = _txt(c[5]) if c.size() > 5 else ""
			comps.append(e)
		for k in sc[1].keys():
			var w = sc[1][k]
			var f = {}
			f["id"] = int(k)
			# schematic wire layout is [kind, points, color, error_state, comment]
			# (input.update_wires reads them in exactly that order), so w[0] is the
			# KIND - reporting it as the colour made every wire look colour 0.
			if typeof(w) == TYPE_ARRAY and w.size() >= 2:
				f["kind"] = w[0]
				f["points"] = _parr(w[1])
				if w.size() > 2:
					f["color"] = w[2]
				if w.size() > 3:
					f["error_state"] = w[3]
				if w.size() > 4:
					f["comment"] = str(w[4])
			wires.append(f)
	var names = _custom_names()
	for c in comps:
		if c["kind"] == "Custom":
			var sc2 = backend.get_current_schematic()
			var cid = 0
			for k in sc2[0].keys():
				if int(k) == int(c["id"]) and sc2[0][k].size() > 4:
					cid = int(sc2[0][k][4])
			c["custom_id"] = str(cid)
			if names.has(str(cid)):
				c["custom_name"] = names[str(cid)]
	var out = {}
	out["level"] = _status()["level"]
	out["components"] = comps
	out["wires"] = wires
	return out

func _custom_names():
	# uuid -> display name for the player's own components
	var backend = _o("backend")
	var out = {}
	var lst = backend.get_custom_components()
	if typeof(lst) == TYPE_ARRAY:
		for e in lst:
			if typeof(e) == TYPE_ARRAY and e.size() >= 2:
				out[str(int(e[1]) if typeof(e[1]) == TYPE_INT else e[1])] = str(e[0])
			elif typeof(e) == TYPE_DICTIONARY:
				out[str(e.get("id", ""))] = str(e.get("name", ""))
	return out

func _res(op, d):
	# mutating commands used to return the whole board (~55 KB JSON) on every
	# call, which made batches of 10+ edits very slow.  The board is now opt-in:
	# pass board:true when you really need it (or call `board` once at the end).
	if op.get("board", false) == true:
		d["board"] = _board()
	return d

func _pin_list(c, pn):
	var out = []
	var pins = c.get(pn)
	if typeof(pins) == TYPE_ARRAY:
		for i in range(pins.size()):
			var pin = pins[i]
			var e = {"i": i}
			if pin != null:
				var pp = pin.get("position")
				if pp != null:
					e["pos"] = _pa(pp)
				var idx = pin.get("pin_index")
				if idx != null:
					e["pin_index"] = int(idx)
			out.append(e)
	return out

func _pins():
	var g = _o("g")
	var comps = g.get("components")
	# Only components that are really on the current board: g.components also
	# holds the campaign map nodes (LevelGate, coordinates x20) which used to
	# pollute this list and produce absurd pin coordinates.
	var live = {}
	var sc = _o("backend").get_current_schematic()
	if typeof(sc) == TYPE_ARRAY and sc.size() > 0:
		for k in sc[0].keys():
			live[int(k)] = true
	var out = []
	if typeof(comps) == TYPE_DICTIONARY:
		for k in comps.keys():
			var c = comps[k]
			if c == null:
				continue
			if int(k) != 0 and not live.has(int(k)):
				continue
			var e = {}
			e["id"] = int(k)
			e["kind"] = _txt(c.get("kind"))
			var cp = c.get("position")
			e["pos"] = _pa(cp) if cp != null else [0, 0]
			e["rot"] = int(c.get("rotation"))
			e["in"] = _pin_list(c, "input_pins")
			e["out"] = _pin_list(c, "output_pins")
			out.append(e)
	return out

func _cmd_open(op):
	var lvl = str(op.get("level", ""))
	if lvl == "":
		return {"ok": false, "error": "level required"}
	_hide_title()
	_o("f").load_level(lvl, str(op.get("schematic", "")))
	return {"ok": true, "status": _status()}

func _uid(value):
	# Component uuids exceed 2^53, so JSON numbers lose precision.  Callers may
	# pass the id as a string ("5504552237293418089") and we convert it here.
	if typeof(value) == TYPE_STRING:
		return int(value)
	if typeof(value) == TYPE_REAL:
		return int(round(value))
	if typeof(value) == TYPE_INT:
		return int(value)
	return 0

func _place_one(backend, g, f, kind, pos, rot, custom, dev):
	var b = _bounds()
	if b.size() > 0 and (pos[0] < b["x0"] or pos[0] > b["x1"] or pos[1] < b["y0"] or pos[1] > b["y1"]):
		return {"ok": false, "reason": "out_of_bounds", "error": "out of bounds: " + str(pos), "bounds": b}
	var okp = backend.can_place_components(dev, [[kind, custom, pos, rot]], g.get("is_campaign") == true)
	if okp == false and dev:
		g.set("LEVEL_DEV_MODE", true)
		g.set("is_campaign", false)
		okp = backend.can_place_components(true, [[kind, custom, pos, rot]], false)
	if okp == false:
		return {"ok": false, "reason": "cannot_place", "error": "cannot place " + kind + " at " + str(pos), "budget": _budget()}
	var id = backend.add_component(kind, pos, rot, custom, "")
	if id == null:
		return {"ok": false, "reason": "add_component", "error": "add_component returned null"}
	var cid = int(id)
	if cid < 0:
		return {"ok": false, "reason": "add_component", "error": "add_component returned " + str(cid)}
	f.update_gate_score()
	var ui = _ui_node()
	if ui != null:
		ui.update_component_button_costs()
	var upd = backend.commit_board_change([cid], [])
	var inp = _input_node()
	if inp != null and typeof(upd) == TYPE_ARRAY:
		for w in upd:
			inp.update_wires(w)
	f.init_component(cid)
	f.refresh_state_ui()
	if inp != null:
		inp.on_change_after_backend_update()
	return {"ok": true, "id": cid}

func _cmd_place(op):
	var backend = _o("backend")
	var g = _o("g")
	var f = _o("f")
	var dev = g.get("LEVEL_DEV_MODE") == true or op.get("dev", false) == true
	var kind = str(op.get("kind", ""))
	if kind == "":
		return {"ok": false, "error": "kind required"}
	if dev:
		g.set("LEVEL_DEV_MODE", true)
	return _place_one(backend, g, f, kind, _pa(op.get("pos", [0, 0])), int(op.get("rot", 0)), _uid(op.get("custom_id", 0)), dev)

func _wire_one(backend, f, pts, wk, color, comment):
	var id = backend.add_wire(pts, wk, color, 0)
	if id == null or int(id) < 0:
		return {"ok": false, "reason": "add_wire", "error": "add_wire failed (endpoint not on a pin?)"}
	var wid = int(id)
	f.add_wire(wid, _path(pts), wk, color, 0, comment)
	# commit_board_change returns the wire ids whose render/drone paths must be
	# rebuilt; skipping this kills the process about a second later.
	var upd = backend.commit_board_change([], [wid])
	var inp = _input_node()
	if inp != null and typeof(upd) == TYPE_ARRAY:
		for w in upd:
			inp.update_wires(int(w))
	var ui = _ui_node()
	if ui != null:
		ui.update_component_button_costs()
	f.refresh_state_ui()
	if inp != null:
		inp.on_change_after_backend_update()
	# Endpoints are only electrically connected when they sit on a pin cell; the
	# backend happily stores a dangling wire, so report both facts separately.
	var ends = 0
	var cells = _pin_cells()
	if pts.size() >= 2:
		for cell in [pts[0], pts[pts.size() - 1]]:
			if cells.has(str(cell[0]) + "," + str(cell[1])):
				ends += 1
	# The backend silently drops a wire whose endpoint is not a pin cell, so the
	# call looks successful while nothing was created.  Verify it is really in
	# the schematic and report it.
	var sc = backend.get_current_schematic()
	var created = false
	var stored = 0
	if typeof(sc) == TYPE_ARRAY and sc.size() > 1:
		for k in sc[1].keys():
			if int(str(k)) == wid:
				created = true
				var wv = sc[1][k]
				if typeof(wv) == TYPE_ARRAY and wv.size() > 1 and typeof(wv[1]) == TYPE_ARRAY:
					stored = wv[1].size()
	if not created:
		return {"ok": false, "id": wid, "created": false, "reason": "not_stored",
			"error": "wire was not stored: an endpoint is probably not on a pin"}
	return {"ok": true, "id": wid, "created": true, "sent": pts.size(), "stored": stored,
		"connected_ends": ends, "connected": ends > 0}

# The backend stores a wire but derives its RENDER path from the point list: a
# cell-by-cell list yields the full polyline, while a sparse corner list collapses
# to a single point and the wire stays invisible (only the endpoint dots show).
func _densify(pts):
	var out = []
	for i in range(pts.size()):
		if i == 0:
			out.append(pts[0])
			continue
		var a = out[out.size() - 1]
		var b = pts[i]
		var dx = 0
		var dy = 0
		if b[0] > a[0]:
			dx = 1
		elif b[0] < a[0]:
			dx = -1
		if b[1] > a[1]:
			dy = 1
		elif b[1] < a[1]:
			dy = -1
		if dx != 0 and dy != 0:
			return []
		var c = [a[0], a[1]]
		while c[0] != b[0] or c[1] != b[1]:
			c = [c[0] + dx, c[1] + dy]
			out.append(c)
			if out.size() > 120:
				return []
	return out

const WIRE_COLORS = 12

func _cmd_wire(op):
	var raw = op.get("points", [])
	var given = _parr(raw)
	if given.size() < 2:
		return {"ok": false, "error": "need at least 2 points"}
	var pts = _densify(given)
	if pts.size() == 0:
		return {"ok": false, "error": "points must be axis-aligned cell steps (no diagonals, max 120 cells)"}
	if pts.size() > 120:
		return {"ok": false, "error": "too many points (max 120)", "points": pts.size()}
	var color = int(op.get("color", 0))
	if color < 0 or color >= WIRE_COLORS:
		# an out-of-range colour makes f.add_wire die indexing g.pin_textures,
		# which leaves the wire electrically connected but invisible
		return {"ok": false, "error": "color must be 0..%d" % (WIRE_COLORS - 1), "color": color}
	var r = _wire_one(_o("backend"), _o("f"), pts, int(op.get("wire_kind", 0)), color, str(op.get("comment", "")))
	if typeof(r) == TYPE_DICTIONARY:
		r["points"] = pts.size()
	return _res(op, r)

# Deleting on a COMPLETED level is allowed by the backend for wires but refused
# for components, so a "clear" there silently erases wires and keeps the parts -
# exactly how a finished sandbox board got damaged once.  Require force=true.
func _guard_complete(op, what):
	var b = _o("backend")
	var g = _o("g")
	if b == null or g == null:
		return null
	var lv = g.get("level")
	if lv == null:
		return null
	if b.is_complete(str(lv.name)) != true:
		return null
	if op.get("force", false) == true:
		return null
	return {"ok": false, "error": "%s on a completed level is permanent; pass force=true to allow it" % what,
		"level": str(lv.name), "hint": "open an unfinished level, or set force=true"}

func _cmd_delete(op):
	if op.has("ids"):
		return _cmd_delete_ids(op)
	if op.has("id"):
		return _cmd_delete_ids(op)
	var point = op.get("pos", op.get("point", null))
	if point == null:
		return {"ok": false, "error": "pos / id / ids required"}
	var r = _raw_delete(point)
	if r.get("ok") != true:
		return r
	return _res(op, r)

func _cmd_delete_ids(op):
	var blocked = _guard_complete(op, "delete")
	if blocked != null:
		return blocked
	# NOTE: never call backend.get_component(id) for an id that may be gone -
	# the Nim side raises KeyError and the process dies.  Positions come from
	# get_current_schematic() instead.
	var backend = _o("backend")
	var ids = op.get("ids", op.get("id", []))
	if typeof(ids) != TYPE_ARRAY:
		ids = [ids]
	var gone = []
	var failed = []
	for rawid in ids:
		var cid = int(rawid)
		var sc = backend.get_current_schematic()
		if typeof(sc) != TYPE_ARRAY or typeof(sc[0]) != TYPE_DICTIONARY:
			failed.append(cid)
			continue
		# schematic keys may be ints or strings depending on the Nim marshalling
		var pos = null
		for k in sc[0].keys():
			if int(str(k)) == cid:
				pos = sc[0][k][1]
				break
		if pos == null:
			failed.append(cid)
			continue
		var r = _raw_delete(pos)
		if r.get("ok") == true:
			gone.append(cid)
		else:
			failed.append(cid)
	return _res(op, {"ok": failed.size() == 0, "deleted": gone, "failed": failed})

func _raw_delete(point):
	# delete whatever sits on this cell, driven by the backend (no Vector2 leak)
	var backend = _o("backend")
	var g = _o("g")
	var f = _o("f")
	var dev = g.get("LEVEL_DEV_MODE") == true
	# NOTE: backend.delete_at_point refuses (returns [false]) when the campaign
	# flag is true, even on an editable level, so we always pass false here.
	var r = backend.delete_at_point(_pa(point), dev, false)
	if typeof(r) != TYPE_ARRAY or r.size() < 3:
		return {"ok": false, "error": "delete_at_point returned " + str(r)}
	for cid in r[1]:
		f.delete_component(int(cid))
	for wid in r[2]:
		f.delete_wire(int(wid))
	backend.finish_delete_dragging()
	var inp = _input_node()
	if inp != null:
		inp.on_change_after_backend_update()
	return {"ok": r[0] == true, "components": _jsonify(r[1]), "wires": _jsonify(r[2])}

func _cmd_clear(op):
	var blocked = _guard_complete(op, "clear")
	if blocked != null:
		return blocked
	var backend = _o("backend")
	var mine = 0
	for i in range(400):
		var sc = backend.get_current_schematic()
		if typeof(sc) != TYPE_ARRAY or typeof(sc[0]) != TYPE_DICTIONARY or sc[0].size() == 0:
			break
		var pick = null
		for kk in sc[0].keys():
			if not str(sc[0][kk][0]).begins_with("Level"):
				pick = kk
				break
		if pick == null:
			break
		_raw_delete(sc[0][pick][1])
		mine += 1
	var wgone = 0
	for i in range(800):
		var sc2 = backend.get_current_schematic()
		if typeof(sc2) != TYPE_ARRAY or typeof(sc2[1]) != TYPE_DICTIONARY or sc2[1].size() == 0:
			break
		var ks = sc2[1].keys()
		var w = sc2[1][ks[0]]
		if typeof(w) != TYPE_ARRAY or w.size() < 2 or typeof(w[1]) != TYPE_ARRAY or w[1].size() == 0:
			break
		_raw_delete(w[1][0])
		wgone += 1
	return _res(op, {"ok": true, "deleted": mine, "wires": wgone})

func _cmd_tick(op):
	var f = _o("f")
	var silent = op.get("silent", true)
	if typeof(silent) != TYPE_BOOL:
		silent = true
	var mode = int(op.get("mode", 0))
	var ign = op.get("ignore_breakpoints", true)
	if typeof(ign) != TYPE_BOOL:
		ign = true
	var r = f.tick(silent, mode, ign)
	return {"ok": true, "result": _result_of(r), "status": _status()}

func _result_of(r):
	if typeof(r) != TYPE_ARRAY:
		return r
	if r.size() == 0:
		return r
	return r[3] if r.size() > 3 else r[0]

func _cmd_run(op):
	var f = _o("f")
	var silent = op.get("silent", true)
	if typeof(silent) != TYPE_BOOL:
		silent = true
	var mode = int(op.get("mode", 0))
	var ign = op.get("ignore_breakpoints", true)
	if typeof(ign) != TYPE_BOOL:
		ign = true
	var maxn = int(op.get("max_ticks", 64))
	if maxn <= 0:
		maxn = 64
	var last = null
	var n = 0
	while n < maxn:
		var r = f.tick(silent, mode, ign)
		n += 1
		if typeof(r) != TYPE_ARRAY or r.size() == 0:
			last = null
			break
		last = _result_of(r)
		if last != 1:
			break
	return {"ok": true, "ticks": n, "last": last, "status": _status()}

func _cmd_reset(op):
	var f = _o("f")
	f.reset_level(true)
	return {"ok": true, "status": _status()}

func _cmd_complete(op):
	var lvls = _levels_node()
	if lvls == null:
		return {"ok": false, "error": "no levels node"}
	var fw = op.get("first_win", false)
	if typeof(fw) != TYPE_BOOL:
		fw = false
	lvls.complete(fw, true)
	return {"ok": true, "status": _status()}

func _cmd_input(op):
	var g = _o("g")
	var vals = op.get("values", [])
	if typeof(vals) != TYPE_ARRAY or vals.size() == 0:
		return {"ok": false, "error": "values required"}
	var cur = g.get("inputs")
	if typeof(cur) != TYPE_ARRAY:
		cur = []
	var out = []
	for i in range(cur.size()):
		out.append(cur[i])
	for i in range(vals.size()):
		var v = vals[i]
		if typeof(v) == TYPE_DICTIONARY and v.has("index"):
			var idx = int(v["index"])
			while out.size() <= idx:
				out.append(0)
			out[idx] = int(v["value"])
		elif i < out.size():
			out[i] = int(v)
		else:
			out.append(int(v))
	g.set("inputs", out)
	return {"ok": true, "inputs": _jsonify(out.slice(0, min(24, out.size())))}

# The title screen is a CanvasLayer overlay that keeps covering the board even
# after a level is loaded, so screenshots would capture the menu instead.
func _hide_title():
	var r = get_tree().get_root()
	var t = r.get_node_or_null("level/title_screen")
	if t != null and t.has_method("hide_title"):
		t.hide_title()

func _cmd_shot(op):
	_hide_title()
	var img = get_viewport().get_texture().get_data()
	img.flip_y()
	var path = str(op.get("path", BDIR + "/shot.png"))
	var err = img.save_png(path)
	return {"ok": err == OK, "path": path, "err": err}

func _cmd_press(op):
	var p = str(op.get("path", ""))
	var n = _nd(p)
	if n == null:
		return {"ok": false, "error": "no node " + p}
	if n.has_method("_pressed"):
		n._pressed()
		return {"ok": true, "pressed": p}
	n.emit_signal("pressed")
	return {"ok": true, "emitted": p}

func _cmd_cam(op):
	# force the camera every frame (the game re-centers it in its own _process)
	if op.get("clear", false) == true:
		cam_pos = null
		cam_zoom = null
	else:
		cam_pos = _v2(op.get("pos", [0, 0]))
		if op.has("zoom"):
			cam_zoom = _v2(op.get("zoom"))
	var c = get_node_or_null("/root/level/camera")
	return {"ok": true, "pos": (c.position if c != null else null), "zoom": (c.zoom if c != null else null)}

# Run a multi-line GDScript body inside the game.  The body is compiled at
# runtime, so a syntax error is reported instead of killing the process.
func _cmd_script(op):
	var code = str(op.get("code", ""))
	if code.strip_edges() == "":
		return {"ok": false, "error": "code required"}
	var src = "extends Reference\n\nfunc run(ctx):\n"
	var lines = code.replace("\r\n", "\n").split("\n")
	for l in lines:
		src += "\t" + l + "\n"
	src += "\treturn null\n"
	var gd = GDScript.new()
	gd.set_source_code(src)
	var err = gd.reload()
	if err != OK:
		return {"ok": false, "error": "parse error (code %d)" % err, "source": src}
	if not gd.can_instance():
		return {"ok": false, "error": "cannot instance script", "source": src}
	var inst = gd.new()
	var out = inst.run(self)
	return {"ok": true, "result": tcb_jsonify(out) if false else _jsonify(out)}

func _cmd_snapshot(op):
	# copy the whole user-data `schematics` tree to snapshots/<unix_time>
	var ud = OS.get_user_data_dir()
	var src = ud.plus_file("schematics")
	var d = Directory.new()
	if not d.dir_exists(src):
		return {"ok": false, "error": "no schematics dir at " + src}
	var dst = ud.plus_file("snapshots").plus_file(str(OS.get_unix_time()))
	var err = _copy_tree(src, dst)
	return {"ok": err == OK, "path": dst, "err": err}

func _copy_tree(src, dst):
	var d = Directory.new()
	var err = d.make_dir_recursive(dst)
	if err != OK and err != ERR_ALREADY_EXISTS:
		return err
	err = d.open(src)
	if err != OK:
		return err
	d.list_dir_begin(true, true)
	var n = d.get_next()
	while n != "":
		var s = src.plus_file(n)
		var t = dst.plus_file(n)
		if d.current_is_dir():
			err = _copy_tree(s, t)
			if err != OK:
				d.list_dir_end()
				return err
		else:
			var fi = File.new()
			if fi.open(s, File.READ) != OK:
				d.list_dir_end()
				return ERR_FILE_CANT_READ
			var data = fi.get_buffer(fi.get_len())
			fi.close()
			var fo = File.new()
			if fo.open(t, File.WRITE) != OK:
				d.list_dir_end()
				return ERR_FILE_CANT_WRITE
			fo.store_buffer(data)
			fo.close()
		n = d.get_next()
	d.list_dir_end()
	return OK

func _pin_cells():
	# g.components positions are in PIXELS while pin offsets are in grid cells, so
	# pin cells must be derived from the board (grid) positions, not from _pins().
	var pins = _pins()
	var pos = {}
	for c in _board()["components"]:
		pos[str(c["id"])] = c["pos"]
	var cells = {}
	for p in pins:
		var base = pos.get(str(p["id"]), null)
		if base == null:
			continue
		for side in ["in", "out"]:
			for e in p[side]:
				if not e.has("pos"):
					continue
				cells[str(base[0] + e["pos"][0]) + "," + str(base[1] + e["pos"][1])] = str(p["id"]) + ":" + side + ":" + str(e["i"])
	return cells

func _cmd_ensure(op):
	# Idempotent "make this level current": load_level alone can be undone by the
	# game's own boot flow, so verify and retry a few times.
	var lvl = str(op.get("level", ""))
	if lvl == "":
		return {"ok": false, "error": "level required"}
	var sch = str(op.get("schematic", ""))
	for _i in range(int(op.get("tries", 3))):
		var cur = _status()
		if cur.get("level") == lvl and (sch == "" or cur.get("schematic") == sch):
			_hide_title()
			return {"ok": true, "entered": true, "already": true, "status": cur}
		_hide_title()
		_o("f").load_level(lvl, sch)
		var now = _status()
		if now.get("level") == lvl:
			return {"ok": true, "entered": true, "already": false, "status": now}
	return {"ok": false, "entered": false, "error": "level did not switch", "status": _status()}

func _cmd_getcomp(op):
	# backend.get_component(<deleted id>) raises a Nim KeyError that kills the
	# process, so look the id up in the schematic first.
	var backend = _o("backend")
	var sc = backend.get_current_schematic()
	var want = int(op.get("id", -1))
	for k in sc[0].keys():
		if int(str(k)) == want:
			return {"ok": true, "component": _jsonify(backend.get_component(want))}
	return {"ok": false, "error": "no component " + str(want)}

func _cmd_netlist(op):
	# Group wires into electrical nets by shared cells and report which pins each
	# net touches.  Endpoints that hit no pin are reported as dangling.
	var b = _board()
	var pins = _pins()
	var pinmap = _pin_cells()
	var byid = {}
	var cell2wires = {}
	for w in b["wires"]:
		byid[str(w["id"])] = w
		for pt in w.get("points", []):
			var key = str(pt[0]) + "," + str(pt[1])
			if not cell2wires.has(key):
				cell2wires[key] = []
			cell2wires[key].append(w["id"])
	var seen = {}
	var nets = []
	var dangling = 0
	for w in b["wires"]:
		var wid = w["id"]
		if seen.has(str(wid)):
			continue
		var stack = [wid]
		var group = []
		seen[str(wid)] = true
		while stack.size() > 0:
			var cur = stack.pop_back()
			group.append(cur)
			var cw = byid[str(cur)]
			for pt in cw.get("points", []):
				var key = str(pt[0]) + "," + str(pt[1])
				for other in cell2wires.get(key, []):
					if not seen.has(str(other)):
						seen[str(other)] = true
						stack.append(other)
		var touched = []
		for gid in group:
			var cw = byid[str(gid)]
			var pts = cw.get("points", [])
			if pts.size() == 0:
				continue
			for cell in [pts[0], pts[pts.size() - 1]]:
				var key = str(cell[0]) + "," + str(cell[1])
				if pinmap.has(key):
					if not touched.has(pinmap[key]):
						touched.append(pinmap[key])
				else:
					dangling += 1
		nets.append({"wires": group, "pins": touched})
	return {"ok": true, "nets": nets, "net_count": nets.size(), "dangling_ends": dangling}

func _cmd(op):
	var name = str(op.get("cmd", ""))
	if name == "status":
		return {"ok": true, "status": _status()}
	elif name == "levels":
		return {"ok": true, "levels": _levels()}
	elif name == "open":
		return _cmd_open(op)
	elif name == "customs":
		return _cmd_customs(op)
	elif name == "configure":
		return _cmd_configure(op)
	elif name == "observe":
		return _cmd_observe(op)
	elif name == "board":
		return {"ok": true, "board": _board()}
	elif name == "pins":
		return {"ok": true, "pins": _pins()}
	elif name == "ensure":
		return _cmd_ensure(op)
	elif name == "netlist":
		return _cmd_netlist(op)
	elif name == "getcomp":
		return _cmd_getcomp(op)
	elif name == "budget":
		return {"ok": true, "budget": _budget()}
	elif name == "place":
		return _cmd_place(op)
	elif name == "wire":
		return _cmd_wire(op)
	elif name == "script":
		return _cmd_script(op)
	elif name == "delete":
		return _cmd_delete(op)
	elif name == "delete_ids":
		return _cmd_delete_ids(op)
	elif name == "cam":
		return _cmd_cam(op)
	elif name == "snapshot":
		return _cmd_snapshot(op)
	elif name == "clear":
		return _cmd_clear(op)
	elif name == "tick":
		return _cmd_tick(op)
	elif name == "run":
		return _cmd_run(op)
	elif name == "reset":
		return _cmd_reset(op)
	elif name == "complete":
		return _cmd_complete(op)
	elif name == "input":
		return _cmd_input(op)
	elif name == "press":
		return _cmd_press(op)
	elif name == "shot":
		return _cmd_shot(op)
	elif name == "save":
		_o("f").save_progress()
		return {"ok": true}
	else:
		return {"ok": false, "error": "unknown cmd " + name}

# ===== 工坊元件（custom components）=====
# 元件 id 是 64 位整数，JSON 里一律用十进制字符串传，避免 double 精度丢失。
func _cmd_customs(op):
	var backend = _o("backend")
	var f = _o("f")
	var action = str(op.get("action", "list"))
	if action == "open" or action == "create":
		var path = str(op.get("name", ""))
		if path == "" or path.find("..") >= 0:
			return {"ok": false, "error": "valid custom name required"}
		if action == "create" and backend.get_custom_id(path) != 0:
			return {"ok": false, "error": "custom component already exists"}
		f.load_level("component_factory", path)
		backend.set_factory_selected_schematic(path)
		f.save_progress()
		f.reload_custom_component(path)
	elif action == "refresh":
		if _o("g").level.name == "component_factory":
			backend.set_factory_selected_schematic(backend.get_current_schematic_name())
		f.save_progress()
		f.reload_custom_component(str(op.get("name", backend.get_current_schematic_name())))
	var out = []
	for c in backend.get_custom_components():
		out.append({"id": str(c[0]), "name": str(c[1]), "pins": _jsonify(backend.get_custom_pin_info(c[0]))})
	return {"ok": true, "customs": out, "count": out.size()}

# 修改组件的持久参数（Constant 值、注释），改完需要重编译。
func _cmd_configure(op):
	var backend = _o("backend")
	var g = _o("g")
	var f = _o("f")
	var id = int(op.get("id", -1))
	if not g.components.has(id):
		return {"ok": false, "error": "unknown component " + str(id)}
	var c = g.components[id]
	if op.has("setting_1"):
		backend.set_setting_1(id, int(op.setting_1))
		c.setting_1 = int(op.setting_1)
	if op.has("setting_2"):
		backend.set_setting_2(id, int(op.setting_2))
		c.setting_2 = int(op.setting_2)
	if op.has("comment"):
		backend.set_component_custom_string(id, str(op.comment))
	c.update_visual()
	f.level_should_reset()
	get_node("/root/level/compile_update").update_after_prepare()
	return {"ok": true, "id": id, "reload_recommended": true}

# 观测每个引脚的电平/z 态（先 settle 一帧仿真，不推进 tick）。
func _cmd_observe(op):
	var g = _o("g")
	var f = _o("f")
	if op.get("settle", true):
		f.simulate(g.inputs, g.NO_TICK)
	var rows = []
	for id in g.components.keys():
		if op.has("ids") and not int(id) in op.ids:
			continue
		var c = g.components[id]
		var ins = []
		var outs = []
		for p in c.input_pins:
			ins.append({"value": str(p.state), "z": p.z_state, "kind": p.kind})
		for p in c.output_pins:
			outs.append({"value": str(p.state), "z": p.z_state, "kind": p.kind})
		rows.append({"id": int(id), "kind": c.kind, "in": ins, "out": outs})
	return {"ok": true, "components": rows, "tick": int(g.tick)}
