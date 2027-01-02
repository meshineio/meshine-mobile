# Development and platform setup

Use Flutter 3.41 or newer with Dart satisfying `pubspec.yaml` (currently
`^3.10.7`). CI pins Flutter 3.47.7. Install dependencies with:

```sh
flutter pub get
```

## Native runtime

The app installs `xconn` from pub.dev. Its Dart build hook downloads, verifies,
and bundles the native runtime, so builds don't need an
XConn source checkout. The [app runtime](../README.md#runtime-apps) is compiled from Rust. The first build needs access to
GitHub Releases; subsequent builds can reuse the verified cache.

This app is for Android and iOS, on phones and tablets. The desktop apps live in
[DeskConn Desktop](https://github.com/xconnio/deskconn-desktop), and the browser
client is [DeskConn Web](https://github.com/xconnio/deskconn-web). Other native
targets require a matching library configured with XConn's `native_library`
build-hook override; see the [package documentation](https://pub.dev/packages/xconn).

## Android

Install the Android SDK and a Gradle-compatible JDK; CI uses Java 17. The app
build targets ARM64 only, matching the bundled native runtime.

```sh
flutter run -d DEVICE_ID
flutter build apk --release --no-tree-shake-icons --target-platform android-arm64
```

The APK is written to `build/app/outputs/flutter-apk/app-release.apk`.
When `android/key.properties` is absent, release builds use the debug signing
configuration. Distribution builds require your release keystore and its
`storeFile`, `storePassword`, `keyAlias`, and `keyPassword` settings in that file.
The Android release workflow obtains these values from repository secrets.

The project includes Firebase configuration for its existing application ID.
A separately branded deployment needs matching Firebase configuration and
platform application identifiers.

## Backend configuration

The app defaults to the hosted DeskConn deployment. Connection endpoints, realms,
and registration identity are defined in `lib/core/constants.dart`; they are
compiled into the app, rather than loaded from a `.env` file.

To build against another router, such as staging, pass an XConn URL. The default
`xconn://api.deskconn.com` uses port 443 and tries QUIC with Yamux over TLS
as the TCP fallback. Users can limit it to QUIC or Yamux in Settings > Connection,
which replaces the URL's scheme. Include a port for a router on a different port.

```sh
flutter run --dart-define=DESKCONN_ROUTER=xconn://staging-api.deskconn.com
flutter build apk --dart-define=DESKCONN_ROUTER=xconn://staging-api.deskconn.com
```

For self-hosting, update the other values to match your Hub and management
deployment before building. The registration identity is shipped to clients and must have
only the permissions intended for registration. XConn verifies the server
certificate against the platform's trusted roots.

Standalone sign-in connects over QUIC and accepts only the certificate whose SHA-256
fingerprint the user entered, so a standalone machine can use a self-signed certificate.
