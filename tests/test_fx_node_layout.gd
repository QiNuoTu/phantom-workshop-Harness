extends SceneTree
## Pure geometry regression tests for FxNodeLayout.

var failures: Array[String] = []
var checks := 0

func _check(ok: bool, label: String, detail: String = "") -> void:
	checks += 1
	if not ok: failures.append(label if detail.is_empty() else "%s（%s）" % [label, detail])

func _initialize() -> void:
	_test_supported_modes()
	_test_scc_sizes_and_determinism()
	_test_frames_and_bounds()
	_test_fail_closed()
	print("FxNodeLayout checks: %d, failures: %d" % [checks, failures.size()])
	for failure in failures: print("FAIL: ", failure)
	quit(1 if not failures.is_empty() else 0)

func _doc() -> Dictionary:
	return {"nodes": [
		{"id":"a","pos":[0.0,400.0],"size":[200.0,120.0]}, {"id":"b","pos":[0.0,100.0],"size":[200.0,120.0]},
		{"id":"c","pos":[0.0,250.0],"size":[200.0,120.0]}, {"id":"d","pos":[40.0,700.0],"size":[200.0,120.0]}],
	"edges": [{"from":"a","to":"c"},{"from":"b","to":"c"},{"from":"c","to":"d"}]}

func _test_supported_modes() -> void:
	var doc := _doc()
	_check(FxNodeLayout.arrange(doc, [], "flow").size() == 4, "flow keeps legacy coverage")
	_check(FxNodeLayout.arrange(doc, [], "align_left").size() == 4, "align_left keeps legacy coverage")
	_check(FxNodeLayout.arrange(doc, [], "align_top").size() == 4, "align_top keeps legacy coverage")
	_check(FxNodeLayout.arrange(doc, [], "distribute").size() == 4, "distribute keeps legacy coverage")
	_check(FxNodeLayout.arrange(doc, [], "snap").size() == 4, "snap keeps legacy coverage")
	_check(FxNodeLayout.arrange(doc, ["a", "b"], "distribute").is_empty(), "two nodes are not distributed")

func _test_scc_sizes_and_determinism() -> void:
	var doc := {"nodes": [
		{"id":"a","pos":[0,0]}, {"id":"b","pos":[0,200]}, {"id":"c","pos":[0,400]}, {"id":"d","pos":[0,700]}, {"id":"z","pos":[900,0]}],
		"edges": [{"from":"a","to":"b"},{"from":"b","to":"a"},{"from":"b","to":"c"},{"from":"c","to":"d"}]}
	var sizes := {"a":Vector2(420,100),"b":Vector2(160,260),"c":Vector2(320,90),"d":Vector2(180,180),"z":Vector2(500,220)}
	var first := FxNodeLayout.arrange(doc, [], "flow", sizes)
	var second := FxNodeLayout.arrange(doc, [], "flow", sizes)
	_check(first == second, "SCC flow is deterministic")
	_check(first.size() == 5, "SCC flow covers all nodes")
	_check((first["c"] as Vector2).x > (first["a"] as Vector2).x, "condensation DAG advances after SCC")
	_check((first["d"] as Vector2).x > (first["c"] as Vector2).x, "downstream layer advances")
	var overlap := false
	var ids := first.keys()
	for i in range(ids.size()):
		for j in range(i + 1, ids.size()):
			var ai := String(ids[i]); var aj := String(ids[j])
			var ra := Rect2(first[ai], sizes[ai]); var rb := Rect2(first[aj], sizes[aj])
			if ra.intersects(rb): overlap = true
	_check(not overlap, "real card sizes do not overlap")

func _test_frames_and_bounds() -> void:
	var doc := _doc()
	doc["frames"] = [{"id":"frame.main","nodes":["a","b","c"]}]
	var sizes := {"a":Vector2(340,120),"b":Vector2(240,220),"c":Vector2(180,100),"d":Vector2(500,200)}
	var moved := FxNodeLayout.arrange(doc, [], "flow", sizes)
	var bounds := FxNodeLayout.frame_bounds(doc, moved, sizes)
	_check(bounds.has("frame.main"), "frame bounds follow doc.frames")
	if bounds.has("frame.main"):
		var rect: Rect2 = bounds["frame.main"]
		_check(rect.has_point(moved["a"]), "frame bounds contain moved member")
		_check(rect.size.x > 340.0 and rect.size.y > 220.0, "frame bounds include margin and real sizes")
	_check(moved.size() == 4, "frame grouping preserves all nodes")

func _test_fail_closed() -> void:
	_check(FxNodeLayout.arrange(_doc(), [], "unknown").is_empty(), "unknown mode fails closed")
	_check(FxNodeLayout.arrange({"nodes":[]}, [], "flow").is_empty(), "empty document returns empty")
	_check(FxNodeLayout.arrange(_doc(), ["missing"], "flow").is_empty(), "unknown ids return empty")

