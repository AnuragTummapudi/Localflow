<p align="center">
  <img src="assets/icon.png" width="96" height="96" alt="LocalFlow icon" />
</p>

<h1 align="center">LocalFlow</h1>

<p align="center">
  <strong>Hold a key, speak, let go. Your words appear wherever you're typing.</strong><br>
  Free, open-source dictation for Mac, Windows and Linux. On-device by default.
</p>

<p align="center">
  <a href="https://github.com/AnuragTummapudi/Localflow/releases/latest"><img src="https://img.shields.io/github/v/release/AnuragTummapudi/Localflow?label=release&color=2F4CDD" alt="Latest release" /></a>
  <a href="https://github.com/AnuragTummapudi/Localflow/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/AnuragTummapudi/Localflow/ci.yml?branch=main&label=CI" alt="CI status" /></a>
  <img src="https://img.shields.io/badge/platform-macOS%20%7C%20Windows%20%7C%20Linux-555" alt="macOS, Windows and Linux" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-2F4CDD" alt="MIT License" /></a>
</p>

<p align="center">
  <a href="https://localflow.in">Website</a> ·
  <a href="#install">Install</a> ·
  <a href="#usage">Usage</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="#development">Development</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

<img src="assets/banner.png" alt="LocalFlow's History window beside the words: Speak. It's written." />

## Why LocalFlow

- **Works in any app.** Dictate into your editor, browser, chat or terminal. The text lands at your cursor.
- **Private by default.** Speech is transcribed on your Mac. No account, no telemetry, no subscription.
- **Your choice of engine.** Apple Speech, local Parakeet or Whisper models, or your own Groq, OpenAI, Gemini or Sarvam key.
- **Clean text, not a transcript.** Filler words and false starts are removed, and formatting adapts to the app you're in.
- **Learns your words.** Fix a name once and LocalFlow remembers it.

## Install

