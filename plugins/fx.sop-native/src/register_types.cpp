#include <gdextension_interface.h>

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/defs.hpp>
#include <godot_cpp/godot.hpp>

#include "sop_attr.h"
#include "sop_instance.h"
#include "sop_modify.h"
#include "sop_render.h"
#include "sop_source.h"

using namespace godot;

// 程序化几何族：一个类一个族。
//
// 为什么不是「一个 FxSop 包打天下」：
//   · 光栅化与几何生成的风险完全不同（前者写像素、要抗锯齿，后者纯数学），
//     编不过时只应该丢那一族；
//   · 停用插件只撤回自己绑的算子，归属清楚；
//   · 每个类的 fx_exec 只做分派，分派错了一眼能看出来。
static void fx_sop_init_module(ModuleInitializationLevel p_level) {
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
	GDREGISTER_CLASS(FxSopSource);
	GDREGISTER_CLASS(FxSopAttr);
	GDREGISTER_CLASS(FxSopModify);
	GDREGISTER_CLASS(FxSopInstance);
	GDREGISTER_CLASS(FxSopRender);
}

static void fx_sop_uninit_module(ModuleInitializationLevel p_level) {
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
}

extern "C" {

GDExtensionBool GDE_EXPORT fx_sop_native_library_init(
		GDExtensionInterfaceGetProcAddress p_get_proc_address,
		const GDExtensionClassLibraryPtr p_library, GDExtensionInitialization *r_initialization) {
	GDExtensionBinding::InitObject init_object(p_get_proc_address, p_library, r_initialization);
	init_object.register_initializer(fx_sop_init_module);
	init_object.register_terminator(fx_sop_uninit_module);
	init_object.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
	return init_object.init();
}
}
