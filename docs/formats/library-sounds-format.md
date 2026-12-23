# Library sounds format (`Segno/Sounds/*.json`)

The saved sounds the Library copies to a USB drive (Library > Backups, My
sounds). This specifies the files that **Copy to USB** writes and that **Add
from USB** reads, so a sound can be read, or written, without the app's code.
A saved sound is one effect, or the effects of one rack, with their settings.
It holds no audio.

The code is `LibrarySoundsCubit`
(`lib/library/cubit/library_sounds_cubit.dart`) for the files, `FxUserPreset`
(`packages/looper_repository/lib/src/models/fx_user_preset.dart`) for a sound,
and `TrackEffect` (`packages/segno_engine/lib/src/track_effect.dart`) for an
effect.

## Where the files live

One sound per file, `Segno/Sounds/<name>.json`, on a removable drive. Each file
is UTF-8 text holding one JSON object.

`<name>` is the sound's name made safe for the drive (`driveSafeName`): each of
`< > : " / \ | ? *` and each control character becomes `-`, trailing dots and
spaces are dropped, and a name with nothing left becomes `-`. The sound's real
name is the `name` field inside the file. The reader does not use the file name.

## The object

```json
{
  "id": "3f2a91c7-4",
  "name": "Long delay",
  "chain": "[{\"type\":3,\"params\":[0.35,0.35,0.35]}]",
  "isRack": false
}
```

| Field | Type | Meaning |
|---|---|---|
| `id` | string, not empty | The sound's identity on the console that wrote it. Required, but Add from USB does not keep it (see "Adding from USB"). |
| `name` | string, not empty | The name the player gave it. |
| `chain` | string | The effects, in processing order: a JSON **array encoded as a string**. It is the bare array, not the envelope a session stores (`session-bundle-format.md`, "Chain envelope"). It must hold at least one effect. |
| `isRack` | bool | Whether the sound was saved from a rack. Required; worked out again when the sound is added. |
| `art` | string | The artwork slug of the rack it came from. Omitted when there is none. A value that is not a string reads as none. |

There is no version field. Unknown fields are ignored.

## An effect

Each element of the decoded `chain` array is an object. An element that is not
an object is skipped. An element whose `type` is 8 and that has a `plugin`
object is a plugin; every other element is a built-in effect.

Both kinds have these fields:

| Field | Type | When omitted |
|---|---|---|
| `type` | int, the engine's effect code (`TrackEffectType.code`; 8 for a plugin) | `0`, no effect |
| `enabled` | bool; written only when `false` | on |
| `channels` | object, below | stereo in, stereo out, centre, level 1 |
| `module` | string: the catalogue's name for the rack pedal | none |

A built-in effect also has:

| Field | Type | Meaning |
|---|---|---|
| `params` | number array | The type's parameters, each normalized to `0..1`, in the type's order. Missing ones take the type's defaults; extra ones are dropped. |
| `choices` | int | Written only for a type with a list that has grown since it shipped (Slicer, Room Verb): how many choices that list had. A position in a list is saved as a fraction of it, so a file without this field, or with another count, is converted from the shorter list. |
| `presetId` | string | The factory preset it was built from. |
| `variant` | string | The rack family whose version of `module` it is. |
| `source` | object, name to number | The factory preset's own values for the module. |

A plugin also has:

| Field | Type | Meaning |
|---|---|---|
| `plugin` | object | `format` (int: 0 VST3, 1 CLAP), `id` (string) and `version` (int, `major << 16 \| minor << 8 \| patch`, 0 when unknown). |
| `paramValues` | object, parameter id to number | Only the parameters the player changed. |
| `state` | string | The plugin's own state, base64. |
| `name` | string | The plugin's display name. |

`channels` holds `input` (`stereo`, `left`, `right` or `monoSum`), `output`
(`stereo` or `mono`), `placement` (`-1..1`, 0 the centre) and `level` (`0..4`,
1 unity).

A sound does not carry a rack, a slot id or a Pre/Post placement: those belong
to where it is used. The effect format has fields for them (`rack`, `slotId`,
`placement`, `rackPath`), and Add from USB drops them if a file has them.

## Copying to USB

Copy writes every saved sound. It needs a drive mounted for writing.

- **Two sounds with the same file name.** File names are compared without
  regard to case. Within one copy, the second sound that would take a name
  gets ` (2)` after it, the third ` (3)`, and so on, so `A:B` and `A/B` become
  `A-B.json` and `A-B (2).json`. No sound is left out.
- **A file already on the drive.** A file with the same name is replaced,
  whatever sound it holds. Every other file stays: a sound renamed or deleted
  on the console leaves its old file on the drive.
- **All or nothing.** The files are written to a hidden
  `.segno-export-Sounds` folder inside `Segno/Sounds` and then moved into
  place. If the copy fails, the files that were there are put back. If power
  is lost during the move, the next copy to that folder puts them back.

## Reading a drive

The console reads the files directly inside `Segno/Sounds` on the first
readable drive whose names end in `.json`, in any case. It does not open
subfolders or follow links, and it skips names starting with `._` or
`.segno-export-`. A missing folder reads as no sounds.

A file that cannot be used is **skipped without a message**, and the others
still show. That covers a file that cannot be read or is not text, JSON that
does not parse, a missing or empty `id` or `name`, a missing `isRack`, and a
`chain` that is missing or holds no effects. One bad effect also skips the
whole file when:

- `type`, or a value inside `params`, is not a number;
- `channels` is not an object, or a field in it is null, not one of the values
  above or out of range;
- a plugin's `format` or `version` is not a number, or its `id`, `state` or
  `name` is not a string;
- `placement` is present and is neither `pre` nor `post`.

Any other field of the wrong type reads as if it were omitted. The count on the
card includes only the sounds that were read. Reading never changes or deletes a
file.

## Adding from USB

Names are compared after trimming spaces and without regard to case.

- When two files on the drive hold the same name, the first is used, with the
  sounds sorted by name.
- When a name is already saved on the console, the app asks once for all of
  them. **Replace** puts the file's effects into the saved sound, which keeps
  its own `id` and `name`. **Keep mine** leaves those sounds as they are and
  adds the rest.
- A new sound gets a new `id`. `isRack` is worked out from the effects.
