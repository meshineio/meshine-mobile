# DeskConn Mobile

Mobile client for [DeskConn](https://github.com/xconnio/deskconn).
Access your computers, open terminals, transfer files, and use remote apps from
your phone.

## Capabilities

- **Terminals:** open interactive shells on your machines.
- **Files:** browse, edit, share, upload, and download remote files.
- **Remote controls:** use supported machine apps for screen locking,
  brightness, screenshots, audio, and media playback.
- **Port forwarding:** reach a machine's TCP ports locally or expose local ports
  to the machine.
- **VPN on Android:** route the phone's traffic through a machine acting as an
  exit node. This feature requires a direct connection.
- **Accounts and access:** sign in, manage devices, and manage machine sharing.

Available tools depend on the machine's operating system and enabled apps.

## How it connects

Built with Flutter and [XConn](https://github.com/xconnio/xconn), the app attempts
a direct peer-to-peer connection by default. After two consecutive failed direct
attempts, it falls back to the Hub's routed connection.

```mermaid
flowchart LR
    M["Mobile app"]
    H["DeskConn Hub<br/>Relay router"]
    D["Machine daemon"]

    M <-->|"Routed fallback and signaling"| H
    H <--> D
    M <-->|"Preferred direct connection"| D
```

Direct connections currently use WebRTC; routed connections use QUIC. Files,
terminals, and TCP forwarding work over either path. Settings can disable P2P,
and machine status controls let you retry a direct connection or choose routing.

## Getting started

Create an account in the app or at [web.deskconn.com](https://web.deskconn.com).
Install DeskConn on a computer and attach it to the account, then select the
machine in the app. See the [DeskConn setup guide](https://github.com/xconnio/deskconn#getting-started).

## Local development

Use Flutter 3.41 or newer with a compatible Dart SDK; CI uses Flutter 3.47.7.
Android development also requires the Android SDK and a compatible JDK.

```sh
flutter pub get
flutter devices
flutter run -d DEVICE_ID
```

XConn is installed from pub.dev with an automatic native-library download.
A Rust toolchain and sibling XConn checkout are not needed for normal builds.
See [platform setup](docs/development.md) for supported native targets
and self-hosted configuration.

## Build and checks

```sh
make check-format
make lint
make test
make build-apk
```

The ARM64 APK is written to
`build/app/outputs/flutter-apk/app-release.apk`. See
[Android build and signing](docs/development.md#android) before distributing it,
and [testing](docs/testing.md) for backend interoperability tests.

## Runtime apps

The build flag opens manifests that declare `uses` in the shared runtime.
Other manifests use the existing renderer. Each runtime app requires one
enabled app that provides its services. The client has no code for either
app. It asks for permission, naming whether the app can only read or also
make changes, and checks the desktop's current app list before every read
and write. Backgrounding or closing the screen ends the approval.

The desktop needs a Meshine version that lists `uses`. To try it, create
a screen that shows the processes using the most memory.

Create a directory containing this `app.yaml` and a `main.yaml` made by putting
`id: main` on its own line before the contents of
[system.yaml](https://github.com/meshineio/meshine-app-runtime/blob/c90910ce87c945626261772f266e69a1192d169d/examples/runtime/system.yaml).

```yaml
app: {id: processes, name: Processes}
api: {key_exchange: com.deskconn.key.exchange}
requires: [resource-monitor]
uses: {system: io.meshine.system/1}
entry_screen: main
screens: [main.yaml]
```

Run `desk app register <machine> <directory>` as an owner or admin and open
**Processes** in the client. Remove it with
`desk app unregister <machine> processes`.
Close and reopen the panel after replacing its registered manifest.

Run `flutter pub get` first. The build script requires Python 3 and Rust.
For Android arm64, set `ANDROID_NDK_HOME` to the NDK directory.

```sh
rustup target add aarch64-linux-android
flutter run --dart-define=MESHINE_RUNTIME=true
```

Gradle builds the pinned Rust library automatically for flagged builds.
The Play Store workflow enables the runtime only on the internal track.

For a physical iOS device on macOS, use `rustup target add aarch64-apple-ios`
and `sh tool/build-runtime.sh ios` before the same Flutter command. Remove
`ios/Flutter/Runtime.xcconfig` before building for the simulator. Xcode rebuilds the library for flagged builds.

Run the native widget test on Linux with mock desktop calls.

```sh
sh tool/build-runtime.sh test
flutter test --dart-define=MESHINE_RUNTIME_LIBRARY="$PWD/build/meshine-runtime/debug/libmeshine_runtime.so" integration/runtime_app_test.dart
```

Remote Control's `manifests` directory has writable volume and brightness screens.
