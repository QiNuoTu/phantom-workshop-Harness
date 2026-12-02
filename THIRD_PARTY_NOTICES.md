# 第三方素材与许可

本仓库的**代码**以 [MIT](LICENSE) 发布。下面这些目录里的美术与字体资源来自第三方，
各自遵循原许可 —— MIT **不覆盖**它们。

这些资源按各插件的外部资源约定分发；`.gdignore` 目录不会作为普通导入资源进入 PCK。
素材解析通常按内置 → 程序目录 → 用户目录搜索；它与插件发现优先级是两套规则：
开发态从项目插件目录读取，导出版插件按用户 → 程序目录 → 随包选择同 id 的实现。
删除资源可能触发外观回退或缺失素材提示，不能据此承诺所有功能与画面保持完整。
具体分发以当前包的资源与随附许可为准，不用代码 MIT 覆盖第三方素材许可。

| 路径 | 来源 | 许可 | 说明 |
| --- | --- | --- | --- |
| `plugins/core.asset/assets/handcrafted/**` | [patch-gg/pixelfx](https://github.com/patch-gg/pixelfx) | **MIT** | 244 套手绘像素特效素材；上游 README 明确「code and effects, MIT, commercial included」 |
| `plugins/core.text/assets/fonts/HarmonyOS Sans/**` | HarmonyOS Sans | **HarmonyOS Sans Font License** | 目录内自带 `LICENSE.txt`，分发时请原样保留 |
| `plugins/skin.maid-atelier/assets/**` | 见该目录 `NOTICE.md` | **CC BY-NC-SA 4.0** | 三层衍生：上善（鲸鱼娘）→ ZipZipPipe（女仆鲸鱼娘）→ Small-tailqwq（本皮肤）。**禁止商业使用**；商业发行前请删除整个目录 |

| `data/ca-bundle.crt` | [Mozilla CA 证书库](https://www.mozilla.org/en-US/about/governance/policies/security-group/certs/)（经 curl 项目分发） | **MPL 2.0** | 150 张根证书，PEM。通过项目设置 `network/tls/certificate_bundle_override` 供引擎使用，取代读取系统证书库 |

| `assets/icon-*.svg` | [tabler/tabler-icons](https://github.com/tabler/tabler-icons) | **MIT** | 选用 outline SVG；保留 Copyright (c) 2020-2026 Pawel Kuna 及 MIT 条款。上游本地许可证：`E:/dsh/特效大师/tabler-icons-main/LICENSE`。 |

## 商业发行注意

- `skin.maid-atelier` 的美术是 **CC BY-NC-SA 4.0**：可以自由分享、修改，
  但**不得用于商业目的**，且衍生作品必须同样以 CC BY-NC-SA 4.0 发布。
  需要商业发行时：删除 `plugins/skin.maid-atelier/assets/`（皮肤会自动回落为纯色/几何装饰，不会崩）。
- HarmonyOS Sans 允许免费商用，但要求随附许可文本；`LICENSE.txt` 已随目录提供，请勿删除。
- pixelfx 为 MIT，保留其署名即可。

## 素材替换

想换成自己的素材：把文件放进对应插件的 `assets/` 下，或用
`FxResourceRoot` 注册新的资源根；插件中心里停用不用的素材插件即可。
