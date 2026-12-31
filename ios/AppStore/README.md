# App Store screenshots

One command builds the app, signs in to made-up accounts in the simulator and captures every screen:

```sh
nvm use && pnpm install
python3 ios/AppStore/capture.py
```

It prints the folder with the pictures. They're never written into the repository. Run it again after any change to the screens, and look at every picture before uploading.

| Option | What it does |
| --- | --- |
| `--device medium` | Only one size. Can be repeated |
| `--dirty` | Uses uncommitted changes under `ios/` |
| `--out FOLDER` | Puts the pictures in a new folder of your choice |

It waits for its turn in the queue `verify.sh` uses, and borrows a shut-down simulator. Afterwards it removes the app from it and shuts it down.

## Sizes

From [Apple's specification](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/), read on December 30, 2026. One to ten pictures per size, PNG or JPEG, without an alpha channel.

| Display | Pixels | Needed? |
| --- | --- | --- |
| Medium, with Dynamic Island (iPhone 18 Pro) | 1206 × 2622 | **Required** |
| Large (iPhone 18 Pro Max) | 1320 × 2868 | Optional. Without it Apple scales another size |
| iPhone Duo, outer | 1398 × 2034 | Optional until April 2027 |
| iPhone Duo, inner | 2007 × 2853 | Optional until April 2027 |

The script has captured the medium and large sizes. **The two Duo sizes haven't produced a full set yet.** The first try asked for the display that was off. That is fixed but not rerun. For the other two, use `--device medium --device large`.

**iPhone Duo** becomes required in April 2027 for apps built with the iOS 27.1 SDK or later. This project is built with 27.3. Uploading Duo pictures also puts a badge on the App Store page saying the app is made for it. The app is iPhone only, so it needs no iPad pictures.

## What they show

The training comes from [`demo-data.ts`](../../scripts/app-store/demo-data.ts), which also fills the reviewer's demo accounts. The date is pinned to Wednesday, December 16, 2026.

The app runs as a Debug build, because only Debug has the stand-in server with offline accounts. Its code isn't changed. The capture stops if a screen shows text that belongs to test builds. Screens that need an account, such as the trainer's clients, don't open in a Release build until `LiveSync.isEnabled` is on. **Upload these pictures only for a build with accounts on.**

`StoreScreenshots.swift` is copied into a temporary copy of the source, so it isn't part of the normal UI tests.
