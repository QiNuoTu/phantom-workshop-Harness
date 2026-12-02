#pragma once
#include <godot_cpp/classes/ref_counted.hpp>
#include <condition_variable>
#include <mutex>
namespace godot {
class FxPixelfxMath : public RefCounted {
 GDCLASS(FxPixelfxMath, RefCounted)
protected: static void _bind_methods();
public:
 int64_t to_bits(double value) const;
 double from_bits(int64_t value) const;
 double cbrt(double value) const;
 double exp(double value) const;
};
class FxPixelfxBakeSignal : public RefCounted {
 GDCLASS(FxPixelfxBakeSignal, RefCounted)
 std::mutex mutex;
 std::condition_variable condition;
 int64_t ready_through = -1;
 bool cancelled = false;
protected: static void _bind_methods();
public:
 void mark_ready(int64_t frame);
 bool wait_for_frame(int64_t frame, int64_t timeout_ms);
 void cancel();
};
}
