# Omaimporter

An [Omarchy](https://omarchy.org/) bar widget for importing photos from an SD card. It shows the photos on the card as thumbnails, and copies the ones you pick into a folder, optionally renaming them as they go.

![Omaimporter showing thumbnails from a card](screenshots/browse.png)

| Importing | Done |
|---|---|
| ![Importing a selection with a progress bar](screenshots/importing.png) | ![Finished banner with imported badges on each photo](screenshots/imported.png) |

## Features

- Thumbnails for JPEG and camera RAW files (CR2, CR3, NEF, ARW, RAF, ORF, RW2, DNG and more)
- Sequential renaming as files copy, for example `Danny Birthday Party_001.jpg`
- Opens by itself when you insert a card (can be turned off)
- Works with several mounted drives at once
- Driven from the keyboard or the mouse
- Follows your Omarchy theme

The card is only ever read. Files are copied, never moved or changed, and existing files in the destination are never overwritten: a clash gets a new name instead.

## Install

```
omarchy plugin add https://github.com/MonkeySausageClub/omaimporter.git --enable
```

The importer icon appears on the right of the bar.

### Dependencies

- **ImageMagick** for thumbnails, built with libraw for RAW files. Omarchy includes it. Without it, JPEGs still show (at full size, so more slowly) and RAW files show as blank tiles, but everything can still be imported.
- **udisks2** automounting drives under `/run/media/$USER`, which Omarchy does out of the box.

### Upgrading from 1.x

Version 2 changed the plugin's ID from `omaimporter` to `monkeysausageclub.omaimporter`, as the Omarchy marketplace requires. Remove the old copy and add it again:

```
omarchy plugin remove omaimporter
omarchy plugin add https://github.com/MonkeySausageClub/omaimporter.git --enable
rm -rf ~/.cache/omarchy/sd-importer
```

## Usage

Insert a card, or click the bar icon. The importer opens on the first drive it finds.

1. Move around the card with the folder buttons, **Up**, or by typing a path.
2. Click photos (or press **Space**) to select them.
3. Check **Copy to**. It starts as `~/Pictures`; type a path or use **Pick…**.
4. Optionally type a name under **Rename**. Copies are numbered `Name_001`, `Name_002`, … in name order. Leave it blank to keep the original names.
5. Click **Import** (or press **Ctrl+Enter**).

### Keys

| Key | Action |
| --- | --- |
| Arrow keys, or `h` `j` `k` `l` | Move between photos |
| Space or Enter | Select or deselect the photo |
| `a` or Ctrl+A | Select all, or none if all are selected |
| Ctrl+Enter | Import the selection |
| Backspace | Go up a folder |
| `/` | Edit the path |
| `r` | Rescan the folder |
| Esc | Leave a text field, or close the importer |
| Tab | Move to the next bar panel |

### A keyboard shortcut

The importer has no shortcut of its own. To add one, put this in `~/.config/hypr/bindings.lua` (pick any free key):

```lua
o.bind("SUPER + ALT + I", "Omaimporter", "omarchy-shell monkeysausageclub.omaimporter toggle")
```

## Settings

Set these in the widget's settings, or in its entry in `~/.config/omarchy/shell.json`:

| Setting | Default | What it does |
| --- | --- | --- |
| `autoOpen` | `true` | Open the importer when a drive is mounted under `/run/media/$USER`. Drives already mounted when the shell starts don't open it. |
| `destination` | `""` | The folder imports go to unless you pick another. Blank uses `~/Pictures`. |

## What it touches

- **Reads** the folder you are browsing, up to six levels deep, without following symlinks.
- **Writes** copies into the destination folder you choose, and thumbnails into `~/.cache/omaimporter`. Thumbnails not used for 90 days are deleted.
- **Runs** ImageMagick on the photos to make thumbnails, with memory and time limits. It is always told the file's format, so a file named `.jpg` is only ever decoded as a JPEG.
- **No network access**, no privileges, nothing running in the background beyond watching `/run/media/$USER` for new drives when `autoOpen` is on.

## Remove

```
omarchy plugin remove monkeysausageclub.omaimporter
rm -rf ~/.cache/omaimporter
```

## License

MIT
