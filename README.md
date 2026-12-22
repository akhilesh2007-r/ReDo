# ReDo — Offline AMOLED PDF & Audiobook Reader

![Flutter](https://img.shields.io/badge/Flutter-3.x-38BDF8?style=for-the-badge&logo=flutter&logoColor=white)
![Platform](https://img.shields.io/badge/Platform-Android-000000?style=for-the-badge&logo=android&logoColor=38BDF8)
![Offline TTS](https://img.shields.io/badge/TTS-100%25%20Offline-181818?style=for-the-badge)
![Theme](https://img.shields.io/badge/UI-Pure%20AMOLED-000000?style=for-the-badge)

A clean, distraction-free, 100% offline PDF reader built with **Flutter**, featuring on-device neural Text-to-Speech (TTS), gapless lookahead buffering, and continuous sentence highlighting.

---

## Why I Built ReDo

Most PDF-to-speech apps on the Play Store come with frustrating limitations:
* **Intrusive Ads:** Constant banner and interstitial ads that ruin reading focus.
* **Server-Based TTS Limits:** Relying on cloud servers introduces daily listening quotas, strict paywalls, and internet requirements.
* **Harsh Reading Modes:** Poor contrast and blinding white backgrounds during night reading.

**ReDo** solves these issues by running completely **offline on your device**—zero ads, zero tracking, zero subscriptions, and unlimited listening.

---

## Key Features

* **100% Offline Neural TTS:** Powered by `sherpa_onnx` and `flutter_tts` for crisp, natural narration without an internet connection.
  * **Voice I** (`en-IN` built-in Indian English)
  * **Claire** (`sherpa_onnx` VITS)
  * **Thomas** (`sherpa_onnx` VCTK)
* **Gapless Lookahead Buffering:** Pre-synthesizes upcoming sentences in the background (`numThreads: 4`) for smooth, natural transitions with configurable pauses.
* **Continuous Line Highlighting:** Merges word bounding boxes into clean, translucent horizontal bars so you can follow along effortlessly without visual clutter.
* **Pure AMOLED UI:** Designed with a `#000000` pure black background, elevated dark cards, and refreshing **Sky Blue (`#38BDF8`)** accents.
* **Reading Modes:** Switch instantly between **Normal**, **Dark (Warm Inverted)**, and **Sepia** modes.
* **Smart Audio Controls:** Floating speed pill (`0.75x` – `2.0x`), auto-scroll with manual pause, **Follow Audio** button, and a built-in **Voice Tester**.
* **Storage Management:** Proper backend deletion of removed books (with confirmation dialog), orphaned file cleanup, and a one-tap **Clear Audio Cache** option.

---

## Tech Stack

* **Framework:** Flutter (Dart)
* **Offline TTS Engines:** `sherpa_onnx`, `flutter_tts`
* **State & Storage:** Local app directories & `shared_preferences`
* **Target Device:** Optimized for AMOLED Android devices (tested on Nothing CMF Phone 1)

---

## Getting Started

```bash
git clone https://github.com/akhilesh2007-r/ReDo.git
cd ReDo
flutter pub get
flutter run
```