| Platform | Download | Requirements |
|---|---|---|
| **macOS** | [LocalFlow.dmg](https://github.com/AnuragTummapudi/Localflow/releases/latest/download/LocalFlow.dmg) | macOS 14 or later, Apple Silicon or Intel |
| **Windows** | [LocalFlow-Setup.exe](https://github.com/AnuragTummapudi/Localflow/releases/latest/download/LocalFlow-Setup.exe) | Windows 10 or later, x64 |
| **Linux** | [AppImage](https://github.com/AnuragTummapudi/Localflow/releases/latest/download/LocalFlow.AppImage) · [.deb](https://github.com/AnuragTummapudi/Localflow/releases/latest/download/LocalFlow.deb) | x86-64 |

> [!NOTE]
> These builds aren't signed by Apple or Microsoft yet, so your system will warn you the first time.
> **macOS:** try to open LocalFlow, then choose **System Settings → Privacy & Security → Open Anyway**.
> **Windows:** choose **More info → Run anyway**.

On a Mac, LocalFlow asks for two permissions: **Microphone**, to hear you while you dictate, and **Accessibility**, to insert text into other apps.

The rest of this page covers the Mac app. The Windows and Linux edition has [its own README](https://github.com/AnuragTummapudi/Localflow/tree/windows-linux#readme).

## Usage

| To do this | Do this |
|---|---|
| Dictate | Hold <kbd>Right Option</kbd> (or <kbd>Fn</kbd>, set in Settings), speak, release |
| Dictate hands-free | Double-tap the key; tap once to finish |
| Cancel | Press <kbd>Esc</kbd> (hands-free offers **Undo**) |
| Polish selected text | <kbd>⌥</kbd> <kbd>1</kbd> |
| Turn rough notes into a structured prompt | <kbd>⌥</kbd> <kbd>2</kbd> |

No Fn or Right Option key? Choose **Start Dictation** in the menu bar. A recording can run up to 10 minutes on-device.

### Voice commands

Say a command on its own while dictating. Anything that isn't clearly a command is typed. Turn commands off in **Settings → Command Mode**.

| Say | Result |
|---|---|
| `open Safari` · `switch to Notes` · `quit Slack` | Opens, switches to or quits an app |
| `open github.com` | Opens a website |
| `search rust async on GitHub` | Searches Google, YouTube, GitHub, Reddit, Amazon and more |
| `play Midnight City on Spotify` | Shows the song in Spotify |
| `pause Spotify` · `resume Spotify` · `next Spotify track` | Controls playback |
| `mute` · `unmute` · `sleep display` · `lock it` | Controls your Mac |

### Speech engines

Choose one in **Settings → Speech & AI**.

| Engine | Runs | Notes |
|---|---|---|
| **Apple Speech** | On your Mac | macOS 26 or later |
| **Parakeet** | On your Mac | Apple Silicon; one-time download |
| **Whisper** | On your Mac | Apple Silicon or Intel; one-time download |
| **Groq, OpenAI, Gemini** | Cloud, your key | About 6 minutes per recording |
| **Sarvam** | Cloud, your key | English and 22 Indian languages; 30 seconds per recording |

Smart Polish has its own setting: Apple Intelligence on your Mac, or Groq, OpenAI, Claude, Gemini or Sarvam with your key.

## Privacy

Nothing you say leaves your Mac unless you turn on a cloud provider.

- **Cloud is opt-in.** Cloud dictation sends only that recording, and Smart Polish only the text you selected, straight to the provider you chose.
- **Keys stay in your Keychain.** They are sent only to their own provider.
- **No tracking.** No analytics and no crash reporting.
- **A hard off switch.** The network block in **Settings → Privacy & Data** stops every cloud request.
- **Corrections stay local.** After a paste, LocalFlow can read that field for up to 30 seconds to learn your fixes. It stores only the learned word, and you can turn this off.

Found a security problem? See [SECURITY.md](SECURITY.md).

## Mac updates

In a signed release with updates enabled, choose **Check for Updates…** at the bottom of Settings or in the LocalFlow app menu. If an update is available, confirm the install to replace LocalFlow and reopen it. An active dictation finishes before the restart. If your current build has no updater, download the first update-enabled DMG and replace the app in Applications.

## Development

You need macOS 14 or later and Xcode 26 or later.

```sh
git clone https://github.com/AnuragTummapudi/Localflow.git
cd Localflow
swift test                  # run the tests
open LocalFlow.xcodeproj    # build and run the app
./Scripts/build-dmg.sh      # package dist/LocalFlow.dmg
```

For an update-enabled release, configure the Developer ID and notarization secrets in the release workflow. Generate a separate [Sparkle signing key](https://sparkle-project.org/documentation/) and keep a backup. Set the repository variable `SPARKLE_PUBLIC_ED_KEY` to the public key and the Actions secret `SPARKLE_PRIVATE_ED_KEY` to the exported private key. Bump both `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` before tagging. The release workflow attaches the signed appcast beside the DMG. The installer-attach workflow promotes that release to Latest after all installers are attached.

| Folder | What's inside |
|---|---|
| `App/` | Menu bar, overlay, settings, and the dictation session |
| `Core/` | Audio capture, hotkeys, model downloads, text insertion |
| `Engines/` | Apple Speech, Parakeet, Whisper, cloud providers |
| `Features/` | Voice commands, formatting, speech cleanup, privacy |
| `Shared/` | Settings, history, dictionary, Keychain |
| `Tests/` | Unit and integration tests |

The Windows and Linux app lives on the [`windows-linux`](https://github.com/AnuragTummapudi/Localflow/tree/windows-linux) branch.

## Contributing

Bug reports and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE). The Windows and Linux edition is built on [OpenWhispr](https://github.com/OpenWhispr/openwhispr), also MIT. Local speech models run on [FluidAudio](https://github.com/FluidInference/FluidAudio) and [WhisperKit](https://github.com/argmaxinc/WhisperKit).
