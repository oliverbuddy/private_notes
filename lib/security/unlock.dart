import 'package:flutter/material.dart';

import '../data/note_repository.dart';
import '../models/note_settings.dart';
import '../theme/app_theme.dart';
import '../ui/show_sheet.dart';
import '../ui/snack.dart';
import 'pin_pad.dart';
import 'pin_throttle.dart';
import 'security_service.dart';

const SecurityService kSecurity = SecurityService();

/// 验证身份：设备有安全锁屏走系统凭证，否则用已设置的备用 PIN。
///
/// 用于「关闭应用锁」「打开/取消锁定某条笔记」这类敏感动作。
///
/// PIN 失败计数与锁屏闸门共用 [PinAttemptGuard]：这条路径同样能试 PIN，
/// 不节流的话闸门上的退避就形同虚设。
Future<bool> verifyIdentity(
  BuildContext context, {
  required NoteRepository repository,
  required String reason,
}) async {
  if (await kSecurity.isDeviceSecure()) {
    return kSecurity.authenticate(reason: reason);
  }
  final NoteSettings settings = repository.settings;
  final String? salt = settings.pinSalt;
  final String? hash = settings.pinHash;
  if (salt == null || hash == null) {
    // 设备没有安全锁屏、也没有备用 PIN：不能直接放行（否则应用锁和
    // 笔记锁定都形同虚设）。与锁屏闸门一致：先让用户设置一个 PIN 再继续。
    if (!context.mounted) {
      return false;
    }
    final String? pin = await promptPinSheet(context, title: '设置应用锁 PIN');
    if (pin == null || !context.mounted) {
      return false;
    }
    try {
      final String newSalt = await kSecurity.randomSalt();
      final String newHash = await kSecurity.hashPin(pin: pin, salt: newSalt);
      await repository.updateSettings(
        repository.settings.copyWith(pinHash: newHash, pinSalt: newSalt),
      );
      await PinAttemptGuard(repository).recordSuccess();
      return true;
    } catch (error) {
      if (context.mounted) {
        showSnack(context, message: '无法设置 PIN：$error');
      }
      return false;
    }
  }
  if (!context.mounted) {
    return false;
  }
  final PinAttemptGuard guard = PinAttemptGuard(repository);
  final int wait = await guard.remainingSecondsGuarded();
  if (wait > 0) {
    if (context.mounted) {
      showSnack(context, message: 'PIN 错误次数过多，请 $wait 秒后重试');
    }
    return false;
  }
  if (!context.mounted) {
    return false;
  }
  final String? pin = await promptPinSheet(context, title: '输入应用锁 PIN');
  if (pin == null) {
    return false;
  }
  final String input = await kSecurity.hashPin(pin: pin, salt: salt);
  if (input != hash) {
    await guard.recordFailure();
    // PIN 输错时给明确反馈：调用方失败后通常直接退出当前动作，
    // 没有这句话用户会以为是「点了没反应」。
    if (context.mounted) {
      final int nextWait = await guard.remainingSecondsGuarded();
      if (context.mounted) {
        showSnack(
          context,
          message:
              nextWait > 0 ? 'PIN 不正确，请 $nextWait 秒后重试' : 'PIN 不正确',
        );
      }
    }
    return false;
  }
  await guard.recordSuccess();
  return true;
}

/// 通用 PIN 输入弹层（6 位数字）。
///
/// 用 [PinEntry] 的应用内数字键盘，不接系统 IME：`TextField` 的 composing
/// 状态在安卓上会和程序状态打架，实测出现「退格后重输一位却补满 6 位」。
Future<String?> promptPinSheet(
  BuildContext context, {
  required String title,
}) async {
  return showXiaojiSheet<String>(
    context: context,
    builder: (BuildContext sheetContext) {
      final AppColors colors = AppColors.of(sheetContext);
      String pin = '';
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setSheetState) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: AppText.sheetTitle.copyWith(color: colors.text),
                  ),
                  const SizedBox(height: 18),
                  PinEntry(
                    value: pin,
                    onChanged: (String next) {
                      setSheetState(() => pin = next);
                    },
                  ),
                  const SizedBox(height: 18),
                  SizedBox(
                    height: AppSize.button,
                    child: FilledButton(
                      // 6 位起：4 位只有一万种组合，离线枚举门槛太低。
                      onPressed: pin.length >= 6
                          ? () => Navigator.of(sheetContext).pop(pin)
                          : null,
                      child: const Text('确定'),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
    },
  );
}
