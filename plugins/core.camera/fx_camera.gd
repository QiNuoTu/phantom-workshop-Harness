class_name FxCamera
extends RefCounted
## 摄像机与图层投影的数学层（全部在插件里，内核不认识「相机」这个领域概念）。
##
## ## 一条管线，一个矩阵
##
## 2D 与 3D 不是两条路，而是**同一个 3×3 齐次矩阵**在两种情况下的取值：
##
##     H = K · R_cam · [ r1·sx | r2·sy | T3 − C ] · M_p
##
##   · `M_p` 把图层归一化坐标 (u,v) 映射到「相对锚点」的局部像素；
##   · `R3 = Rz(rz) · Ry(ry) · Rx(rx)`、`S = diag(sx, sy, sz)` 是图层自己的位姿
##     （旋转向量的 z 分量就是 2D 的「旋转」）；
##   · `T3 = (position + k·A_rel, position.z)` 是图层原点在世界里的位置
##     （k=1 时锚点是不动点；position.z 就是「深度 Z」）；
##   · `R_cam` 是相机（世界→相机），`C` 是机位；
##   · `K` 是内参：透视取 f，正交取等效像素尺度。
##
## 没有 3D 的图层（z=0、无倾角）在默认相机下 `w` 恒等于焦距 ——
## 齐次除法退化成常数除法，H 就是一个**仿射**矩阵。也就是说「2D」不是特例分支，
## 而是这条公式在 z=0 平面的自然结果；调用方据此走 `warp_affine`（更快、逐字节稳定），
## 走 `warp_perspective` 也一样对，只是多做一次除法。
##
## 坐标系（写死在这里，别处不许各说一套）：
##   · 世界原点 = 画布中心；x 向右、y 向下、**z 朝向观众**（越大越近）；
##   · 相机看向 -z；fov 是**垂直**视角（与 AE 的「视角」一致）；
##   · 默认相机与画布 1:1：fov 45° 时焦距 = 画面高一半 / tan(22.5°)，
##     且机位距离取同一个值 —— 于是 z=0 平面的投影正好是恒等。
##
## ## 为什么用解析式而不是「四角求单应」
##   图层是**平面**，所以复合变换天然是 3×3。四角对应点解 8 元方程组是同一件事的
##   另一种写法，但退化时给不出解，而且角点顺序写反只会让画面「歪一点」，极难查。

const DEFAULT_FOV := 45.0
const MIN_FOV := 2.0
const MAX_FOV := 170.0
const EPS := 0.0001


## 「距离 = 0（自动）」时的机位距离。**全工程只有这一个定义。**
##
## 工程相机（`camera.free` / `camera.orbit`）、默认机位、预览窗的 3D 视角
## 全都调它 —— 三处各算一遍焦距是这类工具最容易走偏的地方：
## 查看器一旦用另一支镜头，用户看到的 3D 强度就与导出不一致。
##
## 取「焦距」的含义：z=0 平面恰好 1:1（画幅不变），而 z≠0 时给出近大远小。
## 这与 AE 一致（AE 的默认相机也是「距离 = 焦距」，所以它的 z 常用几百像素）。
static func auto_distance(fov_deg: float, canvas: Vector2i) -> float:
	return focal_of(fov_deg, canvas)


## 默认相机：z=0 平面 1:1 的透视机位（AE 里「没放相机时」的效果）。
## 注意它**不是正交**：z=0 时数学上退化为仿射，所以 2D 图层看不出差别；
## 一旦图层有了 z，它就自动给出近大远小 —— 这正是 AE 的行为。
static func default_camera(canvas: Vector2i) -> Dictionary:
	var f := auto_distance(DEFAULT_FOV, canvas)
	return {
		"position": [0.0, 0.0, f],
		"target": [0.0, 0.0, 0.0],
		"fov": DEFAULT_FOV,
		"ortho": false,
		"zoom": 1.0,
	}


## 焦距（像素）：画面高度一半 / tan(fov/2)。
static func focal_of(fov_deg: float, canvas: Vector2i) -> float:
	var half := maxf(1.0, float(canvas.y)) * 0.5
	var angle := deg_to_rad(clampf(fov_deg, MIN_FOV, MAX_FOV))
	return half / maxf(0.0001, tan(angle * 0.5))


