import { fetch as expoFetch } from 'expo/fetch';
import { File } from 'expo-file-system';
import { ApiError, type CsgApi } from './api';
import { videoContentType, validVideoSize } from './video-upload-policy';
export const MULTIPART_VIDEO_THRESHOLD = 100 * 1024 * 1024;
export { MAX_VIDEO_SIZE } from './video-upload-policy';
const PART_SIZE = 16 * 1024 * 1024;
const MAX_ATTEMPTS = 4;
const MAX_COMPLETION_ATTEMPTS = 3;
// Auth, timeout and rate-limit responses say nothing about the upload itself.
const AMBIGUOUS_CLIENT_STATUSES = new Set([401, 408, 429]);

export interface VideoUploadAsset {
  uri: string;
  name: string;
  size: number;
  mimeType: string;
}

type VideoUploadTarget =
  | { kind: 'recording'; cohortId: number }
  | { kind: 'lesson'; contentBlockId?: number; lessonId?: number };

export type VideoUploadProgress = (percent: number, label: string, stage?: 'confirming') => void;

interface UploadVideoOptions {
  api: CsgApi;
  asset: VideoUploadAsset;
  target: VideoUploadTarget;
  onProgress?: VideoUploadProgress;
  signal?: AbortSignal;
}

/** Uploads a video to managed storage without attaching it to a database row. */
export async function uploadVideoToStorage({ api, asset, target, onProgress, signal }: UploadVideoOptions) {
  validateVideoAsset(asset);
  asset = { ...asset, mimeType: videoContentType(asset.name, asset.mimeType)! };
  const file = new File(asset.uri);

  return asset.size >= MULTIPART_VIDEO_THRESHOLD
    ? uploadMultipart(api, file, asset, target, onProgress)
    : uploadPresignedPost(api, file, asset, target, onProgress, signal);
}

export function validateVideoAsset(asset: VideoUploadAsset) {
  if (asset.size <= 0) throw new Error('The selected video is empty.');
  if (!validVideoSize(asset.size)) throw new Error('Videos must be 5 GB or smaller.');
  if (!videoContentType(asset.name, asset.mimeType)) throw new Error('Choose a video file.');
}

async function uploadPresignedPost(
  api: CsgApi,
  file: File,
  asset: VideoUploadAsset,
  target: VideoUploadTarget,
  onProgress?: VideoUploadProgress,
  signal?: AbortSignal,
) {
  onProgress?.(3, 'Preparing secure upload…');
  const signed = target.kind === 'recording'
    ? await api.presignRecordingUpload(target.cohortId, asset.name, asset.mimeType)
    : await api.presignContentVideoUpload(target.contentBlockId, asset.name, asset.mimeType, target.lessonId);
  const form = new FormData();
  Object.entries(signed.fields).forEach(([key, value]) => form.append(key, value));
  form.append('file', file);
  onProgress?.(12, 'Uploading video…');
  const response = await expoFetch(signed.upload_url, { method: 'POST', body: form });
  if (!response.ok) throw new Error(await storageError(response, 'Storage rejected the video.'));
  if (target.kind === 'lesson' && 'complete_upload' in signed && signed.complete_upload) {
    onProgress?.(96, 'Confirming video upload…', 'confirming');
    await confirmEditorUpload(api, signed.s3_key, signal);
  }
  onProgress?.(97, 'Upload complete…');
  return signed.s3_key;
}

