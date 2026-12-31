#!/usr/bin/env node
import os from "os";
import fs from "fs";
import { fileURLToPath } from "url";
import path from "path";
import axios from 'axios';
import fastify from "fastify";
import cors from "@fastify/cors";
import staticPlugin from "@fastify/static";
import puppeteer from "puppeteer-core";

const app_filename = fileURLToPath(import.meta.url);
const app_directory = path.dirname(app_filename);
const hostname = os.hostname();
const app = fastify({ routerOptions: { ignoreTrailingSlash: true } });

function findChromiumPath() {
    const candidates = [
        process.env.BROWSER,
        process.env.CHROME,
        "/usr/bin/chromium-browser",
        "/Applications/Chromium.app/Contents/MacOS/Chromium",
        "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    ];
    for (const p of candidates) {
        if (!p) continue;
        try {
            if (fs.existsSync(p)) return p;
        } catch (e) {
            // ignore
        }
    }
    return null;
}

// Secrets live outside the repo (and outside the rsync deploy) so they are never
// committed. Format is plain KEY=VALUE lines; anything already in the environment wins.
function loadSecrets(file) {
    try {
        for (const line of fs.readFileSync(file, "utf8").split("\n")) {
            const trimmed = line.trim();
            if (!trimmed || trimmed.startsWith("#")) continue;
            const eq = trimmed.indexOf("=");
            if (eq < 1) continue;
            const key = trimmed.slice(0, eq).trim();
            if (!process.env[key]) process.env[key] = trimmed.slice(eq + 1).trim();
        }
    } catch (err) {
        if (err.code !== "ENOENT") log(`could not read secrets from ${file}: ${err.message}`);
    }
}

const chromiumPath = findChromiumPath();
loadSecrets(process.env.KIOSK_ENV || path.join(os.homedir(), ".kiosk.env"));
const UNSPLASH_ACCESS_KEY = process.env.UNSPLASH_ACCESS_KEY;
const logfile = process.env.LOG || path.join(app_directory, "kiosk.log");
const port = Number(process.env.PORT) || 3000;

// --- Settings ----------------------------------------------------------------
// What the display shows is configured in a JSON file outside the app directory (a
// deploy's rsync --delete would remove it from there). Only the keys being changed need
// to appear in it; everything else comes from these defaults. The file is re-read when
// it changes, and the page reloads itself when the result does.
const DEFAULT_SETTINGS = {
    layout: "auto",         // auto (by screen shape), wide, compact or portrait
    textScale: 1,           // multiplies the size the layout picks for the screen
    panels: {
        background: { enabled: true },
        calendar: { enabled: true },
        clock: { enabled: true, hour12: true },
        weather: { enabled: true, location: null, units: "imperial" }, // location: "lat,lon"
        history: { enabled: true },
        quotes: { enabled: true },
        // Off unless asked for: it saves charts from informationisbeautiful.net, for personal use.
        beautiful: { enabled: false },
    },
    controls: {
        news: true,
        newsFeed: null,     // the RSS or Atom feed the ☰ button lists; no feed, no button
    },
};
const settingsFile = process.env.KIOSK_SETTINGS || path.join(os.homedir(), ".kiosk-settings.json");

function mergeSettings(base, over) {
    if (over === undefined) return structuredClone(base);
    const isObject = v => v && typeof v === "object" && !Array.isArray(v);
    if (!isObject(base) || !isObject(over)) return structuredClone(over);
    const out = structuredClone(base);
    for (const [key, value] of Object.entries(over)) out[key] = mergeSettings(base[key], value);
    return out;
}

const settings = {
    mtime: null,
    value: structuredClone(DEFAULT_SETTINGS),
    // A broken edit keeps the last good settings rather than resetting the display.
    current() {
        let mtime = 0;
        try { mtime = fs.statSync(settingsFile).mtimeMs; } catch (_) { /* no file: defaults */ }
        if (mtime === settings.mtime) return settings.value;
        settings.mtime = mtime;
        if (!mtime) {
            settings.value = structuredClone(DEFAULT_SETTINGS);
            return settings.value;
        }
        try {
            settings.value = mergeSettings(DEFAULT_SETTINGS, JSON.parse(fs.readFileSync(settingsFile, "utf8")));
            log(`loaded settings from ${settingsFile}`);
        } catch (err) {
            log(`could not read settings from ${settingsFile}, keeping the previous ones: ${err.message}`);
        }
        return settings.value;
    },
    panel: name => settings.current().panels[name] || {},
};

async function downloadImage(imageUrl, outputPath) {
    const response = await axios.get(imageUrl, {
        responseType: 'stream',
        headers: { 'User-Agent': 'Mozilla/5.0' },
    });
    const writer = fs.createWriteStream(outputPath);
    response.data.pipe(writer);
    return await new Promise((resolve, reject) => {
        writer.on('finish', resolve);
        writer.on('error', reject);
    });
};

async function getImageDirFilenames(dir, origin) {
    const dirPath = path.join(app_directory, "images", dir);
    fs.mkdirSync(dirPath, { recursive: true });
    const { promisify } = await import('util');
    const readdirAsync = promisify(fs.readdir);
    const files = await readdirAsync(dirPath);
    return files
        .filter(file => /\.(jpe?g|png|webp|gif|avif|svg)$/i.test(file))
        .map(file => `${origin}/kiosk/images/${dir}/${file}`);
}

// Day-long timers can fire up to a second early (seen on macOS). Running then meant a midnight task
// ran at 23:59:59 (fetching the previous day's history) and, since today's target was
// still ahead, was rescheduled to run again a second later (two background downloads a
// night). So an early fire just waits out the remainder, and the task runs once, on time.
function runat(hour, minute, second, func) {
    const target = new Date();
    target.setHours(hour, minute, second, 0);
    if (target <= Date.now()) target.setDate(target.getDate() + 1);
    const fire = async () => {
        if (Date.now() < target) return setTimeout(fire, target - Date.now());
        try { await func(); }
        catch (err) { log(`Error in scheduled task: ${err}`); }
        runat(hour, minute, second, func);
    };
    return setTimeout(fire, target - Date.now());
}

const LOG_MAX_BYTES = 5 * 1024 * 1024;
let logWritesSinceCheck = 0;

// Keep one previous generation so an unattended display can run for months
// without the log filling the disk.
function rotateLogIfLarge() {
    if (logWritesSinceCheck++ % 100 !== 0) return;
    try {
        if (fs.statSync(logfile).size < LOG_MAX_BYTES) return;
        fs.renameSync(logfile, `${logfile}.1`);
    } catch (_) { /* missing log, or a rotation raced us; either way just keep writing */ }
}

function log(message) {
    const timestamp = new Date().toISOString();
    const entry = `[${timestamp}] ${message}\n`;
    if (!logfile) {
        console.log(entry);
        return;
    }
    rotateLogIfLarge();
    fs.appendFile(logfile, entry, err => {
        if (err) console.error(`Failed to write to log file: ${err.message}`);
    });
}

async function shutdown(signal) {
    try {
        log(`Received ${signal}, shutting down...`);
        // Clear any scheduled timers
        if (Array.isArray(app.timers)) {
            app.timers.forEach(id => { try { clearTimeout(id); } catch (_) { } });
        }
        if (app.tickTimer) clearInterval(app.tickTimer);
        await app.close();
        log(`Server closed successfully.`);
        process.exit(0);
    } catch (err) {
        log(`Error during shutdown: ${err.message}`);
        process.exit(1);
    }
};

const update = {
    backgrounds: async () => {
        try {
            const accessKey = UNSPLASH_ACCESS_KEY;
            if (!accessKey) throw new Error("UNSPLASH_ACCESS_KEY is not set");
            const apiUrl = `https://api.unsplash.com/photos/random?query=nature&orientation=landscape`;
            const apiRes = await fetch(apiUrl, {
                headers: { Authorization: `Client-ID ${accessKey}` }
            });
            if (!apiRes.ok) throw new Error(`Unsplash API error: ${apiRes.status}`);
            const photo = await apiRes.json();
            const imageUrl = `${photo.urls.raw}&w=1920&h=1080&fit=crop`;
            const filename = `${photo.id}.jpg`;
            const destPath = path.join(app_directory, "images", "backgrounds", filename);
            fs.mkdirSync(path.dirname(destPath), { recursive: true });
            const imgRes = await fetch(imageUrl);
            const buffer = await imgRes.arrayBuffer();
            fs.writeFileSync(destPath, Buffer.from(buffer));
            log(`saved new background image to: ${destPath} (photo by ${photo.user.name})`);
            return { url: path.join("images", "backgrounds", filename) };
        } catch (err) {
            log(`error fetching background: ${err}`);
            return null;
        }
    },
    history: async () => {
        try {
            const now = new Date(), month = now.getMonth() + 1, day = now.getDate();
            const url = `https://api.wikimedia.org/feed/v1/wikipedia/en/onthisday/selected/${month}/${day}`;
            const resp = await axios.get(url, { headers: { 'User-Agent': 'Duffalo-Kiosk/1.0 (https://github.com/rduff/duffalo-kiosk)', 'Accept': 'application/json' } });
            log(`Fetched history for ${month}/${day}`);
            return resp.data && resp.data.selected ? resp.data.selected : null;
        } catch (err) {
            log(`error fetching history: ${err}`);
            return null;
        }
    },
    quotes: async () => {
        try {
            if (!update.quotes.all) {
                const file = path.join(app_directory, "quotes.json");
                update.quotes.all = JSON.parse(fs.readFileSync(file, "utf8"));
            }
            const all = update.quotes.all;
            const picked = [];
            const taken = new Set();
            while (picked.length < 100 && taken.size < all.length) {
                const index = Math.floor(Math.random() * all.length);
                if (taken.has(index)) continue;
                taken.add(index);
                picked.push(all[index]);
            }
            log(`Selected ${picked.length} quotes from ${all.length} in the local collection`);
            return picked;
        } catch (err) {
            log(`error loading quotes: ${err}`);
            return null;
        }
    },
    weather: async () => {
        try {
            const { location, units } = settings.panel("weather");
            if (!location) throw new Error(`no weather location set (panels.weather.location in ${settingsFile})`);
            const endpoints = await update.endpoints(location);
            if (!endpoints) throw new Error("could not resolve weather endpoints");
            // NWS writes the forecast text in either unit system.
            const forecastUrl = endpoints.forecast + (units === "metric" ? "?units=si" : "");
            const [alerts, forecast, conditions] = await Promise.all([
                update.alerts(endpoints.alerts),
                update.forecast(forecastUrl),
                update.observation(endpoints.stations)
            ]);
            log(`Fetched weather data for ${endpoints.city}`);
            return { alerts, forecast, conditions };
        } catch (err) {
            log(`error fetching weather data: ${err}`);
            return null;
        }
    },
    endpoints: async xy => {
        try {
            // NWS redirects coordinates given to more than 4 decimal places.
            const [lat, lon] = String(xy).split(",").map(n => Number(n).toFixed(4));
            const resp = await fetch(`https://api.weather.gov/points/${lat},${lon}`);
            const json = await resp.json();
            const prop = json.properties;
            const loc = prop.relativeLocation.properties;
            const elements = prop.forecastZone.split("/");
            const zone = elements[elements.length - 1];
            return {
                stations: prop.observationStations,
                zone: zone,
                city: loc.city + ", " + loc.state,
                forecast: prop.forecast,
                alerts: "https://api.weather.gov/alerts/active/zone/" + zone
            };
        } catch (err) {
            log(`error fetching weather endpoints: ${err}`);
            return null;
        }
    },
    forecast: async endpoint => {
        try {
            const response = await fetch(endpoint);
            const json = await response.json();
            let periods = [];
            for (let index = 0; index < 5; index++) {
                periods.push({
                    name: json.properties.periods[index].name,
                    isDaytime: json.properties.periods[index].isDaytime,
                    forecast: json.properties.periods[index].detailedForecast,
                    shortForecast: json.properties.periods[index].shortForecast
                });
            }
            return periods;
        } catch (err) {
            log(`error fetching forecast: ${err}`);
            return null;
        }
    },
    alerts: async endpoint => {
        try {
            const resp = await fetch(endpoint);
            const json = await resp.json();
            let features = [];
            json.features.forEach(feature => {
                features.push({
                    head: feature.properties.event,
                    desc: feature.properties.description
                });
            });
            return features;
        } catch (err) {
            log(`error fetching weather alerts: ${err}`);
            return null;
        }
    },
    observation: async endpoint => {
        try {
            const response = await fetch(endpoint);
            const json = await response.json();
            // NWS posts intermittent partial observations with empty textDescription
            // and null icon between full METARs. Pull a window and pick the freshest
            // entry that has a usable textDescription.
            const obsList = json.features[0].id + "/observations?limit=10";
            const obsResponse = await fetch(obsList);
            update.observation.expires = new Date(obsResponse.headers.get("expires"));
            update.observation.expires.setMinutes(update.observation.expires.getMinutes() + 20);
            const obsJson = await obsResponse.json();
            const features = obsJson.features || [];
            const usable = features.find(f => f.properties && f.properties.textDescription);
            return usable || features[0] || null;
        } catch (err) {
            log(`error fetching weather observation: ${err}`);
            return null;
        }
    },
    news: async () => {
        try {
            const url = settings.current().controls.newsFeed;
            if (!url) return null;
            const resp = await axios.get(url, { headers: { 'User-Agent': 'Duffalo-Kiosk/1.0', 'Accept': 'application/rss+xml, application/xml, text/xml' }, responseType: 'text', timeout: 10000 });
            const xml = resp.data;
            const namedEntities = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ' };
            const decodeEntities = s => s.replace(/&(amp|lt|gt|quot|apos|nbsp|#x?[0-9a-fA-F]+);/g, (_, code) => {
                if (code[0] === '#') {
                    const num = code[1] === 'x' || code[1] === 'X' ? parseInt(code.slice(2), 16) : parseInt(code.slice(1), 10);
                    return Number.isFinite(num) ? String.fromCodePoint(num) : _;
                }
                return namedEntities[code] ?? _;
            });
            const cleanText = s => decodeEntities(s.replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, '$1').replace(/<[^>]+>/g, '')).replace(/\s+/g, ' ').trim();
            const extract = (block, tag) => {
                const m = block.match(new RegExp(`<${tag}[^>]*>([\\s\\S]*?)<\\/${tag}>`));
                return m ? cleanText(m[1]) : '';
            };
            const findImage = block => {
                const tags = block.match(/<media:content[^>]*>/g) || [];
                for (const tag of tags) {
                    const isImage = /medium="image"/.test(tag) || /type="image\//.test(tag);
                    if (!isImage) continue;
                    const urlMatch = tag.match(/\burl="([^"]+)"/);
                    if (urlMatch) return urlMatch[1];
                }
                return null;
            };
            const channelTitleMatch = xml.match(/<channel[^>]*>[\s\S]*?<title[^>]*>([\s\S]*?)<\/title>/) || xml.match(/<feed[^>]*>[\s\S]*?<title[^>]*>([\s\S]*?)<\/title>/);
            const items = [];
            const itemRegex = /<item[^>]*>([\s\S]*?)<\/item>/g;
            let m;
            while ((m = itemRegex.exec(xml)) !== null) {
                const block = m[1];
                items.push({
                    title: extract(block, 'title'),
                    link: extract(block, 'link'),
                    description: extract(block, 'description'),
                    pubDate: extract(block, 'pubDate'),
                    image: findImage(block),
                });
                if (items.length >= 30) break;
            }
            // Atom feeds use <entry>, <link href="…">, <summary> and <updated>.
            const entryRegex = /<entry[^>]*>([\s\S]*?)<\/entry>/g;
            while (items.length < 30 && (m = entryRegex.exec(xml)) !== null) {
                const block = m[1];
                const link = (block.match(/<link\b[^>]*rel="alternate"[^>]*>/) || block.match(/<link\b[^>]*>/) || [""])[0].match(/\bhref="([^"]+)"/);
                items.push({
                    title: extract(block, 'title'),
                    link: link ? decodeEntities(link[1]) : '',
                    description: extract(block, 'summary') || extract(block, 'content'),
                    pubDate: extract(block, 'updated') || extract(block, 'published'),
                    image: findImage(block),
                });
            }
            update.news.expires = Date.now() + 15 * 60 * 1000;
            log(`Fetched ${items.length} news items`);
            return { title: channelTitleMatch ? cleanText(channelTitleMatch[1]) : 'News', fetchedAt: new Date().toISOString(), items };
        } catch (err) {
            log(`error fetching news: ${err.message}`);
            return null;
        }
    },
    beautiful: async () => {
        let browser;
        try {
            if (!chromiumPath) {
                log("No Chromium/Chrome executable found; skipping beautiful update. Set BROWSER env to override.");
                return null;
            }
            log(`Launching Puppeteer with executable: ${chromiumPath}`);
            browser = await puppeteer.launch({
                executablePath: chromiumPath,
                headless: true,
                env: { ...process.env, CHROMIUM_FLAGS: '' },
                args: [
                    "--no-sandbox",
                    "--disable-setuid-sandbox",
                    "--disable-dev-shm-usage",
                    "--disable-gpu",
                    "--single-process",
                    "--disable-extensions",
                    "--disable-background-networking",
                    "--disable-background-timer-throttling",
                    "--disable-breakpad",
                    "--disable-client-side-phishing-detection",
                    "--disable-default-apps",
                    "--disable-hang-monitor",
                    "--disable-popup-blocking",
                    "--disable-prompt-on-repost",
                    "--disable-software-rasterizer",
                    "--no-first-run",
                    // No --remote-debugging-port here: 9222 belongs to the kiosk browser,
                    // and whichever process binds it first wins. Puppeteer does not need it.
                    "--ignore-certificate-errors",
                ],
            });
            const page = await browser.newPage();
            await page.goto("https://informationisbeautiful.net/beautifulnews/random", {
                waitUntil: "networkidle2",
            });
            const imageUrl = await page.evaluate(() => {
                const img = document.querySelector("img.bn-single-image--image");
                return img ? img.src : null;
            });
            if (!imageUrl) throw new Error("No image found on the page");
            const filename = path.basename(imageUrl.split("?")[0]);
            const outputPath = path.join(app_directory, "images", "beautiful", filename);
            await downloadImage(imageUrl, outputPath);
            return { url: path.join("images", "beautiful", filename) };
        }
        catch (err) {
            log(`Error updating beautiful data graphics\n${err.message}`);
            return null;
        }
        finally {
            if (browser) {
                try { await browser.close(); }
                catch (closeErr) { log("Error closing browser in update.beautiful:", closeErr); }
            }
        }
    }
}

