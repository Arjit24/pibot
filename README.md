# pibot

A personal bot running on a Raspberry Pi, for fun.

This is the iPhone app for Nori, a character that lives on the Pi. The Pi does the thinking and draws
the page. The app shows it full screen, keeps the screen on, and speaks with the iPhone's own voices.

- **Settings:** hold two fingers on the screen. Choose a voice there, or change the Pi's address
  (`http://aibox.local:8095` unless you change it).
- **Build:** Actions > Build Nori > Run workflow. It never runs by itself. The app file, `Nori.ipa`,
  is kept for one day.
- **Install:** the app isn't signed with an Apple account, so it needs a jailbroken iPhone on iOS 16
  or later.

| File | What it does |
|---|---|
| `App/NoriViewController.swift` | Shows the page and finds the Pi again if it goes away |
| `App/Speaker.swift` | Speaks with the iPhone's voices |
| `App/bridge.js` | Hands the page's speech to the app, so the Pi's page needs no changes |
| `App/SettingsViewController.swift` | The settings screen |
| `build.sh` | Turns the code into `Nori.ipa` |
