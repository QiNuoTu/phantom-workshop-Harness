#include <gdextension_interface.h>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/godot.hpp>
#include "fx_contour.h"
using namespace godot;
static void initialize(ModuleInitializationLevel level) { if(level==MODULE_INITIALIZATION_LEVEL_SCENE) GDREGISTER_CLASS(FxContour); }
static void uninitialize(ModuleInitializationLevel) {}
extern "C" { GDExtensionBool GDE_EXPORT fx_contour_library_init(GDExtensionInterfaceGetProcAddress get_proc,const GDExtensionClassLibraryPtr library,GDExtensionInitialization *initialization) { GDExtensionBinding::InitObject init(get_proc,library,initialization);init.register_initializer(initialize);init.register_terminator(uninitialize);init.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);return init.init(); } }
