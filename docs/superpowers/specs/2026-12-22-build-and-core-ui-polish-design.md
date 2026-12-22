# 2026-12-22 打包收敛与核心两页精修设计（1.35.0）

## 意图与为什么

- 发布等待时间长：CI 同时编 `android-arm` 与 `android-arm64`，Dart AOT 与 Gradle assemble 各跑两遍，且没有 Gradle / pub 缓存，每次从零解析依赖。以后不再适配老设备，只出 `arm64-v8a`。
- 1.34.0 的视觉精修集中在设置、备份页与标签弹窗，最高频的**首页列表**与**详情页**几乎没动（首页只改了 FAB 圆角和提示卡盾牌徽章，紧凑档只换一处圆角，5522 行详情页一行未改）。这轮把已铺好的 token 用到这两页。
- 列表摘要与详情正文是同一篇笔记的两种呈现，Markdown 效果要尽可能一致；详情右上角「⋯」快捷菜单的交互与观感也要一并打磨。

## 目标 / 非目标 / 反目标

- 目标：只产出 arm64-v8a 单包并明显缩短构建；首页列表与详情页做 B 档细节精修（曲线、描边、层级 + 信息层级微调）；补平两处 md 渲染差异；详情快捷菜单纯视觉精修。
- 非目标：不做数据结构、笔记行为、菜单项集合与分发逻辑的改动；不改签名、权限、备份格式；不重做卡片形态。
- 反目标：为了「更精致」改变列表两档已有的视觉语义（舒适档卡片浮在 pageAlt 上、紧凑档单行正文坐在 page 纯底上）；引入新的圆角/色值字面量；动 `new_editor_page.dart` 的键盘避让、单态编辑、撤销快照等不变量。

## 约束

- 所有色值/字号/间距/圆角走 `app_theme.dart` 的 token；曲线统一 `AppShape.continuous/outlined`。
- 底部弹层只走 `showXiaojiSheet`；禁止自建 AnimationController；控制器归 StatefulWidget 自己 dispose。
- 每次 Edit 后立即 `flutter analyze`；`flutter test` 需 unset 代理；交互验证装 debug 包。
- `docs/assets/app.js` 早已只挑 `arm64-v8a.apk`，只出单包不破坏自动更新/Obtainium。

## 方案（Approaches）

UI 部分曾列三条路径：

- A 曲线/描边一致性收口：不动布局与尺寸，风险最低。
- **B（选定）**：A + 信息层级微调（卡片时间/标签字重对比、卡间距节奏、详情顶栏时间与正文间距），需要更多截图校准。
- C 重做卡片形态（去阴影改描边卡、首行强调/侧色条）：偏离已定稿语言，放弃。

打包部分无分歧：单 ABI + 缓存。

## 决定的做法

### 打包

- `release.yml`：构建命令改 `flutter build apk --release --target-platform android-arm64 --obfuscate --split-debug-info=build/symbols --no-pub`（去掉 `--split-per-abi`，产物 `app-release.apk`）；`setup-java` 加 `cache: gradle`；重命名与 sha256 只处理一个包；Release 说明去掉「老设备选 armeabi-v7a」。
- `android/gradle.properties` 加 `org.gradle.parallel=true`、`org.gradle.caching=true`（不启用 configuration-cache：Flutter Gradle plugin 兼容性未验证）。
- 同步 `build.gradle.kts` 注释、README 下载表/构建命令/发布流程、`docs/index.html` 安装说明。

### UI

- 首页：提示卡与笔记卡统一连续圆角 + 0.5dp hairline 描边；卡片阴影保留（浅色米底白卡、深色黑底亮卡）；紧凑档分隔线左缩进与文字对齐；时间/标签/「+N」字重与间距微调。
- 详情：顶栏下沿整屏硬分隔线改与正文同列宽的发丝线；「⋯」命中区 ≥40dp 且按压统一 `AppPressable`；标签页脚 chip 与标签弹窗同款 squircle + 细描边；工具条描边 token 化。
- 快捷菜单：`action_sheet.dart` 纯视觉精修（描边、图标底、危险态、取消按钮、统计标题），`note_actions.dart` 的动作集合与 `_runNoteMenuAction` 分发一行不改。
- md 一致性：把两边共用的 `CodeBlockCardStyle`、`QuoteBlock`、`NoteTablePreview`、附件卡、语言徽章统一到同一套 squircle + hairline token；核对 `markdownSpans(headingBoost: 1)` 与详情 stylesheet 的 H1–H6 字号/字重/颜色，补齐差异。

## 留给实现

逐项以 widget test 锁住 token 与结构；按项目验证流程走完 analyze → 全量测试 → debug 包明暗逐页截图 → release 单包 → 文档同步 → 提交打 tag → CI/Release 确认。