// --- Feed cache --------------------------------------------------------------
// Every feed used to be fetched once at startup and then retried only at midnight,
// so a brief outage blanked a panel for the rest of the day. Each feed now keeps its
// last good payload on disk, refreshes on its own TTL, and retries with backoff, so a
// dead upstream degrades to stale data rather than to nothing.
const MINUTE = 60 * 1000;
const HOUR = 60 * MINUTE;
const RETRY_MIN = 30 * 1000;
const RETRY_MAX = 30 * MINUTE;
const cacheDir = path.join(app_directory, "cache");

const cache = {
    feeds: {},

    // `served` feeds are exposed on /kiosk/:cache. The others only download assets,
    // but still want the same refresh and backoff behaviour.
    // `enabled` says whether anything shows the feed; a disabled feed is not kept warm.
    // `key` names the settings the payload depends on (weather's location and units):
    // when it changes, a payload fetched under the old one is refetched straight away.
    add(name, fetcher, ttl, { served = true, persist = true, enabled = () => true, key = () => "" } = {}) {
        const feed = {
            name, fetcher, ttl, served, persist, enabled, key,
            value: null, fetchedAt: 0, failures: 0, nextAttempt: 0, inflight: null, fetchedKey: "",
            file: path.join(cacheDir, `${name}.json`)
        };
        if (persist) {
            try {
                const saved = JSON.parse(fs.readFileSync(feed.file, "utf8"));
                feed.value = saved.value ?? null;
                feed.fetchedAt = saved.fetchedAt || 0;
                feed.fetchedKey = saved.key ?? "";
                const age = Math.round((Date.now() - feed.fetchedAt) / MINUTE);
                if (feed.value !== null) log(`restored ${name} from disk (${age}m old)`);
            } catch (err) {
                if (err.code !== "ENOENT") log(`could not restore ${name}: ${err.message}`);
            }
        }
        cache.feeds[name] = feed;
        return feed;
    },

    save(feed) {
        try {
            fs.mkdirSync(cacheDir, { recursive: true });
            fs.writeFileSync(feed.file, JSON.stringify({ fetchedAt: feed.fetchedAt, key: feed.fetchedKey, value: feed.value }));
        } catch (err) {
            log(`could not persist ${feed.name}: ${err.message}`);
        }
    },

    // A settings change makes the payload stale at once, and lifts any backoff.
    stale: feed => {
        if (feed.fetchedAt && feed.key() !== feed.fetchedKey) {
            log(`settings for ${feed.name} changed; refetching`);
            feed.fetchedAt = 0;
            feed.failures = 0;
            feed.nextAttempt = 0;
        }
        return Date.now() - feed.fetchedAt >= feed.ttl;
    },
    due: feed => cache.stale(feed) && Date.now() >= feed.nextAttempt,
    age: feed => (feed.fetchedAt ? Math.round((Date.now() - feed.fetchedAt) / 1000) : null),

    async run(feed) {
        const key = feed.key();
        try {
            const value = await feed.fetcher();
            if (value == null) throw new Error("no data returned");
            feed.value = value;
            feed.fetchedAt = Date.now();
            feed.fetchedKey = key;
            feed.failures = 0;
            feed.nextAttempt = 0;
            if (feed.persist) cache.save(feed);
            log(`refreshed ${feed.name}`);
        } catch (err) {
            feed.failures++;
            const wait = Math.min(RETRY_MIN * 2 ** (feed.failures - 1), RETRY_MAX);
            feed.nextAttempt = Date.now() + wait;
            log(`refresh of ${feed.name} failed (attempt ${feed.failures}, retrying in ${Math.round(wait / 1000)}s): ${err.message}`);
        }
        return feed.value;
    },

    // Collapses concurrent refreshes of the same feed into one upstream call.
    refresh(feed) {
        if (!feed.inflight) feed.inflight = cache.run(feed).finally(() => { feed.inflight = null; });
        return feed.inflight;
    },

    // Serve what we already have and refresh behind it; only block when empty.
    async get(name) {
        const feed = cache.feeds[name];
        if (!feed) return null;
        if (cache.due(feed)) {
            if (feed.value !== null) cache.refresh(feed);
            else await cache.refresh(feed);
        }
        return feed.value;
    },

    // Forces the next tick to refetch, ignoring any backoff. Used at date rollover.
    invalidate(name) {
        const feed = cache.feeds[name];
        if (!feed || !feed.enabled()) return null;
        feed.fetchedAt = 0;
        feed.failures = 0;
        feed.nextAttempt = 0;
        return cache.refresh(feed);
    },

    // Keeps feeds warm even when nothing is asking for them. This is what lets a panel
    // heal itself after an outage instead of waiting for the next page load.
    // In parallel: beautiful() launches a headless browser and takes tens of seconds,
    // which must not hold up weather or news behind it.
    async tick() {
        await Promise.all(Object.values(cache.feeds).filter(feed => feed.enabled() && cache.due(feed)).map(feed => cache.refresh(feed)));
    }
};

