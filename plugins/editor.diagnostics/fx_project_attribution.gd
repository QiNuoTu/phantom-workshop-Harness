extends RefCounted
## 每份报告自己的归属索引；不保留进程级最近文档，避免报告互相污染。
static func owner_index(doc: Dictionary) -> Dictionary:
	var providers: Dictionary = {}
	for i in range(FxRegistry.ledger.size() - 1, -1, -1):
		var entry: Dictionary = FxRegistry.ledger[i]
		var key := String(entry.get("key", ""))
		if String(entry.get("kind", "")) == "op" and not providers.has(key):
			providers[key] = String(entry.get("owner", ""))
	var definitions: Dictionary = {}
	var implementations: Dictionary = {}
	for raw in (doc.get("nodes", []) as Array):
		if not raw is Dictionary:
			continue
		var node: Dictionary = raw
		var id := String(node.get("id", ""))
		var def := FxCatalog.def(node.get("type", ""))
		definitions[id] = def.owner_plugin if def != null else "(未安装)"
		implementations[id] = String(providers.get(String(def.op), "(未归属)")) if def != null else "(未安装)"
	return {"definitions": definitions, "implementations": implementations}

static func time_split(timings: Dictionary, frame_ms: float, owners: Dictionary = {}) -> Dictionary:
	var totals: Dictionary = {}
	var total := 0.0
	for key in timings:
		var owner := String(owners.get(String(key), "(未归属)"))
		var ms := float(timings[key])
		totals[owner] = float(totals.get(owner, 0.0)) + ms
		total += ms
	var denominator := maxf(frame_ms, 0.001)
	var rows: Array = []
	for owner in totals:
		rows.append({"owner": owner, "ms": totals[owner], "share": float(totals[owner]) / denominator})
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a["ms"]) > float(b["ms"]))
	var remainder := maxf(frame_ms - total, 0.0)
	return {"rows": rows, "total": total, "overhead": remainder, "overhead_share": remainder / denominator,
		"note": "包含式算子计时与未分配差额，不是微内核独占计时"}
