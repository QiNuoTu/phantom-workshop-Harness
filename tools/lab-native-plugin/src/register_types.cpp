#include "lab_ops.h"

#include <gdextension_interface.h>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/godot.hpp>

using namespace godot;

static void initialize_lab(ModuleInitializationLevel level) {
	if (level == MODULE_INITIALIZATION_LEVEL_SCENE) {
		GDREGISTER_CLASS(FxPluginLabOps);
	}
}

static void uninitialize_lab(ModuleInitializationLevel) {}

extern "C" {
GDExtensionBool GDE_EXPORT lab_plugin_library_init(
		GDExtensionInterfaceGetProcAddress get_proc,
		GDExtensionClassLibraryPtr library,
		GDExtensionInitialization *initialization) {
	GDExtensionBinding::InitObject init(get_proc, library, initialization);
	init.register_initializer(initialize_lab);
	init.register_terminator(uninitialize_lab);
	init.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
	return init.init();
}
}
