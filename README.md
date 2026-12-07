# Koala controller scripts

The Lua scripts that make hardware MIDI controllers work with
[Koala Sampler](https://koalasampler.com): pads that light up in the pad's
colour, buttons that drive the sequencer, knobs on the selected pad, screens
that show what Koala is doing.

These are the scripts that ship inside Koala. Read them, change them, or start
your own from one.

**The scripting API will change.** It is new and still moving. A script written
for one version of Koala may need updating for the next.

Docs: https://koalasampler.com/developer/lua/

## Scripts

| script | device |
| --- | --- |
| `launchpad-mini-mk3.lua` | Novation Launchpad Mini MK3 |
| `launchkey-mini-mk4.lua` | Novation Launchkey Mini MK4 |
| `m-vave-smc-pad.lua` | M-VAVE SMC-PAD |
| `m-vave-smc-pad-pocket.lua` | M-VAVE SMC-PAD Pocket |

`examples/launchpad-mini-mk3-quadrants.lua` is a simpler Launchpad layout, all
four banks on the grid at once. A good one to start from.

## Using your own script

Put a `.lua` file in the `settings/controllers` folder inside Koala's documents
folder, then plug the device in.

| platform | folder |
| --- | --- |
| macOS | `~/Music/Koala Sampler/settings/controllers` |
| Windows | `Documents\Koala Sampler\settings\controllers` |
| Linux | `~/Documents/Koala Sampler/settings/controllers` |
| Android | `Android/data/com.elf.koalasampler/files/settings/controllers` |

A script with the same file name as one of these replaces it. After an edit,
unplug and re-plug the device to reload.

## Sharing a script

Written a script for a device that isn't here? Open a pull request, or tell us
at https://koalasampler.com/contact/. Good ones can ship inside Koala, where
they work for everyone with that device.

## Licence

[PolyForm Noncommercial 1.0.0](LICENSE.md). Use these scripts, change them and
share them freely. Selling them is not allowed. Scripts you write yourself are
yours.

Want to ship one with a product? Get in touch: https://koalasampler.com/contact/
