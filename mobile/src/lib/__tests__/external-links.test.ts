import { openAuthenticatedWebLesson, onWebHandoffClosed, openExternalPage, openWebTask } from '../external-links';
import { ApiError, type CsgApi } from '../api';
import { brand } from '../brand';
const mockOpen = jest.fn();
jest.mock('expo-web-browser', () => ({ openBrowserAsync: (...args: unknown[]) => mockOpen(...args), WebBrowserPresentationStyle: { PAGE_SHEET: 'pageSheet' } }));
it('hands off to the authenticated runner in the source cohort and block', async () => {
  const webHandoff = jest.fn().mockResolvedValue({ url: 'https://accounts.example.com/one-time' });
  await openAuthenticatedWebLesson({ webHandoff } as unknown as CsgApi, 42, 2, 8);
  expect(webHandoff).toHaveBeenCalledWith('/lessons/42?cohort_id=2#block-8');
  expect(mockOpen).toHaveBeenCalledWith('https://accounts.example.com/one-time', expect.anything());
});

it('refreshes listeners only after the handoff sheet closes', async () => {
  let close!: () => void;
  mockOpen.mockImplementationOnce(() => new Promise<void>(resolve => { close = resolve; }));
  const refresh = jest.fn(); const off = onWebHandoffClosed(refresh);
  const work = openAuthenticatedWebLesson({ webHandoff: async () => ({ url: 'https://example.com' }) } as unknown as CsgApi, 1);
  await Promise.resolve(); expect(refresh).not.toHaveBeenCalled();
  close(); await work; expect(refresh).toHaveBeenCalledTimes(1); off();
});

it('requests the exact lesson editor handoff and preserves the route if the server rejects it', async () => {
  const webHandoff = jest.fn().mockRejectedValue(new ApiError('Unsupported web destination', 422));
  await openWebTask({ webHandoff } as unknown as CsgApi, '/admin/lessons/42/edit');
  expect(webHandoff).toHaveBeenCalledWith('/admin/lessons/42/edit');
  expect(mockOpen).toHaveBeenLastCalledWith(`${brand.appUrl}/admin/lessons/42/edit`, expect.anything());
});

it('opens a link without its helper flag unless it is a starter link Learn flagged', async () => {
  await openExternalPage('https://Code.Shimizu-Technology.Com/#project=x&return=y&helper=1');
  expect(mockOpen).toHaveBeenLastCalledWith('https://code.shimizu-technology.com/#project=x&return=y', expect.anything());
  await openExternalPage('https://code.shimizu-technology.com/#project=x&helper=1', { keepHelper: true });
  expect(mockOpen).toHaveBeenLastCalledWith('https://code.shimizu-technology.com/#project=x&helper=1', expect.anything());
});
