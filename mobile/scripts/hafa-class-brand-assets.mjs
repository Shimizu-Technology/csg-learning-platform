import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import sharp from 'sharp';

const mobile = fileURLToPath(new URL('..', import.meta.url));
const brand = path.join(mobile, 'assets/brand/hafa-class');
const ocean = '#0B5563';
const night = '#0E1A1F';
const lightSplash = '#0E6676';

function svg(content) {
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">${content}</svg>`;
}

function centered(content, scale, y = 0) {
  return `<g transform="translate(512 ${512 + y}) scale(${scale}) translate(-512 -512)">${content}</g>`;
}

async function artwork(name) {
  const source = await readFile(path.join(brand, name), 'utf8');
  return source.slice(source.indexOf('>') + 1, source.lastIndexOf('</svg>'));
}

export async function generateHafaClassAssets(checkOnly) {
  const notebook = await artwork('icon-notebook.svg');
  const silhouette = await artwork('notification-notebook.svg');
  const whiteBook = `<g color="#FFFFFF">${silhouette}</g>`;
  const blackBook = `<g color="#000000">${silhouette}</g>`;
  const oceanBackground = `<defs><linearGradient id="ocean" x2="0%" y2="100%"><stop stop-color="${lightSplash}"/><stop offset="100%" stop-color="${ocean}"/></linearGradient></defs><rect width="1024" height="1024" fill="url(#ocean)"/>`;
  const lightIcon = oceanBackground + notebook;
  const darkIcon = `<rect width="1024" height="1024" fill="${night}"/>` + notebook;
  const exports = [
    ['icon.png', lightIcon, 1024, false],
    ['icon-dark.png', darkIcon, 1024, false],
    ['icon-tinted.png', centered(blackBook, .9, -32), 1024, true],
    ['icon-foreground.png', centered(notebook, .72, -8), 1024, true],
    ['icon-monochrome.png', centered(whiteBook, .62, -24), 1024, true],
    ['notification-icon.png', centered(whiteBook, 1, -30), 96, true],
    ['favicon.png', lightIcon, 48, false],
    ['splash-icon.png', centered(notebook, 1, -8), 1024, true],
    ['splash-icon-dark.png', centered(notebook.replace('stroke="#0E6676"', `stroke="${night}"`), 1, -8), 1024, true],
  ];

  const config = JSON.parse(await readFile(path.join(mobile, 'app.json'), 'utf8')).expo;
  const plugin = (name) => config.plugins.find((entry) => Array.isArray(entry) && entry[0] === name)[1];
  const splash = plugin('expo-splash-screen');
  const notification = plugin('expo-notifications');
  const adaptive = config.android.adaptiveIcon;
  const asset = (name) => `./assets/brand/hafa-class/${name}`;
  assert.deepEqual(
    [config.icon, config.ios.icon.light, config.ios.icon.dark, config.ios.icon.tinted,
      config.android.icon, adaptive.foregroundImage, adaptive.monochromeImage, notification.icon,
      config.web.favicon, splash.image, splash.dark.image],
    ['icon.png', 'icon.png', 'icon-dark.png', 'icon-tinted.png', 'icon.png', 'icon-foreground.png',
      'icon-monochrome.png', 'notification-icon.png', 'favicon.png', 'splash-icon.png', 'splash-icon-dark.png'].map(asset),
  );
  assert.equal(adaptive.backgroundColor.toUpperCase(), ocean);

  for (const [name, content, size, alpha] of exports) {
    const file = path.join(brand, name);
    const image = sharp(Buffer.from(svg(content))).resize(size, size);
    if (!alpha) image.removeAlpha();
    const expected = await image.png().toBuffer();
    if (!checkOnly) {
      await sharp(expected).toFile(file);
    }
    const actual = sharp(file);
    const metadata = await actual.metadata();
    assert.equal(metadata.width, size, `${name} width`);
    assert.equal(metadata.height, size, `${name} height`);
    assert.equal(metadata.hasAlpha, alpha, `${name} alpha`);
    assert.ok((await actual.raw().toBuffer()).equals(await sharp(expected).raw().toBuffer()), `${name} stale; run npm run brand:generate`);

    if (!alpha) continue;
    const pixels = await sharp(file).raw().toBuffer();
    let visible = 0;
    for (let index = 0; index < size * size; index++) {
      const pixel = index * 4;
      if (pixels[pixel + 3] === 0) continue;
      visible++;
      if (name === 'notification-icon.png' || name === 'icon-monochrome.png') {
        assert.equal(pixels[pixel] + pixels[pixel + 1] + pixels[pixel + 2], 765, `${name} must be white`);
      }
      if (name === 'icon-tinted.png') {
        assert.equal(pixels[pixel] + pixels[pixel + 1] + pixels[pixel + 2], 0, `${name} must be black`);
      }
      if (name === 'icon-foreground.png' || name === 'icon-monochrome.png') {
        const radius = Math.hypot(index % size + .5 - size / 2, Math.floor(index / size) + .5 - size / 2);
        assert.ok(radius < size * 33 / 108, `${name} outside Android adaptive safe circle`);
      }
    }
    assert.ok(visible > 0 && visible < size * size, `${name} needs visible art and transparency`);
  }
}
