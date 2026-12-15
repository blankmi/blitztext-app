# Setup

## 1. Install

Either download the signed app from the [releases page](https://github.com/cmagnussen/blitztext-app/releases/latest), or build it:

```bash
brew install xcodegen
xcodebuild -downloadComponent MetalToolchain   # once; the local language model (MLX) needs it
git clone https://github.com/cmagnussen/blitztext-app.git
cd blitztext-app
./build.sh --install --run
```

The app is installed to `/Applications/Blitztext.app` and appears in the menu bar.

## 2. Permissions

- **Microphone:** to record.
- **Accessibility:** to paste into the app you are using. Without it, results stay on the clipboard.

If paste stops working after an update or rebuild, open **System Settings > Privacy & Security > Accessibility**, remove old Blitztext entries, add the current app and restart Blitztext.

## 3. Local Speech Model

Open **Settings > Modelle > Spracherkennung**, pick a model and load it once:

- **Parakeet Ultra** (recommended on Apple silicon): fast, 25 European languages, about 630 MB.
- **Cohere Transcribe 2 Nano** (Apple silicon only): 14 languages, about 585 MB. For meetings and live notes, choose it separately under **Meeting** (beta). Parakeet remains the default.
- **Whisper Large v3 Turbo / Small:** about 100 languages, slower.

After a macOS update the first dictation can take a few minutes while macOS prepares the model for the Neural Engine. Blitztext shows a hint; keep it running.

## 4. Writing Modes

Blitztext+, $%&! and :) need a language model:

- **Apple Intelligence** (macOS 26, turned on in System Settings): runs on your Mac. Nothing to configure.
- **Your own model provider** (optional): **Settings > Modelle > Modell-Anbieter**, choose a provider, paste your API key, test the connection.
- **Ollama or LM Studio:** start the server on this Mac. Under **Modelle > Lokaler Modell-Server**, choose the server, check the port, select a model and click **Verbindung testen**. Under **KI-Modi > Gerät zuerst**, select the server under **Auf diesem Mac**. Check [forwarding settings](privacy.md#when-data-leaves-your-mac) first.

Under **Modi**, each custom mode can choose its own model and whether to include text around the cursor, even when the global context setting is off.

## 5. Shortcuts

`fn` shortcuts only work on Apple keyboards. For other keyboards set your own shortcut per mode in **Settings > Modi** (e.g. `⌃⌥D` or `F13`). You can reassign or remove an `fn` combination here. A registered custom shortcut takes precedence until you remove it. `fn` itself cannot be part of an own shortcut.

**Halten:** hold to record, release to process. **Drücken:** press to start, press again or `Esc` to stop.
