# Orecchino

Orecchino listens for drone Remote ID broadcasts over Wi-Fi and Bluetooth and shows the detections on a map. The receiver firmware runs on five boards, including the Seeed SenseCAP Indicator. The apps show detections from a receiver over USB or Bluetooth LE.

## Download and install

[GitHub Releases](https://github.com/meulemans/orecchino-esp32/releases) has versioned app and firmware downloads, the complete project with Windows x64 app, and SHA-256 checksums. The green **Code → Download ZIP** button downloads the current source tree. The [previous project ZIP](Orecchino-volledig-project-Windows-x64.zip) is also available for reference.

| Platform | Start here |
| --- | --- |
| Windows 10/11 x64 | Extract the Windows ZIP, open `Orecchino.exe` and plug in the receiver over USB. Windows may ask you to install WebView2. [Setup and troubleshooting](app-windows/README.md) |
| macOS 14+ | Open the macOS app and plug in the receiver over USB. [Setup and troubleshooting](app/README.md) |
| Android | Build a signed APK with `mobile/tool/build_android.ps1` on Windows or follow the Flutter build guide. Pair the receiver in the app. [Android build and permissions](mobile/README.md#building) |
| iOS 16+ | Build and sign with Xcode, then pair the receiver in the app. [iOS build and permissions](mobile/README.md#building) |
| ESP32 receivers | Identify your exact board and follow its flash instructions. [Hardware and firmware](docs/hardware.md) |

Windows and macOS have a simulation mode for trying the interface before connecting a receiver.

## App features

| Feature | Windows | macOS | Android | iOS |
| --- | --- | --- | --- | --- |
| Receiver connection | USB | USB | Bluetooth LE | Bluetooth LE |
| Live Remote ID map and ADS-B traffic | Yes | Yes | Yes | Yes |
| Belgian Droneguide zones through 500 ft AGL | Yes | Yes | Yes | Yes |
| Send offline map tiles to SenseCAP or T5 | Yes | Yes | — | — |
| Send live detections to ATAK over UDP | Yes | Yes | — | — |

Use the Droneguide **Active only** option to display zones with confirmed activity. For online updates, enable automatic fetching if you have permission to use the Droneguide API. JSON or GeoJSON imports are also supported. [Official Droneguide map](https://map.droneguide.be/)

## Receiver boards

| Board | USB | Bluetooth LE | On-device offline map | On-device online ADS-B |
| --- | --- | --- | --- | --- |
| [Seeed XIAO ESP32-C3](docs/hardware.md#usb-receiver--firmwareorecchino_fw) | Yes | Yes | — | — |
| [Seeed SenseCAP Indicator](docs/hardware.md#touch-console--firmwareorecchino_sensecap) | Yes | Yes | Yes | — |
| [LilyGO T-Embed CC1101](docs/hardware.md#handheld--firmwareorecchino_tembed) | Yes | Yes | — | — |
| [LilyGO T5 E-Paper S3 Pro](docs/hardware.md#e-paper-board--firmwareorecchino_t5epd) | Yes | Yes | Yes | Yes |
| [Waveshare ESP32-C6-Touch-AMOLED-1.8](docs/hardware.md#pocket-amoled--firmwareorecchino_amoled) | Yes | Yes | — | — |

![SenseCAP console and app showing simulated detections](docs/screens.png)

## Development

- [Builds, test suites and release checks](docs/development.md)
- [Receiver pairing, flash instructions and offline maps](docs/hardware.md)
- [USB and Bluetooth LE messages and commands](docs/receiver-protocol.md)

Orecchino is licensed under GPL-3.0-or-later. [License](LICENSE) · [Third-party components and map attribution](THIRD_PARTY.md)