async function confirmEditorUpload(api: CsgApi, s3Key: string, signal?: AbortSignal) {
  if (signal?.aborted) {
    await api.abandonUpload(s3Key).catch(() => undefined);
    throw new Error('Upload cancelled');
  }

  for (let attempt = 1; ; attempt += 1) {
    try {
      await api.completeEditorVideoUpload(s3Key, signal);
      break;
    } catch (error) {
      const status = error instanceof ApiError ? error.status : undefined;
      if (status !== undefined && status >= 400 && status < 500 && !AMBIGUOUS_CLIENT_STATUSES.has(status)) {
        // After an ambiguous attempt the server may already hold the upload, so leave it for expiry.
        if (attempt === 1) await api.abandonUpload(s3Key).catch(() => undefined);
        throw error;
      }
      if (signal?.aborted || attempt === MAX_COMPLETION_ATTEMPTS) throw error;
      await waitForCompletionRetry(250 * attempt, signal);
      if (signal?.aborted) throw new Error('Upload cancelled');
    }
  }
  if (signal?.aborted) throw new Error('Upload cancelled');
}

function waitForCompletionRetry(ms: number, signal?: AbortSignal) {
  return new Promise<void>((resolve, reject) => {
    const cancel = () => {
      clearTimeout(timer);
      reject(new Error('Upload cancelled'));
    };
    const timer = setTimeout(() => {
      signal?.removeEventListener('abort', cancel);
      resolve();
    }, ms);
    signal?.addEventListener('abort', cancel, { once: true });
  });
}

async function uploadMultipart(
  api: CsgApi,
  file: File,
  asset: VideoUploadAsset,
  target: VideoUploadTarget,
  onProgress?: (percent: number, label: string) => void,
) {
  onProgress?.(2, 'Preparing large video…');
  const initiated = target.kind === 'recording'
    ? await api.initiateMultipartUpload(target.cohortId, asset.name, asset.mimeType, asset.size)
    : await api.initiateContentVideoMultipartUpload(target.contentBlockId, asset.name, asset.mimeType, asset.size, target.lessonId);
  const parts: { part_number: number; etag: string }[] = [];
  const totalParts = Math.ceil(asset.size / PART_SIZE);

  try {
    for (let index = 0; index < totalParts; index += 1) {
      const partNumber = index + 1;
      const start = index * PART_SIZE;
      const end = Math.min(start + PART_SIZE, asset.size);
      const part = file.slice(start, end, asset.mimeType);
      const etag = await uploadPartWithRetry(api, initiated.s3_key, initiated.upload_id, partNumber, part);
      parts.push({ part_number: partNumber, etag });
      onProgress?.(Math.max(3, Math.round((partNumber / totalParts) * 94)), `Uploading part ${partNumber} of ${totalParts}…`);
    }

    await api.completeMultipartUpload(initiated.s3_key, initiated.upload_id, parts);
    onProgress?.(97, 'Finalizing large video…');
    return initiated.s3_key;
  } catch (error) {
    await api.abortMultipartUpload(initiated.s3_key, initiated.upload_id).catch(() => undefined);
    throw error;
  }
}

async function uploadPartWithRetry(
  api: CsgApi,
  s3Key: string,
  uploadId: string,
  partNumber: number,
  part: Blob,
) {
  let lastError: unknown;
  for (let attempt = 1; attempt <= MAX_ATTEMPTS; attempt += 1) {
    try {
      const signed = await api.multipartPartUrl(s3Key, uploadId, partNumber);
      const response = await expoFetch(signed.upload_url, { method: 'PUT', body: part });
      if (!response.ok) throw new Error(await storageError(response, `Part ${partNumber} was rejected.`));
      const etag = response.headers.get('etag');
      if (!etag) throw new Error('Storage did not return the ETag required to finish this upload.');
      return etag;
    } catch (error) {
      lastError = error;
      if (attempt < MAX_ATTEMPTS) await new Promise((resolve) => setTimeout(resolve, 700 * attempt * attempt));
    }
  }
  throw lastError instanceof Error ? lastError : new Error(`Part ${partNumber} failed after ${MAX_ATTEMPTS} attempts.`);
}

async function storageError(response: Response, fallback: string) {
  const body = await response.text().catch(() => '');
  const code = body.match(/<Code>([^<]+)<\/Code>/)?.[1];
  return code ? `${fallback} (${code})` : `${fallback} (${response.status})`;
}
