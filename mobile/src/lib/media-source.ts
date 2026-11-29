import { isPlaybackRate } from './video-progress';
import { brand } from './brand'
import { themes } from '@/constants/csg-theme';
export type MediaProvider = 'youtube' | 'vimeo' | 'loom' | 'direct' | 'external';

export type MediaSource = {
  originalUrl: string;
  provider: MediaProvider;
  providerLabel: string;
  playbackUrl: string | null;
  startSeconds: number;
  type: 'embed' | 'direct' | 'external';
};

const YOUTUBE_ID = /^[A-Za-z0-9_-]{6,20}$/;
const LOOM_ID = /^[A-Za-z0-9_-]{8,80}$/;
const DIRECT_VIDEO_EXTENSION = /\.(?:m3u8|m4v|mov|mp4|webm)$/i;

export function resolveMediaSource(value: string | null | undefined): MediaSource | null {
  if (!value) return null;

  let url: URL;
  try {
    url = new URL(value);
  } catch {
    return null;
  }
  if (url.protocol !== 'https:') return null;

  const originalUrl = url.toString();
  const host = normalizedHost(url.hostname);
  const startSeconds = readStartSeconds(url);

  const youtubeId = youtubeVideoId(url, host);
  if (youtubeId) {
    const playback = new URL(`https://www.youtube-nocookie.com/embed/${youtubeId}`);
    playback.searchParams.set('playsinline', '1');
    playback.searchParams.set('rel', '0');
    playback.searchParams.set('enablejsapi', '1');
    if (startSeconds > 0) playback.searchParams.set('start', String(startSeconds));
    return { originalUrl, provider: 'youtube', providerLabel: 'YouTube', playbackUrl: playback.toString(), startSeconds, type: 'embed' };
  }

  const vimeo = vimeoVideo(url, host);
  if (vimeo) {
    const playback = new URL(`https://player.vimeo.com/video/${vimeo.id}`);
    playback.searchParams.set('playsinline', '1');
    if (vimeo.hash) playback.searchParams.set('h', vimeo.hash);
    if (startSeconds > 0) playback.hash = `t=${startSeconds}s`;
    return { originalUrl, provider: 'vimeo', providerLabel: 'Vimeo', playbackUrl: playback.toString(), startSeconds, type: 'embed' };
  }

  const loomId = loomVideoId(url, host);
  if (loomId) {
    return { originalUrl, provider: 'loom', providerLabel: 'Loom', playbackUrl: `https://www.loom.com/embed/${loomId}`, startSeconds: 0, type: 'embed' };
  }

  if (DIRECT_VIDEO_EXTENSION.test(url.pathname)) {
    return { originalUrl, provider: 'direct', providerLabel: 'Hosted video', playbackUrl: originalUrl, startSeconds, type: 'direct' };
  }

  return { originalUrl, provider: 'external', providerLabel: 'Original host', playbackUrl: null, startSeconds: 0, type: 'external' };
}

export function isAllowedMediaNavigation(value: string) {
  if (value === 'about:blank') return true;
  try {
    const url = new URL(value);
    if (url.protocol !== 'https:') return false;
    const host = normalizedHost(url.hostname);
    return host === normalizedHost(new URL(brand.appUrl).hostname)
      || host === 'youtube-nocookie.com'
      || host.endsWith('.youtube-nocookie.com')
      || host === 'youtube.com'
      || host.endsWith('.youtube.com')
      || host === 'vimeo.com'
      || host.endsWith('.vimeo.com')
      || host === 'loom.com'
      || host.endsWith('.loom.com');
  } catch {
    return false;
  }
}

