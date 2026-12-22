import 'dart:async';
import 'dart:ui' show FlutterView, PlatformDispatcher;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'app/shortcuts.dart';
import 'data/note_repository.dart';
import 'data/note_store.dart';
import 'home/home_page.dart';
import 'models/note_settings.dart';
import 'platform/platform_features.dart';
import 'security/app_lock_gate.dart';
import 'theme/app_theme.dart';

/// 启动时的逻辑宽度。取不到视图时按「窄屏」处理，保持旧行为。
double _startupWidth() {
  final FlutterView? view =
      WidgetsBinding.instance.platformDispatcher.implicitView;
  if (view == null) {
    return 0;
  }
  return view.physicalSize.width / view.devicePixelRatio;
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // 平台通道与读库都不再挡在 runApp 前面：首帧立刻用启动底色上屏，
  // 避免大库冷启动时系统 splash 撤掉后露出默认白底。
  unawaited(_configureSystemChrome());
  runApp(const _StartupGate());
}

/// 系统栏配置：窄屏锁竖屏 + 透明状态栏/导航栏（edge-to-edge）。
///
/// 不阻塞首帧：平台通道在后台跑完即可；图标明暗由页面顶层的
/// AnnotatedRegion 跟随主题。
Future<void> _configureSystemChrome() async {
  // 状态栏透明（edge-to-edge）：部分机型在非 edge-to-edge 模式下会给
  // 状态栏垫一层半透明灰 scrim，观感很脏。全 app 页面顶层都有 SafeArea，
  // 内容不会被状态栏盖住。
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      // 导航栏透明：页面底色直接铺到手势条后面，不再有系统默认的黑色条。
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.dark,
    ),
  );
  try {
    // 窄屏手机锁竖屏：随手记在竖屏下键盘避让/列宽最稳，国内同类也一律竖屏。
    // 平板（宽度 ≥ 600）不锁：横屏才有空间。
    // Android 侧 manifest 已改成 fullUser，这里只在启动时再兜一层。
    if (_startupWidth() < AppBreakpoints.compact) {
      await SystemChrome.setPreferredOrientations(const <DeviceOrientation>[
        DeviceOrientation.portraitUp,
      ]);
    }
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  } catch (_) {
    // 测试环境没有原生实现：不影响启动。
  }
}

/// 启动闸门：先画一帧启动底色，再在后台完成读库、建索引与快捷方式消费。
class _StartupGate extends StatefulWidget {
  const _StartupGate();

  @override
  State<_StartupGate> createState() => _StartupGateState();
}

class _StartupGateState extends State<_StartupGate> {
  NoteRepository? _repository;
  NoteSettings? _settings;
  QuickAction? _initialAction;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_boot());
  }

  Future<void> _boot() async {
    try {
      final store = await NoteStore.create();
      // 先读设置（单文件、很小）：启动底色立刻切到用户选的主题/密度，
      // 不等全库 md 与索引加载完。
      final NoteSettings settings = await store.loadSettings();
      if (mounted) {
        setState(() => _settings = settings);
      }
      final repository = NoteRepository(store);
      await repository.load();

      // 长按桌面图标选「新建小记 / 新建待办」时，冷启动要直接进编辑页，
      // 不经过列表。
      listenShortcutEvents();
      final QuickAction? initialAction = await consumeInitialQuickAction();
      if (!mounted) {
        return;
      }
      setState(() {
        _repository = repository;
        _initialAction = initialAction;
      });

      // UI 起来之后再跑：清理超期回收站、当天首份自动备份。
      // 放在首帧之后，避免大备份和首屏抢 IO。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(repository.runMaintenance());
      });
    } catch (error) {
      // 文档目录不可用（极少见，通常是沙箱异常）时也不能白屏。
      if (mounted) {
        setState(() => _error = '$error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final String? error = _error;
    if (error != null) {
      return _StartupFailureApp(message: error);
    }
    final NoteRepository? repository = _repository;
    if (repository != null) {
      return XiaojiApp(
        repository: repository,
        initialAction: _initialAction,
      );
    }
    return _StartupSplashApp(settings: _settings);
  }
}

/// 启动页：只铺一层与 Android 启动窗口一致的底色，不画内容。
///
/// 默认（尚未读到设置时）跟随系统明暗，与 launch_background 资源一致；
/// 设置读出来后立刻切到 settings.themeMode / density 对应的首页底色。
class _StartupSplashApp extends StatelessWidget {
  const _StartupSplashApp({this.settings});

  final NoteSettings? settings;

  @override
  Widget build(BuildContext context) {
    final ThemeMode mode = settings?.themeMode ?? ThemeMode.system;
    final bool dark = switch (mode) {
      ThemeMode.dark => true,
      ThemeMode.light => false,
      ThemeMode.system =>
        PlatformDispatcher.instance.platformBrightness == Brightness.dark,
    };
    final AppColors colors = dark ? AppColors.dark : AppColors.light;
    final Color background = settings?.density == ListDensity.compact
        ? colors.page
        : colors.pageAlt;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: _systemOverlayStyle(dark),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        home: Scaffold(
          backgroundColor: background,
          body: const SizedBox.expand(),
        ),
      ),
    );
  }
}

