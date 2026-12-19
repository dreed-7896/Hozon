# Hozon

A video player and downloader for iOS that saves videos, files and torrents, with a built-in browser for finding videos to save, maintained by Raahat. The app opens on the **Library**; a dock at the bottom switches between Library and **Downloads** and opens the **Browser**, which slides up over both and slides back down from its own Downloads button. Formerly Drift, and Stash before that.

## Install

Add this source in **SideStore**, **AltStore** or **LiveContainer**:

```
https://github.com/dreed-7896/hozon/releases/download/nightly/source.json
```

Every successful build on `main` publishes a new IPA to it. iOS/iPadOS 16 or later is required. Builds since the bundle ID change install as a new app next to older ones.

## Library (home)

- Your folders as cards: Downloads first, then your own folders, then folders added from the Files app (and torrent storage locations). Each card shows pictures of the videos inside, how many are downloading, how much is watched, and what it holds
- **Add a folder from Files** (in the menu at the top) reads a folder from the Files app where it is (On My iPhone, iCloud Drive, another app's folder, a USB drive), without copying; hold its card to remove it from the Library (the files stay)
- A floating play button over the dock continues the video you were last watching
- A folder shows its folders, then its files: each video with its picture, length, and Watched or the time left; anything still downloading with its live progress and status (downloading, paused, waiting); sort by name, newest or size, make a folder, import into it, or see all its videos (and its subfolders') in a grid
- Episodes keep their number and their own name in the title ("Show S04E01 · Chapter One")
- Videos pick up where you left off, from anywhere they're opened; next and previous play the folder's other videos. Played to the end counts as watched
- Hold a video (or tap ⋯) for its options: resume or start over, mark as watched, rename, move to a folder, share, delete, and what it is (resolution, codecs, size, where it came from). Other files have Share, Rename, Move and Delete
- Search finds files in every folder; the menu at the top has New folder, Add a folder from Files, Import from Files and Settings
- First run: Open browser, Paste a link, Import from Files and Add a folder from Files

## Downloads

- A card at the top shows what's downloading right now: how many, the combined speed and overall progress (tap it to see only active downloads)
- Filter chips: All, Active, Done and Failed (Failed appears only when something failed), with counts
- Each row has its thumbnail, status, size and speed, and a round pause/resume button with the progress around it; swipe to pause, resume or delete, long-press for a preview and more
- **＋** at the top to add a download (paste a web page, file or magnet link); sort (name, date, size) and group by status from the sort button; Settings next to it; Select for batch start, pause, recheck and delete
- The dock at the bottom: **Library**, **Downloads** (with how many are running) and **Browser** (with the number of open tabs)
- First run shows how to save a video, with Paste a link and Open browser

## Browser

- One bottom dock: address bar with the ad-block shield, then Back, Forward/Home, Menu, Downloads (back to the Downloads screen, showing the combined download speed) and Tabs. Tabs and pages stay open while you're in Downloads. The status bar and the area around the dock take the page's own colors (its theme color, else the color along its edges). It tucks away while you scroll down, sits on the keyboard while you type an address, and hides while you type into a page
- Start page: square page thumbnails of your favorite sites, centered on screen
- Bookmarks in folders (create, rename, move, delete), shown as square page thumbnails (taken when you save a page and refreshed when you visit it); history shows site icons
- Dark pages: sites with their own dark theme use it, other pages get their colors remapped (no inverting); switching applies to open pages right away
- Optional auto-clear: history is cleared (and tabs closed) when you come back after a chosen time away
- Videos you start on a page play in Hozon's player (resuming where the page was), with a Save button
- Sign-in: the browser identifies itself like Mobile Safari, so sites such as Google accept and keep sign-ins. Passkeys and saving passwords to iCloud Keychain need Apple's browser entitlement, which a sideloaded app can't have
- Menu sheet: ad blocker for this site, desktop site, dark pages, private tab, find on page, bookmarks, history, downloads, files, settings, search engine (Google, DuckDuckGo, Bing, Brave), clear browsing data
- Settings are grouped: Appearance, Browser, Downloads (with a separate Torrents page for seeding, upload speed and network), Storage, Privacy & security, File sharing
- Tabs and private tabs: swipe the address bar left/right to switch tabs, hold the tabs button to open a new tab; long-press Back for history, pull to refresh
- Long-press a link to open it in a new or private tab, download it or bookmark it
- Address suggestions with a Search/Go row, bookmarks and history with site icons
- The dock's Downloads button shows a live progress ring

### Ad blocker

On by default; turn it off per site from the shield or the menu.

- Blocks requests to ad, tracker and video-ad servers (bundled lists, refreshed weekly from Peter Lowe's list and AdAway), including video ad networks such as Google IMA, FreeWheel and SpotX and pop-under networks
- Blocks third-party ad scripts by path (ad loaders, pop-under and push-ad scripts) and removes invisible full-screen click-jacking overlays
- Hides common ad containers and YouTube ad slots, strips ads from YouTube's player data and skips any that still play
- Blocks pop-ups and pop-unders from other sites (with an option to open one you wanted) and ad-network redirects

### Saving videos

Play a video on any site. When Hozon sees it, a download button appears above the bottom bar; tap it to list the videos on the page and **Save** one. Hozon watches `<video>` elements, media requests the page makes (including inside embedded players) and video URLs opened directly.

- **Files** (MP4, WebM, MOV…) download with parallel connections, using the page's cookies and referrer.
- **HLS streams** (`.m3u8`) download segment by segment at the best quality, decrypt AES-128 streams, and save as one `.ts` (or `.mp4` for fMP4 streams) that the built-in player opens. They pause and resume where they stopped.
- DASH streams and DRM-protected video can't be saved; they are listed as not supported.

## Sharing to Hozon

Share a web page, a file link or a magnet link from any app and choose **Hozon**. Hozon opens and starts the download without a confirmation sheet.

- **Safari pages:** the share runs a small script on the page that finds the video playing on it. Hozon downloads that video and saves the page as the download's **Website**.
- **Links from other apps:** if the link is a web page, Hozon loads it and looks for its video (Open Graph video tags, `<video>`/`<source>` tags, embedded video links). Direct file links download as they are.
- **Expired links:** open the download and tap **Fetch again from website**. Hozon finds the video on the saved page again and restarts the download from the fresh link. **Open website** opens the page in your browser.

Streaming-only videos (HLS/DASH or browser `blob:` players) have no single file to save. Hozon lists the page as failed and keeps its website so you can open it.

iOS lets a share extension open its app only through a workaround. If iOS refuses, the share card shows **Open Hozon** and the link stays queued. A LiveContainer guest cannot register its own share extension; install Hozon through SideStore/AltStore for its own share-sheet entry.

## Downloading

- Web page video detection, with the source website saved for every download
- Direct HTTP/HTTPS downloads with up to 16 parallel connections (4 by default) and automatic single-connection fallback
- Torrents and magnet links, saved in the Downloads folder next to file downloads (unless you pick another storage location)
- A folder's Videos button (in the Library) shows the videos in it and its subfolders in a grid, with duration badges
- Built-in VLC player: controls over the picture in landscape and above and below it in portrait; previous, play/pause and next in the middle at the bottom, with Fit and Rotate at the end; Picture in Picture (can be turned off in Settings › Player); playback settings (speed, audio track, video fit, sleep timer, mute, subtitles, lock); subtitles (the file's tracks, on-device generated ones, text size); delete for saved videos; hold for 2× speed; sound stays off while dragging the timeline or swiping to seek; double-tap either side to skip 10 seconds; and streaming from web pages. The picture fits the screen's height in landscape and its width in portrait until you pick a fit. Swiping to seek or to change brightness or volume clears the screen and shows only a small readout
- Download thumbnails use the site's own picture for the video (player poster or page image) when there is one
- One Live Activity for everything downloading: overall progress, how many (or the name of the only one), combined speed and time left; the Dynamic Island shows the progress ring and the live speed, and tapping opens Downloads
- RSS feeds, WebDAV sharing and Files app integration
- Background downloads, app lock, iPhone and iPad layouts

## Development

Clone with submodules:

```sh
git clone --recurse-submodules https://github.com/dreed-7896/hozon.git
cd hozon
brew install boost
./Submodules/LibTorrent-Swift/make.sh
open iTorrent.xcworkspace
```

All work is committed and pushed directly to `main`; no other branches are created (see `CLAUDE.md`).

Use Xcode 26.6 and the `iTorrent` scheme. The inherited workspace and target names are retained as internal build identifiers. The installed app is named `Hozon` (formerly Drift and Stash) (the built product is still `Pulled.app`). The bundle identifier is `com.dreed7896.hozon` (App Group `group.com.dreed7896.hozon.live-activity`). It replaced `com.dreed7896.IDownloader`, so builds from before the change install as a separate app and don't carry over its downloads or settings. The repository was renamed from IDownloader to hozon; the old source URL redirects to the new one.

The **Build and publish Hozon** workflow (the IPA is `Hozon.ipa`) builds each push to `main` and publishes it. Each build gets its own version (`1.0.<run number>`) and permanent release download URL. The source metadata reads the version, bundle identifier, minimum iOS version, and size from the actual packaged IPA.

## Credits and license

Hozon is based on [iTorrent by XITRIX (Daniil Vinogradov)](https://github.com/XITRIX/iTorrent), distributed under the [MIT license](LICENSE.txt). The original copyright notice is preserved. This is an independently maintained project and does not automatically synchronize with upstream.

Includes LibTorrent, LibTorrent-Swift, MVVMFoundation, GCDWebServer, SwiftVLC, [Hugeicons](https://hugeicons.com) free icons (MIT, see `docs/licenses`), and other dependencies under their respective licenses.