## 相机字典的容错读：缺字段补默认，字符串/数组/Vector3 都认（关键帧采样后是数组）。
static func normalize_camera(raw: Variant, canvas: Vector2i) -> Dictionary:
	var base := default_camera(canvas)
	if not raw is Dictionary:
		return base
	var src: Dictionary = raw
	var out := base.duplicate(true)
	out["position"] = _vec3(src.get("position", base["position"]), base["position"])
	out["target"] = _vec3(src.get("target", base["target"]), base["target"])
	out["fov"] = clampf(FxPortType.as_number(src.get("fov", DEFAULT_FOV), DEFAULT_FOV),
		MIN_FOV, MAX_FOV)
	out["ortho"] = FxPortType.as_bool(src.get("ortho", false), false)
	out["zoom"] = maxf(0.01, FxPortType.as_number(src.get("zoom", 1.0), 1.0))
	return out


static func _vec3(value: Variant, fallback: Variant) -> Array:
	var arr: Array = fallback
	if value is Array and (value as Array).size() >= 3:
		var v: Array = value
		return [float(v[0]), float(v[1]), float(v[2])]
	if value is Vector3:
		var v3: Vector3 = value
		return [v3.x, v3.y, v3.z]
	if value is Array and (value as Array).size() >= 2:
		var v2: Array = value
		return [float(v2[0]), float(v2[1]), float(arr[2])]
	return arr


# ================= 图层位姿 =================

## 图层位姿的规范化（中性键名：core.camera 不认识 core.layer 的字段名）。
## 调用方（core.layer）负责把 `layer_*` 参数翻译成这一组键。
static func normalize_pose(raw: Variant) -> Dictionary:
	var out := {
		"anchor": Vector3(0.5, 0.5, 0.0),
		"position": Vector3.ZERO,
		"scale": Vector3.ONE,
		"rotation": Vector3.ZERO,
		"follow": true,
		"is_3d": false,
	}
	if not raw is Dictionary:
		return out
	var src: Dictionary = raw
	out["anchor"] = FxPortType.as_vec3(src.get("anchor", [0.5, 0.5, 0.0]),
		Vector3(0.5, 0.5, 0.0))
	out["position"] = FxPortType.as_vec3(src.get("position", [0, 0, 0]), Vector3.ZERO)
	out["scale"] = FxPortType.as_vec3(src.get("scale", [1, 1, 1]), Vector3.ONE)
	out["rotation"] = FxPortType.as_vec3(src.get("rotation", [0, 0, 0]), Vector3.ZERO)
	out["follow"] = FxPortType.as_bool(src.get("follow", true), true)
	# 3D 开关：图层关着 3D 时，z 与倾角一律不参与（2D 图层贴在合成平面上）。
	out["is_3d"] = FxPortType.as_bool(src.get("is_3d", false), false)
	return out


static func _vec2(value: Variant, fallback: Vector2) -> Vector2:
	if value is Vector2:
		return value
	if value is Array and (value as Array).size() >= 2:
		var a: Array = value
		return Vector2(float(a[0]), float(a[1]))
	return fallback


## 图层是否「有 3D」：3D 开关打开，并且有深度或有倾角。
## 只开开关、z 与倾角都是 0 时投影仍退化成仿射 —— 数学上就该如此。
##
## 锚点的 z 也算深度：它是「旋转中心的深度偏移」，会把平面转出透视差异。
## 这一条必须与 `FxLayerXform.has_depth()` 一致 —— 两边不一致时，图层侧认为
## 「有 3D」、相机侧认为「没有」，于是拿到一个仿射矩阵，锚点 z 就成了死参数。
static func pose_has_depth(pose: Dictionary) -> bool:
	if not bool(pose.get("is_3d", false)):
		return false
	var position: Vector3 = pose.get("position", Vector3.ZERO)
	var rotation: Vector3 = pose.get("rotation", Vector3.ZERO)
	var anchor: Vector3 = pose.get("anchor", Vector3(0.5, 0.5, 0.0))
	return absf(position.z) > EPS or absf(rotation.x) > EPS or absf(rotation.y) > EPS \
		or absf(anchor.z) > EPS


# ================= 投影 =================

