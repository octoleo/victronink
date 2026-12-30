// Compose the GitHub artwork from the same outlines as the monochrome reader assets.
import { execFileSync } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const source = readFileSync(new URL('energy.svg', import.meta.url), 'utf8');
const folder = fileURLToPath(new URL('../docs/store/', import.meta.url));
mkdirSync(folder, { recursive: true });

const orange = '#ff9429';
const slogan = 'Energy. Anytime. Anywhere.';
const start = source.indexOf('<g id="cable"');
const label = source.indexOf('<g id="lettering"');
if (start < 0 || label <= start) throw new Error('Expected the cable and lettering in energy.svg');
const cable = source.slice(start, source.indexOf('</g>', start) + 4)
    .replace('stroke="#000"', 'stroke="white"')
    .replace('stroke="#000"', `stroke="${orange}"`);
const lettering = source.slice(label, source.indexOf('</svg>', label)).trim();

// One wave in opposite corners, with the orange line ending in a contact.
const trace = 'M-40 132 C90 132 119 32 228 32 S373 132 496 132';
const waves = Array.from({ length: 8 }, (_, i) =>
    `<use xlink:href="#wave" y="${i * 17}"/>`).join('\n      ');

function exportArt(name, width, height, title, body) {
    const svg = `<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"
     width="${width}" height="${height}" viewBox="0 0 ${width} ${height}">
  <title>${title}</title>
  <desc>${slogan}</desc>
  <defs>
    <linearGradient id="blue" x2="1" y2="1">
      <stop stop-color="#0088d4"/>
      <stop offset="0.55" stop-color="#0065b5"/>
      <stop offset="1" stop-color="#003d7e"/>
    </linearGradient>
  </defs>
  <rect width="100%" height="100%" fill="url(#blue)"/>
${body}
</svg>
`;
    const path = folder + name;
    writeFileSync(path + '.svg', svg);
    execFileSync('inkscape', [path + '.svg', '--export-filename=' + path + '.png']);
}

function tagline(x, y, size) {
    const text = slogan.replaceAll('.', `<tspan fill="${orange}">.</tspan>`);
    return `<text x="${x}" y="${y}" text-anchor="middle" fill="white"
      font-family="Noto Sans, sans-serif" font-weight="bold" font-size="${size}">${text}</text>`;
}

exportArt('icon', 512, 512, 'Victronink', `
  <g fill="${orange}" transform="translate(35.2 119) scale(2.4)">
    ${cable}
  </g>
  ${tagline(256, 375, 31)}`);

exportArt('cover', 1200, 675, 'Victronink — Victron VRM for Xteink readers', `
  <defs>
    <path id="wave" d="${trace}"/>
    <g id="corner" fill="none">
      <g stroke="white" stroke-opacity=".17" stroke-width="2">
      ${waves}
      </g>
      <path d="M-40 132 C90 132 119 32 228 32" stroke="${orange}" stroke-width="5"/>
      <circle cx="228" cy="32" r="8" fill="${orange}"/>
    </g>
  </defs>
  <use xlink:href="#corner" transform="translate(-4 506) rotate(10)"/>
  <use xlink:href="#corner" transform="translate(1204 169) rotate(190)"/>
  <g fill="${orange}" transform="translate(74 262) scale(2.04)">
    ${cable}
  </g>
  <g fill="white" transform="translate(480 246) scale(1.47) translate(-194 0)">
    ${lettering}
  </g>
  <text x="483" y="422" fill="white" font-family="Noto Sans, sans-serif" font-size="39">Victron VRM for Xteink readers</text>
  ${tagline(800, 540, 42)}`);
