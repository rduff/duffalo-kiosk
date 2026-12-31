# Duffalo Kiosk

An always-on display for a spare screen. It shows the date and time, the weather, a quotation, what happened on this day in history, a good-news chart from [Beautiful News](https://informationisbeautiful.net/beautifulnews/), and a slowly changing photo backdrop: from Unsplash, an album in Apple Photos or a folder of your own pictures.

![Duffalo Kiosk on a widescreen display: the date and time, a quotation, a Beautiful News chart about whale populations, the forecast and two stories from this day in history, over a photo of a mountain valley reflected in a lake](docs/images/wide.jpg)

It's laid out to fit any screen, at any resolution: widescreen, 4:3 or portrait.

<p>
  <img src="docs/images/portrait.jpg" alt="The same display on a portrait screen, with the panels stacked" height="420">
  &nbsp;
  <img src="docs/images/compact.jpg" alt="The same display on a 4:3 screen" height="420">
</p>

It comes as a Mac app, or as a small Node server you can open in any browser.

## The Mac app

The app shows the display full screen on the monitor you choose. It keeps that screen awake, hides the pointer when it's idle, and reloads the page if anything freezes. It needs macOS 14 (Sonoma) or later.

**To install it**, download the latest `Duffalo-Kiosk-<version>.dmg` from [Releases](https://github.com/rduff/duffalo-kiosk/releases), open it, and drag Duffalo Kiosk to Applications. It's signed and notarized, so it opens like any other app. It runs on Apple silicon and Intel Macs.

To build it yourself instead, see [For developers](#for-developers).

### Setting it up

Open Settings with ⌘,. If the display fills your main screen, move the pointer to the top edge to see the menu bar. Changes appear on the display within a second.

<p>
  <img src="docs/images/settings-general.png" alt="Settings, General tab: the display to use, fill the display, keep the display awake, open at login, layout, text size and checking for updates" width="49%">
  <img src="docs/images/settings-headlines.png" alt="Settings, Headlines tab: headlines from NPR" width="49%">
</p>

- **General:**
  - **Display:** which display to use.
  - **Display options:** fill the display or run in a window, keep the display awake, and open at login.
  - **Layout and text size:** the layout, which fits the screen's shape by default, and how large everything is.
  - **Updates:** whether to check for new versions.
- **Panels:**
  - **What to show:** turn any panel on or off. Beautiful News charts are off until you turn them on.
  - **Clock:** switch to 24-hour time.
  - **Weather:** find your town or address by name (or type its coordinates), and choose the units. Forecasts work anywhere in the world.
  - **Photo backdrop:** where the photos come from and how they're shown.
- **Headlines:** the feed that the ☰ button in the corner lists: NPR, BBC News, The Guardian, The New York Times, or any other RSS or Atom feed. Until you choose one, there's no button.

The **Display** menu has **Reload** (⌘R) and **Fill the Display** (⌃⌘F), which switches between full screen and a window.

**Updates:** once a day the app checks GitHub for a newer version. When there is one, **Download Version…** appears in the Duffalo Kiosk menu and in Settings; it never interrupts the display. **Check for Updates…** in the same menu checks right away.

### The photo backdrop

<img src="docs/images/settings-panels.png" alt="Settings, Panels tab: the panels to show, 24-hour time, the weather location and units, and the photo backdrop set to an album in Photos" width="420" align="right">

Choose where the photos come from:

- **An album in Photos:** Favorites, any of your albums, or a shared album. The first time, the app asks for permission to read your library. Photos that are only in iCloud are downloaded as needed.
- **A folder:** any folder of pictures (JPEG, HEIC, PNG and most other formats), optionally with its subfolders.
- **Unsplash:** a new landscape photo each day, credited to its photographer in the corner of the display. This needs a free access key from [Unsplash](https://unsplash.com/developers).

From a large album or folder, the app shows up to 1,000 photos, a different selection each day. Photos are scaled to the screen and kept in a cache, which the app clears out after 30 days.

You can change the photo every 1 to 60 minutes. Each photo can either fill the screen, cropping its edges, or be shown whole on a blurred copy of itself, which suits portrait photos on a landscape screen.

If the photos can't be read (permission was turned off, or the folder is gone), the backdrop shows the Unsplash photos already saved instead.

<br clear="right">

### Privacy

The app sends nothing about you anywhere. It fetches:

- the forecast for your location, from the National Weather Service (in the US) or Open-Meteo (elsewhere);
- the day's history stories from Wikipedia;
- a chart a day from Beautiful News, if you turn it on;
- headlines from the feed you chose, if any;
- a daily photo from Unsplash, if you use it;
- once a day, the number of the latest version from GitHub, unless you turn that off.

When you look up a place in Settings, the name you type goes to Apple Maps to find it.

Your photos never leave your Mac: the app reads them from Photos or your folder and shows them on the display. You can turn off Photos access at any time in System Settings › Privacy & Security › Photos.

### Where it keeps things

- **Settings:** `~/Library/Application Support/Duffalo Kiosk/settings.json`. You can edit this file instead of using the Settings window; it uses the format described under [Settings file](#settings-file).
- **Saved data:** feed data, saved backdrops and scaled photos are in the same folder.
- **Log:** `~/Library/Logs/Duffalo Kiosk/`.

To remove the app completely, quit it, turn off **Open at login**, then delete the app and these two folders.

## Running it in a browser

Without the Mac app, the display runs as a small Node server that you open in a browser, full screen. This works on any computer with [Node.js](https://nodejs.org/) 20 or later:

```bash
git clone https://github.com/rduff/duffalo-kiosk.git
cd duffalo-kiosk
npm install
npm start
```

Then open <http://localhost:3000/kiosk/> and make the window full screen. The server listens only on this machine (127.0.0.1), not on your network.

The Node server reads its settings from `~/.kiosk-settings.json`; set `KIOSK_SETTINGS` to use another path. Changes reach the screen within a minute, and a file with a mistake in it is ignored, so the last good settings stay.

For the photo backdrop, put a free [Unsplash](https://unsplash.com/developers) access key in `~/.kiosk.env`:

```
UNSPLASH_ACCESS_KEY=your-key
```

Without a key the backdrop stays plain grey and everything else works. Photos are kept in `images/backgrounds/`, so any images you put there are shown too.

The browser version is simpler than the app: its weather covers the US only, it doesn't credit Unsplash photographers, and Apple Photos albums and folders elsewhere are Mac app only.

## Settings file

The Mac app and the Node server use the same settings format. The file only needs what you want to change; everything else keeps its default.

```json
{
  "panels": {
    "weather": { "location": "40.7128,-74.0060", "units": "imperial" },
    "clock": { "hour12": false },
    "quotes": { "enabled": false }
  }
}
```

| Setting | Default | What it does |
| --- | --- | --- |
| `layout` | `"auto"` | `"wide"`, `"compact"` or `"portrait"`; `"auto"` picks one from the screen's shape |
| `textScale` | `1` | Makes everything larger or smaller |
| `panels.<name>.enabled` | `true` | Turns a panel off. Names: `background`, `calendar`, `clock`, `weather`, `history`, `quotes`, `beautiful` (off by default) |
| `panels.clock.hour12` | `true` | 12- or 24-hour time |
| `panels.weather.location` | none | `"latitude,longitude"`; the weather panel needs it |
| `panels.weather.units` | `"imperial"` | `"imperial"` or `"metric"` |
| `panels.background.interval` | `10` | Minutes per photo |
| `panels.background.fit` | `"fill"` | `"fill"` crops each photo to cover the screen; `"fit"` shows the whole photo on a blurred copy of itself |
| `panels.background.source` | `"unsplash"` | Mac app only: `"unsplash"`, `"photos"` (an album in Apple Photos, chosen in Settings) or `"folder"` |
| `panels.background.folder` | none | Mac app only: the folder for `"folder"`; `panels.background.subfolders` (default `true`) includes its subfolders |
| `controls.newsFeed` | none | The RSS or Atom feed the ☰ button lists; with none there's no button |
| `controls.news` | `true` | Set to `false` to hide the ☰ button even with a feed |

To try a layout or size in a browser without editing the file, add `?layout=portrait` or `?textScale=1.2` to the address.

## Where things come from

- **Weather:** the US [National Weather Service](https://www.weather.gov/documentation/services-web-api) in the United States. Elsewhere, the Mac app uses [Open-Meteo](https://open-meteo.com/) (data under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)) and writes the forecast text itself.
- **This day in history:** Wikipedia's [On this day](https://api.wikimedia.org/wiki/Feed_API/Reference/On_this_day), with text under [CC BY-SA](https://creativecommons.org/licenses/by-sa/4.0/).
- **Quotations:** about 8,700 entries from John Bartlett's *Familiar Quotations*, 9th edition (1901), from [Project Gutenberg](https://www.gutenberg.org/ebooks/27889). It's in the public domain. `extract_quotes.py` rebuilds `quotes.json` from the Gutenberg EPUB.
- **Headlines (☰):** the feed you choose. Each publisher's terms apply; most allow personal use.
- **Beautiful News charts (off by default):** one chart a day from Information is Beautiful's [Beautiful News](https://informationisbeautiful.net/beautifulnews/), by David McCandless. The charts are under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/), and the display credits them in its corner.

## For developers

- **Code layout:**
  - The display is one page: `index.html` and `styles.css`.
  - `server.js` serves the page and its feeds for browsers.
  - `mac/` holds the Mac app, a Swift package. The app serves the same page to a built-in web view and fetches the feeds itself, in `mac/Sources/DuffaloKiosk/`.
- **Building the app:** you need Xcode or its command-line tools (`xcode-select --install`).
  - `cd mac && ./build.sh` builds `mac/build/Duffalo Kiosk.app` for Apple silicon and Intel, signed for this Mac only.
  - `./build.sh --release` signs it with your Developer ID instead, so macOS remembers the permissions you grant across builds.
  - `./release.sh` makes a notarized DMG for others to download; the top of the script explains the one-time setup.
  - The version comes from `package.json`. The icon is drawn in `mac/Icon/AppIcon.svg`; `node mac/Icon/make-icon.mjs` rebuilds `AppIcon.icns` from it.
- **Testing the app without a person at the screen:** the app has options for this. Set `DUFFALO_KIOSK_HOME` to a scratch folder to keep test runs away from your real settings.
  - `--self-test out.png --size 1920x1080` renders the display to an image.
  - `--settings-snapshot dir` draws each Settings tab.
  - `--photos-report` checks Photos access and lists albums. Start the app with `open`, not straight from a shell, so macOS asks for permission on the app's behalf.

## Credits and license

MIT. See [LICENSE](LICENSE).

- The app icon is original to this project.
- The weather icons are [Meteocons](https://github.com/basmilius/meteocons) by Bas Milius, under the MIT license ([images/icons/LICENSE-meteocons.txt](images/icons/LICENSE-meteocons.txt)).
- The photo in the screenshots is [Oolah Valley](https://commons.wikimedia.org/wiki/File:Oolah_Valley_(16089307144).jpg), Gates of the Arctic National Park: NPS photo by Cadence Cook, in the public domain.
- The stories in the screenshots are from Wikipedia, under CC BY-SA, with public-domain portraits of Queen Victoria (Alexander Bassano, 1882) and Arthur Guinness.
- The chart in the screenshots is [Whale populations are bouncing back](https://informationisbeautiful.net/beautifulnews/3046-whale-populations-bouncing-back/) by David McCandless, InformationIsBeautiful.net, under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).
