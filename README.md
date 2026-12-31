# Pawprompt: a desktop pet for Claude Code on Windows

![Four pixel pets, the purple cat, Miso, Kibo and Moss, taking turns to show a session that is running, needs input, is ready or is blocked](assets/demo.gif)

Pawprompt is a free, open source [Claude Code](https://code.claude.com) plugin that puts an animated pixel pet on your Windows desktop. It stays on top of your other windows and shows when Claude is working, needs your input or has finished. Click it to open the session, or press **Talk** and tell Claude what to do by voice.

You have one pet on screen at a time. Choose from four, or [add your own](#add-your-own-pet).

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

## Update

```
claude plugin update pawprompt@pawprompt
```

Restart Claude Code. Then right-click the pet, choose **Hide**, and type `/pet` to bring it back. Until you do, the pet on your screen is still the old version.

## What it does

![The pet showing a running session, and the panel that opens when you hover over it](assets/preview.png)

- **Shows each session's state.** A bubble says Running, Needs input, Ready or Blocked. Ready goes away after about 3 seconds.
- **Opens a panel when you hover over it.** The panel lists your open sessions and has a button for a new one. It closes as soon as you move away.
- **Opens the current session when you click it.** This works for sessions in the desktop app. For terminal sessions it brings the app forward.
- **Listens when you press Talk.** Speak, then pause, or press **Send** to finish sooner. Your words go to the session as a message.

Drag the pet to move it. Right-click it to choose another pet or hide it. `/pet` hides it or brings it back, and `/pet <name>` switches pets.

## Choose a pixel pet

![The purple cat, Miso, Kibo and Moss](assets/pets.png)

Right-click the pet to switch, or type `/pet` and a name, such as `/pet miso`.

- **Cat** is the original, and the one you start with.
- **Miso** is a cat who lives in a noodle bowl.
- **Kibo** is a robot fox who delivers letters by comet.
- **Moss** is a frog in a mushroom cap, with a firefly for company.

## Talk to Claude Code by voice

**Talk** opens a small box and starts Windows voice typing (Windows key + H) in it. Your words appear as you speak and are sent after a 2 second pause. Press Enter or **Send** to send sooner, or Esc to cancel. It needs an internet connection, and Windows may send your voice to Microsoft to recognize it.

If you are offline, or Windows types nothing, the pet uses a backup that runs on your PC. The first time, it asks before it downloads about 200 MB: [whisper.cpp](https://github.com/ggml-org/whisper.cpp) and its small speech model. Both files are checked against fixed SHA-256 hashes before anything is unpacked. If you choose **No**, it uses the offline recognizer that comes with Windows, which gets more words wrong. The backup understands English only and deletes each recording straight after.

After you stop Claude in the middle of a turn, Claude Code accepts nothing from a plugin until you send a message yourself. If you talk to the pet then, it puts your words in the message box, and you press Enter to send them.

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

The plugin keeps a small file for each open session in `%USERPROFILE%\.claude\pet-state`, with its title, folder name and state. The pet reads those files and sends them nowhere. What you say to it goes to Claude as a message, and to Microsoft if Windows voice typing uses its online service. The only download is the voice backup, after you agree to it.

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