## 把图层位姿 + 相机合成一个「目标像素 → 源归一化」的**逆**投影。
##
## 返回 `{mode, matrix}`：
##   · `identity`    —— 什么都不用做（默认相机 + 纯 2D + 恒等位姿）；
##   · `affine`      —— `matrix` 是 6 元仿射（[a,b,c,d,tx,ty]），走 `warp_affine`；
##   · `perspective` —— `matrix` 是 8 元逆单应，走 `warp_perspective`；
##   · `hidden`      —— 整层在镜头背后，必须**跳过**（不是叠原图）。
##
## `dst_size` 是目标画布尺寸（通常 = 画布），`canvas` 是位姿的参考尺寸
## （两者分开是因为尺寸包装器可能先改了输出尺寸）。
static func project_layer(raw_pose: Variant, camera: Dictionary,
		canvas: Vector2i, dst_size: Vector2i = Vector2i.ZERO) -> Dictionary:
	var pose := normalize_pose(raw_pose)
	var target := dst_size if dst_size.x > 0 and dst_size.y > 0 else canvas
	# **2D 图层不吃相机。** 这条必须与 `core.layer` 的 `apply()` 严格一致：
	# 那边只有 `layer_3d` 打开才走 `_project_3d`，关着就只做 2D 仿射
	# （AE 同：2D 层永远正对观众，机位当它不存在）。
	#
	# 这里曾经用「传进来的相机」投 2D 层，于是 3D 视角下：
	#   · 画面里的 2D 层是正的（渲染侧不看相机）；
	#   · 选框却是斜的（这里看了相机）；
	#   · 拖动还按斜的矩阵换算 —— 用户看到的就是「框和画面对不上、层会飘」。
	# 用默认机位 = 恒等投影，2D 层的框就与像素同源了。
	if not bool(pose["is_3d"]):
		camera = default_camera(canvas)
	var w := maxf(1.0, float(canvas.x))
	var h := maxf(1.0, float(canvas.y))
	var anchor: Vector3 = pose["anchor"]
	var scale: Vector3 = pose["scale"]
	var offset: Vector3 = pose["position"]
	var rotation: Vector3 = pose["rotation"]
	var a_px := Vector2(anchor.x * w, anchor.y * h)
	var a_rel := a_px - Vector2(w * 0.5, h * 0.5)
	# 锚点的 z 是「旋转中心离图层平面的距离」：平面点 (x,y,0) 减锚点后
	# z 分量 = -anchor.z，旋转时这段偏移就会产生透视差异 —— 这正是 AE 的 3D 锚点。
	var anchor_z := anchor.z if bool(pose["is_3d"]) else 0.0
	var k := 1.0 if bool(pose["follow"]) else 0.0
	# 3D 关闭时 z 与倾角一律归零：2D 图层永远贴在合成平面上（与 AE 一致），
	# 而不是「改了 z 没反应但矩阵里还带着它」。
	var depth := offset.z if bool(pose["is_3d"]) else 0.0
	var t3 := Vector3(offset.x + k * a_rel.x, offset.y + k * a_rel.y, depth)
	var deep := pose_has_depth(pose)
	if not deep and is_default(camera, canvas) and absf(scale.x - 1.0) < EPS \
			and absf(scale.y - 1.0) < EPS and absf(rotation.z) < EPS \
			and Vector2(offset.x, offset.y).length() < EPS \
			and absf(anchor.x - 0.5) < EPS and absf(anchor.y - 0.5) < EPS \
			and absf(anchor_z) < EPS:
		return {"mode": "identity", "matrix": PackedFloat32Array()}

	# 旋转顺序：先绕 X 俯仰、再绕 Y 偏航、最后绕 Z 自转。
	# 2D 的「旋转」就是这里的 z 分量 —— 一条公式覆盖两种情况。
	var rot := rotation_matrix(rotation.z, rotation.x, rotation.y)
	# R·S：平面点只用前两列，但保留完整 3×3 更少出错（第三列是平面法线）。
	var rs := PackedFloat32Array([
		rot[0] * scale.x, rot[1] * scale.y, rot[2] * scale.z,
		rot[3] * scale.x, rot[4] * scale.y, rot[5] * scale.z,
		rot[6] * scale.x, rot[7] * scale.y, rot[8] * scale.z,
	])
	# M_p：(u,v,1) → 相对锚点的局部像素
	var mp := PackedFloat32Array([
		w, 0.0, -w * 0.5 - a_rel.x,
		0.0, h, -h * 0.5 - a_rel.y,
		0.0, 0.0, -anchor_z,
	])
	var world := _mat3_mul(rs, mp)
	# 第三列加 T3：world = RS·p + T
	world[2] += t3.x
	world[5] += t3.y
	world[8] += t3.z

	var ortho := bool(camera.get("ortho", false))
	var view := view_matrix(camera["position"], camera["target"], ortho)
	var eye: Array = camera["position"]
	# cam = R_view · world − R_view · C
	var cam := _mat3_mul(view, world)
	var rc := _mat3_apply(view, Vector3(float(eye[0]), float(eye[1]), float(eye[2])))
	cam[2] -= rc.x
	cam[5] -= rc.y
	if ortho:
		# 正交：**只**把「齐次分母」换成常数 1（深度不参与屏幕位置），
		# 旋转与透视缩放的差别必须留在 x/y 里 —— 倾斜的平面在正交下仍然要被压扁。
		#
		# 早先是反过来做的（先把 world 的第三行换成 (0,0,1) 再乘视角矩阵），
		# 那一步把「绕 X/Y 旋转后 z 会混进 x」这条几何关系一起抹掉了：
		# 结果旋转的层不变形，而且 `cam[8] -= rc.z` 又把分母变成负数，
		# 触发了下面的「整体乘 -1」校正 —— 画面被镜像到源图之外，整层消失（0×0）。
		cam[6] = 0.0
		cam[7] = 0.0
		cam[8] = 1.0
	else:
		cam[8] -= rc.z

	# 平面中心的相机空间深度：<= 0 表示整层在镜头背后（或正穿过镜头）。
	var center_cam := _mat3_apply(cam, Vector3(0.5, 0.5, 1.0))
	if not ortho and center_cam.z >= -0.0001:
		return {"mode": "hidden", "matrix": PackedFloat32Array()}

	var proj := _intrinsics(camera, canvas, ortho)
	var homography := _mat3_mul(proj, cam)
	# 齐次矩阵整体乘 -1 不改变几何，但会翻转「w > 0 = 在镜头前」的判据。
	# 用平面中心的 w 符号校正一次，让 C++ 侧始终按 w > 0 判可见。
	var w_center := homography[6] * 0.5 + homography[7] * 0.5 + homography[8]
	if w_center < 0.0:
		for i in range(9):
			homography[i] = -homography[i]
	var det := _mat3_det(homography)
	if absf(det) < 1e-12:
		return {"mode": "hidden", "matrix": PackedFloat32Array()}
	# 目标归一化 → 目标像素（画布左上为原点）
	var to_px := PackedFloat32Array([
		float(target.x), 0.0, 0.0,
		0.0, float(target.y), 0.0,
		0.0, 0.0, 1.0,
	])
	var inv := _mat3_inv(homography)
	var g := _mat3_mul(inv, to_px)
	var divisor := g[8]
	if absf(divisor) < 1e-12:
		return {"mode": "hidden", "matrix": PackedFloat32Array()}
	var h8 := PackedFloat32Array([
		g[0] / divisor, g[1] / divisor, g[2] / divisor,
		g[3] / divisor, g[4] / divisor, g[5] / divisor,
		g[6] / divisor, g[7] / divisor,
	])
	# 纯 2D（w 恒定）时交给仿射采样器：更快，且与历史 2D 路径逐字节一致。
	if not deep:
		var affine := _affine_of(h8)
		if not affine.is_empty():
			return {"mode": "affine", "matrix": affine}
	return {"mode": "perspective", "matrix": h8}


