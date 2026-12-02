const mockFetch = jest.fn();
const mockSlice = jest.fn((_start?: unknown, _end?: unknown, _type?: unknown) => ({ kind: 'blob' }));

jest.mock('expo/fetch', () => ({ fetch: (...args: unknown[]) => mockFetch(args[0], args[1]) }));
jest.mock('expo-file-system', () => ({
  File: class MockFile {
    uri: string;
    constructor(uri: string) { this.uri = uri; }
    slice(...args: unknown[]) { return mockSlice(args[0], args[1], args[2]); }
  },
}));

// Native Expo modules must be mocked before loading the uploader.
// eslint-disable-next-line import/first
import { ApiError } from '../api';
// eslint-disable-next-line import/first
import { MULTIPART_VIDEO_THRESHOLD, uploadVideoToStorage } from '../video-upload';

function apiMock() {
  return {
    presignContentVideoUpload: jest.fn().mockResolvedValue({ upload_url: 'https://s3.example/post', fields: { key: 'lesson' }, s3_key: 'content_videos/small.mp4' }),
    completeEditorVideoUpload: jest.fn().mockResolvedValue(undefined),
    abandonUpload: jest.fn().mockResolvedValue(undefined),
    initiateContentVideoMultipartUpload: jest.fn().mockResolvedValue({ s3_key: 'content_videos/large.mov', upload_id: 'lesson-upload-1' }),
    multipartPartUrl: jest.fn().mockImplementation((_key, _upload, part) => Promise.resolve({ upload_url: `https://s3.example/part-${part}` })),
    completeMultipartUpload: jest.fn().mockResolvedValue(undefined),
    abortMultipartUpload: jest.fn().mockResolvedValue(undefined),
  };
}

const scopedKey = 'content_videos/scoped.mp4';

function scopedUpload(api: ReturnType<typeof apiMock>, signal?: AbortSignal) {
  api.presignContentVideoUpload.mockResolvedValue({ upload_url: 'https://s3.example/post', fields: {}, s3_key: scopedKey, complete_upload: true });
  return uploadVideoToStorage({
    api: api as never,
    asset: { uri: 'file:///lesson.mp4', name: 'lesson.mp4', size: 1024, mimeType: 'video/mp4' },
    target: { kind: 'lesson', lessonId: 17 },
    signal,
  });
}