SystemUiOverlayStyle _systemOverlayStyle(bool dark) {
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    // 深色页面用亮图标，浅色页面用暗图标。
    statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
    // 导航栏透明 + 图标跟随主题：手势条后面透出的是页面底色，
    // 不再是系统默认的黑色条；三键导航时图标也要跟着换色。
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarDividerColor: Colors.transparent,
    systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
  );
}

class XiaojiApp extends StatefulWidget {
  const XiaojiApp({
    super.key,
    required this.repository,
    this.initialAction,
  });

  final NoteRepository repository;

  /// 冷启动时由桌面快捷方式带来的动作；null 表示从列表正常进入。
  final QuickAction? initialAction;

  @override
  State<XiaojiApp> createState() => _XiaojiAppState();
}

class _XiaojiAppState extends State<XiaojiApp> with WidgetsBindingObserver {
  NoteSettings? _cachedSettings;
  ThemeData? _lightTheme;
  ThemeData? _darkTheme;

  /// 上次同步给 Android 应用级夜间模式的偏好（只在变化时过桥）。
  AppThemeMode? _syncedTheme;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncSystemTheme(widget.repository.settings.theme);
  }

  /// 把主题偏好同步给 Android 应用级夜间模式：系统会持久化它，
  /// 下次冷启动的启动窗口/启动画面与 App 主题保持一致，不再闪一下。
  void _syncSystemTheme(AppThemeMode theme) {
    if (_syncedTheme == theme) {
      return;
    }
    _syncedTheme = theme;
    unawaited(syncAppNightMode(theme.wireValue));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 回到前台时补一次维护：自动备份改为「距上次 ≥24h」判断，
    // 用户长期不冷启动（手机 App 常驻）也能按节奏备份。
    // runMaintenance 内部有并发锁，且 24 小时内会直接返回。
    if (state == AppLifecycleState.resumed) {
      unawaited(widget.repository.runMaintenance());
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.repository,
      builder: (BuildContext context, Widget? child) {
        final settings = widget.repository.settings;

        // 只有设置真的变了才重建 ThemeData。
        // 笔记每次落盘都会 notifyListeners，如果每次都造一个新的 ThemeData，
        // 主题的 InheritedWidget 就会下发变更，正在打字的编辑页会整页重排。
        if (!identical(settings, _cachedSettings)) {
          _cachedSettings = settings;
          _lightTheme = AppTheme.light();
          _darkTheme = AppTheme.dark();
          _syncSystemTheme(settings.theme);
        }

        final darkNow = switch (settings.themeMode) {
          ThemeMode.dark => true,
          ThemeMode.light => false,
          ThemeMode.system =>
            PlatformDispatcher.instance.platformBrightness == Brightness.dark,
        };

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: _systemOverlayStyle(darkNow),
          child: MaterialApp(
            title: '小记',
            debugShowCheckedModeBanner: false,
            theme: _lightTheme,
            darkTheme: _darkTheme,
            themeMode: settings.themeMode,
            // iOS 手感：回弹滚动 + 无 Android 拉伸光晕；一处配置全站生效。
            scrollBehavior: const AppScrollBehavior(),
            // 中文本地化：系统组件（长按选择菜单的剪切/复制/粘贴、日期选择器、
            // 文本选择手柄气泡等）跟随中文，不再回落英文。
            localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const <Locale>[Locale('zh'), Locale('en')],
            locale: const Locale('zh'),
            // 锁屏挂在 builder 上（而不是 home）：home 只是 Navigator 的首个
            // 路由，编辑页/设置页这些 push 出来的页面会盖在锁屏之上 ——
            // 退后台自动锁定后回来，用户仍能看到当前页面的内容。
            // builder 包住整个 Navigator，锁屏才能盖住所有路由。
            builder: (BuildContext context, Widget? child) {
              final Widget content = child ?? const SizedBox.shrink();
              return AppLockGate(
                repository: widget.repository,
                child: content,
              );
            },
            home: HomePage(
              repository: widget.repository,
              startWithNewNote: widget.initialAction == QuickAction.newNote,
              startWithNewTodo: widget.initialAction == QuickAction.newTodo,
            ),
          ),
        );
      },
    );
  }
}

/// 启动失败时的兜底页面。
class _StartupFailureApp extends StatelessWidget {
  const _StartupFailureApp({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: AppColors.light.page,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    '小记无法启动',
                    style: TextStyle(
                      fontSize: AppFontSize.hint,
                      fontWeight: AppWeight.medium,
                      color: AppColors.light.text,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: AppFontSize.meta,
                      height: 1.6,
                      color: AppColors.light.secondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