## 一个**世界点**投到画布像素（y 向下）。返回 `{ok, screen, depth}`：
##   · `ok`     —— 点在镜头前方（正交恒为真）；
##   · `screen` —— 画布像素坐标（左上为原点）；
##   · `depth`  —— 该点在相机前方的距离（像素）。
##
## 为什么需要它：控制柄要在屏幕上画「这根轴往哪走」（Z 手柄的箭头方向）、
## 参考网格要逐点投线。这些都只需要**正**投影，而 `project_layer` 给的是
## 像素 → 源归一化的**逆**矩阵（重采样用）。两者公式同源，但反着来；
## 拿逆矩阵反推点会让「手柄方向」与「画面」差一个采样偏差。
static func project_world(camera: Dictionary, canvas: Vector2i, point: Vector3) -> Dictionary:
	var pos: Array = camera.get("position", [0.0, 0.0, 1.0])
	var tgt: Array = camera.get("target", [0.0, 0.0, 0.0])
	var eye := Vector3(float(pos[0]), float(pos[1]), float(pos[2]))
	var ortho := bool(camera.get("ortho", false))
	var view := view_matrix(pos, tgt, ortho)
	var rel := _mat3_apply(view, point - eye)
	var half_w := float(canvas.x) * 0.5
	var half_h := float(canvas.y) * 0.5
	var f := focal_of(float(camera.get("fov", DEFAULT_FOV)), canvas) \
		* float(camera.get("zoom", 1.0))
	if ortho:
		# 与 `_intrinsics` 的正交分支同一把尺子：焦距 / 机位 z。
		var dist := maxf(1.0, absf(eye.z))
		var s := f / dist
		return {"ok": true, "screen": Vector2(half_w + s * rel.x, half_h + s * rel.y),
			"depth": 0.0}
	var depth := -rel.z
	if depth <= 0.0001:
		return {"ok": false, "screen": Vector2.ZERO, "depth": depth}
	return {"ok": true, "screen": Vector2(half_w + f * rel.x / depth,
		half_h + f * rel.y / depth), "depth": depth}


