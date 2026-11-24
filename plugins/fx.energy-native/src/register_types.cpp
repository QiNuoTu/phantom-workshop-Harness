#include <gdextension_interface.h>

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/defs.hpp>
#include <godot_cpp/godot.hpp>

#include "fx_energy_ops.h"

using namespace godot;

// 能量族注册成一个类：六个算子共用同一套参数读取与噪声工具。
//
// 为什么仍然「一族一类」而不是「一算子一类」：
//   · 停用插件只撤回自己绑的算子，一族一类已经能给出正确的失败粒度；
//   · 六个算子共享 fbm / 坐标归一化，拆成六个类只会让公共部分无处安放。
static void fx_energy_init_module(ModuleInitializationLevel p_level) {
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
	GDREGISTER_CLASS(FxEnergy);
}

static void fx_energy_uninit_module(ModuleInitializationLevel p_level) {
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
}

extern "C" {

GDExtensionBool GDE_EXPORT fx_energy_library_init(
		GDExtensionInterfaceGetProcAddress p_get_proc_address,
		const GDExtensionClassLibraryPtr p_library, GDExtensionInitialization *r_initialization) {
	GDExtensionBinding::InitObject init_object(p_get_proc_address, p_library, r_initialization);
	init_object.register_initializer(fx_energy_init_module);
	init_object.register_terminator(fx_energy_uninit_module);
	init_object.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
	return init_object.init();
}
}
