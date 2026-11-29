import { DarkTheme, DefaultTheme, ThemeProvider as NavigationThemeProvider } from 'expo-router';
import { useMemo, type PropsWithChildren } from 'react';
import { themes } from '@/constants/csg-theme';
import { useTheme } from './theme-provider';

const navigationThemes = Object.fromEntries(Object.values(themes).map((theme) => [theme.scheme, {
  ...(theme.dark ? DarkTheme : DefaultTheme),
  colors: { ...(theme.dark ? DarkTheme : DefaultTheme).colors, primary: theme.colors.action.primary,
    background: theme.colors.surface.page, card: theme.colors.surface.raised, text: theme.colors.text.strong,
    border: theme.colors.border.subtle, notification: theme.colors.status.info.fg },
}]));

export function NavigationAppearance({ children }: PropsWithChildren) {
  const theme = useTheme();
  const value = useMemo(() => {
    const base = navigationThemes[theme.scheme];
    if (theme === themes[theme.scheme]) return base;
    return { ...base, colors: { ...base.colors, primary: theme.colors.action.primary } };
  }, [theme]);
  return <NavigationThemeProvider value={value}>{children}</NavigationThemeProvider>;
}
