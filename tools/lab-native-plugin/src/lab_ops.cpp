#include "lab_ops.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;

void FxPluginLabOps::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxPluginLabOps::fx_exec);
}

Dictionary FxPluginLabOps::fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env) {
	Dictionary out;
	out["lab"] = true;
	out["abi"] = env.get("abi", 0);
	out["node"] = String(env.get("node", ""));
	out["params"] = params.size();
	out["inputs"] = inputs.size();
	// 每次调用递增不了（不持有跨帧状态），所以放一个常量让调用方确认「是我」。
	out["family"] = String("FxPluginLabOps");
	return out;
}
