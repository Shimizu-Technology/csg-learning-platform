import { useSyncExternalStore } from 'react';
import type { components } from './api.generated';
import { brand, publicBrand } from './brand';
import { schoolPalette } from './school-palette';

/**
 * Signed-in native school brand store (Hafa Wave 3), matching web/src/lib/schoolBrand.ts.
 *
 * Only a server-confirmed session with `brand.source === 'school'` applies a
 * non-CSG school's name, logo, support email, byline, and accent color.
 * CSG users (and signed-out / loading / error states) keep `publicBrand` intact.
 */
export type SessionSchoolBrand = components['schemas']['SchoolBrand'];

const ACCENT = /^#[0-9a-f]{6}$/i;
const LOCAL_LOGO = /^\/[A-Za-z0-9._-][A-Za-z0-9._/-]*$/;

const listeners = new Set<() => void>();
let version = 0;

/** An https:// URL with a host and no credentials, or an app-relative path resolved against the app origin. */
export function safeLogoUrl(value: string | null | undefined, appOrigin = publicBrand.appUrl): string {
  if (!value) return '';
  if (LOCAL_LOGO.test(value)) return `${appOrigin.replace(/\/$/, '')}${value}`;
  if (!/^https:\/\/[^/\s@]+(\/|$)/.test(value)) return '';
  try {
    const url = new URL(value);
    return url.protocol === 'https:' && url.hostname && !url.username && !url.password && !/\s/.test(value) ? value : '';
  } catch {
    return '';
  }
}

function validHex(value: string | null | undefined): string | null {
  return value && ACCENT.test(value) ? value.toLowerCase() : null;
}

/** Contrast-safe action fill for a school's accent hex in light or dark mode, or null if unset/invalid. */
export function schoolActionColor(accentColor: string | null | undefined, scheme: 'light' | 'dark'): string | null {
  const hex = validHex(accentColor);
  return hex ? schoolPalette(hex)[scheme].action : null;
}

function notify() {
  version += 1;
  listeners.forEach((listener) => listener());
}

function applyFields(school: SessionSchoolBrand | null) {
  const next = school
    ? {
        source: 'school' as const,
        schoolName: school.name,
        productName: school.product_name,
        schoolShortName: school.short_name,
        schoolAbbreviation: school.abbreviation,
        supportEmail: school.support_email,
        logoUrl: safeLogoUrl(school.logo_url),
        accentColor: validHex(school.accent_color),
        actionColor: validHex(school.action_color),
        platformName: school.platform_name || '',
        platformByline: typeof school.platform_byline === 'string' ? school.platform_byline : '',
      }
    : {
        ...publicBrand,
        source: 'deployment' as const,
        logoUrl: '',
        accentColor: null,
        actionColor: null,
        platformName: '',
        platformByline: '',
      };

  const changed = (Object.keys(next) as (keyof typeof next)[]).some((key) => brand[key] !== next[key]);
  if (!changed) return;
  Object.assign(brand, next);
  notify();
}

/** Apply the server-confirmed session brand (or restore the build/CSG brand). */
export function applySchoolBrand(school?: SessionSchoolBrand | null) {
  const own = school?.source === 'school' ? school : null;
  applyFields(own);
}

/** Restore the build/deployment brand (CSG). */
export function resetSchoolBrand() {
  applyFields(null);
}

function subscribe(listener: () => void) {
  listeners.add(listener);
  return () => { listeners.delete(listener); };
}

const snapshot = () => version;

/** Re-render when the active school brand changes; returns the live brand object. */
export function useSchoolBrand() {
  useSyncExternalStore(subscribe, snapshot, snapshot);
  return brand;
}