// "On this day" is date-specific and is force-refreshed at midnight below; the TTL is
// only a backstop. Weather and news mirror their upstreams' own update cadence.
const shown = panel => () => settings.panel(panel).enabled !== false;
cache.add("history", update.history, 6 * HOUR, { enabled: shown("history") });
cache.add("weather", update.weather, 20 * MINUTE, {
    enabled: shown("weather"),
    key: () => { const { location, units } = settings.panel("weather"); return JSON.stringify([location, units]); }
});
const newsShown = () => settings.current().controls.news !== false && !!settings.current().controls.newsFeed;
cache.add("news", update.news, 15 * MINUTE, { enabled: newsShown, key: () => settings.current().controls.newsFeed || "" });
cache.add("quotes", update.quotes, 24 * HOUR, { persist: false, enabled: shown("quotes") });
cache.add("backgrounds", update.backgrounds, 24 * HOUR, { served: false, persist: false, enabled: shown("background") });
cache.add("beautiful", update.beautiful, 24 * HOUR, { served: false, persist: false, enabled: shown("beautiful") });

// Frontend page + JSON API, all mounted under '/kiosk'
async function routes(instance) {
    instance.get(`/`, async (_req, reply) => { return reply.sendFile('index.html', app_directory); });
    instance.get(`/styles.css`, async (_req, reply) => { return reply.sendFile('styles.css', app_directory); });
    instance.get(`/favicon.ico`, async (_req, reply) => { return reply.sendFile('favicon.ico', app_directory); });
    // The page shows the ☰ button only when a feed is chosen.
    instance.get(`/settings`, async (_req, reply) => {
        const current = settings.current();
        reply.send({ ...current, controls: { ...current.controls, news: newsShown() } });
    });
    instance.get(`/health`, async (_req, reply) => {
        const feeds = {};
        for (const feed of Object.values(cache.feeds)) {
            feeds[feed.name] = { enabled: feed.enabled(), age: cache.age(feed), stale: cache.stale(feed), failures: feed.failures, empty: feed.value === null };
        }
        reply.send({ status: "ok", uptime: process.uptime(), feeds });
    });
    instance.get(`/list/:dir`, async (req, reply) => {
        const origin = process.env.ORIGIN || `${req.protocol}://${req.hostname}:${port}`;
        reply.send(["beautiful", "backgrounds", "icons"].includes(req.params.dir) ?
            await getImageDirFilenames(req.params.dir, origin) : { error: "invalid image directory" });
    });

    instance.get(`/:cache`, async (req, reply) => {
        const cacheKey = req.params.cache;
        const feed = cache.feeds[cacheKey];
        if (!feed || !feed.served)
            return reply.code(404).send({ error: `invalid cache key "${cacheKey}"` });
        const response = await cache.get(cacheKey);
        // A known key with an empty cache means the upstream fetch failed. Reporting that as
        // `invalid cache key` (and as 200) hid a total loss of outbound network for days.
        if (response == null) return reply.code(503).send({ error: `${cacheKey} data unavailable` });
        reply.header("X-Cache-Age", cache.age(feed) ?? "unknown");
        reply.send(response);
    });

    instance.post(`/log`, async (req, reply) => {
        const { message } = req.body || {};
        if (message) log(`${req.ip} ${message}`);
        reply.send({ status: "ok" });
    });
}

