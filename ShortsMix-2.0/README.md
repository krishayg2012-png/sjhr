# ShortsMix 2.0

An offline, YouTube-Shorts-style player for iPhone (SwiftUI, iOS 17+, tuned for iPhone 14 Pro), plus an improved Windows/Mac/Linux downloader.

```
ShortsMix-2.0/
├─ App/ShortsMix/            iOS app (XcodeGen project.yml + Sources + Assets)
├─ Downloader/               shorts_downloader_improved.py, sources.txt, test_downloader.py
├─ Examples/ShortsMix/       real example comments/metadata/manifest/archive produced by a test run
└─ README.md
```

## 1. Feasibility report – downloading inside the iPhone app

| Component | Verdict | Why |
|---|---|---|
| **yt-dlp in a native iOS app** | **Not realistically possible (reliably)** | Python *can* be embedded (Python 3.13+ supports iOS officially; BeeWare's Python-Apple-support), and yt-dlp is pure Python, so metadata and comment extraction *can* run in principle. But: (1) YouTube now requires a JavaScript runtime (yt-dlp uses Deno/Node for signature/n-challenge solving). iOS doesn't let apps launch helper processes or run third-party JIT runtimes, and yt-dlp has no JavaScriptCore backend, so many formats fail or get throttled. (2) yt-dlp calls ffmpeg via `subprocess`, which iOS doesn't allow. (3) Background execution is limited to minutes, so long batches stop when the app is suspended. (4) YouTube changes break extractors often, and an in-app copy can't be updated with `pip install -U`; you'd have to rebuild and re-sign the app. (5) App Store rules don't allow YouTube downloaders, so it could only be sideloaded. |
| **FFmpeg on iOS** | **Possible with limitations** | It can be compiled as static libraries (as the now-retired FFmpegKit did) and called in-process. It can merge, remux and convert H.264/HEVC. There are no maintained prebuilt binaries, though: you have to build it yourself, mind LGPL/GPL licensing (x265 is GPL), and software encoding on the phone is slow and heats it up. Not needed for playback. |
| **FFprobe on iOS** | **Possible with limitations / replaced** | Same build route as FFmpeg. ShortsMix doesn't need it: **AVFoundation natively reports codec (hvc1/avc1), resolution, duration and tracks**, which is implemented in *Media Info*. |

**Recommendation (implemented):** keep downloading on the PC with the improved Python script, then sync the `ShortsMix` folder to the iPhone (iCloud Drive, a USB copy via Finder/iTunes into *On My iPhone*, or OneDrive). The app plays offline and never depends on the downloader.

**Dependencies:** PC: Python 3.9+, `pip install -U yt-dlp`, ffmpeg + ffprobe on PATH. iPhone: none (no third-party packages, no network, no login).

**Signing:** you need a **Mac with Xcode 15+**. A free Apple ID can install to your own iPhone, but the app expires after **7 days** (rebuild to refresh). A paid developer account (\$99/yr) gives 1-year signing. Not suitable for the App Store.

## 2. Downloader
```
pip install -U yt-dlp
python shorts_downloader_improved.py --root "D:\ShortsMix" --limit 50
python test_downloader.py          # offline test suite (needs ffmpeg with libx264/libx265)
```
* Selection: highest resolution ≤1080p → HEVC preferred over H.264 at equal height → MP4 → bitrate. AV1/VP9/other codecs are never selected, so videos with only those are **skipped and logged**. Audio must be AAC/M4A. Already-compliant files are only remuxed (no re-encode).
* **Note:** YouTube rarely serves HEVC, so expect most files to be H.264. The script never labels a file HEVC unless ffprobe confirms it.
* Each file is verified with ffprobe (actual codec, ≤1080 short side, duration vs. YouTube's). Anything that fails is **not** recorded as downloaded.
* History: `download_manifest.json` (written atomically, backed up if corrupt) + `archive.txt`. On every start it: marks interrupted downloads for retry, retries files you deleted, relinks renamed files by ID, and adopts unknown files on disk. `.part` files are kept in `staging/` so downloads can resume. Failed IDs are retried up to `--max-attempts`.
* Your source list: edit `sources.txt` (one URL per line). **I couldn't see your original script because no file was uploaded**, so paste your sources there.
* Folder layout: `videos/ comments/<ID>.json metadata/<ID>.json staging/ archive.txt playback_order.m3u download_log.txt download_manifest.json`

## 3. Building the iOS app (Mac required)
1. `brew install xcodegen`
2. `cd App/ShortsMix && xcodegen generate && open ShortsMix.xcodeproj`
3. Xcode ▸ Target ▸ Signing & Capabilities ▸ choose your Team; change the bundle ID if it's taken.
4. Connect the iPhone 14 Pro, turn on Developer Mode (Settings ▸ Privacy & Security), then Run (⌘R).

No XcodeGen? Create a new iOS App project in Xcode (SwiftUI, iOS 17), delete the generated `ContentView`/App file, drag in `Sources/*.swift` and `Assets.xcassets`, and set the orientation to Portrait.

## 4. Using the app
Library (top-right icon) ▸ **Add Folder** ▸ pick the `ShortsMix` folder. Videos stay where they are; ShortsMix keeps a security-scoped bookmark and reads them in place. Comments/metadata JSON are copied into the app so they work offline. Multiple folders are supported, and a video found in two folders appears once.
*Added Folders*: counts, status, open, rescan (swipe or inside), remove (with confirmation; original files are never deleted), and import errors.
*Delete All Shorts from App*: removes only ShortsMix's database, caches and thumbnails, with an option to keep watched history.

**iOS limitation:** if you move or rename the folder in Files, the bookmark can break; the folder then shows "Access lost – re-add folder". Watched history is keyed by video ID, so it survives re-adding.

Supported: MP4/MOV/M4V with H.264/HEVC, audio AAC/MP3/WAV/M4A. WebM/MKV/AVI/Opus/etc. are listed with a clear error and are not presented as playable.
