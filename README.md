<p align="center">
  <img src="docs/images/claude-camera-banner.09f6f147.png" alt="Claude Camera: shoot or scan with your iPhone and the picture lands in your Claude prompt" width="100%">
</p>

# Claude Camera

Point your iPhone at something, tap the shutter, and the photo shows up in your Claude prompt. It works for a part you can't identify, a whiteboard, a printed page, a board that won't boot. You don't install anything on the iPhone, and you add one plugin to Claude Code.

It uses Apple's Continuity Camera, the same "Take Photo" and "Scan Documents" that Notes and Finder offer. The plugin's id is still `iphone-camera`, so that's the name you'll see in commands and settings.

## Install

One plugin, one command. At the prompt of a terminal session:

```
/plugin install iphone-camera --marketplace Ekveer-Sahoo/claude-camera
```

From a shell:

```
claude plugin install iphone-camera --marketplace Ekveer-Sahoo/claude-camera
```

In the desktop app, where `/plugin` doesn't run: click + next to the prompt box, then Plugins, then Add marketplace with `Ekveer-Sahoo/claude-camera`, then Add plugin.

Then make sure the Mac and the iPhone are signed in to the same Apple Account. That's the only setup. The first photo takes about fifteen seconds longer than the rest because the plugin builds a small helper app on your Mac (see [First use](#first-use)).

## How it works

<p align="center">
  <img src="docs/images/flow.01a6799d.png" alt="Three ways to start: the button, the /iphone-camera command, or asking Claude. The iPhone opens its camera, you crop on the Mac, and Claude reads the file." width="100%">
</p>

You start from the Mac in one of three ways. The iPhone opens its own camera screen, so you get the live preview, zoom, lenses and flash you already know. You shoot, or switch to the document scanner. The picture comes back to the Mac as a 1440x1920 JPEG, you crop it if you want, and it goes into the prompt as an `@` mention.

## Three ways to start

### 1. Press the button

Press `iPhone camera` above the prompt box.

<p align="center">
  <img src="docs/images/button.130ffb1d.png" alt="The iPhone camera button above the Claude prompt box, with the name of the connected iPhone and a switch link beside it" width="100%">
</p>

If more than one iPhone is nearby, `switch` beside the button picks which one. Claude remembers the choice.

### 2. Run the command

```
/iphone-camera
/iphone-camera which connector is this?
```

Anything after the command goes into the prompt beside the photo.

### 3. Ask Claude

Say what you want in plain words: "take a photo with my iPhone and tell me what this part is". Claude calls the `take_photo` tool, your iPhone's camera opens, and Claude reads the photo you confirm.

## On the iPhone

The iPhone opens its own camera. Choose a photo or a document scan.

<p align="center">
  <img src="docs/images/iphone.0429407b.png" alt="The iPhone camera in photo mode with zoom and flash, next to the document scanner outlining a notebook page" width="100%">
</p>

## On the Mac

While you shoot, a window on the Mac waits for the picture.

<p align="center">
  <img src="docs/images/mac-waiting.3b7fcce6.png" alt="The Mac window waiting for the iPhone, with a Take a photo with iPhone prompt and a Cancel button" width="80%">
</p>

When you tap Use Photo, the picture appears in the window.

<p align="center">
  <img src="docs/images/mac-photo.717b03fe.png" alt="The Mac window showing the photo from the iPhone with Retake, Scan Document, Cancel and Add to Claude buttons" width="80%">
</p>

### Crop before you send

Drag on the photo to keep only the part you care about. A small chip, one line of a datasheet, one corner of a page.

<p align="center">
  <img src="docs/images/mac-crop.77c0d073.png" alt="The Mac window with a white crop box drawn around one component" width="80%">
</p>

| Control | What it does |
| --- | --- |
| Drag on the photo | Marks the part to keep. Double-click clears it. |
| Return, or Add to Claude | Saves the photo (cropped if you marked it) and adds it to the prompt. |
| Retake | Opens the iPhone's camera again. |
| Scan Document | Uses the iPhone's document scanner instead. Every page you scan goes into the prompt. |
| Esc, or Cancel | Adds nothing. |

## Requirements

- macOS 14 or later, and an iPhone on iOS 16 or later.
- Both signed in to the same Apple Account, with Wi-Fi and Bluetooth on. The iPhone should be nearby or connected by cable.
- Claude Code 2.1.326 or newer. 2.1.311 is too old to load the plugin.
- A Mac. It doesn't run anywhere else.

## First use

The first photo builds a small helper app, which takes about fifteen seconds and happens once. It needs the Xcode Command Line Tools. If you don't have them:

```
xcode-select --install
```

That's the only thing the plugin needs on your Mac beyond itself, and nothing goes on the iPhone.

## Settings

| Setting | What it does |
| --- | --- |
| How the photo is taken | `phone` (the default) is the flow above. `instant` takes the shot at once with the iPhone as a webcam: no preview, 1920x1440 at most, and macOS asks to allow the camera for "iPhone camera". |
| Button above the prompt | Shows or hides the button. `/iphone-camera` and Claude's own tool still work with it off. |
| iPhone to use | Part of a phone's name or model (`iPhone16,2`) to always use that one. |
| Where photos are saved | Another folder for the photos. The default is `~/Pictures/claude-iphone-cam`. |

## When something goes wrong

- **The iPhone's camera never opens.** Check that both devices use the same Apple Account, that Wi-Fi and Bluetooth are on, and that the iPhone is close by. A cable helps.
- **The first photo fails to build.** Install the Command Line Tools with the command above.
- **A photo went missing.** Each run writes its steps to `last-capture.json.log` in the plugin's data folder. Start there.

## Under the hood

`helper/iphone-snap.swift` is compiled into `iPhoneCamera.app` in the plugin's own data folder, signed for this Mac alone, and started with `open`. For a photo it asks macOS which nearby iPhones offer "Take Photo" (the items macOS lists under File > Import from iPhone), starts that on the chosen phone, and receives the picture macOS hands back. The helper only runs when you press the button, run the command, or approve Claude's tool call.

## Rebuilding the images

The screenshots of the iPhone and the Mac window are real captures. The banner, the flowchart and the button picture are illustrations drawn to match the real interface, rendered from the HTML in `docs/src`. To regenerate those with Chrome installed:

```
node docs/src/build.mjs
python3 docs/src/frame.py
```

The first script renders the pictures into `docs/src/raw`. The second adds the white frame and rounded corners, writes the finished files to `docs/images` with a hash in each name, and points the README at them.

## License

MIT. See [LICENSE](LICENSE).
