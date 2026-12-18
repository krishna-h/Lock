import 'package:flutter_riverpod/flutter_riverpod.dart';

/// True while the camera/gallery picker is open or picked items are being
/// encrypted, so auto-lock (background and idle) is skipped.
final pickingProvider = StateProvider<bool>((ref) => false);

/// True while a video is playing, so watching it doesn't count as idle.
final videoPlayingProvider = StateProvider<bool>((ref) => false);
