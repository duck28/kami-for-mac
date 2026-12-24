<p align="center"><img src="Resources/Branding/kami-icon.png" width="128" alt="Kami"></p>

# Kami for Mac

A native macOS app for block-based pages, tasks, daily notes, collections and whiteboards. Everything is stored as files in a folder you choose, and the AI runs locally through [Ollama](https://ollama.com). (Ollama also offers cloud models. Kami marks them, and uses one only if you choose it; Ollama then sends the text to its own servers.)

Website: [kami.rollando.dev](https://kami.rollando.dev)

This is an early version. Keep a backup of notes that matter.

## Download and install

Needs macOS 14 or later, on Apple silicon or Intel.

1. Download `Kami-<version>-mac.dmg` from the [latest release](https://github.com/duck28/kami-for-mac/releases/latest).
2. Open the disk image and drag **Kami** to **Applications**.
3. Open Kami. Releases are signed ad hoc and not notarized by Apple, so macOS blocks the first start: click **Done**, open **System Settings › Privacy & Security** and click **Open Anyway**. Or run `xattr -dr com.apple.quarantine /Applications/Kami.app` in Terminal.

Kami looks for new versions only if you turn that on, in the setup guide or in Settings → Appearance. It then asks GitHub up to twice a day and sends nothing about you or your notes.

## Features

- **Pages** made of blocks: text, headings, lists, toggles, tasks, quotes, callouts, code, tables, images, files, bookmarks and nested pages. `/` opens the block menu, `[[` links a page.
- **Obsidian vaults** opened in place: Kami edits the Markdown files directly and rewrites only what you change.
- **Library** with nested folders, nested tags, stars, templates, Trash and search.
- **Tasks and calendar**: dates, deadlines, reminders, repeats, list and board views, daily notes, and events from Google Calendar or macOS Calendar, which you can add, change and delete.
- **Collections** as table, board, gallery or list, with sorting and filtering.
- **Whiteboards** with notes, shapes, arrows, drawing, images and page cards.
- **Styles**: eight built-in page styles, plus your own.
- **Version history** for every page.
- **Export**: PDF, Word, Markdown, TextBundle, PNG, print, and a self-contained web page with optional password encryption. Whiteboards export only as a list of their texts, and not as a web page.
- **Local AI**: rewrite, translate, summarize, your own prompts, image reading, title and tag suggestions, filling collection columns, search by meaning, and an assistant that can look through your pages and create pages and tasks.

## Workspace folder

    workspace.json   folders, styles, prompts
    Documents/       one JSON file per page, whiteboard or collection
    Assets/          images and files
    History/         earlier versions
    Index/           search vectors (can be deleted, Kami rebuilds it)

Move it in Settings → Workspace. Kami copies, checks the copy, then puts the old files in the Trash.

## Obsidian vaults

Open a vault from the setup guide, the workspace menu or Settings → Workspace. Notes stay ordinary Markdown files, renaming a note updates the links to it, and deleted notes go to the Trash. Page styles, icons, stars, version history, the search index, whiteboards and collections have no place in Markdown, so Kami keeps them in `~/Library/Application Support/Kami/Vaults`, never in the vault.

## Google Calendar

Settings → Calendar → Google lists the steps. Kami signs in with an OAuth client of your own (type Desktop app). Google's [setup page for personal use](https://console.cloud.google.com/auth/overview/personal) creates one that only your account can use, without verification. The client and the sign-in are kept in the Keychain.

## Build

    ./build.sh          # universal app and disk image in build/
    ./build.sh debug
    swift test
    scripts/selftest.sh # drives a debug build with real key events; needs Ollama for the AI part

Xcode is not required. With only the Command Line Tools, `build.sh` uses the macOS 26 SDK; for `swift test`, set `SDKROOT` to it yourself.

## License

[MIT](LICENSE)
