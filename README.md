# Mic Drop

A small Mac menu bar app. It does two things:

1. **Mutes your microphone** with one click or one shortcut. The icon turns bright red when you are muted.
2. **Sets the volume of each app** separately, so you can mix a call and your music yourself.

## How to use it

| Action | Result |
| --- | --- |
| Left-click the menu bar icon | Mute or unmute the mic |
| Press **Control + Shift + D** | Mute or unmute the mic, from any app |
| Right-click the icon (or Option-click) | Open the panel with the app volume sliders |
| Panel › **Settings…** | Change the shortcut, start at login, mic behavior at quit |

The mute works for all apps at the same time (Zoom, Meet, FaceTime and so on), because it mutes the input device of the Mac. Your call stays connected.

In the panel, each app that plays audio has a slider from 0% to 150% and a mute button. **Reset all** puts all apps back to 100%.

When Mic Drop quits, all app volumes go back to normal and the mic is always unmuted. A small helper does the same if Mic Drop crashes or is force-quit.

## Install

1. Download `MicDrop-<version>.zip` from Releases and open it.
2. Move **Mic Drop** to your Applications folder.
3. The first time, right-click the app and choose **Open**, then **Open** again. This step is necessary because the app is not signed with a paid Apple Developer ID.

Or build it yourself (Xcode command line tools are necessary):

```bash
./build.sh
```

## The one permission

The first time you move an app's slider, macOS asks for **System Audio Recording**. Mic Drop needs this to change an app's volume: macOS gives the app's sound to Mic Drop, Mic Drop makes it louder or quieter, and plays it.

- Mic Drop does not record, save or send any audio.
- Mic Drop does not use the network.
- Mic Drop does not listen to the microphone. It only sets the mute switch.
- The shortcut does not need the Accessibility permission, and Mic Drop cannot see your other keystrokes.

If an app goes silent after you move its slider, the permission is off. Turn it on in **System Settings › Privacy & Security › Screen & System Audio Recording**, or click **Reset all**.

## Limits

- macOS 14.2 or later.
- The app is ad-hoc signed. After each update, macOS can ask for the permission again.
- An app whose volume you changed plays on the default output device of the Mac.
- An app at 100% is not touched, so it uses no CPU.

## License

MIT
