import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../app/copyright.dart';
import '../editor/markdown_syntax_sheet.dart';
import '../theme/app_theme.dart';
import '../ui/app_icon_button.dart';
import '../ui/app_list.dart';
import '../ui/content_frame.dart';
import '../ui/show_sheet.dart';
import '../ui/snack.dart';
import '../util/app_info.dart';
import '../util/external_link.dart';

/// 关于页。
///
/// 设置页只留一个「关于」入口：版本、许可、联系方式都属于低频信息，
/// 平铺在设置页里会把「外观 / 安全 / 数据」三组的节奏打断。
/// 这里单独一页，顶部是应用身份，下面依次是使用帮助（语法速查）、
/// 数据与隐私说明、可操作的元信息。
///
/// 「数据与隐私」原本是设置页数据组里的一行纯说明弹层（点开只有 4 条
/// 文字 + 知道了，零操作）—— 说明不该占一级入口，内容并到这里。
/// 「Markdown 语法」原在详情页「更多」菜单里，属于全局帮助而非笔记操作，
/// 一并收到这一页。
class AboutPage extends StatefulWidget {
  const AboutPage({super.key});

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  static const String _repoUrl = 'https://github.com/oliverbuddy/private_notes';
  static const String _contactEmail = 'qiwei0727@gmail.com';

  /// 从已安装的 APK 读取版本；拿不到时页面其余内容照常显示。
  AppInfo? _appInfo;

  @override
  void initState() {
    super.initState();
    _loadAppInfo();
  }

