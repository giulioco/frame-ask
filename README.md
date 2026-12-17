# Frame Ask

Tap your [Brilliant Labs Frame](https://brilliant.xyz) glasses, and Claude tells you about what you're looking at, right in the lens.

Frame Ask is an open-source iPhone app plus a small Lua script that runs on the glasses. It needs only your phone: no laptop and no server.

```
tap glasses ──▶ Frame takes a photo ──Bluetooth──▶ iPhone ──HTTPS──▶ Claude API
                                                                      │
lens shows the answer ◀──────────Bluetooth─────── iPhone ◀── answer ──┘
```

> **Status: early prototype.** The Bluetooth protocol follows Brilliant Labs' docs and Python SDK, but it hasn't been tested much on real glasses yet. Bug reports and pull requests are welcome.

## What it does

- **Tap the glasses** to take a photo and ask your question (by default, "What am I looking at?"). The lens shows *Looking...*, then *Thinking...*, then the answer.
- **Tap again** to see the next page of a long answer. A tap on the last page dismisses it. Answers also disappear on their own after 30 s.
- **Ask anything.** Change the question in Settings, for example: *"Translate any text into English"*, *"Estimate the calories in this food"*, *"What plant is this and how do I care for it?"*.
- **Pick a model:** Claude Opus 5.5 (default), Sonnet 5.5, or Haiku 5.5 (fastest and cheapest).
- **Works with your phone in your pocket.** The app keeps its Bluetooth connection in the background and reconnects on its own when the glasses wake up.
- **History.** Each photo and answer is listed in the app for this session.
- **Saves battery.** After 5 minutes with no taps, the glasses go into deep sleep. A tap wakes them up.

## Requirements

- Brilliant Labs **Frame** glasses (not Halo)
- An iPhone on iOS 17 or later, and a Mac with Xcode to install the app
- An **Anthropic API key** from [console.anthropic.com](https://console.anthropic.com/settings/keys). Each tap is one API call, billed to your API account; a Claude.ai subscription doesn't cover API use. With Haiku a tap costs a fraction of a cent; Opus costs more.

## Install

1. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). This is only needed if you change `project.yml`, since the generated project is committed.
2. Open `FrameAsk.xcodeproj` in Xcode.
3. Under **Signing & Capabilities**, choose your team and change the bundle identifier to one of your own (for example `com.yourname.frameask`).
4. Plug in your iPhone and press **Run**.
5. In the app, open **Settings**, paste your API key, and tap **Done**.
6. Put on the glasses and tap them to wake them. The app finds them, asks iOS to pair, and installs its script on the glasses on its own.

With a free Apple developer account, the app expires after 7 days and you have to run it from Xcode again. A paid account makes that one year.

## How it works

**On the glasses** ([`FrameAsk/Lua/main.lua`](FrameAsk/Lua/main.lua)): the app uploads this as `main.lua`, so it runs whenever Frame starts. A loop keeps the camera's auto-exposure tuned. A tap captures a 512×512 JPEG and streams it to the phone in Bluetooth-sized chunks. The script then draws whatever text the phone sends back.

**On the phone:**

| File | What it does |
| --- | --- |
| [`FrameConnection.swift`](FrameAsk/FrameConnection.swift) | CoreBluetooth: finds and pairs the glasses, installs and updates the Lua app, receives photos, sends text |
| [`ClaudeClient.swift`](FrameAsk/ClaudeClient.swift) | One call to the Claude Messages API with the photo and your question |
| [`TextLayout.swift`](FrameAsk/TextLayout.swift) | Wraps the answer to Frame's 640×400 display using its font's glyph widths, 6 lines per page |
| [`AppModel.swift`](FrameAsk/AppModel.swift) | Connects them: photo in, answer out, kept running in the background |

### Bluetooth protocol

Frame has one service, `7A230001-5475-A6A4-654C-8431F6AD49C4`. The phone writes to TX (`…0002`) and Frame notifies on RX (`…0003`). Raw data in either direction starts with `0x01`; the next byte is a message type defined by this app:

| Direction | Type | Meaning |
| --- | --- | --- |
| glasses → phone | `0x01` | photo chunk |
| glasses → phone | `0x02` | photo done (followed by the chunk count) |
| glasses → phone | `0x05` | glasses app started (followed by its version) |
| phone → glasses | `0x10` / `0x11` | answer text, continued / final part (`\n` between lines, `\f` between pages) |
| phone → glasses | `0x12` | take a photo now (the app's **Ask now** button) |
| phone → glasses | `0x13` | clear the display |
| phone → glasses | `0x14` | one-line status, such as an error |

When it connects, the app sends `0x03` (break) and reads `APP_VERSION`. If the version differs, it uploads `main.lua`, then sends `0x04` (reset) to start it. **This replaces any other `main.lua` on your glasses**, such as Brilliant's Noa app.

## Privacy

Photos go directly from your phone to the Anthropic API under your own key. Nothing else receives them. The key is kept in the iPhone keychain on this device only, and history lives in memory only.

## Ideas

- Ask by voice: stream Frame's microphone to the phone, transcribe it with Apple's on-device speech recognition, and send the question along with the photo
- Keep a running conversation, so follow-up questions remember the last photo
- Android version

## License

MIT. Not affiliated with Brilliant Labs or Anthropic.