## 图层位姿的**锚点世界坐标**（像素）。3D 手柄与参考网格都用它当原点。
static func anchor_world(pose: Dictionary, canvas: Vector2i) -> Vector3:
	var anchor: Vector3 = pose.get("anchor", Vector3(0.5, 0.5, 0.0))
	var offset: Vector3 = pose.get("position", Vector3.ZERO)
	var k := 1.0 if bool(pose.get("follow", true)) else 0.0
	var a_rel := Vector2(anchor.x * float(canvas.x), anchor.y * float(canvas.y)) \
		- Vector2(float(canvas.x) * 0.5, float(canvas.y) * 0.5)
	return Vector3(offset.x + k * a_rel.x, offset.y + k * a_rel.y,
		offset.z if bool(pose.get("is_3d", false)) else 0.0)


## 相机的世界基向量（单位向量）。屏幕映射约定与 `project_world` 同一把尺子：
##
##   +right → 屏幕 x 增大（向右）
##   +up    → 屏幕 y 增大（**向下**：这个工程的 y 轴朝下）
##   +forward → 从镜头指向目标（朝画面里）
##
## 为什么要有这个入口：预览窗的「沿屏幕平面拖动」「中键平移机位」
## 都要把屏幕位移换成世界位移。**这两处绝不能自己再算一遍**右/上/前 ——
## 一旦与 `view_matrix` 的取法不同（`right = forward × up`、`cam_up = right × forward`），
## 拖动的方向会和画面对不上，而且只在倾斜机位下才看得出来。
## 改 `view_matrix` 时必须同时改这里，`test_fx_gizmo_geometry` 有对拍。
static func view_basis(camera: Dictionary) -> Dictionary:
	var pos: Array = camera.get("position", [0.0, 0.0, 1.0])
	var tgt: Array = camera.get("target", [0.0, 0.0, 0.0])
	var eye := Vector3(float(pos[0]), float(pos[1]), float(pos[2]))
	var at := Vector3(float(tgt[0]), float(tgt[1]), float(tgt[2]))
	var forward := at - eye
	if forward.length_squared() < 0.000001:
		forward = Vector3(0, 0, -1)
	forward = forward.normalized()
	var up := Vector3(0, 1, 0)
	if absf(forward.dot(up)) > 0.9995:
		up = Vector3(0, 0, 1)
	var right := forward.cross(up)
	if right.length_squared() < 0.000001:
		right = Vector3(1, 0, 0)
	right = right.normalized()
	return {
		"right": right,
		"up": right.cross(forward).normalized(),
		"forward": forward,
	}


