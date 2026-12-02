extends SceneTree
## Focused editor.timeline regression tests; no shell, renderer, layout or user settings.

var failures: Array[String] = []
var checks := 0
var panel: FxTimelinePanel
var store: FxDocumentStore


func _initialize() -> void:
	FxPluginHost.ensure()
	_run.call_deferred()


func _run() -> void:
	_test_frame_toggles()
	_test_loaded_timeline_controls()
	_test_release_on_header()
	_test_last_row_viewport()
	_test_drag_parity()
	_test_selection_lifetime()
	_test_multi_track_drag()
	_test_marquee()
	_test_unsorted_ranges()
	_test_cache_interval()
	_benchmark_ranges()
	_dispose_fixture()
	print("TIMELINE_INTERACTIONS checks=%d failures=%d" % [checks, failures.size()])
	for failure in failures:
		print("FAIL: ", failure)
	FxPluginHost.shutdown()
	quit(0 if failures.is_empty() else 1)


func _check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures.append(label)


func _dispose_fixture() -> void:
	if panel != null:
		panel.free()
		panel = null
	if store != null:
		store.dispose_all()
		store = null


func _fixture(keys: Array, fps: int = 30, duration: float = 1.0, two_nodes: bool = false) -> void:
	_dispose_fixture()
	var doc := FxGraphDoc.create("timeline interaction regression")
	FxGraphDoc.set_timeline(doc, fps, duration, false)
	FxGraphDoc.add_node(doc, "image.blur", "a", Vector2.ZERO,
		{"radius": {"track": keys.duplicate(true), "interp": "linear"}})
	if two_nodes:
		FxGraphDoc.add_node(doc, "image.blur", "b", Vector2.ZERO,
			{"radius": {"track": [[0.2, 20.0], [0.8, 80.0]], "interp": "linear"}})
	store = FxDocumentStore.new()
	store.attach(doc)
	panel = FxTimelinePanel.new()
	panel.size = Vector2(1260, 320)
	root.add_child(panel)
	panel.setup(store)


func _keys(id: String = "a") -> Array:
	var raw: Variant = FxCatalog.value_at(FxGraphDoc.node(store.doc, id).get("params", {}), "radius")
	return (raw as Dictionary).get("track", []) if raw is Dictionary else []


func _position(time: float, id: String = "a") -> Vector2:
	var row := panel.find_track(id, "radius")
	return Vector2(panel._time_to_x(time), panel._row_y(row) + FxTimelinePanel.ROW_H * 0.5)


func _button(at: Vector2, pressed: bool, shift: bool = false, ctrl: bool = false,
		double_click: bool = false) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.position = at
	event.pressed = pressed
	event.shift_pressed = shift
	event.ctrl_pressed = ctrl
	event.double_click = double_click
	panel._gui_input(event)


func _motion(at: Vector2) -> void:
	var event := InputEventMouseMotion.new()
	event.position = at
	event.button_mask = MOUSE_BUTTON_MASK_LEFT
	panel._gui_input(event)


func _key(code: Key) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.pressed = true
	panel._gui_input(event)


func _test_frame_toggles() -> void:
	for fps in [60, 120]:
		var dt := 1.0 / float(fps)
		_fixture([[0.0, 10.0], [dt, 20.0], [2.0 * dt, 30.0]], fps)
		var at := _position(dt)
		_button(at, true, false, false, true)
		_button(at, false)
		_check(_keys().size() == 2 and float(_keys()[0][1]) == 10.0 and float(_keys()[1][1]) == 30.0,
			"%dfps double click removes only middle adjacent key" % fps)
		store.undo()
		_check(_keys().size() == 3, "%dfps toggle is undoable" % fps)
		store.set_time(dt)
		var copied := panel._collect_frame_keys()
		_check(copied.size() == 1 and float(copied[0]["value"]) == 20.0,
			"%dfps frame copy excludes adjacent keys" % fps)
	_fixture([[0.0, 0.0], [0.8, 8.0]])
	_button(_position(1.0 / 30.0), true, false, false, true)
	_button(_position(1.0 / 30.0), false)
	_check(_keys().size() == 3 and absf(float(_keys()[1][0]) - 1.0 / 30.0) < 0.00000001,
		"new 30fps key retains exact frame time rather than millisecond quantization")
	_fixture([[0.0, 0.0], [0.2, 1.0]], 30, 0.25)
	_check(absf(panel._snap_time(0.25) - 7.0 / 30.0) < 0.00000001,
		"fractional duration end snaps to valid integral frame")
	_check(panel._snap_time(-100.0) == 0.0, "negative snap clamps to first frame")


