# OmaGrid

Press a key → the screen becomes a keyboard → click anything.

An Omarchy-native, Hyprland-aware keyboard interaction layer. Activate the overlay
and the whole monitor becomes a lettered grid. Type a letter and the mouse jumps
to that cell and left-clicks — no mouse needed.

## Install

```bash
# 1. Required: grid-click (synthetic mouse via ydotool + user daemon)
sudo pacman -S ydotool
sudo systemctl enable --now ydotoold

# 2. Install the plugin (fetches from git and enables it)
omarchy plugin add https://github.com/GrzeskoByte/OmaGrid.git --enable

# 3. Add the activation keybinding to ~/.config/hypr/bindings.lua
#    o.bind("SUPER + SHIFT + T", "OmaGrid", "omarchy-shell shell toggle io.github.grzeskobyte.omagrid")
#    then reload Hyprland config: hyprctl reload
```

To update later: `omarchy plugin update io.github.grzeskobyte.omagrid`.
To uninstall: `omarchy plugin remove io.github.grzeskobyte.omagrid`.

## Usage

1. Press `SUPER + SHIFT + T` — the screen dims and the focused monitor is divided
   into an 8×8 grid, each cell labeled with a two-letter combo (row letter +
   column letter, e.g. `AQ`, `AW`).
2. Type the letter of the cell you want to click — the cursor jumps to that cell
   and left-clicks. The overlay closes.
3. **Precision zoom:** hold `Shift` and type a letter to zoom into that cell — a
   smaller grid appears in its place, ready for a more precise click. There are
   **3 levels total** (8×8 → 4×4 → 2×2 by default); at the deepest level `Shift` + letter
   clicks there directly.
4. `Esc` closes the overlay without clicking.

| Goal | Keys |
|---|---|
| Show grid | `SUPER + SHIFT + T` |
| Click a cell | type its letter |
| Zoom into a cell (precision) | `Shift` + letter |
| Step back one zoom level | `Esc` |
| Select a cell (highlight) | `↑` / `↓` / `←` / `→`, then `Enter` to click |
| Close without clicking | `Esc` (or click outside the grid) |

Grid dimensions are configurable per zoom level via `config.json` in the plugin
folder (`~/.config/omarchy/plugins/io.github.grzeskobyte.omagrid/config.json`):

```json
{
  "rowLetters": "ASDFGHJK",
  "colLetters": "QWERTYUI",
  "levels": [
    { "cols": 8, "rows": 8, "labelSize": 16 },
    { "cols": 6, "rows": 6, "labelSize": 24 },
    { "cols": 4, "rows": 4, "labelSize": 32 },
    { "cols": 2, "rows": 2, "labelSize": 48 }
  ]
}
```

Each entry is one grid level: level 0 covers the whole monitor, each `Shift`+letter
zoom steps to the next entry (fewer, bigger cells). Add or remove entries to change
the number of zoom levels. Edits apply on the next open (no shell restart). Any
`cols × rows` up to 676 cells works. `labelSize` sets that level's label font
size in pixels (default `Style.font.heading`, ~16px) — zoom deeper levels up since
their cells are bigger. Set `"singleLetter": true` on a level to use instant
one-key selection (`A`–`Z`) instead of two-letter labels — handy on small grids
like the deepest `2×2`:

```json
{ "cols": 2, "rows": 2, "labelSize": 48, "singleLetter": true }
```

Full control over geometry: give a level `colWeights` and `rowWeights` arrays
(one positive number per column/row) to make cells uneven — weights are scaled to
the grid, so `[1, 2, 1]` makes the middle column twice as wide. Cells keep their
proportions through zoom and clicks:

```json
{ "cols": 3, "rows": 2, "colWeights": [1, 2, 1], "rowWeights": [1, 3] }
```

Labels are always two letters: a **row letter** (defaults `A S D F G H J K`)
combined with a **column letter** (defaults `Q W E R T Y U I`), so the first cell
is `AQ`, the next `AW`, … `KI`. Override the letter sets with `rowLetters` and
`colLetters` (use up to 26 chars each; grids larger than your sets fall back to
`AA`, `AB`, …). For full control, give a level its own explicit `labels` array
(`{ "cols": 8, "rows": 8, "labels": ["AQ", "AW", …] }`) — it must contain exactly
`cols × rows` entries. Clicking is typeahead-based: type enough letters to
identify a cell; `Backspace` corrects, `Esc` clears.
## How it works

Each grid cell center is computed from the focused monitor's `HyprlandMonitor`
geometry. Picking a cell runs:

```bash
ydotool mousemove --absolute -x <cx> -y <cy> && ydotool click 0xC0
```

`ydotool` needs its daemon `ydotoold` running (a user service on Arch) with
`/dev/uinput` access. If the binary or the daemon socket is missing, the overlay
shows a hint and clicks are disabled until it's available.

## Troubleshooting

- **Overlay won't open** — `omarchy-shell shell ping`, then
  `omarchy plugin list` to confirm the id is enabled, and check the `bindings.lua`
  line; the binding only fires after a `hyprctl reload`.
- **Grid shows but clicking does nothing** — `ydotool` is missing or `ydotoold`
  isn't running: `systemctl --user status ydotoold`, socket should exist at
  `$XDG_RUNTIME_DIR/.ydotool_socket`.
- **Typed label didn't register** — the overlay grabs the keyboard exclusively;
  make sure no other overlay is open.