export function embeddedMediaHtml(source: MediaSource, initialPosition = source.startSeconds, playbackRate = 1) {
  if (source.type !== 'embed' || !source.playbackUrl) throw new Error('An embeddable media source is required.');
  const playbackUrl = new URL(source.playbackUrl);
  const resumeAt = Math.max(0, Math.floor(initialPosition));
  if (source.provider === 'youtube') {
    playbackUrl.searchParams.set('origin', `${brand.appUrl}`);
    if (resumeAt > 0) playbackUrl.searchParams.set('start', String(resumeAt));
  } else if (source.provider === 'vimeo' && resumeAt > 0) {
    playbackUrl.hash = `t=${resumeAt}s`;
  }

  const frameSource = escapeHtmlAttribute(playbackUrl.toString());
  const title = escapeHtmlAttribute(`${source.providerLabel} video player`);
  const rate = isPlaybackRate(playbackRate) ? playbackRate : 1;
  const bridge = source.provider === 'youtube'
    ? youtubeBridge(rate)
    : source.provider === 'vimeo' ? vimeoBridge(rate) : '';
  return `<!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; frame-src https://www.youtube-nocookie.com https://player.vimeo.com https://www.loom.com; script-src 'nonce-csg-player' https://www.youtube.com https://player.vimeo.com; style-src 'unsafe-inline'"><style>html,body,iframe{width:100%;height:100%;margin:0;padding:0;border:0;background:${themes.light.colors.media.bg};overflow:hidden}</style></head><body><iframe id="player-frame" src="${frameSource}" title="${title}" allow="accelerometer; autoplay; encrypted-media; gyroscope; picture-in-picture; fullscreen" allowfullscreen referrerpolicy="strict-origin-when-cross-origin"></iframe>${bridge}</body></html>`;
}

const youtubeBridge = (savedRate: number) => `
<script nonce="csg-player" src="https://www.youtube.com/iframe_api"></script>
<script nonce="csg-player">
  var timer, player, playerReady, pendingSeek, restoringRate;
  function emit(state) {
    var duration = player.getDuration() || 0;
    var ended = state === YT.PlayerState.ENDED;
    window.ReactNativeWebView.postMessage(JSON.stringify({
      type: 'progress', position: ended ? duration : player.getCurrentTime() || 0, duration: duration,
      playing: state === YT.PlayerState.PLAYING, rate: player.getPlaybackRate(),
      buffering: state === YT.PlayerState.BUFFERING, ended: ended
    }));
  }
  function applySeek() {
    if (!playerReady || !pendingSeek) return;
    var request = pendingSeek;
    pendingSeek = null;
    var duration = player.getDuration() || request.seconds;
    player.seekTo(Math.min(request.seconds, duration), true);
    if (request.play) player.playVideo();
  }
  window.csgSeekTo = function(seconds, play) { pendingSeek = { seconds: seconds, play: play }; applySeek(); };
  window.csgPause = function() { if (playerReady) player.pauseVideo(); };
  function onYouTubeIframeAPIReady() {
    player = new YT.Player('player-frame', { events: {
      onReady: function() {
        playerReady = true;
        var availableRates = typeof player.getAvailablePlaybackRates === 'function' ? player.getAvailablePlaybackRates() : null;
        var rates = Array.isArray(availableRates)
          ? availableRates.filter(function(rate) { return typeof rate === 'number' && rate >= 0.25 && rate <= 2; })
          : [];
        var saved = ${savedRate};
        var nearest = rates.reduce(function(best, rate) {
          return Math.abs(rate - saved) < Math.abs(best - saved) ? rate : best;
        }, rates[0] || 1);
        if (rates.length && nearest !== player.getPlaybackRate()) {
          restoringRate = nearest;
          player.setPlaybackRate(nearest);
        }
        applySeek();
        emit(player.getPlayerState());
      },
      onPlaybackRateChange: function(event) {
        if (playerReady && event.data !== restoringRate) {
          window.ReactNativeWebView.postMessage(JSON.stringify({ type: 'playbackratechange', rate: event.data }));
        }
        restoringRate = undefined;
      },
      onStateChange: function(event) {
        emit(event.data);
        clearInterval(timer);
        if (event.data === YT.PlayerState.PLAYING) {
          timer = setInterval(function() { emit(player.getPlayerState()); }, 250);
        }
      }
    } });
  }
</script>`;

