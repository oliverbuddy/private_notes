import 'dart:async';

import 'package:flutter/material.dart';

import '../data/note_repository.dart';
import '../theme/app_theme.dart';
import 'pin_pad.dart';
import 'pin_throttle.dart';
import 'security_service.dart';

/// 应用锁闸门：启用后冷启动 / 后台超时回来先显示锁屏。
///
/// 解锁优先走系统凭证（设备 PIN/图案/指纹），设备没有安全锁屏时回退到
/// 应用内 6 位 PIN。锁屏期间内容不渲染 + FLAG_SECURE，避免多任务预览
/// 和截屏把正文带出去。
class AppLockGate extends StatefulWidget {
  const AppLockGate({
    super.key,
    required this.repository,
    required this.child,
  });

  final NoteRepository repository;
  final Widget child;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  static const SecurityService _security = SecurityService();

  late bool _locked = widget.repository.settings.lockEnabled;
  DateTime? _backgroundedAt;

  /// 离场时长用单调秒表计量：系统时间被回拨时 `DateTime.now()` 差值为负，
  /// 会让「1/5 分钟自动锁定」判定失效。
  final Stopwatch _awayTimer = Stopwatch();
  bool _authenticating = false;

  /// 当前 PIN 退避剩余秒数（墙钟与开机单调时钟取较大值）。
  int _lockoutSeconds = 0;

  /// 设备没有系统安全锁屏时，锁屏页内联展示 PIN 输入。
  ///
  /// 不能用 `showXiaojiSheet`：闸门挂在 `MaterialApp.builder` 上，
  /// 位于 Navigator 之上，`Navigator.of(context)` 取不到路由 —— 之前
  /// 弹底部 PIN 层会直接抛出空指针。所以这里用 [PinEntry] 自绘键盘。
  bool _pinMode = false;
  String _pinDigits = '';
  String? _pinError;

  /// 锁屏页里的 PIN 是「首次设置」而不是「校验」。
  ///
  /// 只有一种情况会走到这里：用户开启应用锁时设备还有系统锁屏，之后把
  /// 系统锁屏关掉了，同时没有备用 PIN。此时系统验证不可用、也没有可校验
  /// 的 PIN —— 直接放行等于应用锁失效，所以强制先设置一个 PIN 再进入。
  bool _pinSetup = false;

  bool get _enabled => widget.repository.settings.lockEnabled;

  /// PIN 退避倒计时用的秒级定时器（只在退避窗口内存在）。
  Timer? _lockoutTicker;