## 位姿的欧拉角（度）→ Godot `Basis`。
##
## **顺序只有一种：ZYX**（= `Rz·Ry·Rx`，与 `rotation_matrix()` 逐字一致）。
## 这是本条管线最容易踩的坑：换一种欧拉顺序不报错，只是「转出来的方向和
## 你在面板里填的数字不一样」。`tests/_probe_euler.gd` 的结论是 ZYX 能往返，
## 其余五种都不能 —— 而 `test_fx_gizmo_geometry` 把往返钉进了回归。
##
## 列排法也要注意：`rotation_matrix()` 是**行主序**（`M·v`），
## 而 Godot 的 `Basis` 用列，所以构造时把行转成列（`Vector3(m0, m3, m6)` …）。
static func rotation_basis(rotation: Vector3) -> Basis:
	var m := rotation_matrix(rotation.z, rotation.x, rotation.y)
	return Basis(
		Vector3(m[0], m[3], m[6]),
		Vector3(m[1], m[4], m[7]),
		Vector3(m[2], m[5], m[8]))


## `rotation_basis()` 的逆：任意 `Basis` → 本管线的欧拉角（度）。
##
## **自己解解析式，不用 `Basis.get_euler()`**：那要看引擎的欧拉约定（4.7 里
## `EULER_ORDER_ZYX` 恰好对得上，但这是「碰巧对上」，换个引擎版本或换个枚举就错），
## 而这条换算的错误表现是「转出来的角度看着像，但哪一根轴都不对」——
## 本文件下面把 `R = Rz·Ry·Rx` 的九个元素逐项写出来解，与 `rotation_matrix()`
## 是同一份公式的两向，随机往返由 `test_fx_gizmo_geometry` 钉住。
##
## 万向锁（俯仰 ±90°）时 `rz` 与 `rx` 只差一个常数：取 `rz = 0`，把差额吸收进 `rx`，
## 面板上表现为「俯仰到 90° 时自转变为 0」——这是欧拉表示的固有缺陷，不能靠代码消除。
static func rotation_euler(basis_in: Basis) -> Vector3:
	# Basis 的 x/y/z 轴 = 我们矩阵的三列（rotation_basis 就是这么装的）。
	var m00 := basis_in.x.x
	var m01 := basis_in.y.x
	var m02 := basis_in.z.x
	var m10 := basis_in.x.y
	var m11 := basis_in.y.y
	var m12 := basis_in.z.y
	var m20 := basis_in.x.z
	var m21 := basis_in.y.z
	var m22 := basis_in.z.z
	var sy := clampf(-m20, -1.0, 1.0)
	var ry := asin(sy)
	var cy := sqrt(maxf(0.0, 1.0 - sy * sy))
	var rx := 0.0
	var rz := 0.0
	if cy > 1e-5:
		rx = atan2(m21, m22)
		rz = atan2(m10, m00)
	else:
		# 万向锁：m01 = sy·sx、m02 = sy·cx（rz 取 0 后），乘 sy 把符号折回来。
		var s := signf(sy) if absf(sy) > 0.5 else 1.0
		rx = atan2(m01 * s, m02 * s)
		rz = 0.0
	return Vector3(rad_to_deg(rx), rad_to_deg(ry), rad_to_deg(rz))


## 绕**世界轴**把一份位姿转 `deg` 度，返回新的欧拉角（度）。
##
## 用法只有一处：预览窗的托盘式旋转（绕视线滚转 / 绕屏幕水平垂直轴翻转）。
## 为什么必须走矩阵：绕任意世界轴转一次，落到欧拉三轴上会同时改动三个分量，
## 直接改某一个轴等于「转错了」；先合成 `Q · B` 再解回欧拉才是同一个旋转。
##
## 旋转中心是**图层的锚点**（`project_layer` 里 `mp` 已经把锚点减成原点），
## 所以这里不需要补偿位置：锚点在空间里不动，屏幕上也就不会漂。
static func rotation_about(rotation: Vector3, axis: Vector3, deg: float) -> Vector3:
	if axis.length_squared() < 1e-9 or absf(deg) < 1e-6:
		return rotation
	var turned := Basis(Quaternion(axis.normalized(), deg_to_rad(deg))) \
		* rotation_basis(rotation)
	return rotation_euler(turned)


