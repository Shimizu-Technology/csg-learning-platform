import { Building2, Check, ChevronRight } from 'lucide-react-native';
import { useRef, useState } from 'react';
import { ActivityIndicator, Image, ScrollView, StyleSheet, Text, TextInput, View } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';

import { Button } from '@/components/ui/button';
import { PressableScale as Pressable } from '@/components/ui/pressable-scale';
import { fontScaleLimits, fonts } from '@/constants/csg-theme';
import { useKeepInputAboveKeyboard } from '@/hooks/use-keep-input-above-keyboard';
import { safeLogoUrl, schoolActionColor } from '@/lib/school-brand';
import {
  normalizeSchoolSlug,
  SCHOOL_ACCESS_REJECTED_MESSAGE,
  type SelectableSchool,
} from '@/lib/school-context';
import { makeStyles, useTheme } from '@/providers/theme-provider';

export interface SchoolPickerProps {
  schools: SelectableSchool[];
  activeSlug?: string | null;
  loading?: boolean;
  pendingSlug?: string | null;
  error?: string | null;
  onSelect: (school: { slug: string; id?: number | null; name?: string | null; shortName?: string | null }) => void;
  onSignOut?: () => void;
  onCancel?: () => void;
}

function SchoolOptionMark({ school }: { school: SelectableSchool }) {
  const styles = useStyles();
  const { colors: c, scheme } = useTheme();
  const [failedLogoUrl, setFailedLogoUrl] = useState<string | null>(null);
  const logoUrl = safeLogoUrl(school.logo_url);
  const imageFailed = Boolean(logoUrl && failedLogoUrl === logoUrl);

  if (logoUrl && !imageFailed) {
    return (
      <Image
        accessibilityLabel={school.name}
        accessibilityRole="image"
        onError={() => setFailedLogoUrl(logoUrl)}
        resizeMode="contain"
        source={{ uri: logoUrl }}
        style={styles.logo}
        testID={`school-option-logo-${school.slug}`}
      />
    );
  }

  const badgeColor = schoolActionColor(school.accent_color, scheme) ?? c.action.primary;
  const initial = ((school.short_name || school.name).trim().charAt(0) || 'S').toUpperCase();
  return (
    <View style={[styles.badge, { backgroundColor: badgeColor }]}>
      <Text style={styles.badgeText}>{initial}</Text>
    </View>
  );
}