func _test_loaded_timeline_controls() -> void:
	_fixture([[0.0, 0.0]], 30, 1.0)
	FxGraphDoc.set_timeline(store.doc, 60, 2.0, false)
	panel._on_coeffects(null, ["doc", "timeline", "selection"])
	_check(panel._fps_spin.value == 60 and panel._frames_spin.value == 120, "document reload synchronizes header when selection changes in same notification")
	_check(not panel._loop_check.button_pressed, "document reload synchronizes loop state")


func _test_release_on_header() -> void:
	_fixture([[0.1, 1.0], [0.5, 5.0]])
	var start := _position(0.1)
	_button(start, true)
	_motion(start + Vector2(70, -start.y + 10))
	_button(Vector2(start.x + 70, 10), false)
	_check(panel._mode.is_empty(), "key release over header ends gesture")
	var committed := _keys().duplicate(true)
	_motion(start + Vector2(200, 0))
	_check(_keys() == committed, "hover after header release cannot continue key edit")
	_button(Vector2(panel.LABEL_W + 10, panel.TOP_PAD + 8), true)
	_button(Vector2(panel.LABEL_W + 10, 10), false)
	_check(panel._mode.is_empty(), "scrub release over header ends gesture")
	var middle := InputEventMouseButton.new()
	middle.button_index = MOUSE_BUTTON_MIDDLE
	middle.position = start
	middle.pressed = true
	panel._gui_input(middle)
	middle.pressed = false
	middle.position.y = 10
	panel._gui_input(middle)
	_check(panel._mode.is_empty(), "middle pan release over header ends gesture")


func _test_last_row_viewport() -> void:
	_fixture([[0.1, 1.0], [0.5, 5.0]], 30, 1.0, true)
	panel.size.y = 150
	panel._scroll = panel._max_scroll()
	var last := panel._rows.size() - 1
	var top := panel._row_y(last)
	var bottom := top + panel._row_height(panel._rows[last])
	_check(top >= panel.TOP_PAD + panel.RULER_H + 4 and bottom <= panel.size.y - 24.0 + 0.001, "last track fits entire drawable viewport at maximum scroll")
	_check(not panel._key_at(_position(0.2, "b")).is_empty(), "last visible track remains editable after scroll")


func _test_drag_parity() -> void:
	for target in [0.123 + 1.0 / 30.0, -0.2, 1.3]:
		_fixture([[0.0, 0.0], [0.123, 42.0], [0.9, 90.0]])
		var start := _position(0.123)
		_button(start, true)
		var end := Vector2(panel._time_to_x(target), start.y)
		_motion(end)
		var preview := clampf(0.123 + panel._key_preview_delta, 0.0, 1.0)
		_button(end, false)
		var committed := -1.0
		for pair in _keys():
			if float(pair[1]) == 42.0:
				committed = float(pair[0])
		_check(absf(committed - preview) < 0.00000001, "off-grid drag preview equals commit at %f" % target)
		_check(absf(committed * 30.0 - roundf(committed * 30.0)) < 0.000001,
			"dragged anchor lands on exact frame at %f" % target)
		store.undo()
		_check(absf(float(_keys()[1][0]) - 0.123) < 0.00000001, "drag is a single reversible edit")
	_fixture([[0.1, 1.0], [0.5, 2.0]])
	var start := _position(0.1)
	_button(start, true)
	_motion(start + Vector2(100, 0))
	_key(KEY_ESCAPE)
	_button(start + Vector2(100, 0), false)
	_check(absf(float(_keys()[0][0]) - 0.1) < 0.00000001 and panel._mode.is_empty(), "Escape cancels pending drag")


