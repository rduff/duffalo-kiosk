# Duffalo Kiosk

An always-on display for a spare screen. It shows:

- the date and time
- the weather
- a quotation that changes every 20 seconds
- what happened on this day in history
- a slowly changing photo backdrop

It's laid out to fit any screen: widescreen, 4:3 or portrait, at any resolution.

A signed Mac app is on the way. Until then, it runs as a small Node server that you open in a browser, full screen.

## Run it

You need [Node.js](https://nodejs.org/) 20 or later.

```bash
git clone https://github.com/rduff/duffalo-kiosk.git
cd duffalo-kiosk
npm install
npm start
```

Then open <http://localhost:3000/kiosk/> and make the window full screen. The server listens only on this machine (127.0.0.1), not on your network.

## The Mac app (in progress)

`mac/` holds a native Mac app that shows the same page without Node or a browser. It fetches the feeds itself, fills a chosen display, keeps the screen awake, hides an idle pointer, reloads the page if it crashes or freezes, and has a Settings window (⌘,) for everything below. Its backdrop can also show an album from Apple Photos or a folder of pictures. It needs macOS 14 or later and Xcode's command-line tools to build:

```bash
cd mac
./build.sh            # builds mac/build/Duffalo Kiosk.app for this Mac
./build.sh --release  # signs with your Developer ID instead
```

The app keeps its settings in `~/Library/Application Support/Duffalo Kiosk/settings.json` (same format as below) and its log in `~/Library/Logs/Duffalo Kiosk/`. Signed, notarized downloads will come with the first release.

## Settings

Settings live in `~/.kiosk-settings.json`; set `KIOSK_SETTINGS` to use another path. The file only needs what you want to change; everything else keeps its default. Changes reach the screen within a minute, and a file with a mistake in it is ignored, so the last good settings stay.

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
| `controls.news` | `true` | The ☰ button, which opens the latest headlines |
| `controls.links` | `[]` | More corner buttons, each opening a page: `{ "icon": "⌂", "label": "Home", "url": "http://…" }` |

To try a layout or size without editing the file, add `?layout=portrait` or `?textScale=1.2` to the address.

### Photo backdrop

The backdrop downloads one new landscape photo a day from [Unsplash](https://unsplash.com/developers). It needs a free Unsplash access key. Put the key in `~/.kiosk.env`:

```
UNSPLASH_ACCESS_KEY=your-key
```

Without a key the backdrop stays plain grey and everything else works. Photos are kept in `images/backgrounds/`, so any images you put there are shown too.

## Where things come from

- **Weather:** the US [National Weather Service](https://www.weather.gov/documentation/services-web-api). It only covers the United States for now.
- **This day in history:** Wikipedia's [On this day](https://api.wikimedia.org/wiki/Feed_API/Reference/On_this_day), with text under [CC BY-SA](https://creativecommons.org/licenses/by-sa/4.0/).
- **Quotations:** about 8,700 entries from John Bartlett's *Familiar Quotations*, 9th edition (1901), from [Project Gutenberg](https://www.gutenberg.org/ebooks/27889). It's in the public domain. `extract_quotes.py` rebuilds `quotes.json` from the Gutenberg EPUB.
- **Headlines (☰):** The New York Times home-page RSS feed, for personal use.
- **Beautiful News (off by default):** saves one chart a day from [informationisbeautiful.net](https://informationisbeautiful.net/beautifulnews/), for personal use. It needs Google Chrome installed.

## License

MIT. See [LICENSE](LICENSE).

The weather icons are [Meteocons](https://github.com/basmilius/meteocons) by Bas Milius, under the MIT license ([images/icons/LICENSE-meteocons.txt](images/icons/LICENSE-meteocons.txt)).
