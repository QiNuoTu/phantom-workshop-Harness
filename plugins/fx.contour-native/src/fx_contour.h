#ifndef FX_CONTOUR_H
#define FX_CONTOUR_H
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
namespace godot {
class FxContour : public RefCounted {
 GDCLASS(FxContour, RefCounted)
protected:
 static void _bind_methods();
public:
 Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};
}
#endif
