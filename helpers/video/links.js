import {artwork} from './normalize.js';

export function channelPath(value) {
  return typeof value === 'string' && /^(?:@[\p{L}\p{N}\p{M}._-]{1,100}|(?:c|user)\/[A-Za-z0-9._-]{1,100})$/u.test(value);
}

export async function channelLink(youtube, value) {
  if (!channelPath(value)) throw new RangeError('Invalid channel identity');
  const endpoint = await youtube.resolveURL(`https://www.youtube.com/${value}`);
  const id = endpoint?.payload?.browseId;
  if (typeof id !== 'string' || !/^UC[A-Za-z0-9_-]{1,254}$/.test(id))
    throw new Error('Channel identity is unavailable');
  const channel = await youtube.getChannel(id);
  return {items: [{id, kind: 'channel', title: String(channel.metadata?.title ?? 'YouTube channel'),
    creators: [], duration_seconds: null, is_live: false, shorts_status: 'unknown',
    artwork_uri: artwork(channel.metadata?.avatar) ?? artwork(channel.header?.author?.thumbnails)}],
    continuation: null, complete: true};
}