## 8 元单应 → 6 元仿射（仅当第三行是 (0,0,1) 的量级时可表示）。
##
## **元素顺序是这条管线唯一容易搞错的地方**：单应按行主序是
## `[h0 h1 h2 / h3 h4 h5 / h6 h7 h8]`，而 `warp_affine` 与
## `FxLayerXform.inverse_matrix()` 收的是 `[a, b, c, d, tx, ty]`，语义是
##
##     su = a*u + b*v + tx        (a=h0, b=h1, tx=h2)
##     sv = c*u + d*v + ty        (c=h3, d=h4, ty=h5)
##
## 也就是**先抽掉平移再排**：`[h0, h1, h3, h4, h2, h5]`。直接交出 h0..h5 会让
## 平移被当成 c、c 被当成 tx —— 表现是「图层要么整片空白、要么歪到画外」，
## 而且只在「走了 3D 分支但结果退化成仿射」时出现（锚点 z、接了机位的 2D 层）。
static func _affine_of(h8: PackedFloat32Array) -> PackedFloat32Array:
	if h8.size() < 8:
		return PackedFloat32Array()
	if absf(h8[6]) > 1e-6 or absf(h8[7]) > 1e-6:
		return PackedFloat32Array()
	return PackedFloat32Array([h8[0], h8[1], h8[3], h8[4], h8[2], h8[5]])


## 图层旋转矩阵（行主序）：先绕 X 俯仰、再绕 Y 偏航、最后绕 Z 自转。
## 顺序写死在这里：2D 的 `rotation` 就是绕 Z 那一项，所以 2D 与 3D 共用同一条公式。
static func rotation_matrix(rz_deg: float, rx_deg: float, ry_deg: float) -> PackedFloat32Array:
	var rz := deg_to_rad(rz_deg)
	var rx := deg_to_rad(rx_deg)
	var ry := deg_to_rad(ry_deg)
	var cz := cos(rz)
	var sz := sin(rz)
	var cx := cos(rx)
	var sx := sin(rx)
	var cy := cos(ry)
	var sy := sin(ry)
	# Rz · Ry · Rx
	var rzy := PackedFloat32Array([
		cz * cy, cz * sy * sx - sz * cx, cz * sy * cx + sz * sx,
		sz * cy, sz * sy * sx + cz * cx, sz * sy * cx - cz * sx,
		-sy, cy * sx, cy * cx,
	])
	return rzy


## 相机矩阵（世界 → 相机），行主序 9 元。
## 正交时第三行取 (0,0,1)：z 不参与屏幕位置（只影响遮挡顺序），这是 AE 正交相机的行为。
static func view_matrix(position: Array, target: Array, ortho: bool = false) -> PackedFloat32Array:
	var eye := Vector3(float(position[0]), float(position[1]), float(position[2]))
	var at := Vector3(float(target[0]), float(target[1]), float(target[2]))
	var forward := at - eye
	if forward.length_squared() < 0.000001:
		forward = Vector3(0, 0, -1)
	forward = forward.normalized()
	var up := Vector3(0, 1, 0)
	if absf(forward.dot(up)) > 0.9995:
		up = Vector3(0, 0, 1)
	var right := forward.cross(up)
	if right.length_squared() < 0.000001:
		right = Vector3(1, 0, 0)
	right = right.normalized()
	var cam_up := right.cross(forward).normalized()
	if ortho:
		return PackedFloat32Array([
			right.x, right.y, right.z,
			cam_up.x, cam_up.y, cam_up.z,
			0.0, 0.0, 1.0,
		])
	return PackedFloat32Array([
		right.x, right.y, right.z,
		cam_up.x, cam_up.y, cam_up.z,
		-forward.x, -forward.y, -forward.z,
	])


## 内参：透视第三行取 -1（齐次除法 = 前方深度），正交取 1（无除法）。
static func _intrinsics(camera: Dictionary, canvas: Vector2i, ortho: bool) -> PackedFloat32Array:
	var half_w := float(canvas.x) * 0.5
	var half_h := float(canvas.y) * 0.5
	var zoom := float(camera.get("zoom", 1.0))
	if ortho:
		var f := focal_of(float(camera.get("fov", DEFAULT_FOV)), canvas) * zoom
		var dist := maxf(1.0, absf(float((camera.get("position", [0, 0, 1]) as Array)[2])))
		# 与透视在「画布平面」处对齐：换成正交不该让画面突然缩放。
		var s := f / dist
		return PackedFloat32Array([s, 0.0, half_w, 0.0, s, half_h, 0.0, 0.0, 1.0])
	# 透视：第三行取 -1，于是齐次除法 = 前方深度。
	# 前两行的第三列必须是 **-半宽/-半高**：屏幕坐标里的「画布中心」是加在除法之后的常数，
	# 写成 +半宽会让整个画面左右上下各翻一次（错误表现是「2D 正常、一开 3D 就镜像」）。
	var f2 := focal_of(float(camera.get("fov", DEFAULT_FOV)), canvas) * zoom
	return PackedFloat32Array([f2, 0.0, -half_w, 0.0, f2, -half_h, 0.0, 0.0, -1.0])


