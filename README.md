<img src="docs/icon.png" width="96" alt="">

# Perch

Perch turns the notch on your Mac into a place for music, files, timers, calendar, clipboard and more than thirty small tools. It is free, and works on Macs without a notch too.

![Perch open, with weather, calendar, a timer and system load](docs/home.png)

## Download

**[Download Perch for Mac](https://github.com/Sreeman16/perch/releases/latest/download/Perch.dmg)**

You need a Mac with Apple silicon (M1 or later) and macOS 14 or later.

1. Open the download and drag Perch to Applications.
2. Open Perch. macOS says it can't check the app, because Perch isn't registered with Apple's paid developer program. Click Done.
3. Open System Settings, then Privacy & Security. Scroll down and click Open Anyway next to Perch.

You only do this once. After that, Perch tells you when there is a new version and updates itself if you agree.

Point at the notch to peek, and click to open it. Esc closes anything Perch has open.

## What it does

![All tools in Perch](docs/tools.png)

- Music: what's playing, lyrics, a volume for each app, and what you listened to
- Files: drop files on the notch and drag them out later, resize, convert, zip, AirDrop, or send to a phone with LocalSend
- Medicine: reminders that wait for an answer, how much is left, and a history you can print for your doctor
- Quick add: press ⌃⌥N and type “Call the bank tomorrow 4pm”. It goes to Todoist, Apple Reminders or Perch's own list
- Daily routine: paste your day with a time on each line, get a reminder for each thing, and keep it in step with Todoist
- Time: timers, Pomodoro, calendar, reminders, meeting alerts, world clock and screen time
- Text: clipboard history, snippets, notes, dictation, translation, and rewriting on your Mac
- Screen: screenshots with markup, long screenshots, magnifier, extra brightness, and brightness for external displays
- Windows and keys: place and switch windows, command search, app launcher, and a Hyper key
- System: battery, fans, devices, app updates and an uninstaller
- Developers: a small terminal, open ports, Xcode builds, Claude Code requests, and GitHub, Linear and Plane issues

![Files kept in the notch](docs/files.png)

Settings, Try It checks which features work on your Mac.

## Permissions

Perch asks for a permission only when you use something that needs it, and works without the rest.

- Accessibility: moving windows, snippets, and the volume and brightness keys
- Screen Recording: screenshots and the magnifier
- Calendar, Reminders, Camera, Microphone and Speech: the tools with those names

Fan speed and staying awake with the lid closed need a small helper that runs as administrator. Perch installs it only if you ask, and can remove it again.

## Privacy

Perch has no account, no ads and no tracking. Your files, clipboard, notes, medicines and speech stay on your Mac.

It goes online only for these:

- its own updates, from this page
- weather (Open-Meteo), lyrics (LRCLIB), stock prices (Yahoo Finance), and updates for your other apps
- web searches and links you open
- accounts you connect yourself, such as Todoist or GitHub, with keys kept in your Mac's keychain
- iCloud Drive, if you turn on syncing

## Build it yourself

You need Xcode 27 or later. There are no other dependencies.

```bash
./build.sh
```

```bash
./test.sh
```

The app ends up in `build/Perch.app`. The tests open and close the notch by themselves for a few seconds.

Code is in `Sources`, with one folder for each area and one file for each feature. `helper` has the fan helper and the part that reads what's playing.

Some features use parts of macOS that Apple doesn't document, so a macOS update can break them. If something stops working, please [open an issue](https://github.com/Sreeman16/perch/issues).

## License

[MIT](LICENSE)
