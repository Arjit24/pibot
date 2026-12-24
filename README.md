# pibot

A personal bot running on a Raspberry Pi, for fun.

This is the iPhone app for it. The Pi does the thinking and draws the page. The app shows it full screen,
keeps the screen on, and does everything that needs a phone. None of it needs the internet:

- **Hold to talk.** Apple's own recognition if it works offline on this phone, otherwise a small model inside the app.
- **Voices.** The iPhone's own, or "Bubbly", which the app makes itself.
- **Point and read.** The camera reads a letter, label or recipe. PDFs too, also scanned ones.
- **Alarms and reminders** that ring from the phone, even when the Pi is off.
- **Rain, lullabies and animal sounds**, with a sleep timer and a limit on the loudness.
- **Small things:** a dim screen at night, a buzz, sharing, and eyes that follow your face (off unless you turn it on).

Pictures, sound and what you say stay on the phone. Only the resulting text goes to the Pi, over home Wi-Fi.

- **Settings:** hold two fingers on the screen. Choose a voice there, how it listens, or change the Pi's address
  (`http://aibox.local:8095` unless you change it).
- **Build:** Actions > Build Pibot > Run workflow. It never runs by itself. The app file, `Pibot.ipa`,
  is kept for one day. Tick "Test" to run the app's self-test in a simulator instead.
- **Install:** the app isn't signed with an Apple account, so it needs a jailbroken iPhone on iOS 16
  or later.

| File | What it does |
|---|---|
| `App/PibotViewController.swift` | Shows the page, finds the Pi again if it goes away, and answers what the page asks for |
| `App/bridge.js` | Puts `pibotApp` in the page: `pibotApp.ask('camera.read')`, `pibotApp.on('alarm', ...)` |
| `App/Listener.swift` | Hold to talk |
| `App/Speaker.swift`, `App/NaturalVoice.swift` | Speaking |
| `App/OfflineSpeech.swift`, `App/Speech.c` | The speech models inside the app |
| `App/TextReader.swift`, `App/CameraViewController.swift` | Reading photos, PDFs and scans |
| `App/Alarms.swift`, `App/RingView.swift` | Timers and reminders |
| `App/SoundPlayer.swift`, `App/Session.swift` | Sounds, the loudness limit and the sleep timer |
| `App/FaceWatcher.swift`, `App/Phone.swift` | Face following, brightness, buzz and sharing |
| `App/SettingsViewController.swift` | The settings screen |
| `App/SelfTest.swift`, `Test/`, `test.sh` | The self-test. Not part of the real app |
| `parts.sh` | Gets the speech library and models, and checks them |
| `build.sh` | Turns the code into `Pibot.ipa` |

## Thanks to

- [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) (Apache 2.0), with [ONNX Runtime](https://github.com/microsoft/onnxruntime) (MIT)
  and [eSpeak NG](https://github.com/espeak-ng/espeak-ng) (GPL 3.0).
- [Moonshine](https://github.com/moonshine-ai/moonshine) tiny, which turns speech into text (MIT).
- The "Bubbly" voice is [Piper](https://github.com/rhasspy/piper)'s `hfc_female`, trained on the
  [Hi-Fi-CAPTAIN](https://ast-astrec.nict.go.jp/en/release/hi-fi-captain/) recordings (CC BY-NC-SA 4.0: not for commercial use).

These are downloaded while building, not stored here.
