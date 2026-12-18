import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/session_provider.dart';
import '../services/user_service.dart';
import '../theme.dart';

enum _Mode { enter, current, create, confirm }

/// "Create PIN" once on first launch (enter + confirm); afterwards only
/// "Enter PIN". There is a single user, so no option to create another.
///
/// With [changePin] it's the Change PIN flow instead (current PIN, new PIN,
/// confirm) and pops with `true` once the new PIN is set.
class LockScreen extends ConsumerStatefulWidget {
  final bool changePin;

  const LockScreen({super.key, this.changePin = false});

  @override
  ConsumerState<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends ConsumerState<LockScreen> with SingleTickerProviderStateMixin {
  static const _pinLength = 6;

  late _Mode _mode = widget.changePin
      ? _Mode.current
      : UserService.hasUser
      ? _Mode.enter
      : _Mode.create;
  String _currentPin = '';
  String _pin = '';
  String _firstPin = '';
  String? _error;
  bool _busy = false;
  int _lockoutLeft = 0;
  Timer? _lockoutTimer;

  late final _shake = AnimationController(vsync: this, duration: const Duration(milliseconds: 400));

  @override
  void initState() {
    super.initState();
    // A lockout from earlier wrong PINs still applies after an app restart.
    UserService.lockoutRemaining().then((left) {
      if (mounted && left > Duration.zero) _startLockout(left);
    });
  }

  @override
  void dispose() {
    _lockoutTimer?.cancel();
    _shake.dispose();
    super.dispose();
  }

  String get _title => switch (_mode) {
    _Mode.enter => 'Enter your PIN',
    _Mode.current => 'Enter current PIN',
    _Mode.create => widget.changePin ? 'Enter new PIN' : 'Create a PIN',
    _Mode.confirm => widget.changePin ? 'Confirm new PIN' : 'Confirm your PIN',
  };

  String get _subtitle => switch (_mode) {
    _Mode.enter => 'Unlock your private vault',
    _Mode.current => 'To change your PIN, enter the one you use now',
    _Mode.create => 'Choose 6 digits to protect your photos & videos',
    _Mode.confirm => 'Enter the same 6 digits again',
  };

  /// Invisible PIN: no feedback while typing an existing PIN. Creating a new
  /// one always shows the dots so the user can see what they set.
  bool get _hideInput => UserService.invisiblePin && (_mode == _Mode.enter || _mode == _Mode.current);

  void _onDigit(String d) {
    if (_busy || _lockoutLeft > 0 || _pin.length >= _pinLength) return;
    if (!_hideInput) HapticFeedback.selectionClick();
    setState(() {
      _pin += d;
      _error = null;
    });
    if (_pin.length == _pinLength) _submit();
  }

  void _onBackspace() {
    if (_busy || _pin.isEmpty) return;
    setState(() => _pin = _pin.substring(0, _pin.length - 1));
  }

  void _fail(String message) {
    HapticFeedback.heavyImpact();
    _shake.forward(from: 0);
    setState(() {
      _error = message;
      _pin = '';
      _busy = false;
    });
  }

  void _startLockout(Duration duration) {
    _lockoutTimer?.cancel();
    setState(() => _lockoutLeft = duration.inSeconds.clamp(1, 1 << 30));
    _lockoutTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      setState(() => _lockoutLeft--);
      if (_lockoutLeft <= 0) {
        t.cancel();
        setState(() => _error = null);
      }
    });
  }

  String get _lockoutText {
    final m = _lockoutLeft ~/ 60, s = _lockoutLeft % 60;
    return m > 0 ? '$m:${s.toString().padLeft(2, '0')}' : '${s}s';
  }

  Future<void> _submit() async {
    try {
      await _submitPin();
    } catch (_) {
      // Never leave the keypad stuck on "Unlocking…".
      if (mounted) _fail('Something went wrong. Try again.');
    }
  }

  Future<void> _submitPin() async {
    final session = ref.read(sessionProvider.notifier);
    switch (_mode) {
      case _Mode.enter:
        setState(() => _busy = true);
        Duration? lockout;
        int attemptsLeft = 0;
        // On success the session changes and main.dart swaps in the gallery.
        final ok = await session.unlock(
          _pin,
          onWrong: (l, left) {
            lockout = l;
            attemptsLeft = left;
          },
        );
        if (ok || !mounted) return;
        await _wrongPin(lockout, attemptsLeft);
      case _Mode.current:
        setState(() => _busy = true);
        Duration? lockout;
        int attemptsLeft = 0;
        final ok = await UserService.verifyPin(
          _pin,
          onWrong: (l, left) {
            lockout = l;
            attemptsLeft = left;
          },
        );
        if (!mounted) return;
        if (!ok) return _wrongPin(lockout, attemptsLeft);
        setState(() {
          _currentPin = _pin;
          _pin = '';
          _busy = false;
          _mode = _Mode.create;
        });
      case _Mode.create:
        if (widget.changePin && _pin == _currentPin) {
          _fail('New PIN must be different.');
          return;
        }
        setState(() {
          _firstPin = _pin;
          _pin = '';
          _mode = _Mode.confirm;
        });
      case _Mode.confirm:
        if (_pin != _firstPin) {
          _fail("PINs don't match. Start again.");
          setState(() => _mode = _Mode.create);
          return;
        }
        setState(() => _busy = true);
        if (widget.changePin) {
          await UserService.changePin(_pin);
          if (mounted) Navigator.of(context).pop(true);
          return;
        }
        try {
          await session.createUser(_pin);
        } on UserAlreadyExistsException {
          // A user was created meanwhile: only unlocking is allowed now.
          _fail('A PIN already exists. Enter your PIN.');
          setState(() => _mode = _Mode.enter);
        }
    }
  }

  /// [lockout] is null when a lockout from before still applies.
  Future<void> _wrongPin(Duration? lockout, int attemptsLeft) async {
    if (lockout == null) {
      _fail('Too many attempts.');
      _startLockout(await UserService.lockoutRemaining());
    } else if (lockout > Duration.zero) {
      _fail('Too many attempts.');
      _startLockout(lockout);
    } else {
      _fail('Wrong PIN. $attemptsLeft attempt(s) left.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(gradient: AppColors.gradient),
        child: SafeArea(
          child: Column(
            children: [
              if (widget.changePin)
                Align(
                  alignment: Alignment.centerLeft,
                  child: IconButton(
                    tooltip: 'Cancel',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(false),
                  ),
                ),
              const Spacer(flex: 2),
              _logo(),
              const SizedBox(height: 28),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                child: Column(
                  key: ValueKey(_mode),
                  children: [
                    Text(_title, style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 32),
                      child: Text(
                        _subtitle,
                        textAlign: TextAlign.center,
                        style: text.bodyMedium?.copyWith(color: Colors.white60),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 36),
              AnimatedBuilder(
                animation: _shake,
                builder: (_, child) => Transform.translate(
                  offset: Offset(sin(_shake.value * pi * 6) * 12 * (1 - _shake.value), 0),
                  child: child,
                ),
                child: _dots(),
              ),
              const SizedBox(height: 16),
              SizedBox(
                height: 20,
                child: _lockoutLeft > 0
                    ? Text(
                        'Too many attempts. Try again in $_lockoutText',
                        style: text.bodyMedium?.copyWith(color: AppColors.error),
                      )
                    : _busy
                    ? Text(switch (_mode) {
                        _Mode.enter => 'Unlocking…',
                        _Mode.current => 'Checking…',
                        _ => 'Securing your vault…',
                      }, style: text.bodyMedium?.copyWith(color: Colors.white60))
                    : _error == null
                    ? null
                    : Text(_error!, style: text.bodyMedium?.copyWith(color: AppColors.error)),
              ),
              const Spacer(flex: 3),
              AnimatedOpacity(
                opacity: _lockoutLeft > 0 ? 0.3 : 1,
                duration: const Duration(milliseconds: 200),
                child: _keypad(),
              ),
              const SizedBox(height: 40),
            ],
          ),
        ),
      ),
    );
  }

  Widget _logo() => Container(
    width: 88,
    height: 88,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: AppColors.accentGradient,
      boxShadow: [BoxShadow(color: AppColors.accent.withValues(alpha: 0.45), blurRadius: 32, spreadRadius: 2)],
    ),
    child: Icon(
      _mode == _Mode.enter || _mode == _Mode.current ? Icons.lock_rounded : Icons.lock_open_rounded,
      size: 40,
      color: Colors.white,
    ),
  );

  // Same height as the dots so the layout doesn't move.
  Widget _dots() => _hideInput ? const SizedBox(height: 18) : _visibleDots();

  Widget _visibleDots() => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: List.generate(_pinLength, (i) {
      final filled = i < _pin.length;
      final color = _error != null ? AppColors.error : AppColors.accent;
      return AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        margin: const EdgeInsets.symmetric(horizontal: 9),
        width: filled ? 18 : 14,
        height: filled ? 18 : 14,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: filled ? AppColors.accentGradient : null,
          border: filled ? null : Border.all(color: color.withValues(alpha: 0.7), width: 2),
          boxShadow: filled ? [BoxShadow(color: AppColors.accent.withValues(alpha: 0.5), blurRadius: 10)] : null,
        ),
      );
    }),
  );

  Widget _keypad() {
    Widget key({String? digit, IconData? icon, VoidCallback? onTap}) => Padding(
      padding: const EdgeInsets.all(9),
      child: SizedBox(
        width: 74,
        height: 74,
        child: onTap == null
            ? null
            : Material(
                color: digit != null ? Colors.white.withValues(alpha: 0.07) : Colors.transparent,
                shape: CircleBorder(
                  side: BorderSide(color: Colors.white.withValues(alpha: digit != null ? 0.08 : 0)),
                ),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  splashFactory: _hideInput ? NoSplash.splashFactory : null,
                  highlightColor: _hideInput ? Colors.transparent : null,
                  onTap: onTap,
                  child: Center(
                    child: icon != null
                        ? Icon(icon, size: 26, color: Colors.white70)
                        : Text(digit!, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w500)),
                  ),
                ),
              ),
      ),
    );

    Widget row(List<String> digits) => Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [for (final d in digits) key(digit: d, onTap: () => _onDigit(d))],
    );

    return Column(
      children: [
        row(['1', '2', '3']),
        row(['4', '5', '6']),
        row(['7', '8', '9']),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            key(),
            key(digit: '0', onTap: () => _onDigit('0')),
            key(icon: Icons.backspace_outlined, onTap: _onBackspace),
          ],
        ),
      ],
    );
  }
}
