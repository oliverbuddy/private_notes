import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final RegExp _versionPattern =
    RegExp(r'^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$', multiLine: true);

void main() {
  test('pubspec buildNumber 必须高于历史拆分包 versionCode', () {
    final String pubspec = File('pubspec.yaml').readAsStringSync();
    final Match? match = _versionPattern.firstMatch(pubspec);
    expect(match, isNotNull,
        reason: 'pubspec.yaml 需要 version: x.y.z+buildNumber');
    final int code = int.parse(match!.group(2)!);
    // 1.34.0 的 arm64-v8a 拆分包：1000 * 2 (ABI_VERSION) + 135 = 2135。
    // 去掉 --split-per-abi 后若回落到裸 buildNumber，覆盖安装会被判降级。
    expect(
      code,
      greaterThan(2135),
      reason: 'versionCode 必须高于历史拆分包，否则 Android 拒绝覆盖安装',
    );
  });
}
