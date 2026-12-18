# Pinora

**A private, PIN-protected vault for your photos and videos.** Everything you add is encrypted on the device: no account, no cloud, no internet needed.

Built with Flutter for Android and iOS.

## Features

### Privacy & security
- **6-digit PIN**, set once. There is one user per device and no way to create a second one.
- **AES-256-GCM encryption** for every photo, video, thumbnail and record. Files on disk are unreadable without the PIN.
- **The PIN protects the key.** The data key is wrapped with a key derived from the PIN (PBKDF2 + HKDF) together with a device secret kept in the Android Keystore or iOS Keychain. The PIN itself is never stored.
- **Brute-force protection:** after every 5 wrong PINs the app locks you out for 30 s, then 5 min, 30 min and 1 h. The lockout survives restarts.
- **Auto-lock** after 30 seconds without a touch, and immediately when you leave the app.
- **Gone from recent apps:** on Android the app closes itself and is removed from recents when it locks.
- **Blocks screenshots and screen recording** (Android), and hides the app-switcher preview behind a cover.
- **Invisible PIN** (optional): no dots, ripples or vibration while you type.
- **No leftovers:** decrypted data is wiped from memory and temp files on lock, and Android backup is disabled.

### Media
- **Add photos and videos** from an in-app gallery picker, newest first, which updates live when new photos arrive, or take a photo with the camera.
- **Originals kept** at full resolution with no re-compression. Live photos and motion photos keep their clip.
- **Viewer:** swipe between items, pinch or double-tap to zoom, hold a live photo to play it, full video player controls.
- **Save to gallery:** export a decrypted copy back to the phone, after a warning that the copy isn't encrypted.
- **Delete** items from the vault.

### Account
- **Change PIN:** asks for the current PIN first. Only the key is re-wrapped, so no media has to be re-encrypted.
- **Logout** from the ☰ menu.

## Tech stack

| Area | Packages |
|---|---|
| UI / state | Flutter, Riverpod |
| Encryption | `cryptography` (AES-GCM, PBKDF2, HKDF), `flutter_secure_storage` |
| Storage | Hive (encrypted boxes) |
| Media | `photo_manager`, `image_picker`, `video_player` |

## Project structure

```
lib/
  main.dart                  app root, auto-lock, privacy cover
  providers/                 session, media list, picking state
  services/
    crypto_service.dart      AES-GCM chunked file encryption
    key_vault.dart           PIN → key wrapping, secure storage
    user_service.dart        single user, unlock, lockouts, change PIN
    media_service.dart       save / decrypt / export media
    storage.dart             Hive setup
  screens/                   lock, gallery, picker, viewer
test/                        unit tests (encryption)
.github/workflows/ci.yml     CI/CD
```

## Build & run

```bash
flutter pub get
flutter run
```

Small release APK (about 17 MB):

```bash
flutter build apk --release --split-per-abi --target-platform android-arm64 --obfuscate --split-debug-info=build/symbols
```

Tests:

```bash
flutter test
```

## CI/CD

GitHub Actions ([ci.yml](.github/workflows/ci.yml)):
- **On every push or pull request:** analyze, test, and build the APK.
- **On a `v*` tag** (for example `v1.0.1`): build a release APK signed with your key and publish it as a GitHub Release.

Signing comes from four repository secrets: `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD`. Locally, the build uses `android/key.properties` if it exists, and the debug key otherwise.

## Important

- **Uninstalling the app deletes the vault.** The data and its keys exist only on this device. Export anything you want to keep before uninstalling.
- **A forgotten PIN cannot be recovered.** There is no backdoor and no reset that keeps the data.
- The Android package id stays `com.oneinsure.lock`, so existing installs keep their data when updated.