export function SchoolPicker({
  schools,
  activeSlug,
  loading = false,
  pendingSlug,
  error,
  onSelect,
  onSignOut,
  onCancel,
}: SchoolPickerProps) {
  const styles = useStyles();
  const { colors: c, scheme } = useTheme();
  const [slugInput, setSlugInput] = useState('');
  const [inputError, setInputError] = useState<string | null>(null);
  const [showManualEntry, setShowManualEntry] = useState(false);
  const scrollRef = useRef<ScrollView>(null);
  const keyboardSpace = useKeepInputAboveKeyboard(scrollRef);

  const showNote = Boolean(error) && (schools.length > 0 || error === SCHOOL_ACCESS_REJECTED_MESSAGE);

  const handleManualSubmit = () => {
    const normalized = normalizeSchoolSlug(slugInput);
    if (!normalized) {
      setInputError('Enter a valid school code using letters, numbers, or hyphens.');
      return;
    }
    setInputError(null);
    onSelect({ slug: normalized });
  };

  const renderManualCard = () => (
    <View style={styles.manualCard}>
      <Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.label}>School code</Text>
      <TextInput
        {...keyboardSpace.inputProps}
        accessibilityLabel="School code"
        autoCapitalize="none"
        autoCorrect={false}
        editable={!loading}
        keyboardAppearance={scheme}
        onChangeText={(value) => {
          setSlugInput(value);
          if (inputError) setInputError(null);
        }}
        onSubmitEditing={handleManualSubmit}
        placeholder="e.g. csg"
        placeholderTextColor={c.text.muted}
        returnKeyType="go"
        style={styles.input}
        testID="school-slug-input"
        value={slugInput}
      />
      {inputError ? <Text style={styles.errorText}>{inputError}</Text> : null}
      <Button
        accessibilityRole="button"
        disabled={loading}
        label="Continue"
        loading={loading}
        onPress={handleManualSubmit}
        testID="school-slug-submit"
        variant="primary"
      />
    </View>
  );

  return (
    <SafeAreaView style={styles.safe} testID="school-picker">
      <ScrollView
        ref={scrollRef}
        automaticallyAdjustKeyboardInsets
        contentContainerStyle={styles.content}
        keyboardShouldPersistTaps="handled"
        {...keyboardSpace.scrollProps}
      >
        <View style={styles.icon}>
          <Building2 color={c.text.body} size={28} strokeWidth={2} />
        </View>
        <Text accessibilityRole="header" maxFontSizeMultiplier={fontScaleLimits.display} style={styles.title}>
          Choose a school
        </Text>
        <Text maxFontSizeMultiplier={fontScaleLimits.content} style={styles.copy}>
          {schools.length > 0
            ? 'Your account belongs to more than one school. Choose where you want to continue.'
            : 'Your account belongs to more than one school. Enter your school code to continue.'}
        </Text>

        {showNote ? (
          <Text accessibilityLiveRegion="polite" maxFontSizeMultiplier={fontScaleLimits.content} style={styles.note}>{error}</Text>
        ) : null}

        {schools.length > 0 ? (
          <>
            <View style={styles.list}>
              {schools.map((school, index) => {
                const selected = activeSlug === school.slug;
                const count = (school.unread_notification_count ?? 0) + (school.unread_dm_count ?? 0);
                return (
                  <Pressable
                    key={school.slug}
                    accessibilityRole="button"
                    accessibilityLabel={`Continue to ${school.name}${count > 0 ? `, ${count} unread` : ''}`}
                    accessibilityState={{ selected, disabled: loading }}
                    disabled={loading}
                    onPress={() => onSelect({
                      slug: school.slug,
                      id: school.id ?? null,
                      name: school.name,
                      shortName: school.short_name ?? null,
                    })}
                    style={({ pressed }) => [
                      styles.row,
                      index > 0 && styles.rowDivider,
                      pressed && styles.pressed,
                      loading && styles.disabled,
                    ]}
                    testID={`school-option-${school.slug}`}
                  >
                    <SchoolOptionMark school={school} />
                    <View style={styles.flex}>
                      <Text style={styles.schoolName}>{school.name}</Text>
                      {school.short_name && school.short_name !== school.name ? (
                        <Text style={styles.schoolSub}>{school.short_name}</Text>
                      ) : null}
                    </View>
                    {count > 0 ? <Text style={styles.pendingBadge}>{count > 99 ? '99+' : count}</Text> : null}
                    {loading && pendingSlug === school.slug ? (
                      <ActivityIndicator color={c.text.body} size="small" testID={`school-option-loading-${school.slug}`} />
                    ) : selected ? (
                      <Check color={c.action.primary} size={18} />
                    ) : (
                      <ChevronRight color={c.text.muted} size={18} />
                    )}
                  </Pressable>
                );
              })}
            </View>
            {showManualEntry ? (
              renderManualCard()
            ) : (
              <Button
                accessibilityRole="button"
                disabled={loading}
                label="Enter a school code"
                onPress={() => setShowManualEntry(true)}
                style={styles.secondaryAction}
                testID="school-picker-manual-toggle"
                textStyle={styles.secondaryText}
                variant="quiet"
              />
            )}
          </>
        ) : renderManualCard()}

        {onCancel ? (
          <Button
            accessibilityRole="button"
            disabled={loading}
            label="Cancel"
            onPress={onCancel}
            style={styles.secondaryAction}
            textStyle={styles.secondaryText}
            variant="quiet"
          />
        ) : null}

        {onSignOut ? (
          <Button
            accessibilityRole="button"
            disabled={loading}
            label="Use a different account"
            onPress={onSignOut}
            style={styles.secondaryAction}
            textStyle={styles.secondaryText}
            variant="quiet"
          />
        ) : null}
      </ScrollView>
    </SafeAreaView>
  );
}

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  safe: { flex: 1, backgroundColor: c.surface.page },
  content: { flexGrow: 1, justifyContent: 'center', paddingHorizontal: 24, paddingVertical: 32 },
  icon: {
    width: 60,
    height: 60,
    borderRadius: 20,
    alignItems: 'center',
    justifyContent: 'center',
    backgroundColor: c.surface.sunken,
    borderWidth: 1,
    borderColor: c.border.subtle,
    marginBottom: 20,
  },
  title: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 28, lineHeight: 34, letterSpacing: -0.8 },
  copy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 15, lineHeight: 22, marginTop: 10 },
  note: { color: c.text.muted, fontFamily: fonts.medium, fontSize: 13, lineHeight: 19, marginTop: 8 },
  list: {
    marginTop: 22,
    borderRadius: 18,
    backgroundColor: c.surface.raised,
    borderWidth: 1,
    borderColor: c.border.subtle,
    overflow: 'hidden',
  },
  row: {
    minHeight: 62,
    flexDirection: 'row',
    alignItems: 'center',
    gap: 12,
    paddingHorizontal: 16,
    paddingVertical: 12,
  },
  rowDivider: { borderTopWidth: StyleSheet.hairlineWidth, borderTopColor: c.border.subtle },
  badge: {
    width: 36,
    height: 36,
    borderRadius: 10,
    alignItems: 'center',
    justifyContent: 'center',
  },
  logo: {
    width: 36,
    height: 36,
    borderRadius: 10,
  },
  badgeText: { color: c.text.onAction, fontFamily: fonts.extraBold, fontSize: 16 },
  pendingBadge: { color: c.text.strong, backgroundColor: c.surface.sunken, borderRadius: 12, paddingHorizontal: 8, paddingVertical: 3, fontFamily: fonts.bold },
  flex: { flex: 1 },
  schoolName: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 15 },
  schoolSub: { color: c.text.body, fontFamily: fonts.regular, fontSize: 13, marginTop: 2 },
  manualCard: {
    marginTop: 22,
    padding: 18,
    borderRadius: 18,
    backgroundColor: c.surface.raised,
    borderWidth: 1,
    borderColor: c.border.subtle,
    gap: 12,
  },
  label: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12 },
  input: {
    minHeight: 48,
    borderRadius: 12,
    borderWidth: 1,
    borderColor: c.border.strong,
    backgroundColor: c.surface.page,
    color: c.text.strong,
    fontFamily: fonts.medium,
    fontSize: 16,
    paddingHorizontal: 14,
  },
  errorText: { color: c.status.danger.fg, fontFamily: fonts.medium, fontSize: 13 },
  secondaryAction: { alignSelf: 'center', minHeight: 44, justifyContent: 'center', paddingHorizontal: 20, marginTop: 14 },
  secondaryText: { color: c.text.body, fontFamily: fonts.bold, fontSize: 13 },
  pressed: { opacity: 0.78 },
  disabled: { opacity: 0.55 },
}));
