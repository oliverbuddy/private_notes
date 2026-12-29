import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/data/note_repository.dart';
import 'package:xiaoji/data/note_store.dart';
import 'package:xiaoji/models/note_settings.dart';
import 'package:xiaoji/security/pin_throttle.dart';

/// 应用锁 PIN 退避：策略表 + 计数落盘。
///
/// 6 位 PIN 只有一百万个组合，退避是「拿到手机的人在线爆破」的唯一阻力，
/// 所以这里把每一档等待时间钉死。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PinThrottle 策略', () {
    test('未到阈值不等待', () {
      for (var i = 0; i < PinThrottle.freeAttempts; i++) {
        expect(PinThrottle.delayFor(i), Duration.zero, reason: '第 $i 次不该罚');
      }
    });

    test('到达阈值后从 30 秒起步，逐次翻倍', () {
      expect(PinThrottle.delayFor(5), const Duration(seconds: 30));
      expect(PinThrottle.delayFor(6), const Duration(seconds: 60));
      expect(PinThrottle.delayFor(7), const Duration(seconds: 120));
      expect(PinThrottle.delayFor(8), const Duration(seconds: 240));
    });

    test('封顶 5 分钟，不会无限增长', () {
      expect(PinThrottle.delayFor(9), PinThrottle.maxDelay);
      expect(PinThrottle.delayFor(999), PinThrottle.maxDelay);
    });

    test('不需要等待时不写截止时间', () {
      final DateTime now = DateTime(2026, 12, 8, 10);
      expect(PinThrottle.lockedUntil(now, 3), isNull);
      expect(
        PinThrottle.lockedUntil(now, 5),
        now.add(const Duration(seconds: 30)),
      );
    });
  });

  group('NoteSettings 退避字段', () {
    test('JSON 互逆', () {
      final NoteSettings original = const NoteSettings().copyWith(
        pinFailedAttempts: 7,
        pinLockedUntil: '2026-12-08T10:00:30.000',
      );
      expect(NoteSettings.fromJson(original.toJson()), original);
    });

    test('旧配置缺字段时回落为「不在退避中」', () {
      final NoteSettings settings = NoteSettings.fromJson(<String, dynamic>{});
      expect(settings.pinFailedAttempts, 0);
      expect(settings.pinLockedUntil, isNull);
    });

    test('字段类型被手改坏也不抛异常', () {
      final NoteSettings settings = NoteSettings.fromJson(<String, dynamic>{
        'pinFailedAttempts': 'many',
        'pinLockedUntil': 42,
      });
      expect(settings.pinFailedAttempts, 0);
      expect(settings.pinLockedUntil, isNull);
    });

    test('clearPinLockout 能真正清空截止时间', () {
      final NoteSettings locked = const NoteSettings()
          .copyWith(pinLockedUntil: '2026-12-08T10:00:30.000');
      expect(locked.copyWith(clearPinLockout: true).pinLockedUntil, isNull);
    });

    test('单调时钟截止时间随 JSON 往返，并随退避一起清除', () {
      final NoteSettings original = const NoteSettings().copyWith(
        pinFailedAttempts: 5,
        pinLockedUntil: '2026-12-08T10:00:30.000',
        pinLockedUntilElapsed: 123456,
      );
      expect(NoteSettings.fromJson(original.toJson()), original);
      final NoteSettings cleared = original.copyWith(clearPinLockout: true);
      expect(cleared.pinLockedUntil, isNull);
      expect(cleared.pinLockedUntilElapsed, isNull);
    });
  });

  group('PinAttemptGuard 计数落盘', () {
    late NoteRepository repository;

    setUp(() async {
      final Directory dir =
          Directory.systemTemp.createTempSync('xiaoji_pin_throttle_');
      addTearDown(() {
        if (dir.existsSync()) {
          dir.deleteSync(recursive: true);
        }
      });
      final NoteStore store =
          await NoteStore.openAt(Directory('${dir.path}/Xiaoji'));
      repository = NoteRepository(store);
      await repository.load();
    });

    test('连续失败累计，达到阈值写入退避截止时间', () async {
      final PinAttemptGuard guard = PinAttemptGuard(repository);
      for (var i = 0; i < 5; i++) {
        await guard.recordFailure();
      }
      expect(repository.settings.pinFailedAttempts, 5);
      expect(repository.settings.pinLockedUntil, isNotNull);
      expect(guard.remainingSeconds, greaterThan(0));
    });

    test('清零后不再处于退避中', () async {
      final PinAttemptGuard guard = PinAttemptGuard(repository);
      for (var i = 0; i < 6; i++) {
        await guard.recordFailure();
      }
      expect(guard.isLockedOut, isTrue);
      await guard.recordSuccess();
      expect(repository.settings.pinFailedAttempts, 0);
      expect(repository.settings.pinLockedUntil, isNull);
      expect(guard.isLockedOut, isFalse);
    });

    test('截止时间被手改成非法字符串时不把用户锁死', () async {
      await repository.updateSettings(
        repository.settings.copyWith(pinLockedUntil: 'not-a-date'),
      );
      expect(PinAttemptGuard(repository).remainingSeconds, 0);
    });

    test('拨快系统时间不能绕过退避：取单调时钟与墙钟较大值', () async {
      const MethodChannel channel = MethodChannel('xiaoji/native');
      int elapsed = 1000000;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
        if (call.method == 'elapsedRealtime') {
          return elapsed;
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final PinAttemptGuard guard = PinAttemptGuard(repository);
      for (var i = 0; i < 5; i++) {
        await guard.recordFailure();
      }
      expect(repository.settings.pinLockedUntilElapsed, isNotNull);

      // 模拟用户把系统时间往前拨：墙钟截止时间已过，但单调时钟仍在窗口内。
      await repository.updateSettings(
        repository.settings.copyWith(
          pinLockedUntil: DateTime.now()
              .subtract(const Duration(hours: 1))
              .toIso8601String(),
        ),
      );
      elapsed += 1000;
      expect(await guard.remainingSecondsGuarded(), greaterThan(0));

      // 单调时钟也走完：放行。
      elapsed += 120000;
      expect(await guard.remainingSecondsGuarded(), 0);
    });
  });
}
