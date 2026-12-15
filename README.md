# Mic Drop

A small Mac menu bar app. It does two things:

1. **Mutes your microphone** with one click or one shortcut. The icon turns bright red when you are muted.
2. **Sets the volume of each app** separately, so you can mix a call and your music yourself.

## How to use it

| Action | Result |
| --- | --- |
| Left-click the menu bar icon | Mute or unmute the mic |
| Press **Control + Shift + D** | Mute or unmute the mic, from any app |
| Right-click the icon (or Option-click, or Control-click) | Open the panel with the app volume sliders |
| Panel › **Settings** | Change the shortcut, start at login, sound, shake reminder, apps allowed while muted |

### Mute

Mic Drop mutes **every real microphone** that is connected to the Mac and can be muted. Every app hears silence, and your call stays connected. A mic that you plug in while muted is muted too. The icon shows the state of the default input, the one in System Settings › Sound › Input.

- A short sound plays on mute and unmute. Choose **Chime** or **Thud** in Settings, or turn it off.
- If you are muted and another app is using the mic, the red icon shakes every few seconds. This reminds you that the call cannot hear you. Mic Drop does not know if you are speaking. It only knows that an app has the mic open.

### Apps allowed while muted

You can let a dictation app use the mic while you are muted. Add it in **Settings › Allowed while muted** (the app must be open to show in the list).

- When an allowed app opens the mic, Mic Drop unmutes the mic for that moment and the icon turns **blue**. When the app closes the mic, Mic Drop mutes it again and the icon turns red.
- This works only when no other app is using the mic. macOS can mute a microphone for all apps or for none, so Mic Drop cannot let one app hear you and keep a call silent. **During a call, the mic stays muted for every app**, also for the allowed ones.
- An app that keeps the mic open all the time also keeps the mic unmuted. Add only apps that open the mic when you press a key.

### App volumes

Each app that plays audio has a slider from 0% to 150% and a mute button. The slider stops for a moment at 100%, so the normal volume is easy to find. **Reset all** puts all apps back to 100%.

### When Mic Drop stops

When Mic Drop quits, all app volumes go back to normal and the mic is always unmuted. A small process named **Mic Drop Helper** turns the mic back on if Mic Drop crashes or is force-quit. If the Mac loses power while you are muted, Mic Drop unmutes the mic the next time it starts.

## Install

1. Download `MicDrop-<version>.zip` from [Releases](../../releases) and open it.
2. Move **Mic Drop** to your Applications folder and open it. macOS blocks it the first time, because the app is not signed with a paid Apple Developer ID.
3. Open **System Settings › Privacy & Security**, scroll down, and click **Open Anyway** next to Mic Drop.

Or build it yourself. Xcode or its command line tools are necessary:

```bash
./build.sh
```

If you build it often, run `Tools/make-signing-cert.sh` one time first. It makes a signing certificate that stays on your Mac, so macOS keeps the audio permission after each build.

## The one permission

The first time you move an app's slider, macOS asks for **System Audio Recording**. Mic Drop needs this to change an app's volume: macOS gives the app's sound to Mic Drop, Mic Drop makes it louder or quieter, and plays it.

- Mic Drop does not record, save or send any audio.
- Mic Drop does not use the network.
- Mic Drop does not listen to the microphone. It sets the mute switch, and it reads a flag that says if another app is using the mic.
- The shortcut does not need the Accessibility permission, and Mic Drop cannot see your other keystrokes.

If an app goes silent after you move its slider, the permission is off. Turn it on in **System Settings › Privacy & Security › Screen & System Audio Recording**, or click **Reset all**.

## Limits

- macOS 14.2 or later.
- Some microphones have no mute control, for example an iPhone used as a mic. If the default input is one of these, Mic Drop beeps and the icon does not turn red. If a call app uses one that is not the default input, Mic Drop cannot mute it.
- Mic Drop leaves virtual microphones alone unless one is the default input.
- An app whose volume you changed plays on the default output device of the Mac.
- App volumes with a headset or display that has its own microphone are not tested yet.
- An app at 100% is not touched, so it uses no CPU.

## License

MIT
