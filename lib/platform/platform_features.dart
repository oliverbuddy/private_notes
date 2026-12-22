import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const MethodChannel _nativeChannel = MethodChannel('xiaoji/native');

/// 平台能力探测。
///
/// 业务层只问「这个平台有没有这个能力」，不要在各处直接写
/// `Platform.isAndroid` —— 界面据此自动隐藏或降级，不会把系统调用打挂。
abstract final class PlatformFeatures {
  static bool get isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// 能否接收其他 App 的分享（Android ACTION_SEND）。
  static bool get canReceiveShare => isAndroid;
}

/// 把主题偏好（system / light / dark）同步给 Android 应用级夜间模式。
///
/// API 31+ 由系统持久化，并应用到下次冷启动的启动画面与资源限定符，
/// 这样「App 主题与系统相反」时启动窗口颜色也和 App 一致。
/// 桌面/测试环境没有原生实现，静默忽略。
Future<void> syncAppNightMode(String mode) async {
  if (!PlatformFeatures.isAndroid) {
    return;
  }
  try {
    await _nativeChannel.invokeMethod<void>(
      'setAppNightMode',
      <String, Object?>{'mode': mode},
    );
  } on MissingPluginException {
    // 测试环境 / 无原生实现。
  } on PlatformException {
    // 同步失败不影响当前会话，下次启动最多沿用系统明暗。
  }
}