  PinAttemptGuard get _pinGuard => PinAttemptGuard(widget.repository);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.repository.addListener(_onSettingsChanged);
    _applySecureFlag();
    unawaited(_refreshLockout());
  }

  @override
  void dispose() {
    widget.repository.removeListener(_onSettingsChanged);
    WidgetsBinding.instance.removeObserver(this);
    _lockoutTicker?.cancel();
    _lockoutTicker = null;
    if (_locked) {
      // 页面销毁时注销截屏保护（例如被系统回收后重建）。
      _security.setSecureHolder(_secureKey, false).catchError((Object _) {});
    }
    super.dispose();
  }

  /// 用墙钟 + 单调时钟重新计算退避剩余秒数，并同步倒计时定时器。
  Future<void> _refreshLockout() async {
    final int remaining = await _pinGuard.remainingSecondsGuarded();
    if (!mounted) {
      return;
    }
    if (remaining != _lockoutSeconds) {
      setState(() => _lockoutSeconds = remaining);
    }
    _syncLockoutTicker();
  }

  /// 退避窗口内每秒刷新一次倒计时；窗口结束后自动停表。
  ///
  /// 只在需要时存在定时器：锁屏页平时不跑任何周期性任务。
  void _syncLockoutTicker() {
    if (_lockoutSeconds > 0) {
      _lockoutTicker ??= Timer.periodic(const Duration(seconds: 1), (Timer _) {
        if (!mounted) {
          return;
        }
        unawaited(_refreshLockout());
      });
    } else {
      _stopLockoutTicker();
    }
  }

  void _stopLockoutTicker() {
    _lockoutTicker?.cancel();
    _lockoutTicker = null;
  }

  /// 应用锁在截屏保护持有者里的 key。
  static const String _secureKey = 'applock';

  void _onSettingsChanged() {
    if (!_enabled && _locked) {
      // 用户在设置里关掉了应用锁：立即放行。
      setState(() => _locked = false);
      _applySecureFlag();
    }
  }

  /// App 是否在前台。离开前台期间也要开 FLAG_SECURE：多任务缩略图是在
  /// 离开的瞬间抓的，只靠「锁定时才开」挡不住那段自动锁定延迟窗口。
  bool _foreground = true;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_enabled) {
      return;
    }
    // 系统凭证页是我们自己拉起的另一个 Activity：拉起时 paused、验证结束
    // 后 resumed，都发生在验证流程内部。若按普通「离开 App」处理，自动锁定
    // 设为「立即」时验证刚通过就又会被锁上 —— 用户看到的就是永远解不开。
    if (SecurityService.isAuthenticating) {
      return;
    }
    if (state == AppLifecycleState.resumed) {
      if (!_foreground) {
        _foreground = true;
        _applySecureFlag();
      }
      final DateTime? leftAt = _backgroundedAt;
      _backgroundedAt = null;
      _awayTimer.stop();
      if (leftAt == null || _locked) {
        return;
      }
      final int timeout = widget.repository.settings.autoLockSeconds;
      // 用单调秒表而不是墙钟差值：用户回拨系统时间绕不过自动锁定。
      if (_awayTimer.elapsed.inSeconds >= timeout) {
        setState(() => _locked = true);
        _applySecureFlag();
      }
      return;
    }
    // 只认 paused 来判定「App 离开前台」做自动锁定：hidden 在「从别的
    // Activity 返回」时也会触发（顺序是 paused → hidden → inactive →
    // resumed），系统验证页一关就会先来一次 hidden，自动锁定设为「立即」
    // 时又会重新上锁。paused 已经足够表达「App 离开前台」。
    //
    // 但 FLAG_SECURE 要更早开：inactive 是第一个「可能被抓缩略图」的信号，
    // 等到 paused 再开会留下一帧没遮住的后台预览。
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      if (_foreground) {
        _foreground = false;
        _applySecureFlag();
      }
    }
    if (state == AppLifecycleState.paused) {
      _backgroundedAt = DateTime.now();
      _awayTimer
        ..reset()
        ..start();
      if (widget.repository.settings.autoLockSeconds == 0) {
        // 「立即锁定」：一退到后台就锁，回来必验证。
        if (!_locked) {
          setState(() => _locked = true);
          _applySecureFlag();
        }
      }
    }
  }

  void _applySecureFlag() {
    // 锁定中，或已经离开前台：两种情况正文都不该出现在截图/后台预览里。
    final bool shouldSecure = widget.repository.settings.secureScreen &&
        (_locked || !_foreground);
    // 失败不影响锁屏本身（部分 ROM 可能不支持）。
    _security
        .setSecureHolder(_secureKey, shouldSecure)
        .catchError((Object _) {});
  }

  Future<void> _unlock() async {
    if (_authenticating) {
      return;
    }
    setState(() => _authenticating = true);
    try {
      final bool deviceSecure = await _security.isDeviceSecure();
      if (!mounted) {
        return;
      }
      if (deviceSecure) {
        final bool ok = await _security.authenticate(reason: '验证身份后查看小记');
        if (!mounted) {
          return;
        }
        if (ok) {
          // 系统凭证通过 = 身份已验证，顺带把 PIN 失败计数清零。
          await _pinGuard.recordSuccess();
          if (!mounted) {
            return;
          }
          _onUnlocked();
        }
      } else if (widget.repository.settings.pinHash != null) {
        // 没有系统锁屏：切到锁屏页内联的 PIN 键盘（校验已有 PIN）。
        setState(() {
          _pinMode = true;
          _pinSetup = false;
          _pinDigits = '';
          _pinError = null;
        });
      } else {
        // 既没有系统锁屏也没有备用 PIN：先要求设置一个 PIN，再解锁。
        // 直接放行会让应用锁静默失效（用户以为还锁着，实际谁都能看）。
        setState(() {
          _pinMode = true;
          _pinSetup = true;
          _pinDigits = '';
          _pinError = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _pinError = '验证失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _authenticating = false);
      }
    }
  }

  void _onUnlocked() {
    setState(() {
      _locked = false;
      _pinMode = false;
      _pinSetup = false;
      _pinDigits = '';
      _pinError = null;
      _lockoutSeconds = 0;
    });
    _awayTimer.stop();
    _stopLockoutTicker();
    // 验证成功后必须清掉离场时间：系统凭证页关闭会紧接着来一次 resumed，
    // 残留的 _backgroundedAt 会让「立即锁定 / 1 分钟」判定成立而重新上锁。
    _backgroundedAt = null;
    _applySecureFlag();
  }

  /// 校验锁屏页里输入的 PIN；[_pinSetup] 为真时改为「设置并解锁」。
  Future<void> _submitPin() async {
    if (_pinDigits.length < 6) {
      setState(() => _pinError = '请输入 6 位 PIN');
      return;
    }
    if (_pinSetup) {
      await _saveNewPin();
      return;
    }
    final settings = widget.repository.settings;
    final String? salt = settings.pinSalt;
    final String? hash = settings.pinHash;
    if (salt == null || hash == null) {
      // 异常状态（没有可校验的 PIN）：不能直接放行，改为先设置 PIN。
      setState(() {
        _pinSetup = true;
        _pinDigits = '';
        _pinError = '请先设置应用锁 PIN';
      });
      return;
    }
    // 退避窗口内直接拒绝：连尝试的机会都不给，避免「一直点」把等待刷没。
    // 用墙钟 + 单调时钟的较大值：拨快系统时间绕不过等待。
    final int wait = await _pinGuard.remainingSecondsGuarded();
    if (!mounted) {
      return;
    }
    if (wait > 0) {
      setState(() {
        _pinDigits = '';
        _lockoutSeconds = wait;
        _pinError = 'PIN 错误次数过多，请 $wait 秒后重试';
      });
      _syncLockoutTicker();
      return;
    }
    if (_authenticating) {
      return;
    }
    setState(() {
      _authenticating = true;
      _pinError = null;
    });
    try {
      final String input = await _security.hashPin(pin: _pinDigits, salt: salt);
      if (!mounted) {
        return;
      }
      if (input == hash) {
        await _pinGuard.recordSuccess();
        if (!mounted) {
          return;
        }
        _onUnlocked();
      } else {
        await _pinGuard.recordFailure();
        if (!mounted) {
          return;
        }
        final int nextWait = await _pinGuard.remainingSecondsGuarded();
        if (!mounted) {
          return;
        }
        setState(() {
          _lockoutSeconds = nextWait;
          _pinError = nextWait > 0
              ? 'PIN 不正确，请 $nextWait 秒后重试'
              : 'PIN 不正确';
          _pinDigits = '';
        });
        _syncLockoutTicker();
      }
    } catch (error) {
      if (mounted) {
        setState(() => _pinError = '验证失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _authenticating = false);
      }
    }
  }

  /// 首次设置备用 PIN（设备已无系统锁屏时）。
  Future<void> _saveNewPin() async {
    if (_authenticating) {
      return;
    }
    setState(() {
      _authenticating = true;
      _pinError = null;
    });
    try {
      final String salt = await _security.randomSalt();
      final String hash = await _security.hashPin(pin: _pinDigits, salt: salt);
      if (!mounted) {
        return;
      }
      await widget.repository.updateSettings(
        widget.repository.settings.copyWith(pinHash: hash, pinSalt: salt),
      );
      // 新 PIN 等于一次身份重置：旧计数/退避不能跟到新 PIN 上。
      await _pinGuard.recordSuccess();
      if (mounted) {
        _onUnlocked();
      }
    } catch (error) {
      if (mounted) {
        setState(() => _pinError = '设置失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _authenticating = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_enabled) {
      return widget.child;
    }
    final AppColors colors = AppColors.of(context);
    // 退避剩余秒数：每秒由 [_syncLockoutTicker] 刷新，倒计时因此是活的。
    final int lockoutSeconds = _lockoutSeconds;
    // 用 Stack 盖住整个 Navigator，而不是把 child 从树上摘掉：
    // 摘掉会销毁 Navigator 状态（锁定时正在编辑的页面会被关掉）。
    // 锁定时 child 以 Visibility 隐藏（不绘制、不响应点击），解锁后原样回来。
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Visibility(
          visible: !_locked,
          maintainState: true,
          maintainAnimation: true,
          maintainSize: true,
          child: widget.child,
        ),
        if (_locked)
          Scaffold(
            backgroundColor: colors.page,
            body: SafeArea(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(Icons.lock_outline_rounded,
                          size: AppIcon.hero, color: colors.secondary),
                      const SizedBox(height: 18),
                      Text(
                        '小记已锁定',
                        style: TextStyle(
                          fontSize: AppFontSize.title,
                          height: 1.2,
                          fontWeight: AppWeight.medium,
                          color: colors.text,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _pinSetup
                            ? '设备锁屏已关闭，请先设置应用锁 PIN'
                            : _pinMode
                                ? '输入应用锁 PIN'
                                : '验证身份后查看你的笔记',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: AppFontSize.labelLg,
                          height: 1.6,
                          color: colors.tertiary,
                        ),
                      ),
                      const SizedBox(height: 28),
                      if (_pinMode)
                        PinEntry(
                          value: _pinDigits,
                          error: lockoutSeconds > 0
                              ? 'PIN 错误次数过多，请 $lockoutSeconds 秒后重试'
                              : _pinError,
                          onChanged: (String next) {
                            setState(() {
                              _pinDigits = next;
                              _pinError = null;
                            });
                          },
                        )
                      else
                        const SizedBox.shrink(),
                      if (_pinMode) const SizedBox(height: 16),
                      SizedBox(
                        width: 200,
                        height: AppSize.button,
                        child: FilledButton(
                          // 退避窗口内禁用「提交 PIN」；但首次点「解锁」仍要
                          // 能切到 PIN 键盘，否则用户看不到倒计时、也不知道
                          // 为什么点不动。
                          onPressed: _authenticating ||
                                  (_pinMode && lockoutSeconds > 0)
                              ? null
                              : (_pinMode ? _submitPin : _unlock),
                          child: _authenticating
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : Text(_pinSetup ? '设置并解锁' : '解锁'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
