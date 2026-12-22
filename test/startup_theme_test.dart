import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/platform/platform_features.dart';
import 'package:xiaoji/theme/app_theme.dart';

/// 启动链路回归：首帧不能被读库挡住；启动窗口底色必须跟 App 主题一致。
String _hex(Color color) =>
    '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('启动窗口底色与默认舒适档首页底色一致', () {
    final String light = File(
      'android/app/src/main/res/values/colors.xml',
    ).readAsStringSync();
    final String dark = File(
      'android/app/src/main/res/values-night/colors.xml',
    ).readAsStringSync();
    expect(
      light,
      contains(
        '<color name="launch_background">${_hex(AppColors.light.pageAlt)}</color>',
      ),
    );
    expect(
      dark,
      contains(
        '<color name="launch_background">${_hex(AppColors.dark.pageAlt)}</color>',
      ),
    );
  });

  test('启动流程先把首帧交给启动页，不等待读库', () {
    final String source = File('lib/main.dart').readAsStringSync();
    final int runApp = source.indexOf('runApp(const _StartupGate())');
    final int load = source.indexOf('NoteStore.create()');
    expect(runApp, greaterThanOrEqualTo(0));
    expect(load, greaterThan(runApp), reason: '读库必须在 runApp 之后异步执行');
  });

  test('syncAppNightMode 把主题偏好同步给原生通道', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const MethodChannel channel = MethodChannel('xiaoji/native');
    final List<MethodCall> calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    await syncAppNightMode('dark');
    expect(calls, hasLength(1));
    expect(calls.single.method, 'setAppNightMode');
    expect(calls.single.arguments, <String, Object?>{'mode': 'dark'});
  });

  test('Android 启动窗口按 settings 主题/密度取色并同步应用夜间模式', () {
    final String activity = File(
      'android/app/src/main/kotlin/com/xiaoji/xiaoji/MainActivity.kt',
    ).readAsStringSync();
    expect(activity, contains('applyWindowBackgroundFromSettings()'));
    expect(activity, contains('setAppNightMode'));
    expect(activity, contains('setApplicationNightMode'));
    expect(activity, contains('settings.json'));
  });
}
