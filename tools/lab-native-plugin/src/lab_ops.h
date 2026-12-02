#ifndef FX_PLUGIN_LAB_H
#define FX_PLUGIN_LAB_H
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>

namespace godot {

// 最小原生算子：不碰像素，只回一个字典。
//
// 目的不是算东西，而是让「库到底在不在内存里」可被观测：
//   · 类注册了 → ClassDB.class_exists("FxPluginLabOps") 为真；
//   · 算子能跑 → 返回 {"lab": true, ...}；
//   · 库卸了 → 类消失、算子表里的 Callable 也被撤回。
// 任何一条对不上，宿主说的「卸载成功」就不成立。
class FxPluginLabOps : public RefCounted {
	GDCLASS(FxPluginLabOps, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

}

#endif
