# How to Pair the iPhone Companion

The iPhone companion app relays voice, calls, results, and agent approvals to your Mac. Your Mac stores all tasks, memory, and agent sessions.

## Prerequisites

- **Xcode 26** on macOS 26 or later
- An **iPhone running iOS 26** on the same local network or Tailscale tailnet as your Mac
- `Darvis.app` running on your Mac with **Local Network** permission granted

## 1. Install the iPhone App

1. Open `src/iOS/Darvis.xcodeproj` in Xcode.
2. Select your Apple Developer team under **Signing & Capabilities**.
3. Select your iPhone as the run destination and click **Run** (⌘R).

To test the iPhone UI on the iOS Simulator from the command line:

```sh
xcodebuild -project src/iOS/Darvis.xcodeproj -scheme Darvis -sdk iphonesimulator
```

## 2. Pair the iPhone with Your Mac

1. On your Mac, open **Settings → 연결 → 휴대폰 연결** (Phone Link).
2. Enable phone pairing to display the `DARVIS1:` QR code.
3. On your iPhone, open Darvis and tap **맥과 연결** (Connect to Mac).
4. Scan the QR code on the Mac screen.

<p align="center">
  <img src="../../src/Sources/DarvisUI/Guide/phone-guide-1.jpg" alt="iPhone guide step 1: scanning the Mac pairing QR code" width="38%" />
</p>

## 3. Daily iPhone Workflows

Once paired, you can use four main workflows from your iPhone (`src/Sources/DarvisUI/PhoneUsageGuide.swift`):

| Workflow | How to Use It |
|---|---|
| **Push-to-talk** | Hold the bottom microphone button, speak your request, and release to send. The Mac executes the work and sends the answer back. |
| **Voice call** | Tap the top phone button to start a call. Calls continue even when the iPhone screen locks. |
| **Answer coding agents** | When Claude Code or Codex asks a question or requests approval, tap the notification and reply with a single option or approval button. |
| **Desk stand mode** | Rotate the iPhone to landscape to display Darvis's face. Press and hold anywhere on the screen to talk; release to send. |

<p align="center">
  <img src="../../src/Sources/DarvisUI/Guide/phone-guide-2.jpg" alt="iPhone guide step 2: push-to-talk with microphone button" width="23%" />
  &nbsp;
  <img src="../../src/Sources/DarvisUI/Guide/phone-guide-3.jpg" alt="iPhone guide step 3: hands-free voice call even while locked" width="23%" />
  &nbsp;
  <img src="../../src/Sources/DarvisUI/Guide/phone-guide-4.jpg" alt="iPhone guide step 4: answering Claude Code and Codex notifications" width="23%" />
  &nbsp;
  <img src="../../src/Sources/DarvisUI/Guide/phone-guide-5.jpg" alt="iPhone guide step 5: landscape desk stand mode" width="23%" />
</p>

## Security and Privacy Guarantees

- **Encrypted local transport**: Direct Mac–iPhone connections use **TLS 1.2 Pre-Shared Key** (`0xCCAC`, ChaCha20-Poly1305 PSK) authenticated with the 32-byte random secret and UUID encoded in the `DARVIS1:` QR payload (`src/Sources/DarvisCore/Pairing.swift`, `PairedTransport.swift`).
- **Private host restriction**: `PairingEndpoint` accepts only `localhost`, `.local` Bonjour hosts, and private IPv4 addresses (including Tailscale `utun` interfaces).
- **Secret filtering before sync**: Every task field sent to the phone passes through `PhoneTaskFilter` and `SecretText.Strict` (`src/Sources/DarvisHost/PhoneTaskFilter.swift`), which scrubs credentials and sensitive URLs before transmission.
