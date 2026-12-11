<p align="center">
  <img src="src/assets/logo.svg" alt="LocalFlow" width="120" />
</p>

<h1 align="center">LocalFlow for Windows &amp; Linux</h1>

<p align="center">
  Free, open-source dictation for Windows and Linux. Hold a key, speak, let go — your words appear at the cursor in any app.<br/>
  The Windows and Linux edition of <a href="https://github.com/AnuragTummapudi/Localflow">LocalFlow</a>.
</p>

---

## What it is

LocalFlow turns your voice into clean text in any app. Transcription runs on your computer with local
models (Whisper, NVIDIA Parakeet, Cohere Transcribe), or with your own API key for a cloud provider.
There is no LocalFlow account and no LocalFlow cloud: nothing leaves your computer unless you add a
provider key yourself.

- **Local or bring-your-own-key** — on-device models, or your own OpenAI, Groq, Gemini, Anthropic,
  Mistral or AssemblyAI key. API keys are encrypted with the operating system's keystore.
- **Works everywhere you type** — pastes into the focused app, with native hotkeys on Windows and on
  Linux (X11, GNOME, KDE, Hyprland and other Wayland desktops).
- **Cleanup, notes and meetings** — optional AI cleanup of what you said, local notes, meeting
  transcription and a custom dictionary.

## Download

Get the installer, AppImage or `.deb` from the [latest release](https://github.com/AnuragTummapudi/Localflow/releases/latest).

| Platform          | Package                                |
| ----------------- | -------------------------------------- |
| Windows 10+ (x64) | `.exe` installer                       |
| Linux (x86-64)    | `.AppImage`, `.deb`                   |

The Mac app is a separate native app in the `main` branch of the same repository.

## Build from source

```bash
git clone -b windows-linux https://github.com/AnuragTummapudi/Localflow.git localflow-desktop
cd localflow-desktop
npm install
npm run dev
```

Requires Node.js 24 (see `.nvmrc`). Package with `npm run build:win` or `npm run build:linux`.
Run the checks with `npm test` and `npm run typecheck`.

Auto-update is off until LocalFlow publishes its own update feed (`src/updater.js`).

## Credits and license

LocalFlow for Windows &amp; Linux is built on **[OpenWhispr](https://github.com/OpenWhispr/openwhispr)**
by the OpenWhispr Team, used under the MIT License. LocalFlow removes OpenWhispr's accounts, hosted
cloud and paid plans, and rebrands the app; it is not affiliated with or endorsed by OpenWhispr.
The model catalog and some helper binaries are still downloaded from OpenWhispr's public GitHub
releases.

- License: [MIT](LICENSE) — OpenWhispr's copyright notice is kept alongside LocalFlow's.
- Third-party components and their licenses: [NOTICE.md](NOTICE.md).

Also built with [whisper.cpp](https://github.com/ggerganov/whisper.cpp),
[sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx), [llama.cpp](https://github.com/ggerganov/llama.cpp),
[Electron](https://www.electronjs.org/), [React](https://react.dev/) and
[shadcn/ui](https://ui.shadcn.com/).
