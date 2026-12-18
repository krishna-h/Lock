import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'providers/picking_provider.dart';
import 'providers/session_provider.dart';
import 'screens/gallery_screen.dart';
import 'screens/lock_screen.dart';
import 'services/storage.dart';
import 'services/user_service.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Storage.init();
  await UserService.init();
  runApp(const ProviderScope(child: LockApp()));
}

class LockApp extends ConsumerStatefulWidget {
  const LockApp({super.key});

  @override
  ConsumerState<LockApp> createState() => _LockAppState();
}

class _LockAppState extends ConsumerState<LockApp> with WidgetsBindingObserver {
  /// Unlocked vault locks itself after this long without a touch.
  static const _idleTimeout = Duration(seconds: 30);

  final _navigatorKey = GlobalKey<NavigatorState>();
  // True while the app isn't in the foreground (not for a picker).
  bool _obscured = false;
  Timer? _idleTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Restarts the idle countdown; called on every touch and on unlock.
  void _resetIdleTimer() {
    _idleTimer?.cancel();
    if (ref.read(sessionProvider) == null) return;
    _idleTimer = Timer(_idleTimeout, _onIdle);
  }

  static const _appChannel = MethodChannel('pinora/app');

  Future<void> _onIdle() async {
    // Picking/importing or watching a video isn't idle: check again later.
    if (ref.read(pickingProvider) || ref.read(videoPlayingProvider)) return _resetIdleTimer();
    await _lockAndClose();
  }

  /// Locks, then on Android closes the app and removes it from recent apps.
  /// iOS doesn't allow that; there the vault is locked and the snapshot covered.
  Future<void> _lockAndClose() async {
    await _lock();
    if (Platform.isAndroid) await _appChannel.invokeMethod('closeApp');
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final picking = ref.read(pickingProvider);
    // Hide the vault from the app-switcher snapshot as soon as we lose focus.
    setState(() => _obscured = state != AppLifecycleState.resumed && !picking);
    // In the background: lock right away so the data key isn't kept in memory,
    // and (Android) close so the app never shows in recent apps.
    if (state == AppLifecycleState.paused && !picking) _lockAndClose();
  }

  Future<void> _lock() async {
    _navigatorKey.currentState?.popUntil((r) => r.isFirst);
    await ref.read(sessionProvider.notifier).logout();
  }

  @override
  Widget build(BuildContext context) {
    final userId = ref.watch(sessionProvider);
    // Start the countdown on unlock, stop it on lock.
    ref.listen(sessionProvider, (_, _) => _resetIdleTimer());
    // Android closes Pinora as soon as it leaves the screen, except for pickers.
    if (Platform.isAndroid) {
      ref.listen(pickingProvider, (_, allow) => _appChannel.invokeMethod('setAllowBackground', allow));
    }
    return MaterialApp(
      title: 'Pinora',
      navigatorKey: _navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      // Any touch anywhere (screens, dialogs, sheets) counts as activity.
      builder: (_, child) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => _resetIdleTimer(),
        onPointerMove: (_) => _resetIdleTimer(),
        child: Stack(
          children: [
            ?child,
            if (_obscured) const Positioned.fill(child: _PrivacyCover()),
          ],
        ),
      ),
      home: userId == null ? const LockScreen() : GalleryScreen(onLogout: _lock),
    );
  }
}

/// Shown instead of the app while it's not in the foreground, so the
/// app-switcher snapshot (iOS) never contains vault contents.
class _PrivacyCover extends StatelessWidget {
  const _PrivacyCover();

  @override
  Widget build(BuildContext context) {
    return const DecoratedBox(
      decoration: BoxDecoration(gradient: AppColors.gradient),
      child: Center(child: Icon(Icons.lock_rounded, size: 72, color: Colors.white70)),
    );
  }
}
