# Pets that ship with Pawprompt

Each folder here is a pet that everyone gets when they install the plugin.

## Before you add one

This repository is public, and anyone can copy what is in it. Only add a pet if you drew the character yourself, or have written permission from its owner to share it in a free public download. Changing a well-known character a little does not make it yours.

## Add a pet

1. Make a folder with the pet's name in lower case, such as `pets/my-pet`.
2. Put in its `pet.json` and `spritesheet.webp`. The [main README](../README.md#add-your-own-pet) has the format.
3. Add a `LICENSE.txt` beside them that says who made the art and how others may use it. The plugin's MIT license covers the code, not your art.
4. Raise `version` in `.claude-plugin/plugin.json`, so people who already have the plugin get the update.
5. Run `claude plugin validate .` and `claude plugin test .`, then commit and push.