func _test_selection_lifetime() -> void:
	_fixture([[0.1, 1.0], [0.5, 2.0]], 30, 1.0, true)
	_button(_position(0.2, "b"), true, true)
	_button(_position(0.2, "b"), false)
	_check(panel._selected_keys.size() == 1, "select second node key")
	store.set_selection("a")
	_button(_position(0.2, "b"), true, true)
	_button(_position(0.2, "b"), false)
	_check(panel._selected_keys.size() == 1, "selection exists immediately before scope switch")
	panel.set_scope_all(false)
	_check(panel._selected_keys.is_empty(), "scope rebuild clears positional key selection")
	var before := _keys().duplicate(true)
	_key(KEY_DELETE)
	_check(_keys() == before, "Delete after scope rebuild cannot target different node")
	panel.set_scope_all(true)
	var start := _position(0.1)
	_button(start, true)
	_motion(start + Vector2(40, 0))
	store.apply_path("a", "amount", {"track": [[0.0, 7.0], [0.5, 8.0]]})
	_check(panel._selected_keys.is_empty() and panel._mode.is_empty(), "row insertion cancels stale drag and selection")
	_button(start + Vector2(40, 0), false)
	_check(_keys() == before, "release after document rebuild cannot move another track")
	store.undo()
	_check(panel._selected_keys.is_empty(), "undo rebuild leaves no stale selection")


func _test_multi_track_drag() -> void:
	_fixture([[0.123, 1.0], [0.6, 6.0]], 30, 1.0, true)
	_button(_position(0.123), true, true)
	_button(_position(0.123), false)
	_button(_position(0.2, "b"), true, true)
	_button(_position(0.2, "b"), false)
	var start := _position(0.123)
	_button(start, true)
	_motion(start + Vector2(100, 0))
	var delta := panel._key_preview_delta
	_button(start + Vector2(100, 0), false)
	_check(absf(float(_keys()[0][0]) - (0.123 + delta)) < 0.00000001, "multi-track drag moves anchor by preview delta")
	_check(absf(float(_keys("b")[0][0]) - (0.2 + delta)) < 0.00000001, "multi-track drag preserves relative timing across rows")
	store.undo()
	_check(absf(float(_keys()[0][0]) - 0.123) < 0.00000001 and absf(float(_keys("b")[0][0]) - 0.2) < 0.00000001, "one undo restores entire multi-track gesture")


func _marquee(from: Vector2, to: Vector2, shift: bool = false, ctrl: bool = false) -> void:
	_button(from, true, shift, ctrl)
	_motion(to)


func _test_marquee() -> void:
	_fixture([[0.1, 1.0], [0.5, 5.0], [0.9, 9.0]])
	var row := panel.find_track("a", "radius")
	var outside := panel._sel_key(row, 0)
	var inside := panel._sel_key(row, 1)
	_button(_position(0.1), true, true)
	_button(_position(0.1), false)
	var from := _position(0.4) - Vector2(0, 8)
	var to := _position(0.6) + Vector2(0, 8)
	_marquee(from, to, true)
	_check(panel._selected_keys.has(outside) and panel._selected_keys.has(inside), "Shift marquee updates live and preserves outside selection")
	_button(to, false)
	_marquee(from, to, false, true)
	_check(panel._selected_keys.size() == 1 and panel._selected_keys.has(outside), "Ctrl marquee excludes inside and preserves outside live")
	_button(to, false)
	_marquee(to, from)
	_check(panel._selected_keys.size() == 1 and panel._selected_keys.has(inside), "reverse replace marquee replaces outside selection")
	_button(from, false)
	_button(_position(0.5), true, false, true)
	_button(_position(0.5), false)
	_marquee(from, to, true)
	_motion(from + Vector2(1, 1))
	_check(panel._selected_keys.is_empty(), "shrinking add marquee to tiny box restores original empty base")
	_button(from + Vector2(1, 1), false)
	_button(_position(0.5), true, true)
	_button(_position(0.5), false)
	_button(_position(0.9), true, true)
	_button(_position(0.9), false)
	_button(_position(0.5), true, false, true)
	_button(_position(0.5), false)
	_check(panel._selected_keys.size() == 1 and panel._selected_keys.has(panel._sel_key(row, 2)), "modified key clicks add and exclude without dragging")


