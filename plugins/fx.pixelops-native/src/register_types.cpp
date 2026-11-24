#include <gdextension_interface.h>

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/defs.hpp>
#include <godot_cpp/godot.hpp>

#include "fx_px_anim.h"
#include "fx_px_color.h"
#include "fx_px_draw.h"
#include "fx_px_edit.h"

using namespace godot;

// 一族一个类：绘制 / 编辑 / 换色 / 动画。
// 某一族编不出来时只丢那一族的算子，其余照常绑定 —— 与其它原生包同一条规矩。
static void fx_pixelops_init_module(ModuleInitializationLevel p_level) {
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
	GDREGISTER_CLASS(FxPxDraw);
	GDREGISTER_CLASS(FxPxEdit);
	GDREGISTER_CLASS(FxPxColor);
	GDREGISTER_CLASS(FxPxAnim);
}

static void fx_pixelops_uninit_module(ModuleInitializationLevel p_level) {
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
}

extern "C" {

GDExtensionBool GDE_EXPORT fx_pixelops_library_init(
		GDExtensionInterfaceGetProcAddress p_get_proc_address,
		const GDExtensionClassLibraryPtr p_library, GDExtensionInitialization *r_initialization) {
	GDExtensionBinding::InitObject init_object(p_get_proc_address, p_library, r_initialization);
	init_object.register_initializer(fx_pixelops_init_module);
	init_object.register_terminator(fx_pixelops_uninit_module);
	init_object.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
	return init_object.init();
}
}
