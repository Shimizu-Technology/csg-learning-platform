import { useState } from 'react';
import { Image, Text, View } from 'react-native';
import { SvgXml } from 'react-native-svg';
import { fonts } from '@/constants/csg-theme';
import { useSchoolBrand } from '@/lib/school-brand';
import { useTheme } from '@/providers/theme-provider';

export function CsgMark({ width = 25, height = 36 }: { width?: number; height?: number }) {
  const schoolBrand = useSchoolBrand();
  const { colors: c } = useTheme();
  const [failedLogoUrl, setFailedLogoUrl] = useState<string | null>(null);

  if (schoolBrand.source !== 'school') {
    return <SvgXml xml={schoolBrand.logoSvg} width={width} height={height} accessibilityLabel={schoolBrand.schoolName} accessibilityRole="image" />;
  }

  const size = Math.min(width, height);
  const borderRadius = Math.max(6, Math.round(size * 0.24));
  const imageFailed = Boolean(schoolBrand.logoUrl && failedLogoUrl === schoolBrand.logoUrl);

  if (schoolBrand.logoUrl && !imageFailed) {
    return (
      <Image
        source={{ uri: schoolBrand.logoUrl }}
        style={{ width, height, borderRadius }}
        resizeMode="contain"
        onError={() => setFailedLogoUrl(schoolBrand.logoUrl)}
        accessibilityLabel={schoolBrand.schoolName}
        accessibilityRole="image"
      />
    );
  }

  const initial = ((schoolBrand.schoolShortName || schoolBrand.schoolName).trim().charAt(0) || 'S').toUpperCase();
  return (
    <View
      accessibilityLabel={schoolBrand.schoolName}
      accessibilityRole="image"
      style={{
        width,
        height,
        borderRadius,
        backgroundColor: c.action.primary,
        alignItems: 'center',
        justifyContent: 'center',
      }}
    >
      <Text style={{ color: c.text.onAction, fontFamily: fonts.extraBold, fontSize: Math.max(12, Math.round(size * 0.56)) }}>
        {initial}
      </Text>
    </View>
  );
}
