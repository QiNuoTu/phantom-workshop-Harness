extends SceneTree
const MODEL := preload("res://plugins/editor.workspaces/fx_workspace_model.gd")
const WORKSPACE := preload("res://plugins/editor.workspaces/fx_workspace.gd")
const IDS := ["fx.gallery", "editor.document", "editor.graph", "editor.preview", "editor.inspector", "fx.pixelcomp.stage", "editor.timeline"]
var checks := 0
var failures := 0
class Witness extends Control:
	var entries := 0
	var exits := 0
	func _enter_tree() -> void:
		entries += 1
	func _exit_tree() -> void:
		exits += 1
func _init() -> void:
	_run.call_deferred()
func check(value: bool, message: String) -> void:
	checks += 1
	if not value:
		failures += 1
		push_error(message)
func frames(count: int = 6) -> void:
	for index in count:
		await process_frame
func mount(path: String) -> Control:
	var view = WORKSPACE.new()
	view.persistence_path = path
	root.add_child(view)
	view.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for id in IDS:
		var control := Witness.new()
		view.add_panel(id, {"title": id}, control)
	view.finish_registration()
	return view
func _run() -> void:
	for mode in MODEL.MODES:
		var state := MODEL.preset(str(mode.id))
		check(MODEL.validate(state, IDS).ok, "preset " + str(mode.id))
		check(MODEL.validate(JSON.parse_string(JSON.stringify(state)), IDS).ok, "JSON roundtrip " + str(mode.id))
		check(MODEL.panel_group(state, "editor.graph").is_empty() == (mode.id == "layer"), "node visibility " + str(mode.id))
	check(MODEL.preset("retired").is_empty(), "unknown mode rejected")
	var original := MODEL.preset("standard")
	var encoded := JSON.stringify(original)
	var moved := MODEL.move_panel(original, "editor.preview", "graph", "right")
	check(MODEL.validate(moved, IDS).ok, "edge split valid")
	check(JSON.stringify(original) == encoded, "move does not mutate source")
	check(MODEL.groups(moved).size() == MODEL.groups(original).size(), "empty source group removed")
	var floated := MODEL.move_panel(moved, "editor.preview", "", "float")
	check(floated.floating.size() == 1 and MODEL.validate(floated, IDS).ok, "float valid")
	var float_id := str(floated.floating[0].group.id)
	floated = MODEL.move_panel(floated, "editor.document", float_id, "left")
	check(floated.floating[0].group.panels.size() == 2 and MODEL.validate(floated, IDS).ok, "floating group accepts tabs")
	var closed := MODEL.close_panel(floated, "editor.preview")
	closed = MODEL.close_panel(closed, "editor.document")
	check(closed.floating.is_empty(), "empty float withdrawn")
	check(MODEL.move_panel(original, "editor.preview", "absent", "left").is_empty(), "missing target rejected")
	var invalid := original.duplicate(true)
	invalid.schema = 1
	check(not MODEL.validate(invalid).ok, "old schema rejected")
	invalid = original.duplicate(true)
	MODEL.find_group(invalid, "graph").panels.append("editor.preview")
	check(not MODEL.validate(invalid).ok, "duplicate panel rejected")
	invalid = original.duplicate(true)
	invalid.root.ratio = "bad"
	check(not MODEL.validate(invalid).ok, "malformed ratio rejected")
	check(MODEL.validate(MODEL.adapt(original, ["editor.graph"]), ["editor.graph"]).ok, "provider withdrawal normalized")
	var stress := original.duplicate(true)
	for index in 80:
		var target := MODEL.panel_group(stress, "editor.graph")
		stress = MODEL.move_panel(stress, "editor.preview", str(target.id), "right" if index % 2 == 0 else "bottom")
		check(not stress.is_empty() and MODEL.validate(stress, IDS).ok, "repeated move %d" % index)
	var path := "user://workspace-test-%d.json" % Time.get_ticks_usec()
	var ui = mount(path)
	await frames()
	var parent: Node = ui._panels["editor.preview"].get_parent()
	ui._panels["editor.timeline"].custom_minimum_size = Vector2(3000, 180)
	for resolution in [Vector2i(1280, 720), Vector2i(1440, 900), Vector2i(1920, 1080), Vector2i(2560, 1440)]:
		root.size = resolution
		for mode in MODEL.MODES:
			ui.set_mode(str(mode.id))
			await frames()
			check(MODEL.validate(ui.state, IDS).ok, "UI state %s %s" % [resolution, mode.id])
			for id in IDS:
				var control: Witness = ui._panels[id]
				check(control.entries == 1 and control.exits == 0, "stable content lifecycle " + id)
			for entry in ui._groups.values():
				var id := str(entry.spec.active)
				if ui._slots.has(id):
					var slot: Control = ui._slots[id]
					check(slot.visible and slot.size.x > 20 and slot.size.y > 20, "usable slot " + id)
	ui.set_mode("standard")
	ui.move_panel("editor.preview", "graph", "right")
	await frames()
	var remembered := JSON.stringify(ui.state)
	ui.set_mode("film")
	ui.set_mode("standard")
	check(JSON.stringify(ui.state) == remembered, "independent per-mode memory")
	check(ui._panels["editor.preview"].get_parent() == parent, "drag keeps parent")
	var timeline_view: ScrollContainer = ui._panels["editor.timeline"].get_parent()
	check(timeline_view.clip_contents, "oversized content has a clipping viewport")
	check(timeline_view.get_h_scroll_bar().max_value > timeline_view.get_h_scroll_bar().page, "oversized minimum remains accessible by scrolling")
	ui.move_panel("editor.preview", "", "float")
	await frames()
	var floating_id := str(ui.state.floating[0].group.id)
	ui.change_floating(floating_id, Vector2(10000, 10000), false)
	ui.change_floating(floating_id, Vector2(10000, 10000), true)
	await frames()
	check(MODEL.validate(ui.state, IDS).ok, "floating drag and resize constrained")
	var frame: Control = ui._float_root.get_child(0)
	var grip: Control = frame.get_meta("grip")
	check(grip.size == Vector2(16, 16), "floating resize grip has bounded hit area")
	ui.save_layout()
	var saved: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	check(saved is Dictionary and saved.get("schema") == MODEL.SCHEMA, "saved JSON readable")
	var restored = mount(path)
	await frames()
	if restored.state != ui.state:
		print("RESTORE_DIFFERENCE " + JSON.stringify({"expected": ui.state, "actual": restored.state}, "", true, true))
	check(restored.state == ui.state, "saved layout restores all values (JSON numbers are untyped)")
	restored.free()
	ui.free()
	await frames(2)
	DirAccess.remove_absolute(path)
	print("WORKSPACE_TEST_RESULT " + JSON.stringify({"checks": checks, "failures": failures, "resolutions": 4, "modes": 5}))
	quit(1 if failures else 0)