  Future<void> _loadAppInfo() async {
    final AppInfo? info = await loadAppInfo();
    if (mounted) {
      setState(() => _appInfo = info);
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppColors colors = AppColors.of(context);

    return Scaffold(
      backgroundColor: colors.pageAlt,
      body: SafeArea(
        child: Column(
          children: <Widget>[
            _buildHeader(context, colors),
            Expanded(
              // 平板/宽屏上限宽居中，与设置页保持同一套版心。
              child: ContentFrame(
                child: ListView(
                  physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  padding: const EdgeInsets.fromLTRB(
                    AppSpace.page,
                    8,
                    AppSpace.page,
                    32,
                  ),
                  children: <Widget>[
                    const SizedBox(height: 24),
                    _buildIdentity(colors),
                    const SizedBox(height: 28),
                    AppListSection(
                      header: '使用帮助',
                      children: <Widget>[
                        AppListRow(
                          label: 'Markdown 语法速查',
                          value: '高亮 / 表格 / 代码块',
                          chevron: true,
                          onTap: () => showMarkdownSyntaxSheet(context),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    _buildPrivacySection(colors),
                    const SizedBox(height: 24),
                    AppListSection(
                      children: <Widget>[
                        AppListRow(
                          label: '开源许可',
                          value: 'PolyForm 非商业',
                          chevron: true,
                          onTap: _showLicenseSheet,
                        ),
                        AppListRow(
                          label: '联系作者',
                          value: _contactEmail,
                          chevron: true,
                          onTap: _copyContactEmail,
                        ),
                        AppListRow(
                          label: '项目主页',
                          value: 'GitHub',
                          chevron: true,
                          onTap: () => openExternalLink(_repoUrl),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    Center(
                      child: Text(
                        '${_appInfo?.packageName ?? 'com.xiaoji.xiaoji'}'
                        ' · 数据仅保存在本机',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: AppFontSize.caption,
                            color: colors.tertiary),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 数据与隐私说明（原设置页「数据与隐私」弹层的内容）。
  ///
  /// 只是说明、没有操作，所以直接铺在关于页里读，不再套一层「点开—知道了」。
  Widget _buildPrivacySection(AppColors colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(left: AppSpace.lg, bottom: 6),
          child: Text(
            '数据与隐私',
            style: AppText.caption.copyWith(color: colors.secondary),
          ),
        ),
        DecoratedBox(
          decoration: ShapeDecoration(
            color: colors.page,
            shape: AppShape.continuous(AppRadius.card),
            shadows: AppShadow.card,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpace.lg,
              vertical: 4,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                _privacyItem(
                  colors,
                  Icons.folder_outlined,
                  '存放位置',
                  '应用私有目录，系统「文件」管理器看不到，也不随系统云备份上传。',
                ),
                _privacyItem(
                  colors,
                  Icons.warning_amber_outlined,
                  '卸载风险',
                  '卸载 App 会一并删除，换机前请先在「备份与恢复」里导出 zip。',
                ),
                _privacyItem(
                  colors,
                  Icons.schedule_outlined,
                  '自动备份',
                  '本机每天 1 份（保留最近 2 份）；开启文件夹后每 24 小时 1 份'
                      '（保留最近 3 份）。',
                ),
                _privacyItem(
                  colors,
                  Icons.lock_outline_rounded,
                  '锁定笔记',
                  '正文密文只在本机可解密，标题与标签为明文以便查找；'
                      '导出 zip 默认不含锁定笔记与「回收站」。',
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _privacyItem(
    AppColors colors,
    IconData icon,
    String title,
    String text,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: colors.surface2,
              borderRadius: BorderRadius.circular(AppRadius.block),
            ),
            child: Icon(icon, size: AppIcon.inline, color: colors.secondary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: TextStyle(
                    fontSize: AppFontSize.summary,
                    height: 1.3,
                    fontWeight: AppWeight.medium,
                    color: colors.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  text,
                  style: TextStyle(
                    fontSize: AppFontSize.labelLg,
                    height: 1.6,
                    color: colors.secondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 应用身份区：图标、名称、一句话定位、版本号。
  ///
  /// 版本号做成小胶囊而不是普通行，是为了让「我现在用的是哪个版本」
  /// 这一眼能被看到（反馈问题时用户第一句话往往就是这个）。
  Widget _buildIdentity(AppColors colors) {
    return Column(
      children: <Widget>[
        ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: Image.asset(
            'assets/app_icon.png',
            width: 76,
            height: 76,
            filterQuality: FilterQuality.high,
          ),
        ),
        const SizedBox(height: 16),
        Text(
          '小记',
          style: TextStyle(
            fontSize: AppFontSize.title,
            height: 1.3,
            fontWeight: AppWeight.medium,
            letterSpacing: 0.3,
            color: colors.text,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '你的笔记，只属于你。',
          style: TextStyle(
            fontSize: AppFontSize.label,
            height: 1.4,
            color: colors.tertiary,
          ),
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            // surface2 在浅色下几乎与页面同色，补一圈描边（与搜索框、
            // 筛选 chip 同一套「浅底 + 细边」语言），深色下同样成立。
            color: colors.surface2,
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(color: colors.chipBorder, width: 0.5),
          ),
          child: Text(
            _appInfo == null ? '版本 —' : '版本 ${_appInfo!.displayVersion}',
            style: TextStyle(
                fontSize: AppFontSize.caption, color: colors.secondary),
          ),
        ),
        const SizedBox(height: 6),
        // 构建标识：极小、低对比，不干扰阅读，但能用来核对「这份安装包
        // 是不是本项目的构建产物」（权属标记见 lib/app/copyright.dart）。
        Text(
          '构建 $xiaojiBuildTag',
          style: TextStyle(
            fontSize: 10,
            height: 1.2,
            letterSpacing: 0.2,
            color: colors.tertiary.withValues(alpha: 0.7),
          ),
        ),
      ],
    );
  }

  Widget _buildHeader(BuildContext context, AppColors colors) {
    // 与内容同一版心：宽屏下返回键/标题不再贴着窗口左缘。
    return ContentFrame(
      child: SizedBox(
        height: AppSize.navBar,
        child: Row(
          children: <Widget>[
            const AppBackButton(),
            // 标题与箭头同属「返回」热区：点标题也能返回（主流桌面应用惯例）。
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.of(context).maybePop(),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                child: Text(
                  '关于',
                  style: AppText.sheetTitle.copyWith(color: colors.text),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _copyContactEmail() async {
    await Clipboard.setData(const ClipboardData(text: _contactEmail));
    if (mounted) {
      showSnack(context, message: '邮箱已复制');
    }
  }

  Future<void> _showLicenseSheet() {
    return showXiaojiSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) {
        final AppColors colors = AppColors.of(sheetContext);
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '开源许可',
                  style: AppText.sheetTitle.copyWith(color: colors.text),
                ),
                const SizedBox(height: 10),
                Text(
                  'PolyForm Noncommercial 1.0.0\n\n'
                  '个人与非商业用途可以自由使用、修改和分发；'
                  '商业用途需要获得作者的书面授权。',
                  style: TextStyle(
                    fontSize: AppFontSize.label,
                    height: 1.7,
                    color: colors.secondary,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '授权咨询：$_contactEmail',
                  style: TextStyle(
                      fontSize: AppFontSize.meta, color: colors.tertiary),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
