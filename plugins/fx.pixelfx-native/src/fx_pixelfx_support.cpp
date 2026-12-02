#include "fx_pixelfx_support.h"
#include <godot_cpp/core/class_db.hpp>
#include <chrono>
#include <cmath>
#include <cstring>
#include <limits>
#include <algorithm>
namespace godot {
static uint64_t bits(double x) { uint64_t v; std::memcpy(&v, &x, sizeof(v)); return v; }
static double real(uint64_t x) { double v; std::memcpy(&v, &x, sizeof(v)); return v; }
void FxPixelfxMath::_bind_methods() {
 ClassDB::bind_method(D_METHOD("to_bits", "value"), &FxPixelfxMath::to_bits);
 ClassDB::bind_method(D_METHOD("from_bits", "value"), &FxPixelfxMath::from_bits);
 ClassDB::bind_method(D_METHOD("cbrt", "value"), &FxPixelfxMath::cbrt);
 ClassDB::bind_method(D_METHOD("exp", "value"), &FxPixelfxMath::exp);
}
int64_t FxPixelfxMath::to_bits(double value) const { int64_t v; std::memcpy(&v, &value, sizeof(v)); return v; }
double FxPixelfxMath::from_bits(int64_t value) const { double v; std::memcpy(&v, &value, sizeof(v)); return v; }
// Port of the existing core/px.gd fdlibm-compatible algorithms. Keep operation order and strict FP.
double FxPixelfxMath::cbrt(double x) const {
 const uint32_t B1=715094163, B2=696219795;
 const double P0=1.87595182427177009643, P1=-1.88497979543377169875,
 P2=1.621429720105354466140, P3=-0.758397934778766047437, P4=0.145996192886612446982;
 const uint64_t xb=bits(x); uint32_t hx=uint32_t(xb>>32), low=uint32_t(xb);
 const uint32_t sign=hx&0x80000000U; hx^=sign;
 if(hx>=0x7ff00000U) return x+x;
 double t;
 if(hx<0x00100000U) {
  if((hx|low)==0) return x;
  t=real(uint64_t(0x43500000U)<<32); t*=x;
  const uint32_t high=uint32_t(bits(t)>>32);
  t=real(uint64_t(sign|((high&0x7fffffffU)/3U+B2))<<32);
 } else t=real(uint64_t(sign|(hx/3U+B1))<<32);
 double r=(t*t)*(t/x);
 t=t*((P0+r*(P1+r*P2))+((r*r)*r)*(P3+r*P4));
 t=real((bits(t)+uint64_t(0x80000000U))&~uint64_t(0x3fffffffU));
 const double s=t*t; r=x/s; const double w=t+t;
 r=(r-t)/(w+r); t=t+t*r; return t;
}
double FxPixelfxMath::exp(double x) const {
 const double half[2]={0.5,-0.5};
 const double hi2[2]={6.93147180369123816490e-01,-6.93147180369123816490e-01};
 const double lo2[2]={1.90821492927058770002e-10,-1.90821492927058770002e-10};
 const double inv=1.44269504088896338700e+00, P1=1.66666666666666019037e-01,
 P2=-2.77777777770155933842e-03,P3=6.61375632143793436117e-05,
 P4=-1.65339022054652515390e-06,P5=4.13813679705723846039e-08;
 const uint64_t b=bits(x); uint32_t hx=uint32_t(b>>32); const uint32_t sign=(hx>>31)&1U;
 hx&=0x7fffffffU; double hi=0.0,lo=0.0; int64_t k=0;
 if(hx>=0x40862e42U) {
  if(hx>=0x7ff00000U) { if((hx&0xfffffU)|uint32_t(b)) return x+x; return sign==0?x:0.0; }
  if(x>7.09782712893383973096e+02) return std::numeric_limits<double>::infinity();
  if(x<-7.45133219101941108420e+02) return 0.0;
 }
 if(hx>0x3fd62e42U) {
  if(hx<0x3ff0a2b2U) { if(x==1.0) return 2.718281828459045; hi=x-hi2[sign]; lo=lo2[sign]; k=1-int64_t(sign)-int64_t(sign); }
  else { k=int64_t(inv*x+half[sign]); const double t=double(k); hi=x-t*hi2[0]; lo=t*lo2[0]; }
  x=hi-lo;
 } else if(hx<0x3e300000U) return 1.0+x;
 const double square=x*x;
 const int64_t exponent=0x3ff00000LL+(k>=-1021?k:k+1000)*1048576LL;
 const double power=real(uint64_t(exponent)<<32);
 const double c=x-square*(P1+square*(P2+square*(P3+square*(P4+square*P5))));
 if(k==0) return 1.0-((x*c)/(c-2.0)-x);
 const double y=1.0-((lo-(x*c)/(2.0-c))-hi);
 if(k>=-1021) { if(k==1024) return y*2.0*real(uint64_t(0x7fe00000U)<<32); return y*power; }
 return y*power*real(uint64_t(0x01700000U)<<32);
}
void FxPixelfxBakeSignal::_bind_methods() {
 ClassDB::bind_method(D_METHOD("mark_ready","frame"), &FxPixelfxBakeSignal::mark_ready);
 ClassDB::bind_method(D_METHOD("wait_for_frame","frame","timeout_ms"), &FxPixelfxBakeSignal::wait_for_frame);
 ClassDB::bind_method(D_METHOD("cancel"), &FxPixelfxBakeSignal::cancel);
}
void FxPixelfxBakeSignal::mark_ready(int64_t frame) {
 { std::lock_guard<std::mutex> lock(mutex); ready_through=std::max(ready_through,frame); }
 condition.notify_all();
}
bool FxPixelfxBakeSignal::wait_for_frame(int64_t frame,int64_t timeout_ms) {
 std::unique_lock<std::mutex> lock(mutex);
 const auto timeout=std::chrono::milliseconds(std::max<int64_t>(0,std::min<int64_t>(timeout_ms,60000)));
 const bool signalled=condition.wait_for(lock,timeout,[this,frame]{return cancelled||ready_through>=frame;});
 return signalled&&!cancelled&&ready_through>=frame;
}
void FxPixelfxBakeSignal::cancel() {
 { std::lock_guard<std::mutex> lock(mutex); cancelled=true; }
 condition.notify_all();
}
}
