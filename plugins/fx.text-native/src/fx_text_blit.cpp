#include "fx_text_blit.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;

void FxTextBlit::_bind_methods() {
	ClassDB::bind_method(D_METHOD("build", "size", "atlases", "atlas_flags", "glyphs",
		"alpha", "outline", "outline_color", "fill_color"),
		&FxTextBlit::build);
}

// 字形覆盖率的读取：三种图集格式各一条分支，**在像素循环之外选好**。
// 循环里比较格式字符串是这里最容易犯的错 —— 每像素一次 String 构造，
// 320×180 就能把一个 0.5 ms 的操作拖到 8 ms（文档 §5.2 那条规则的由来）。
static inline uint8_t coverage_at(const uint8_t *data, int format, size_t index) {
	switch (format) {
		case 0: // RGBA8
			return data[index * 4 + 3];
		case 1: // LA8
			return data[index * 2 + 1];
		case 2: // L8
			return data[index];
		default:
			return 0;
	}
}

static inline int format_code(const Ref<Image> &atlas, int use_alpha) {
	if (atlas.is_null()) {
		return -1;
	}
	switch (atlas->get_format()) {
		case Image::FORMAT_RGBA8:
			return 0;
		case Image::FORMAT_LA8:
			return 1;
		case Image::FORMAT_L8:
			return 2;
		default:
			break;
	}
	return use_alpha ? 0 : 2;
}

