#ifndef FX_LAYER_OPS_H
#define FX_LAYER_OPS_H
// 图层合成族（fx.layer-native）：把一张「图层图」按矩阵搬到目标画布上。
//
// 为什么另起一份库，而不是往 pixels.native / fx.native-kit 里加函数：
//   · 那些族的语义是「整幅图逐像素改色/扭曲」，输入输出同尺寸；
//   · 图层变换是**换空间**：源图铺满画布，按一个 2×3 / 单应矩阵重采样到
//     另一张画布上，越界透明、alpha 预乘、可以只画一部分。
//   两者参数语义不同，混进同一族会让「停用图层插件」牵连到调色节点。
//
// 这一层只认**哑参数**：目标尺寸、归一化逆矩阵、采样档、不透明度。
// 它不知道什么叫锚点、旋转多少度、哪个节点在调用 —— 那些都在 GDScript 侧
// （plugins/core.layer/fx_layer.gd），与「原生扩展的边界是通用图元」一致。

#include "common/image_access.h"
#include "common/prelude.h"

namespace godot {

class FxLayerOps : public RefCounted {
	GDCLASS(FxLayerOps, RefCounted)

protected:
	static void _bind_methods();

public:
	/// 仿射图层合成。`inverse` = [a, b, c, d, tx, ty]：
	///   src_u = a*u + b*v + tx,  src_v = c*u + d*v + ty   （u/v 为目标画布的归一化坐标）
	/// 传逆矩阵而不是正矩阵，是因为采样天然是「从目标反查源」；正变换只用于算包围盒。
	Ref<Image> warp_affine(const Ref<Image> &src, int32_t dst_w, int32_t dst_h,
			const PackedFloat32Array &inverse, int32_t sampling, double opacity);

	/// 透视图层合成（3D 摄像机投影）。`homography` = [h0..h7] 的**逆**单应：
	///   src_u = (h0*u + h1*v + h2) / (h6*u + h7*v + 1)
	///   src_v = (h3*u + h4*v + h5) / (h6*u + h7*v + 1)
	Ref<Image> warp_perspective(const Ref<Image> &src, int32_t dst_w, int32_t dst_h,
			const PackedFloat32Array &homography, int32_t sampling, double opacity);

	/// 自检：族在场时要能被诊断读到「实现了什么、上限多大」。
	Dictionary info() const;
};

} // namespace godot

#endif // FX_LAYER_OPS_H