describe('lesson video storage upload', () => {
  beforeEach(() => {
    jest.clearAllMocks();
    mockFetch.mockResolvedValue({ ok: true, status: 200, headers: { get: () => '"etag"' }, text: () => Promise.resolve('') });
  });

  afterEach(() => jest.useRealTimers());

  it('uploads a normal lesson video through a content-block presign', async () => {
    const api = apiMock();
    const result = await uploadVideoToStorage({ api: api as never, asset: { uri: 'file:///lesson.mp4', name: 'lesson.mp4', size: 4_000_000, mimeType: 'video/mp4' }, target: { kind: 'lesson', contentBlockId: 42 } });

    expect(result).toBe('content_videos/small.mp4');
    expect(api.presignContentVideoUpload).toHaveBeenCalledWith(42, 'lesson.mp4', 'video/mp4', undefined);
    expect(api.completeEditorVideoUpload).not.toHaveBeenCalled();
    expect(mockFetch).toHaveBeenCalledWith('https://s3.example/post', expect.objectContaining({ method: 'POST' }));
  });

  it('confirms a scoped single-part upload before returning the editor key', async () => {
    const api = apiMock();
    const result = await scopedUpload(api);

    expect(result).toBe(scopedKey);
    expect(api.presignContentVideoUpload).toHaveBeenCalledWith(undefined, 'lesson.mp4', 'video/mp4', 17);
    expect(api.completeEditorVideoUpload).toHaveBeenCalledWith(scopedKey, undefined);
    expect(mockFetch.mock.invocationCallOrder[0]).toBeLessThan(api.completeEditorVideoUpload.mock.invocationCallOrder[0]);
  });

  it('retries with the same key after the server commits and the response is lost', async () => {
    jest.useFakeTimers();
    const api = apiMock();
    const uploadedKeys = new Set<string>();
    api.completeEditorVideoUpload.mockImplementation(async (key: string) => {
      if (uploadedKeys.has(key)) return;
      uploadedKeys.add(key);
      throw new ApiError('Connection lost');
    });

    const result = scopedUpload(api);
    await jest.runAllTimersAsync();

    await expect(result).resolves.toBe(scopedKey);
    expect(api.completeEditorVideoUpload.mock.calls).toEqual([[scopedKey, undefined], [scopedKey, undefined]]);
    expect(mockFetch).toHaveBeenCalledTimes(1);
    expect(api.abandonUpload).not.toHaveBeenCalled();
  });

  it('abandons once when the server rejects confirmation', async () => {
    const api = apiMock();
    const error = new ApiError('Uploaded video could not be verified', 422, 'storage_grant_incomplete');
    api.completeEditorVideoUpload.mockRejectedValue(error);

    await expect(scopedUpload(api)).rejects.toBe(error);
    expect(api.completeEditorVideoUpload).toHaveBeenCalledTimes(1);
    expect(api.abandonUpload.mock.calls).toEqual([[scopedKey]]);
  });

  it('keeps the upload when a rejection follows an ambiguous attempt', async () => {
    jest.useFakeTimers();
    const api = apiMock();
    const error = new ApiError('Uploaded video could not be verified', 422, 'storage_grant_incomplete');
    api.completeEditorVideoUpload.mockRejectedValueOnce(new ApiError('Connection lost')).mockRejectedValue(error);

    const rejection = expect(scopedUpload(api)).rejects.toBe(error);
    await jest.runAllTimersAsync();

    await rejection;
    expect(api.completeEditorVideoUpload).toHaveBeenCalledTimes(2);
    expect(api.abandonUpload).not.toHaveBeenCalled();
  });

  it.each([401, 408, 429])('retries a %i confirmation response without abandoning', async (status) => {
    jest.useFakeTimers();
    const api = apiMock();
    api.completeEditorVideoUpload.mockRejectedValueOnce(new ApiError('Try again', status)).mockResolvedValue(undefined);

    const result = scopedUpload(api);
    await jest.runAllTimersAsync();

    await expect(result).resolves.toBe(scopedKey);
    expect(api.completeEditorVideoUpload).toHaveBeenCalledTimes(2);
    expect(api.abandonUpload).not.toHaveBeenCalled();
  });

  it('surfaces the last error after three ambiguous responses without abandoning', async () => {
    jest.useFakeTimers();
    const api = apiMock();
    const error = new ApiError('Request timed out');
    api.completeEditorVideoUpload
      .mockRejectedValueOnce(new ApiError('Connection lost'))
      .mockRejectedValueOnce(new ApiError('Gateway unavailable', 503))
      .mockRejectedValue(error);

    const rejection = expect(scopedUpload(api)).rejects.toBe(error);
    await jest.runAllTimersAsync();

    await rejection;
    expect(api.completeEditorVideoUpload.mock.calls).toEqual(Array.from({ length: 3 }, () => [scopedKey, undefined]));
    expect(api.abandonUpload).not.toHaveBeenCalled();
  });

  it('stops retrying when cancelled during backoff and leaves the unknown grant for expiry', async () => {
    jest.useFakeTimers();
    const api = apiMock();
    const controller = new AbortController();
    api.completeEditorVideoUpload.mockRejectedValue(new ApiError('Request timed out'));

    const rejection = expect(scopedUpload(api, controller.signal)).rejects.toThrow('Upload cancelled');
    await jest.advanceTimersByTimeAsync(0);
    expect(api.completeEditorVideoUpload.mock.calls).toEqual([[scopedKey, controller.signal]]);
    controller.abort();

    await rejection;
    expect(api.completeEditorVideoUpload).toHaveBeenCalledTimes(1);
    expect(api.abandonUpload).not.toHaveBeenCalled();
  });

  it('aborts an in-flight confirmation and leaves the unknown grant for expiry', async () => {
    jest.useFakeTimers();
    const api = apiMock();
    const controller = new AbortController();
    const aborted = new Error('The request was aborted');
    api.completeEditorVideoUpload.mockImplementation((_key: string, signal: AbortSignal) => new Promise<void>((_resolve, reject) => {
      signal.addEventListener('abort', () => reject(aborted), { once: true });
    }));

    const rejection = expect(scopedUpload(api, controller.signal)).rejects.toBe(aborted);
    await jest.advanceTimersByTimeAsync(0);
    expect(api.completeEditorVideoUpload.mock.calls).toEqual([[scopedKey, controller.signal]]);
    controller.abort();

    await rejection;
    expect(api.completeEditorVideoUpload).toHaveBeenCalledTimes(1);
    expect(api.abandonUpload).not.toHaveBeenCalled();
  });

  it('abandons once when cancelled before any confirmation request', async () => {
    const api = apiMock();
    const controller = new AbortController();
    controller.abort();

    await expect(scopedUpload(api, controller.signal)).rejects.toThrow('Upload cancelled');
    expect(api.completeEditorVideoUpload).not.toHaveBeenCalled();
    expect(api.abandonUpload.mock.calls).toEqual([[scopedKey]]);
  });

  it('uses generic multipart lesson storage when the lesson has no video block yet', async () => {
    const api = apiMock();
    await uploadVideoToStorage({ api: api as never, asset: { uri: 'file:///lesson.mov', name: 'lesson.mov', size: MULTIPART_VIDEO_THRESHOLD, mimeType: 'video/quicktime' }, target: { kind: 'lesson' } });

    expect(api.initiateContentVideoMultipartUpload).toHaveBeenCalledWith(undefined, 'lesson.mov', 'video/quicktime', MULTIPART_VIDEO_THRESHOLD, undefined);
    expect(api.multipartPartUrl).toHaveBeenCalledTimes(7);
    expect(api.completeMultipartUpload).toHaveBeenCalledWith('content_videos/large.mov', 'lesson-upload-1', expect.arrayContaining([{ part_number: 1, etag: '"etag"' }]));
  });

  it('aborts a multipart upload when a part cannot be stored', async () => {
    jest.useFakeTimers();
    const api = apiMock();
    mockFetch.mockResolvedValue({ ok: false, status: 503, headers: { get: () => null }, text: () => Promise.resolve('<Code>SlowDown</Code>') });
    const pending = uploadVideoToStorage({ api: api as never, asset: { uri: 'file:///lesson.mov', name: 'lesson.mov', size: MULTIPART_VIDEO_THRESHOLD, mimeType: 'video/quicktime' }, target: { kind: 'lesson', contentBlockId: 42 } });
    const rejection = expect(pending).rejects.toThrow('SlowDown');
    await jest.runAllTimersAsync();

    await rejection;
    expect(api.abortMultipartUpload).toHaveBeenCalledWith('content_videos/large.mov', 'lesson-upload-1');
  });
});