func _test_unsorted_ranges() -> void:
	_fixture([[1.0, 100.0], [0.0, 0.0], [0.5, 50.0]])
	var row := panel.find_track("a", "radius")
	var data: Dictionary = panel._rows[row]
	_check(data["key_order"] == [1, 2, 0], "sorted view retains document index map")
	_check(float(_keys()[0][0]) == 1.0, "building index does not mutate document order")
	panel._zoom = 10.0
	panel._view_start = 0.9
	var hit := panel._key_at(_position(1.0))
	_check(not hit.is_empty() and int(hit.get("index", -1)) == 0, "zoomed hit finds unsorted last-time key by original index")
	_marquee(_position(0.99) - Vector2(0, 8), _position(1.0) + Vector2(2, 8))
	_button(_position(1.0) + Vector2(2, 8), false)
	_check(panel._selected_keys.has(panel._sel_key(row, 0)), "marquee selects original index through sorted view")
	_key(KEY_DELETE)
	_check(_keys().size() == 2 and float(_keys()[1][1]) == 50.0, "indexed deletion removes intended unsorted key")
	var sorted: Array = [[0.0, 1], [0.5, 2], [0.5, 3], [1.0, 4]]
	_check(panel._key_range(sorted, 0.5, 0.5) == Vector2i(1, 3), "binary range includes duplicate boundary times")
	_check(panel._key_range(sorted, 2.0, 3.0) == Vector2i(4, 4), "binary range beyond end is empty")
	_check(panel._key_range([], 0.0, 1.0) == Vector2i.ZERO, "binary range handles empty track")
	_check(panel._key_range(sorted, 1.0, 0.0) == Vector2i.ZERO, "binary range handles reversed interval")


func _test_cache_interval() -> void:
	_fixture([[0.0, 0.0]], 30, 800.0)
	panel._zoom = 240.0
	panel._view_start = 790.0
	_check(panel._cache_first_index(30.0, 1) == 23700, "cache scan skips all hidden history at high zoom")
	panel._view_start = 790.05
	_check(panel._cache_first_index(30.0, 7) == 23695, "cache scan retains partially visible aggregate block")


func _benchmark_ranges() -> void:
	var keys: Array = []
	for i in range(24000):
		keys.append([float(i) / 30.0, i])
	_fixture(keys, 30, 800.0)
	var step := panel._key_draw_step(24000)
	_check(step > 1 and ceili(24000.0 / step) <= ceili(panel._lane_w() / 5.0), "dense overview bounds drawing by screen pixels")
	_check(panel._key_draw_step(12) == 1, "sparse keys retain individual drawing")
	_check(panel._timecode() == "00:00:00:00", "timecode remains available without render service")
	panel._zoom = 240.0
	panel._view_start = 790.0
	var samples: Array[float] = []
	for run in range(3):
		var started := Time.get_ticks_usec()
		for query in range(1000):
			panel._key_at(_position(790.0 + float(query % 90) / 30.0))
		samples.append(float(Time.get_ticks_usec() - started) / 1000.0)
	print("BENCH timeline 24000 keys; 1000 zoomed event-hit queries; ms=%s; headless, not draw/end-to-end" % str(samples))
	var rebuilds: Array[float] = []
	for run in range(3):
		var started := Time.get_ticks_usec()
		panel._rebuild_tracks()
		rebuilds.append(float(Time.get_ticks_usec() - started) / 1000.0)
	print("BENCH timeline 24000 sorted keys; full row-index rebuild; ms=%s; headless" % str(rebuilds))
