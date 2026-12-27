# PinSaver

A Mac app that saves the images of your own Pinterest account into ordinary folders, and lets you browse, sort and clean up that collection.

[Website](https://gudehus.github.io/PinSaver/) · [Download for Mac](https://github.com/gudehus/PinSaver/releases/latest/download/PinSaver.dmg)

> **Read the [legal notice](#legal-notice) first.** PinSaver is not affiliated with Pinterest, and automated downloading is not permitted by Pinterest's terms.

## Features

- Downloads your boards and board sections into `Account/Board/Image` folders, including secret boards when you are signed in
- Skips images it already has; images you delete are not downloaded again
- Several accounts side by side, each downloadable in its own tab
- Zoomable thumbnail grid, full screen viewer, multiple selection
- Sort by pin date, download date, title, source, saves, resolution, file size or name
- Inspector with the details Pinterest reports and those of the file
- Adds selected images to a "PinSaver" album in Photos
- The library is just files: move it, back it up or keep it in iCloud Drive

## Requirements

macOS 26 or later.

## Installation

1. Download `PinSaver.dmg` from the [latest release](https://github.com/gudehus/PinSaver/releases/latest).
2. Open it and drag **PinSaver** into **Applications**.
3. Start PinSaver.

## Getting started

1. Click **Add Account …** and sign in on the Pinterest page that appears.
2. Check the profile name (the part after `pinterest.com/`) and click **Save Sign-in**. You can also add a profile without signing in; then only public boards are downloaded.
3. Click **Download** in the toolbar.

The library is stored in `~/Downloads/Pinterest`. You can choose another folder in **Settings** (⌘,). If you move an existing library, move the whole folder, including the hidden `.pinsaver` folder, and then select it in Settings.

The first download of a large account takes a long time: PinSaver asks Pinterest for one page at a time, with a pause between requests.

## Understanding the numbers

Pinterest counts **pins**. PinSaver saves **images**. The two are not the same, so the totals rarely match.

### In the account list

| Number | Meaning |
| --- | --- |
| **Pins** | The pin count Pinterest shows for the profile |
| **Images downloaded** | Image files currently in that account's folder |

### In the status line of a download

For example: `12 new, 480 already there, 3 deleted, 25 pins without image, 1 errors · 510 pins checked`

| Number | Meaning |
| --- | --- |
| **new** | Images downloaded in this run |
| **already there** | Images Pinterest listed that are already in your library |
| **deleted** | Images you removed earlier; they are not downloaded again |
| **pins without image** | Pins that offer no picture to save, for example video-only pins |
| **errors** | Images that could not be loaded, plus boards that could not be read |
| **pins checked** | Different pins Pinterest returned in this run |

The first three and the last two count different things: images on one side, pins on the other. Each image and each pin is counted **once per run**, even if Pinterest lists it more than once.

### Why the totals differ

- **One pin, several images.** Carousels and multi-page story pins give you more images than pins.
- **Pins without a picture.** Video-only pins add to the pin count but not to the images.
- **Pins Pinterest does not hand out.** The profile's pin count can include pins that are no longer available, or secret pins when you are not signed in.
- **Images only you still have.** If a pin was removed from Pinterest after you saved it, the file stays in your library and is not part of the run's numbers.
- **The same picture saved twice.** Two different pins of the same picture are two files.

Pins that are on no board are stored in the folder `No board`.

## Deleting images

Deleting in PinSaver moves files to the Trash and records a checksum, so the image is not downloaded again. Images you delete in the Finder are not downloaded again either, because PinSaver remembers what it has already fetched. To get one back, restore it from the Trash into its folder.

If macOS refuses to move a file to the Trash, which can happen in iCloud Drive, PinSaver asks the Finder to do it. macOS then asks once whether PinSaver may control the Finder.

Deleting an account can keep or remove its images. If you remove them, a later download fetches them again.

## Keyboard and mouse

| Action | Keys |
| --- | --- |
| Move between accounts, albums and images | Tab, ⇧Tab |
| Move the selection | Arrow keys (with ⇧ to extend) |
| Select several images | ⇧-click, ⌘-click, ⌘A |
| Full screen | Double-click |
| Image details | ⌘I |
| Delete selected images | ⌫ |
| Delete without asking | ⌘⌫ |
| Larger or smaller thumbnails | ⌘+, ⌘−, pinch |
| New tab | ⌘T |
| In full screen | ← → Space to browse, I for details, ⌫ to delete, Esc or double-click to leave |

In full screen a circular arrow appears when a full round brings you back to the image you started with.

## Privacy

- PinSaver has no analytics, no advertising and no server of its own.
- It connects to Pinterest and its image servers. A third-party sign-in window connects to that provider.
- The session cookies are stored in your macOS keychain.
- If you leave **Remember email and password** switched on, PinSaver reads what you type into the Pinterest login form and stores it in your keychain, so it can fill the form next time. Switch it off if you do not want that.
- Images and their details stay in the folder you chose.

## Legal notice

PinSaver is an independent hobby project. It is **not affiliated with, endorsed by or sponsored by Pinterest**. Pinterest is a trademark of Pinterest, Inc.

- **Terms of service.** Pinterest's [Terms of Service](https://policy.pinterest.com/en/terms-of-service) and [Developer Guidelines](https://policy.pinterest.com/en/developer-guidelines) do not permit scraping or automated access without permission. PinSaver uses the website's internal interface. Pinterest may restrict or close your account.
- **No official API.** Pinterest's official API does not allow storing the data it returns, so it cannot be used for this purpose. For the same reasons PinSaver is not offered in the App Store.
- **Copyright.** Images on Pinterest usually belong to their creators. Saving them does not give you any rights. Keep copies for personal use only and do not publish or share them without permission. What private copying allows differs from country to country.
- **Your own account only.** Do not use PinSaver to collect other people's content.
- **Name.** Pinterest asks that other products do not use "Pin" in their name. This project may have to be renamed or withdrawn.
- **No warranty.** Use PinSaver at your own risk. It can stop working whenever Pinterest changes its website.

This is not legal advice. You are responsible for how you use the software.

## Building from source

1. Open `PinSaver.xcodeproj` in Xcode 26 or later.
2. To sign with your own team, create `Local.xcconfig` next to `Signing.xcconfig` containing `DEVELOPMENT_TEAM = YOURTEAMID`.
3. Run.

`scripts/release.sh` builds, signs, notarizes and packages the DMG. After editing this README, run `python3 scripts/build_help.py` to update the in-app help.

| File | Contents |
| --- | --- |
| `PinSaverApp.swift` | App, menus, tabs, keyboard focus |
| `ContentView.swift` | Main window and Settings |
| `Library.swift` | Accounts, albums, sorting, selection, deletion |
| `Downloader.swift` | A download run and its counters |
| `Pinterest.swift` | Requests to Pinterest, images of a pin |
| `Login.swift` | Sign-in sheet |
| `Storage.swift` | Keychain and download records |
| `Metadata.swift`, `InfoPanel.swift` | Pin details and inspector |
| `Viewer.swift` | Thumbnails and full screen |
| `PhotoAlbum.swift` | Export to Photos |
| `Platform.swift` | iCloud Drive file handling |
| `Help.swift` | Help window |

## License

[MIT](LICENSE) © 2026 Jörg Gudehus
