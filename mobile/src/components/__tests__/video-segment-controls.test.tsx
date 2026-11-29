import { render } from '@testing-library/react-native';
import { VideoSegmentControls } from '../video-segment-controls';
import { themes } from '@/constants/csg-theme';
import { contrastRatio } from '@/test-utils/contrast';

jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => name === '__esModule' ? false : () => null }));
const segment = { label: 'Introduction', start_seconds: 0, end_seconds: 12, required: true };
it('overrides every active row edge, including the base bottom hairline, without making playback state a live region', () => {
  const ui = render(<VideoSegmentControls segments={[segment]} activeSegment={segment} onSelect={jest.fn()} />);
  expect(ui.getByRole('button')).toHaveStyle({ borderWidth: 2, borderColor: themes.light.colors.selection.indicator, borderBottomWidth: 2, borderBottomColor: themes.light.colors.selection.indicator });
  expect(ui.getByRole('button').props.accessibilityState.selected).toBe(true);
  expect(ui.getByText('Playing this section').props.accessibilityLiveRegion).toBeUndefined();
});
it('pairs completed section text with the success surface and polite live announcement', () => {
  const ui = render(<VideoSegmentControls segments={[segment]} completedRanges={[`${segment.start_seconds}:${segment.end_seconds}`]} onSelect={jest.fn()} />);
  const c = themes.light.colors;
  expect(ui.getByText('Section finished')).toHaveStyle({ color: c.status.success.fg, backgroundColor: c.status.success.bg });
  expect(ui.getByText('Section finished').props.accessibilityLiveRegion).toBe('polite');
  expect(contrastRatio(c.status.success.fg, c.status.success.bg)).toBeGreaterThanOrEqual(4.5);
});
it('renders non-interactive reference rows when tracking is unavailable for an external link', () => {
  const ui = render(<VideoSegmentControls segments={[segment]} activeSegment={segment} interactive={false} onSelect={jest.fn()} />);
  expect(ui.queryByRole('button')).toBeNull();
  expect(ui.getByText('Introduction')).toBeTruthy();
  expect(ui.getByText(/Watch progress and section jumping aren’t available/)).toBeTruthy();
  expect(ui.queryByText('Playing this section')).toBeNull();
});
