# 2026-12-22 UI 精细美化（第一批：曲线与描边）

## 意图与为什么

项目已有完整设计系统（`app_theme.dart` 的颜色/字号/间距/圆角/阴影/动效 token，
`AppListSection`、`AppPressable`、`showXiaojiSheet`、`AppEmptyState` 等统一组件）。
不精细处不在「缺规范」，而在规范没收到的收尾：曲线语言混用、描边层级缺失、
个别弹层内容排布松散。本轮只做视觉，不改任何流程、状态、数据与交互逻辑。

## 目标 / 非目标 / 反目标

- 目标：曲线语言统一；描边与分层在浅色/深色都成立；详情标签弹窗内容明显更整齐。
- 非目标：换色板、换字阶、改圆角体系数值、增删任何入口或动作、重构编辑器渲染。
- 反目标：引入 Material 水波纹、改变热区尺寸导致误触、让截图前后出现「结构变了」的观感。

## 方案（已选 A + B）

- A 克制收口：曲线、描边、分隔线可见度、按压/选中态、间距节奏统一。
- B 有限质感升级：主操作卡、选项行、提示卡、空态补层次（0.5 描边、选中底、
  图标徽章、光学对齐），不动结构。
- C 换视觉语言（否决）：与已定稿规范冲突、回归风险高。

第一批按用户指定优先级：先曲线与描边，尤其详情标签弹窗内容。

## 具体改动

### 1. 曲线
- 新增 `AppRadius.fab`（56 尺寸 squircle）与 `AppRadius.grabber`、`AppRadius.snackAction`、
  `AppRadius.pin` 等，把散落的 `BorderRadius.circular(2.5/6/12/20/4)` 收进 token。
- 首页 FAB：`BoxShape.circle` → `ShapeDecoration + AppShape.continuous(AppRadius.fab)`，
  保留原阴影与 56 尺寸；按压反馈不变。
- 详情标签弹窗添加按钮：去掉 `IconButton`/`InkWell` 水波纹，改
  `AppPressable + ShapeDecoration(AppShape.continuous(AppRadius.field))`。
- 候选标签 chip：`BorderRadius.circular(4)` 的 28 高方块感 → 连续圆角 + 0.5 描边，
  按压统一走 `AppPressable`。
- 不动编辑器渲染热路径（`quote_block`、`mobile_table`、`new_editor_page` 的 RRect 绘制）。

### 2. 描边与分层
- 新增 `AppColors.hairline`（0.5 描边专用色，浅/深各一档），供卡片/选项行/说明区使用。
- `AppListSection` 卡片在深色下补 0.5 描边，解决「卡片与页底只靠纯色差、边界糊」。
- 备份页「数据说明」由散落裸文字收进带描边的说明卡，与分组卡片语言一致。
- 导出选项弹层两个单选项改成整行可点的选项行（选中底 + 0.5 描边）。
- 首页一次性提示卡的盾牌图标加淡色徽章底， tighten 字距与行距。

### 3. 详情标签弹窗内容（重点）
- 已选区补分组小标题「已选标签」，与「全部标签」形成对称节奏；右上「已选 N」保留。
- 两区之间用 0.5 分隔线/间距分开，chip 间距与行距按 4 的倍数收齐。
- 已选 chip：色底 + 0.5 描边 + ×（现有语义不变，点一下仍是取消）。
- 未选 chip：中性底 + 色点 + 0.5 描边（点一下仍是选中）。
- 输入框与添加按钮等高、同曲线；底部「取消 / 完成」沿用 `AppSheetButton`。

## 验证

`flutter analyze` 零问题 → 全量 `flutter test` → debug 包模拟器明暗逐页截图对比
（首页、详情菜单、标签弹窗、设置、备份页、导出选项、恢复确认）→ release 分包构建
→ 文档与版本 → 提交打 tag → 确认 CI 与 Release。
