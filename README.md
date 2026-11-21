# iPhone camera

Take a photo with your iPhone and add it straight to the prompt in Claude. The iPhone opens its own camera screen, so you get the live preview, zoom, lenses and flash there; the photo then comes to the Mac, where you can crop it before it goes into the prompt. This is the same Continuity Camera "Take Photo" that Notes and Finder offer.

The iPhone sends the photo to the Mac as a 1440x1920 JPEG, whatever the phone's camera can do: that size is Apple's, and it is about what Claude reads an image at anyway.

## Install

At the prompt of a terminal session:

```
/plugin install iphone-camera --marketplace Ekveer-Sahoo/iphone-camera
```

From a shell:

```
claude plugin install iphone-camera --marketplace Ekveer-Sahoo/iphone-camera
```

In the desktop app, where `/plugin` does not run: click + next to the prompt box, then Plugins, Add marketplace with `Ekveer-Sahoo/iphone-camera`, then Add plugin.

It runs on a Mac only, and needs a recent Claude Code: 2.1.326 works, 2.1.311 is too old to load it.

## Using it

- **Button**: press `iPhone camera` above the prompt box. The iPhone's camera opens: frame, shoot, and tap Use Photo. A window on the Mac shows the photo; drag on it to crop, then press Return. The file is added to the prompt as an `@` mention; type your question and send.
- **Command**: `/iphone-camera` does the same; `/iphone-camera which connector is this?` puts the question beside the photo.
- **Ask Claude**: "take a photo with my iPhone and tell me what this part is". Claude calls the `take_photo` tool, the iPhone's camera opens for you to shoot, and Claude reads the photo you confirm.

In the window on the Mac:

| Control | What it does |
| --- | --- |
| Drag on the photo | Marks the part to keep. Double-click clears it. |
| Return, or Add to Claude | Saves the photo (cropped if marked) and adds it to the prompt. |
| Retake | Opens the iPhone's camera again. |
| Scan Document | Uses the iPhone's document scanner instead; every page is added. |
| Esc, or Cancel | Adds nothing. |

With more than one iPhone nearby, `switch` beside the button (or the menu in the window) picks which one; the choice is remembered.

Photos are saved to `~/Pictures/claude-iphone-cam` unless you set another folder.

## First use

The first photo builds a small helper app (about fifteen seconds, once). This needs the Xcode Command Line Tools: `xcode-select --install`.

## Requirements

- macOS 14 or later, and an iPhone on iOS 16 or later.
- Both signed in to the same Apple Account, with Wi-Fi and Bluetooth on, and the iPhone nearby or connected by cable.

## Settings

| Setting | What it does |
| --- | --- |
| How the photo is taken | `phone` (the default) is the flow above. `instant` takes the shot at once with the iPhone as a webcam: no preview, 1920x1440 at most, and macOS asks to allow the camera for "iPhone camera". |
| Button above the prompt | Shows or hides the button. |
| iPhone to use | Part of a phone's name or model (`iPhone16,2`) to always use that one. |
| Where photos are saved | Another folder for the photos. |

## How it works

`helper/iphone-snap.swift` is compiled into `iPhoneCamera.app` in the mod's own data folder, signed for this Mac alone, and started with `open`. For a photo it asks macOS which nearby iPhones offer "Take Photo" (the items macOS lists under File > Import from iPhone), starts that on the chosen phone, and receives the picture macOS hands back. The helper runs only when you press the button, run the command, or Claude's tool call is allowed. Each run leaves its steps in `last-capture.json.log` in the mod's data folder, which is the place to look when a photo goes missing.