await app.register(cors, {
    origin: [`http://localhost:${port}`, `http://127.0.0.1:${port}`]
});
await app.register(staticPlugin, {
    root: path.join(app_directory, 'images'),
    prefix: '/kiosk/images/',
    setHeaders: (res) => {
        res.setHeader('Cache-Control', 'public, max-age=86400, s-maxage=604800');
    },
});
await app.register(routes, { prefix: "/kiosk" });

// Start the server (loopback-only: the kiosk browser and server always share the same machine)
const address = await app.listen({ host: '127.0.0.1', port });
const ready = `Running on "${hostname}", listening on ${address}, logging to ${logfile}`;
log(ready);
console.log(ready);

// Force a refetch at the date rollover, ahead of the TTLs, so "on this day" and the
// daily artwork turn over on time.
app.timers = [];
app.timers.push(runat(0, 0, 0, () => cache.invalidate("history")));
app.timers.push(runat(0, 10, 0, () => cache.invalidate("beautiful")));
app.timers.push(runat(0, 20, 0, () => cache.invalidate("quotes")));
app.timers.push(runat(0, 20, 0, () => cache.invalidate("backgrounds")));

// Warm everything now, then keep it warm. Deliberately not awaited: the display should
// come up immediately and fill in as feeds land.
const TICK_INTERVAL = MINUTE;
cache.tick();
app.tickTimer = setInterval(() => cache.tick(), TICK_INTERVAL);

process.on('SIGINT', () => shutdown('SIGINT'));
process.on('SIGTERM', () => shutdown('SIGTERM'));