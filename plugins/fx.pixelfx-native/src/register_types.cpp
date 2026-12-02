#include <gdextension_interface.h>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/godot.hpp>
#include "fx_pixelfx_support.h"
using namespace godot;
static void initialize_support(ModuleInitializationLevel level) {
 if(level!=MODULE_INITIALIZATION_LEVEL_SCENE)return;
 GDREGISTER_CLASS(FxPixelfxMath); GDREGISTER_CLASS(FxPixelfxBakeSignal);
}
static void terminate_support(ModuleInitializationLevel level) { (void)level; }
extern "C" GDExtensionBool GDE_EXPORT fx_pixelfx_library_init(GDExtensionInterfaceGetProcAddress get_proc,const GDExtensionClassLibraryPtr library,GDExtensionInitialization *initialization) {
 GDExtensionBinding::InitObject object(get_proc,library,initialization);
 object.register_initializer(initialize_support); object.register_terminator(terminate_support);
 object.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE); return object.init();
}
