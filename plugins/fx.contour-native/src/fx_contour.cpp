#include "fx_contour.h"
#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <algorithm>
#include <cmath>
#include <vector>
using namespace godot;
namespace {
constexpr float INF = 1.0e12f;
double number(const Dictionary &p, const char *k, double fallback) {
 Variant v = p.get(k, fallback);
 if(v.get_type()!=Variant::INT && v.get_type()!=Variant::FLOAT) return fallback;
 double x = double(v); return std::isfinite(x) ? x : fallback;
}
Color color(const Dictionary &p, const char *k, Color fallback) {
 Variant v=p.get(k, fallback);
 if(v.get_type()==Variant::COLOR) return v;
 if(v.get_type()==Variant::STRING && Color::html_is_valid(String(v))) return Color::html(String(v));
 return fallback;
}
// Exact squared Euclidean distance, separable lower envelope of parabolas.
// All scratch memory belongs to this invocation; a shared instance is reentrant.
void edt_line(const float *f, float *out, int n, std::vector<int> &v, std::vector<float> &z) {
 int k=0; v[0]=0; z[0]=-INF; z[1]=INF;
 for(int q=1;q<n;++q) {
  float s;
  do { int j=v[k]; s=((f[q]+float(q)*q)-(f[j]+float(j)*j))/(2.f*(q-j));
   if(s>z[k] || k==0) break; --k;
  } while(true);
  ++k; v[k]=q; z[k]=s; z[k+1]=INF;
 }
 k=0;
 for(int q=0;q<n;++q) { while(z[k+1]<q) ++k; float d=float(q-v[k]); out[q]=d*d+f[v[k]]; }
}
std::vector<float> field(const uint8_t *src, int w, int h, int threshold, bool foreground) {
 int pw=w+2, ph=h+2, n=std::max(pw,ph);
 std::vector<float> a(size_t(pw)*ph), f(n), out(n), z(n+1); std::vector<int> v(n);
 for(int y=0;y<ph;++y) {
  for(int x=0;x<pw;++x) {
   bool inside=x>0 && x<=w && y>0 && y<=h;
   bool solid=inside && src[(size_t(y-1)*w+x-1)*4+3]>=threshold;
   f[x]=(solid==foreground) ? 0.f : INF;
  }
  edt_line(f.data(),out.data(),pw,v,z);
  std::copy_n(out.data(),pw,a.data()+size_t(y)*pw);
 }
 for(int x=0;x<pw;++x) {
  for(int y=0;y<ph;++y) f[y]=a[size_t(y)*pw+x];
  edt_line(f.data(),out.data(),ph,v,z);
  for(int y=0;y<ph;++y) a[size_t(y)*pw+x]=out[y];
 }
 return a;
}
float smooth(float a,float b,float x) { float t=std::clamp((x-a)/std::max(b-a,1e-5f),0.f,1.f);return t*t*(3.f-2.f*t); }
uint8_t byte(float x) { return uint8_t(std::clamp(x,0.f,1.f)*255.f+.5f); }
void over(uint8_t *p, Color c, float opacity) {
 float sa=std::clamp(c.a*opacity,0.f,1.f), da=p[3]/255.f, a=sa+da*(1-sa);
 if(a<=0.f) {p[0]=p[1]=p[2]=p[3]=0;return;}
 p[0]=byte((c.r*sa+p[0]/255.f*da*(1-sa))/a);
 p[1]=byte((c.g*sa+p[1]/255.f*da*(1-sa))/a);
 p[2]=byte((c.b*sa+p[2]/255.f*da*(1-sa))/a);p[3]=byte(a);
}
}
void FxContour::_bind_methods() { ClassDB::bind_method(D_METHOD("fx_exec","inputs","params","env"), &FxContour::fx_exec); }
Dictionary FxContour::fx_exec(const Dictionary &inputs,const Dictionary &p,const Dictionary &env) {
 Dictionary result; Ref<Image> source=inputs.get("image",Variant());
 if(source.is_null() || source->is_empty()) { result["image"]=Ref<Image>();return result; }
 Ref<Image> image=source;
 if(image->is_compressed() || image->get_format()!=Image::FORMAT_RGBA8) {
  image.instantiate(); image->copy_from(source);
  if(image->is_compressed() && image->decompress()!=OK) {result["image"]=Ref<Image>();return result;}
  image->convert(Image::FORMAT_RGBA8);
 }
 int w=image->get_width(),h=image->get_height(),pw=w+2;
 PackedByteArray data=image->get_data(); const uint8_t *s=data.ptr();
 int threshold=int(std::clamp(number(p,"threshold",.5),.001,1.)*255.+.5);
 String op=env.get("op","");int mode=op==String("contour.stroke")?0:(op==String("contour.halo")?1:2);
 bool solid=false;for(int64_t i=3;i<int64_t(w)*h*4;i+=4) if(s[i]>=threshold) {solid=true;break;}
 PackedByteArray output;output.resize(int64_t(w)*h*4);output.fill(0);uint8_t *d=output.ptrw();
 bool only=p.get("effect_only",false);
 if(!solid) { if(!only) output=data;result["image"]=Image::create_from_data(w,h,false,Image::FORMAT_RGBA8,output);return result; }
 auto outside=field(s,w,h,threshold,true);
 std::vector<float> inside;
 String placement=p.get("placement","outside");int place=placement==String("inside")?1:(placement==String("center")?2:0);
 if(mode==2 || (mode==0 && place!=0)) inside=field(s,w,h,threshold,false);
 float width=float(std::clamp(number(p,"width",4.),0.,512.));
 float softness=float(std::clamp(number(p,"softness",1.),.01,128.));
 float radius=float(std::clamp(number(p,"radius",12.),0.,512.));
 float opacity=float(std::clamp(number(p,"opacity",1.),0.,1.));
 float depth=float(std::clamp(number(p,"depth",4.),.1,128.));
 float strength=float(std::clamp(number(p,"strength",.65),0.,1.));
 double angle=number(p,"angle",135.)*3.141592653589793/180.;
 float lx=float(std::cos(angle)),ly=float(-std::sin(angle));
 Color ink=color(p,"color",Color(1,1,1));Color light=color(p,"light_color",Color(1,1,1));Color dark=color(p,"shadow_color",Color(.06,.08,.14));
 for(int y=0;y<h;++y) for(int x=0;x<w;++x) {
  size_t i=(size_t(y)*w+x)*4,k=size_t(y+1)*pw+x+1;
  float alpha=s[i+3]/255.f;bool fg=s[i+3]>=threshold;
  float distance=fg ? (inside.empty()?-.5f:.5f-std::sqrt(inside[k])) : std::sqrt(outside[k])-.5f;
  if(mode==0) {
   float lo=place==0?0.f:(place==1?-width:-width*.5f),hi=place==0?width:(place==1?0.f:width*.5f);
   float a=width>0.f ? smooth(lo-softness*.5f,lo+softness*.5f,distance)*(1.f-smooth(hi-softness*.5f,hi+softness*.5f,distance)) : 0.f;
   if(place==0) {over(d+i,ink,a*opacity);if(!only) over(d+i,Color(s[i]/255.f,s[i+1]/255.f,s[i+2]/255.f,alpha),1.f);}
   else {if(!only) std::copy_n(s+i,4,d+i);over(d+i,ink,a*opacity*(place==1?alpha:1.f));}
  } else if(mode==1) {
   float a=radius>0.f ? 1.f-smooth(0.f,radius,std::max(distance,0.f)):0.f;
   // Full silhouette beneath the source avoids a seam at antialiased edges.
   over(d+i,ink,a*opacity);if(!only) over(d+i,Color(s[i]/255.f,s[i+1]/255.f,s[i+2]/255.f,alpha),1.f);
  } else {
   if(!only) std::copy_n(s+i,4,d+i);
   if(alpha<=0.f || distance>=0.f) continue;
   auto height_at=[&](size_t q){return std::min(std::sqrt(inside[q])-.5f,depth);};
   float nx=(height_at(k+1)-height_at(k-1))*.5f,ny=(height_at(k+pw)-height_at(k-pw))*.5f;
   float norm=std::sqrt(nx*nx+ny*ny+1.f);
   float shade=(nx*lx+ny*ly)/norm*strength;
   Color tint=shade>=0?light:dark; float mix=std::clamp(std::abs(shade)*tint.a,0.f,1.f);
   if(only) over(d+i,tint,std::abs(shade)*alpha);
   else { d[i]=byte(s[i]/255.f*(1-mix)+tint.r*mix); d[i+1]=byte(s[i+1]/255.f*(1-mix)+tint.g*mix); d[i+2]=byte(s[i+2]/255.f*(1-mix)+tint.b*mix); d[i+3]=s[i+3]; }
  }
 }
 result["image"]=Image::create_from_data(w,h,false,Image::FORMAT_RGBA8,output);return result;
}
