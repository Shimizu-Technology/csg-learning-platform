/**
 * A school's colour tokens derived from its brand accent (Hafa Wave 3).
 * Pure, matching web/src/lib/schoolPalette.ts against mobile's light and dark
 * surfaces from csg-theme.ts so every button fill and indicator keeps contrast.
 */
export type Rgb = [number, number, number];

export const LIGHT_SURFACES = ['#ffffff', '#f8f7f4', '#f3f2ee'] as const;
export const DARK_SURFACES = ['#0d0f14', '#161922', '#202532'] as const;
export const DARK_BUTTON_SURFACE = '#161922';
export const ACTION_ON_WHITE = 5.1;
export const TEXT_CONTRAST = 4.5;
export const UI_CONTRAST = 3;

export interface SchoolPalette {
  accent: string;
  light: { action: string; hover: string; pressed: string; ink: string; soft: string; softLine: string; softInk: string; indicator: string };
  dark: { action: string; hover: string; pressed: string; ink: string; soft: string; softLine: string; softInk: string; indicator: string };
}

export function parseHex(hex: string): Rgb {
  const clean = hex.replace('#', '');
  return [0, 2, 4].map((i) => parseInt(clean.slice(i, i + 2), 16)) as Rgb;
}

export function toHex(rgb: Rgb): string {
  return `#${rgb.map((channel) => Math.max(0, Math.min(255, Math.round(channel))).toString(16).padStart(2, '0')).join('')}`;
}

export function luminance(hex: string): number {
  const [r, g, b] = parseHex(hex).map((channel) => {
    const c = channel / 255;
    return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

export function contrast(a: string, b: string): number {
  const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x);
  return (hi + 0.05) / (lo + 0.05);
}

function darken(hex: string, step: number): string {
  return toHex(parseHex(hex).map((c) => c * (1 - step * 0.02)) as Rgb);
}

export function mix(hex: string, toward: string, t: number): string {
  const a = parseHex(hex);
  const b = parseHex(toward);
  return toHex(a.map((c, i) => c + (b[i] - c) * t) as Rgb);
}

function firstShade(make: (step: number) => string, ok: (hex: string) => boolean, fallback: string): string {
  for (let step = 0; step <= 50; step += 1) {
    const shade = make(step);
    if (ok(shade)) return shade;
  }
  return fallback;
}

const minContrast = (hex: string, surfaces: readonly string[]) =>
  Math.min(...surfaces.map((surface) => contrast(hex, surface)));

export function schoolPalette(accent: string): SchoolPalette {
  const action = firstShade((step) => darken(accent, step), (shade) => contrast(shade, '#ffffff') >= ACTION_ON_WHITE, '#000000');
  const lightSoft = mix(accent, '#ffffff', 0.94);
  const lightSurfaces = [...LIGHT_SURFACES, lightSoft];
  const ink = firstShade((step) => darken(action, step), (shade) => minContrast(shade, lightSurfaces) >= TEXT_CONTRAST, '#000000');
  const light = {
    action: ink,
    hover: darken(ink, 6),
    pressed: darken(ink, 12),
    ink,
    soft: lightSoft,
    softLine: mix(accent, '#ffffff', 0.7),
    softInk: firstShade((step) => darken(ink, step + 3), (shade) => contrast(shade, lightSoft) >= TEXT_CONTRAST, '#000000'),
    indicator: firstShade((step) => darken(accent, step), (shade) => minContrast(shade, lightSurfaces) >= UI_CONTRAST, ink),
  };

  const fillOk = (shade: string) => contrast(shade, '#ffffff') >= TEXT_CONTRAST && contrast(shade, DARK_BUTTON_SURFACE) >= UI_CONTRAST;
  const tooLight = contrast(accent, '#ffffff') < TEXT_CONTRAST;
  const fill = fillOk(accent) ? accent : firstShade(
    (step) => (tooLight ? darken(accent, step) : mix(accent, '#ffffff', step * 0.02)),
    fillOk,
    tooLight ? action : mix(accent, '#ffffff', 0.4),
  );
  const lighterSteps = [3, 2, 1].map((step) => mix(fill, '#ffffff', step * 0.02));
  const darkerSteps = [3, 2, 1].map((step) => darken(fill, step));
  const darkSoft = mix(accent, DARK_BUTTON_SURFACE, 0.82);
  const darkSurfaces = [...DARK_SURFACES, darkSoft];
  const darkInk = firstShade((step) => mix(accent, '#ffffff', step * 0.02), (shade) => minContrast(shade, darkSurfaces) >= TEXT_CONTRAST, '#ffffff');
  const dark = {
    action: fill,
    hover: lighterSteps.find(fillOk) ?? fill,
    pressed: darkerSteps.find(fillOk) ?? fill,
    ink: darkInk,
    soft: darkSoft,
    softLine: mix(accent, DARK_BUTTON_SURFACE, 0.55),
    softInk: firstShade((step) => mix(darkInk, '#ffffff', step * 0.02), (shade) => contrast(shade, darkSoft) >= TEXT_CONTRAST, '#ffffff'),
    indicator: firstShade((step) => mix(accent, '#ffffff', step * 0.02), (shade) => minContrast(shade, darkSurfaces) >= UI_CONTRAST, darkInk),
  };
  return { accent, light, dark };
}
