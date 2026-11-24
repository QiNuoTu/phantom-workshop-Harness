#include <gdextension_interface.h>

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/defs.hpp>
#include <godot_cpp/godot.hpp>

#include "fx_fx_color.h"
#include "fx_fx_gen.h"
#include "fx_fx_warp.h"

using namespace godot;

// 三个族各注册一个类：生成 / 重映射 / 调色。
// 分族的理由与 fx.native-kit 相同：某一族编不出来时只丢那几个算子，
// 停用插件时也只撤回自己绑的那些。
static void fx_fx_init_module(ModuleInitializationLevel p_level) {
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
	GDREGISTER_CLASS(FxFxGen);
	GDREGISTER_CLASS(FxFxWarp);
	GDREGISTER_CLASS(FxFxColor);
}

static void fx_fx_uninit_module(ModuleInitializationLevel p_level) {
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
}

extern "C" {

GDExtensionBool GDE_EXPORT fx_fx_library_init(
		GDExtensionInterfaceGetProcAddress p_get_proc_address,
		const GDExtensionClassLibraryPtr p_library, GDExtensionInitialization *r_initialization) {
	GDExtensionBinding::InitObject init_object(p_get_proc_address, p_library, r_initialization);
	init_object.register_initializer(fx_fx_init_module);
	init_object.register_terminator(fx_fx_uninit_module);
	init_object.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
	return init_object.init();
}
}
