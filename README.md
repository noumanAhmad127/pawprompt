# Pawprompt

A desktop pet for [Claude Code](https://code.claude.com) on Windows. It sits on top of your other windows, shows what Claude is doing, and lets you talk to your sessions.

![The pet showing a running session, and the panel that opens when you hover over it](assets/preview.png)

## Install

At the prompt of a Claude Code terminal session:

```
/plugin install pawprompt --marketplace noumanAhmad127/pawprompt
```

Or from a shell:

```
claude plugin install pawprompt --marketplace noumanAhmad127/pawprompt
```

In the desktop app, click **+** next to the prompt box, then **Plugins**, **Add marketplace** with `noumanAhmad127/pawprompt`, then **Add plugin**.

The pet appears when your next session starts.

You need Windows 10 or 11 and a recent Claude Code. It is tested on 2.1.358. Version 2.1.330 is too old to load it, so run `claude update` if the pet does not appear.

## What it does

- **Shows each session's state.** A bubble says Running, Needs input, Ready or Blocked. Ready goes away after about 3 seconds.
- **Opens a panel when you hover over it.** The panel lists your open sessions and has a button for a new one. It closes as soon as you move away.
- **Opens the current session when you click it.** This works for sessions in the desktop app. For terminal sessions it brings the app forward.
- **Listens when you press Talk.** Speak, then pause. Your words go to the session, and the pet reads the reply aloud and listens again.

Drag the pet to move it. Right-click it to choose another pet or hide it. `/pet` hides it or brings it back, and `/pet <name>` switches pets.

## Voice chat

The first time you press **Talk**, the pet asks before it downloads about 200 MB: [whisper.cpp](https://github.com/ggml-org/whisper.cpp) and its small speech model. Both files are checked against fixed SHA-256 hashes before anything is unpacked.

Speech is turned into text on your PC, and each recording is deleted straight after. Voice chat understands English only. Your words are sent as soon as they are recognized, without a chance to edit them.

## Add your own pet

Put a folder in `%USERPROFILE%\.claude\pets` with two files, then right-click the pet and pick it:

```
my-pet/
  pet.json
  spritesheet.webp
```

```json
{ "id": "my-pet", "displayName": "My pet", "description": "What it is.", "spritesheetPath": "spritesheet.webp" }
```

The sheet is a transparent PNG or WebP of 1536 x 1872 pixels: 8 columns and 9 rows of 192 x 208 cells. This is the format Codex pets use, and the pet finds those in `%USERPROFILE%\.codex\pets` too.

| Row | Shows | Frames |
| --- | --- | --- |
| 1 | Idle | 6 |
| 2 | Dragged right | 8 |
| 3 | Dragged left | 8 |
| 4 | Waving | 4 |
| 5 | Jumping | 5 |
| 6 | Blocked | 8 |
| 7 | Needs input | 6 |
| 8 | Running | 6 |
| 9 | Ready | 6 |

Leave the unused cells of a row empty. Only use artwork you made or have permission to use.

To ship a pet with the plugin itself, see [pets/README.md](pets/README.md).

## Privacy

The plugin keeps a small file for each open session in `%USERPROFILE%\.claude\pet-state`, with its title, folder name and state. The pet reads those files and nothing is sent anywhere. The only download is the voice setup, after you agree to it.

The pet window is a PowerShell script. It starts with the `RemoteSigned` execution policy for its own process, and your system's setting is not changed.

## Uninstall

```
claude plugin uninstall pawprompt
```

Then right-click the pet and choose **Hide**. To remove everything, delete `pet-state` and `pet-voice` from `%USERPROFILE%\.claude`.

## Develop

```
claude --plugin-dir .
claude plugin validate .
claude plugin test .
```

## License

[MIT](LICENSE). Not affiliated with Anthropic.
