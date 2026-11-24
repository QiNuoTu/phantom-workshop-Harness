#include <gdextension_interface.h>

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/defs.hpp>
#include <godot_cpp/godot.hpp>

#include "fx_pc_deform.h"
#include "fx_pc_light.h"
#include "fx_pc_material.h"
#include "fx_pc_particles.h"
#include "fx_pc_shape.h"

using namespace godot;

// 一族一个类：材质 / 变形 / 光照 / 形状 / 粒子。
// 这样某一族编不出来时只丢那一族的算子，其余照常绑定 —— 与 fx.native-kit 同一条规矩。
static void fx_pixelcomp_init_module(ModuleInitializationLevel p_level) {
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
	GDREGISTER_CLASS(FxPcMaterial);
	GDREGISTER_CLASS(FxPcDeform);
	GDREGISTER_CLASS(FxPcLight);
	GDREGISTER_CLASS(FxPcShape);
	GDREGISTER_CLASS(FxPcParticles);
}

static void fx_pixelcomp_uninit_module(ModuleInitializationLevel p_level) {
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
}

extern "C" {

GDExtensionBool GDE_EXPORT fx_pixelcomp_library_init(
		GDExtensionInterfaceGetProcAddress p_get_proc_address,
		const GDExtensionClassLibraryPtr p_library, GDExtensionInitialization *r_initialization) {
	GDExtensionBinding::InitObject init_object(p_get_proc_address, p_library, r_initialization);
	init_object.register_initializer(fx_pixelcomp_init_module);
	init_object.register_terminator(fx_pixelcomp_uninit_module);
	init_object.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
	return init_object.init();
}
}