## 相机是否就是「默认机位」（用于 identity 快速路径）。
static func is_default(camera: Dictionary, canvas: Vector2i) -> bool:
	var base := default_camera(canvas)
	var pos: Array = camera.get("position", [])
	var tgt: Array = camera.get("target", [])
	var bp: Array = base["position"]
	return absf(float(pos[0]) - float(bp[0])) < 0.001 \
		and absf(float(pos[1]) - float(bp[1])) < 0.001 \
		and absf(float(pos[2]) - float(bp[2])) < 0.5 \
		and absf(float(tgt[0])) < 0.001 and absf(float(tgt[1])) < 0.001 \
		and absf(float(tgt[2])) < 0.001 \
		and absf(float(camera.get("fov", DEFAULT_FOV)) - DEFAULT_FOV) < 0.001 \
		and absf(float(camera.get("zoom", 1.0)) - 1.0) < 0.001 \
		and not bool(camera.get("ortho", false))


# ================= 3×3 工具（行主序 PackedFloat32Array） =================

static func _mat3_mul(a: PackedFloat32Array, b: PackedFloat32Array) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(9)
	for row in range(3):
		for col in range(3):
			out[row * 3 + col] = a[row * 3] * b[col] + a[row * 3 + 1] * b[3 + col] \
				+ a[row * 3 + 2] * b[6 + col]
	return out


static func _mat3_apply(m: PackedFloat32Array, v: Vector3) -> Vector3:
	return Vector3(
		m[0] * v.x + m[1] * v.y + m[2] * v.z,
		m[3] * v.x + m[4] * v.y + m[5] * v.z,
		m[6] * v.x + m[7] * v.y + m[8] * v.z)


static func _mat3_det(m: PackedFloat32Array) -> float:
	return m[0] * (m[4] * m[8] - m[5] * m[7]) \
		- m[1] * (m[3] * m[8] - m[5] * m[6]) \
		+ m[2] * (m[3] * m[7] - m[4] * m[6])


static func _mat3_inv(m: PackedFloat32Array) -> PackedFloat32Array:
	var det := _mat3_det(m)
	var inv := PackedFloat32Array()
	inv.resize(9)
	inv[0] = (m[4] * m[8] - m[5] * m[7]) / det
	inv[1] = (m[2] * m[7] - m[1] * m[8]) / det
	inv[2] = (m[1] * m[5] - m[2] * m[4]) / det
	inv[3] = (m[5] * m[6] - m[3] * m[8]) / det
	inv[4] = (m[0] * m[8] - m[2] * m[6]) / det
	inv[5] = (m[2] * m[3] - m[0] * m[5]) / det
	inv[6] = (m[3] * m[7] - m[4] * m[6]) / det
	inv[7] = (m[1] * m[6] - m[0] * m[7]) / det
	inv[8] = (m[0] * m[4] - m[1] * m[3]) / det
	return inv


## 一句话描述（节点副标题 / 日志）。
static func summary(camera: Dictionary, canvas: Vector2i) -> String:
	if is_default(camera, canvas):
		return ""
	var pos: Array = camera["position"]
	var parts: PackedStringArray = PackedStringArray()
	parts.append("位置 (%s, %s, %s)" % [str(snappedf(float(pos[0]), 0.1)),
		str(snappedf(float(pos[1]), 0.1)), str(snappedf(float(pos[2]), 0.1))])
	parts.append("视角 %s°" % str(snappedf(float(camera["fov"]), 0.1)))
	if bool(camera["ortho"]):
		parts.append("正交")
	if absf(float(camera["zoom"]) - 1.0) > 0.001:
		parts.append("缩放 %s×" % str(snappedf(float(camera["zoom"]), 0.01)))
	return " · ".join(parts)
