// Renders AppIcon.svg into AppIcon.icns. Run it after changing the SVG:
//   npm install          (once, in the repository root, for puppeteer-core)
//   node mac/Icon/make-icon.mjs
// It needs Google Chrome; the .icns it writes is checked in, so builds don't.
import puppeteer from "puppeteer-core";
import { execFileSync } from "child_process";
import fs from "fs";
import os from "os";
import path from "path";
import { fileURLToPath } from "url";

const here = path.dirname(fileURLToPath(import.meta.url));
const svg = fs.readFileSync(path.join(here, "AppIcon.svg"), "utf8");
const iconset = fs.mkdtempSync(path.join(os.tmpdir(), "duffalo-kiosk-")) + "/AppIcon.iconset";
fs.mkdirSync(iconset);

const browser = await puppeteer.launch({
    executablePath: process.env.CHROME || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    headless: true,
});
const page = await browser.newPage();
for (const base of [16, 32, 128, 256, 512]) {
    for (const scale of [1, 2]) {
        const size = base * scale;
        await page.setViewport({ width: size, height: size });
        await page.setContent(`<body style="margin:0">${svg.replace('width="1024" height="1024"', `width="${size}" height="${size}"`)}</body>`);
        const name = `icon_${base}x${base}${scale === 2 ? "@2x" : ""}.png`;
        await page.screenshot({ path: path.join(iconset, name), omitBackground: true, clip: { x: 0, y: 0, width: size, height: size } });
    }
}
await browser.close();
execFileSync("iconutil", ["-c", "icns", iconset, "-o", path.join(here, "AppIcon.icns")]);
console.log(`wrote ${path.join(here, "AppIcon.icns")}`);
