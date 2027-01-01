# Bifold

A native two-panel file manager for macOS in the spirit of Midnight Commander and Dos Navigator, with a real terminal under the panels.

**[Download Bifold for Mac](https://github.com/marvec/bifold/releases/latest/download/Bifold.dmg)** (macOS 14 or later, Apple silicon and Intel) · [Website](https://marvec.github.io/bifold/) · [All versions](https://github.com/marvec/bifold/releases)

![Two panels, a file list and image icons, above a terminal](docs/panels.png)

## Features

**Panels**
- Four views: list, tree, icons with image previews, and a preview of the file selected in the other panel (text, images, PDF, documents)
- Tabs that remember their folder and view
- Sortable, resizable, reorderable columns; folder sizes calculated on demand
- **Open with** in the context menu lists every app that can open the marked files
- Click any folder in the path above a panel to go there, or the arrow behind it to type a path
- Volume switching like drives in DOS; each panel remembers its folder on every volume
- Network drives in the same list: the connected ones, and the file servers on your network ready to connect
- A bookmark toolbar and mc's directory hotlist, with number shortcuts
- Archives (zip, tar.\*, 7z, iso…) open like folders and can be changed in place; rar, cab and lha are read-only

**File operations**
- Midnight Commander style dialogs, usable entirely from the keyboard
- Copy, move and rename with source masks (`*.tgz` → `*.tar.gz`), shell patterns or regular expressions, and a preview of the resulting names
- Overwrite rules: all, older, none, smaller, size differs; also append, resume and keep both
- Progress with speed and remaining time; skip, suspend, abort, or continue in the background
- An existing file is replaced only once its new version is complete
- Symbolic and hard links, permissions and owner

**Editor**
- `F4` opens a built-in editor in the skin's monospaced font, with syntax colours for more than 30 languages, soft wrap, line numbers, and find and replace
- Hex mode for any file, whatever its size: type over the digits or the characters
- Markdown and HTML show beside the text as you type. The preview runs no scripts
- Files keep their encoding, line ends and permissions. Files inside archives can be edited too
- Prefer `$EDITOR`? `⇧F4` opens it in the terminal, and Settings can make that the default

**Terminal**
- Runs zsh with your own startup files, prompt and completion
- Tabs; the active panel and the shell follow each other's directory
- Typing in a panel goes to the command line, as in mc

**Looks**
- Light and dark skins, following the system or fixed
- Reuses your iTerm2 colour profiles and presets, for the terminal and for whole skins

## Screenshots

Copying with a source mask, with a preview of the new names:

![The copy dialog](docs/copy-dialog.png)

The light skin, with icons on the left and a preview panel on the right:

![Icons and a preview panel in the light skin](docs/preview-light.png)

## Install

Open the [disk image](https://github.com/marvec/bifold/releases/latest/download/Bifold.dmg) and drag Bifold to Applications. It is signed and notarized by Apple.

Bifold asks GitHub for a new version when it starts and once a day, and offers it with a button in the title bar. One click downloads it, checks its signature, installs it and restarts. The request contains nothing about you or your Mac beyond what any web request does. To turn the check off, use Settings (`⌘,`); **Bifold ▸ Check for Updates…** always works.

## Build

You need macOS 14 or later and Xcode or its command line tools, with Swift 5.9 or later.

```sh
git clone https://github.com/marvec/bifold.git
cd bifold
./scripts/bundle.sh
open build/Bifold.app
```

An app you build yourself is signed ad hoc, not notarized. macOS may ask for access to folders such as Desktop and Documents, and may ask again after a rebuild.

## Keys

Press `F1` in the app for the complete list.

| Key | Action |
| --- | --- |
| `Tab` | Switch panel |
| `Enter` | Open, or run the typed command |
| `Insert`, `⌃T`, `⇧↑` `⇧↓` | Mark files |
| `+` `-` `*` | Select group, unselect group, invert marks |
| `F2` | User menu |
| `F3` / `F4` / `⇧F4` | View / edit / edit in `$EDITOR` |
| `F5` / `F6` / `⇧F6` | Copy / move / rename |
| `F7` | Create directory |
| `F8` / `⇧F8` | Move to Trash / delete permanently |
| `F9` / `F10` | Menu / quit |
| `⌃X` then `S` `V` `L` | Symbolic, relative symbolic, hard link |
| `⌃X` then `C` / `J` | Permissions and owner / background jobs |
| `⌥F1` / `⌥F2` | Volumes for the left / right panel (also `Esc` then `F1` / `F2`) |
| `⌘L` | Go to a folder |
| `⌃1` … `⌃9`, `⌃0` | Go to a bookmark in the toolbar |
| `⌃\` | Bookmark list |
| `⌃X` then `H` | Bookmark the current folder |
| `⌘⇧B` | Show or hide the bookmark toolbar |
| `⌃S` | Quick search |
| `⌃Space` | Calculate folder size |
| `⌃O` | Smaller or larger panels |
| `⌘J` | Focus the terminal or the panels |
| `⌘1` … `⌘4` | List, tree, icons, preview |
| `⌘T` / `⌘⇧T` | New panel tab / new terminal tab |

In the editor: `F2` saves, `F3` shows or hides the preview, `F4` switches to hex, `F5` goes to a line, `F6` switches soft wrap, `F7` and `F8` find and replace, and `Esc` closes. `⇧` with the cursor keys selects.

In dialogs: `Tab` and the arrows move, `Space` toggles, `Enter` confirms, `Esc` cancels. An underlined letter jumps to its control; in a text field, hold `⌘` or `⌥`. `⌥Tab` completes a path and `⌥↑` recalls earlier entries.

If macOS uses the function keys for brightness and sound, hold `fn`, or turn on "Use F1, F2, etc. keys as standard function keys" in the Keyboard settings.

## Customizing

- **Skins:** put `*.json` skins or `*.itermcolors` files into `~/Library/Application Support/Bifold/Skins`. Settings can export the current skin as a starting point.
- **User menu:** `F2` uses mc's menu format, read from `~/.config/mc/menu` if it exists, otherwise from `~/Library/Application Support/Bifold/menu`.

## Development

The project uses git-flow: work happens on `develop`, and `main` holds releases.

- `./scripts/run-test.sh` builds and starts `BifoldTest.app`, a separate app with its own settings and automation hooks
- `./scripts/release.sh` builds the signed and notarized disk image; `--dry-run` does everything that needs no Apple account
- GitHub Actions checks the build on every push to `develop` and every pull request. A version tag builds the notarized disk image into a draft release, once the run is approved.
- The website is in `docs`; GitHub Pages serves it from `main`
- `./scripts/make-icons.sh` rebuilds the app icon from `Resources/Icon`

## Credits

The terminal is [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) by Miguel de Icaza. The editor's Markdown preview uses [cmark-gfm](https://github.com/swiftlang/swift-cmark). The website is set in [Archivo](https://github.com/Omnibus-Type/Archivo) by Omnibus-Type.

If Bifold saves you time, you can [buy me a coffee](https://buymeacoffee.com/marvec).

## License

[MIT](LICENSE)