const vimeoBridge = (savedRate: number) => `
<script nonce="csg-player" src="https://player.vimeo.com/api/player.js"></script>
<script nonce="csg-player">
  var player = new Vimeo.Player(document.getElementById('player-frame'));
  var playerReady, pendingSeek, playing, seeking, buffering, last, restoringRate;
  var rate = 1;
  function emit(data, ended, settled) {
    last = data;
    window.ReactNativeWebView.postMessage(JSON.stringify({
      type: 'progress', position: data.seconds || 0, duration: data.duration || 0,
      playing: !!playing && !seeking && !buffering, rate: rate,
      seeking: !!seeking, buffering: !!buffering, ended: !!ended, settled: !!settled
    }));
  }
  function applySeek() {
    if (!pendingSeek || !playerReady) return;
    var request = pendingSeek;
    pendingSeek = null;
    player.getDuration().then(function(duration) {
      return player.setCurrentTime(Math.min(request.seconds, duration));
    }).then(function() {
      if (request.play) return player.play();
    }).catch(function() {});
  }
  window.csgSeekTo = function(seconds, play) { pendingSeek = { seconds: seconds, play: play }; applySeek(); };
  window.csgPause = function() { if (playerReady) player.pause().catch(function() {}); };
  player.ready().then(function() {
    playerReady = true;
    applySeek();
    if (${savedRate} === rate) return;
    restoringRate = ${savedRate};
    return player.setPlaybackRate(restoringRate);
  }).catch(function() { restoringRate = undefined; });
  player.on('play', function(data) { playing = true; emit(data); });
  player.on('seeking', function(data) { seeking = true; emit(data); });
  player.on('seeked', function(data) { emit(data, false, true); seeking = false; });
  player.on('bufferstart', function() { buffering = true; if (last) emit(last); });
  player.on('bufferend', function() { buffering = false; });
  player.on('playbackratechange', function(data) {
    rate = data.playbackRate;
    if (playerReady && rate !== restoringRate) {
      window.ReactNativeWebView.postMessage(JSON.stringify({ type: 'playbackratechange', rate: rate }));
    }
    restoringRate = undefined;
  });
  player.on('timeupdate', function(data) { emit(data); });
  player.on('pause', function(data) { playing = false; emit(data); });
  player.on('ended', function(data) { playing = false; emit(data, true); });
</script>`;

function normalizedHost(value: string) {
  return value.toLowerCase().replace(/^www\./, '').replace(/^m\./, '');
}

function youtubeVideoId(url: URL, host: string) {
  let candidate: string | null = null;
  if (host === 'youtu.be') candidate = url.pathname.split('/').filter(Boolean)[0] || null;
  if (host === 'youtube.com' || host.endsWith('.youtube.com') || host === 'youtube-nocookie.com' || host.endsWith('.youtube-nocookie.com')) {
    const parts = url.pathname.split('/').filter(Boolean);
    candidate = url.searchParams.get('v') || (['embed', 'shorts', 'live'].includes(parts[0] || '') ? parts[1] : null);
  }
  return candidate && YOUTUBE_ID.test(candidate) ? candidate : null;
}

function vimeoVideo(url: URL, host: string) {
  if (host !== 'vimeo.com' && !host.endsWith('.vimeo.com')) return null;
  const parts = url.pathname.split('/').filter(Boolean);
  const idIndex = parts[0] === 'video' ? 1 : parts[0] === 'channels' ? 2 : 0;
  const id = parts[idIndex];
  if (!id || !/^\d+$/.test(id)) return null;
  const hash = url.searchParams.get('h') || parts[idIndex + 1];
  return { id, hash: hash && /^[A-Za-z0-9]+$/.test(hash) ? hash : undefined };
}

function loomVideoId(url: URL, host: string) {
  if (host !== 'loom.com' && !host.endsWith('.loom.com')) return null;
  const parts = url.pathname.split('/').filter(Boolean);
  const prefixIndex = parts.findIndex((part) => part === 'share' || part === 'embed');
  const candidate = prefixIndex >= 0 ? parts[prefixIndex + 1] : null;
  return candidate && LOOM_ID.test(candidate) ? candidate : null;
}

function readStartSeconds(url: URL) {
  const raw = url.searchParams.get('start') || url.searchParams.get('t') || url.hash.match(/(?:^#|[?&])t=([^&]+)/)?.[1] || '';
  if (/^\d+$/.test(raw)) return Number(raw);
  const match = raw.match(/^(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?$/i);
  if (!match) return 0;
  return Number(match[1] || 0) * 3600 + Number(match[2] || 0) * 60 + Number(match[3] || 0);
}

function escapeHtmlAttribute(value: string) {
  return value.replaceAll('&', '&amp;').replaceAll('"', '&quot;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
}
