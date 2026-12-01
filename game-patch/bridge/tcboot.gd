extends Node
# Bootstrap: instantiate the persistent bridge and attach it to the tree root so
# it survives scene changes (the game swaps scenes a lot).
#
# Dev mode: if DEV_SRC exists on disk, compile that file as GDScript at runtime.
# This lets us iterate on the bridge without rebuilding the .pck every time.

# Set TC_DEV_SRC to a .gd file to hot-load a bridge build from disk (development
# only); the shipped plugin uses the copy compiled into the .pck.
# where the bridge keeps its command files; TC_BRIDGE overrides (dev copies)
func bridge_dir():
	var env = OS.get_environment("TC_BRIDGE")
	if env != "":
		return env
	return OS.get_user_data_dir() + "/tcbridge"

func boot_log_path():
	return bridge_dir() + "/boot.log"

func blog(msg):
	var d = Directory.new()
	d.make_dir_recursive(bridge_dir())
	var LOG = boot_log_path()
	var f = File.new()
	if f.open(LOG, File.READ_WRITE) == OK:
		f.seek_end()
	else:
		f.open(LOG, File.WRITE)
	f.store_line(str(OS.get_ticks_msec()) + " " + msg)
	f.close()

func dev_script():
	var DEV_SRC = OS.get_environment("TC_DEV_SRC")
	if DEV_SRC == "":
		return null
	var f = File.new()
	if not f.file_exists(DEV_SRC):
		blog("no dev source")
		return null
	if f.open(DEV_SRC, File.READ) != OK:
		blog("dev source unreadable")
		return null
	var txt = f.get_as_text()
	f.close()
	var gd = GDScript.new()
	gd.set_source_code(txt)
	var r = gd.reload()
	blog("dev reload=" + str(r) + " can_instance=" + str(gd.can_instance()) + " len=" + str(txt.length()))
	if r == OK and gd.can_instance():
		return gd
	return null

func _ready():
	blog("boot _ready pid=" + str(OS.get_process_id()))
	var s = dev_script()
	if s == null:
		s = load("res://tc/tcbridge.gd")
		blog("load res -> " + str(s))
	if s == null:
		return
	var n = s.new()
	blog("new -> " + str(n))
	if n == null:
		return
	n.name = "TCBridge"
	yield(get_tree(), "idle_frame")
	yield(get_tree(), "idle_frame")
	var root = get_tree().get_root()
	root.add_child(n)
	blog("added to root, children=" + str(root.get_child_count()) + " parent=" + str(n.get_parent()))