// 文字合成：覆盖缓冲 → 轮廓膨胀 → 一次上色。
//
// 为什么不是「按描边偏移逐次叠图」：那是现有 GDScript 实现的做法，
// 一次描边半径 2 的文字要叠 21 遍，每遍每像素一次 Color 分配 + 一次 String match，
// 320×180 实测 100 ms 以上。覆盖缓冲把「同一个像素被叠了几次」变成一次 max，
// 无论描边半径多大都只走一遍。
Ref<Image> FxTextBlit::build(Vector2i p_size, Array p_atlases, PackedInt32Array p_atlas_flags,
		PackedInt32Array p_glyphs, double p_alpha, int32_t p_outline,
		Color p_outline_color, Color p_fill_color) {
	int w = p_size.x;
	int h = p_size.y;
	if (w <= 0 || h <= 0) {
		Ref<Image> empty;
		return empty;
	}
	const int stride = 8;
	int count = p_glyphs.size() / stride;
	std::vector<uint8_t> fill(static_cast<size_t>(w) * size_t(h), 0);
	std::vector<uint8_t> outline_map;

	// 图集数据每份只取一次：get_data() 是一次拷贝，放在字形循环里会按字形数重复。
	int atlas_count = p_atlases.size();
	std::vector<PackedByteArray> blobs;
	std::vector<int> formats;
	blobs.resize(static_cast<size_t>(atlas_count));
	formats.resize(static_cast<size_t>(atlas_count));
	for (int i = 0; i < atlas_count; i++) {
		Ref<Image> atlas = Ref<Image>(p_atlases[i]);
		int use_alpha = i < p_atlas_flags.size() ? p_atlas_flags[i] : 1;
		formats[static_cast<size_t>(i)] = format_code(atlas, use_alpha);
		if (atlas.is_valid()) {
			blobs[static_cast<size_t>(i)] = atlas->get_data();
		}
	}

	for (int g = 0; g < count; g++) {
		const int32_t *rec = p_glyphs.ptr() + g * stride;
		int atlas_index = rec[0];
		if (atlas_index < 0 || atlas_index >= atlas_count) {
			continue;
		}
		int format = formats[static_cast<size_t>(atlas_index)];
		if (format < 0) {
			continue;
		}
		const PackedByteArray &blob = blobs[static_cast<size_t>(atlas_index)];
		const uint8_t *src = blob.ptr();
		int ax = rec[1];
		int ay = rec[2];
		int aw = rec[3];
		int ah = rec[4];
		int dx = rec[5];
		int dy = rec[6];
		Ref<Image> atlas = Ref<Image>(p_atlases[atlas_index]);
		int atlas_w = atlas.is_valid() ? atlas->get_width() : 0;
		for (int y = 0; y < ah; y++) {
			int py = dy + y;
			if (py < 0 || py >= h) {
				continue;
			}
			for (int x = 0; x < aw; x++) {
				int px = dx + x;
				if (px < 0 || px >= w) {
					continue;
				}
				size_t src_index = static_cast<size_t>(ay + y) * size_t(atlas_w) + size_t(ax + x);
				uint8_t cover = coverage_at(src, format, src_index);
				if (cover == 0) {
					continue;
				}
				size_t index = static_cast<size_t>(py) * size_t(w) + size_t(px);
				if (cover > fill[index]) {
					fill[index] = cover;
				}
			}
		}
	}

	int radius = std::max(0, int(p_outline));
	if (radius > 0) {
		outline_map.resize(static_cast<size_t>(w) * size_t(h), 0);
		int r2 = radius * radius;
		// 只从「有覆盖的像素」向外铺：空白处逐个做半径扫描是纯浪费。
		for (int y = 0; y < h; y++) {
			for (int x = 0; x < w; x++) {
				size_t index = static_cast<size_t>(y) * size_t(w) + size_t(x);
				uint8_t cover = fill[index];
				if (cover == 0) {
					continue;
				}
				for (int oy = -radius; oy <= radius; oy++) {
					int typ = y + oy;
					if (typ < 0 || typ >= h) {
						continue;
					}
					for (int ox = -radius; ox <= radius; ox++) {
						if (ox * ox + oy * oy > r2) {
							continue;
						}
						int txp = x + ox;
						if (txp < 0 || txp >= w) {
							continue;
						}
						size_t target = static_cast<size_t>(typ) * size_t(w) + size_t(txp);
						if (cover > outline_map[target]) {
							outline_map[target] = cover;
						}
					}
				}
			}
		}
	}

	PackedByteArray out;
	out.resize(static_cast<int64_t>(w) * int64_t(h) * 4);
	uint8_t *dst = out.ptrw();
	double alpha = std::clamp(p_alpha, 0.0, 1.0);
	double fr = p_fill_color.r;
	double fg = p_fill_color.g;
	double fb = p_fill_color.b;
	double orr = p_outline_color.r;
	double og = p_outline_color.g;
	double ob = p_outline_color.b;
	for (size_t i = 0; i < static_cast<size_t>(w) * size_t(h); i++) {
		double a_in = double(fill[i]) / 255.0 * alpha;
		double a_out = radius > 0 ? double(outline_map[i]) / 255.0 * alpha : a_in;
		if (a_out <= 0.0001 && a_in <= 0.0001) {
			continue;
		}
		// 描边先叠在透明底上，再把字身叠上去 —— 与 GDScript 回落的顺序一致。
		double a_total = a_in + a_out * (1.0 - a_in);
		if (a_total <= 0.0001) {
			continue;
		}
		double mix_out = a_out * (1.0 - a_in);
		double r = (fr * a_in + orr * mix_out) / a_total;
		double g = (fg * a_in + og * mix_out) / a_total;
		double b = (fb * a_in + ob * mix_out) / a_total;
		dst[i * 4] = static_cast<uint8_t>(std::clamp(std::round(r * 255.0), 0.0, 255.0));
		dst[i * 4 + 1] = static_cast<uint8_t>(std::clamp(std::round(g * 255.0), 0.0, 255.0));
		dst[i * 4 + 2] = static_cast<uint8_t>(std::clamp(std::round(b * 255.0), 0.0, 255.0));
		dst[i * 4 + 3] = static_cast<uint8_t>(std::clamp(std::round(a_total * 255.0), 0.0, 255.0));
	}
	return Image::create_from_data(w, h, false, Image::FORMAT_RGBA8, out);
}
