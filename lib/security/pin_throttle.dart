import '../data/note_repository.dart';
import '../models/note_settings.dart';
import 'security_service.dart';

/// 应用锁 PIN 的失败退避策略。
///
/// 6 位 PIN 只有一百万个组合，没有节流时对着锁屏页慢慢试也能试开；
/// 这里把「错几次开始等多久」收敛成一张纯函数表，便于单测与两处复用
/// （锁屏闸门、敏感动作的身份校验）。
abstract final class PinThrottle {
  /// 前 [freeAttempts] 次输错不等待：手滑不该被惩罚。
  static const int freeAttempts = 5;

  /// 到达阈值后的第一档等待时长。
  static const Duration baseDelay = Duration(seconds: 30);

  /// 等待上限：再错也不超过 5 分钟，避免把用户彻底锁在门外。
  static const Duration maxDelay = Duration(minutes: 5);

  /// 已连续输错 [failures] 次时，下一次尝试需要等待多久。
  ///
  /// 未到阈值返回 [Duration.zero]；之后每多错一次翻倍，封顶 [maxDelay]。
  static Duration delayFor(int failures) {
    if (failures < freeAttempts) {
      return Duration.zero;
    }
    final int step = failures - freeAttempts;
    // 位移前封顶，避免 failures 很大时算出天文数字。
    final int factor = 1 << (step > 8 ? 8 : step);
    final int seconds = baseDelay.inSeconds * factor;
    return Duration(
      seconds: seconds > maxDelay.inSeconds ? maxDelay.inSeconds : seconds,
    );
  }

  /// 第 [failures] 次失败后的退避截止时间；不需要等待时返回 null。
  static DateTime? lockedUntil(DateTime now, int failures) {
    final Duration delay = delayFor(failures);
    return delay == Duration.zero ? null : now.add(delay);
  }
}

/// PIN 失败计数的读写入口：把「还剩几秒能试」与失败记录收在一处。
///
/// 计数写在 settings.json 里而不是内存：杀掉进程重进不能把等待时间清零。
class PinAttemptGuard {
  const PinAttemptGuard(this.repository);

  final NoteRepository repository;

  int get failedAttempts => repository.settings.pinFailedAttempts;

  /// 距离可以再次尝试还剩几秒；0 表示现在就能试。
  int get remainingSeconds {
    final String? raw = repository.settings.pinLockedUntil;
    if (raw == null || raw.isEmpty) {
      return 0;
    }
    final DateTime? until = DateTime.tryParse(raw);
    if (until == null) {
      // 文件被手改成非法时间：当作不在退避中，别把用户锁死。
      return 0;
    }
    final int seconds = until.difference(DateTime.now()).inSeconds;
    return seconds > 0 ? seconds : 0;
  }

  bool get isLockedOut => remainingSeconds > 0;

  /// 结合单调时钟的剩余秒数：取墙钟与开机单调时钟的较大值。
  ///
  /// 系统时间可以被用户往前拨来提前结束退避；单调时钟（`elapsedRealtime`）
  /// 不受修改系统时间影响，因此只要它还显示在退避窗口内就继续拒绝。
  /// 非 Android 环境拿不到单调时钟时回退到墙钟。
  Future<int> remainingSecondsGuarded() async {
    final int wall = remainingSeconds;
    final int? deadline = repository.settings.pinLockedUntilElapsed;
    if (deadline == null) {
      return wall;
    }
    final int? elapsedNow = await const SecurityService().elapsedRealtimeMs();
    if (elapsedNow == null) {
      return wall;
    }
    final int mono = ((deadline - elapsedNow) / 1000).ceil();
    return mono > wall ? mono : wall;
  }

  /// 记一次失败：累计次数并写入下一档退避截止时间。
  Future<void> recordFailure() async {
    final NoteSettings settings = repository.settings;
    final int failures = settings.pinFailedAttempts + 1;
    final DateTime now = DateTime.now();
    final DateTime? until = PinThrottle.lockedUntil(now, failures);
    int? elapsedUntil;
    if (until != null) {
      final int? elapsedNow = await const SecurityService().elapsedRealtimeMs();
      if (elapsedNow != null) {
        elapsedUntil = elapsedNow + until.difference(now).inMilliseconds;
      }
    }
    await repository.updateSettings(
      settings.copyWith(
        pinFailedAttempts: failures,
        pinLockedUntil: until?.toIso8601String(),
        pinLockedUntilElapsed: elapsedUntil,
        clearPinLockout: until == null,
      ),
    );
  }

  /// 验证成功：清零计数与退避。
  Future<void> recordSuccess() async {
    final NoteSettings settings = repository.settings;
    if (settings.pinFailedAttempts == 0 && settings.pinLockedUntil == null) {
      return;
    }
    await repository.updateSettings(
      settings.copyWith(pinFailedAttempts: 0, clearPinLockout: true),
    );
  }
}
