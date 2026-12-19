import {artwork, normalize} from './normalize.js';

const TABS = {videos: ['has_videos', 'getVideos'], live: ['has_live_streams', 'getLiveStreams'],
  playlists: ['has_playlists', 'getPlaylists']};
const SORTS = {
  newest: ['latest', 'newest', 'date added (newest)', 'date published (newest)'],
  popular: ['popular', 'most popular'],
  oldest: ['oldest', 'date added (oldest)', 'date published (oldest)']
};

function text(value, bytes = 256) {
  let result = value;
  for (let depth = 0; depth < 4 && result && typeof result !== 'string'; depth++)
    result = result.text ?? result.content ?? result.simpleText ??
      (Array.isArray(result.runs) ? result.runs.map(run => run.text ?? '').join('') : null);
  if (typeof result !== 'string' || !result.trim() || result === 'N/A') return null;
  let output = '';
  let size = 0;
  for (const char of result.trim()) {
    size += new TextEncoder().encode(char).length;
    if (size > bytes) break;
    output += char;
  }
  return output || null;
}

export function channelOptions(params) {
  const tab = params.channel_tab ?? 'videos';
  const sort = params.channel_sort ?? 'newest';
  if (typeof tab !== 'string' || typeof sort !== 'string' || !Object.hasOwn(TABS, tab) || !Object.hasOwn(SORTS, sort))
    throw new Error('Invalid channel options');
  return {tab, sort};
}

export function channelScope(identity, options) { return `${identity}:${options.tab}:${options.sort}`; }

// The pinned HTTPClient exposes status through this terminal message; info is
// the response body string. Restrict recovery to failed continuation requests.
export function expiredChannelContinuation(error) {
  return error instanceof Error && !(error instanceof TypeError) &&
    /^Request to https:\/\/\S+ failed with status code (?:400|404|410)$/.test(error.message);
}

export function channelProfile(channel, identity) {
  const header = channel.header ?? {};
  const view = header.content ?? {};
  const parts = (view.metadata?.metadata_rows ?? []).flatMap(row => row.metadata_parts ?? [])
    .map(part => text(part.text)).filter(Boolean);
  const result = {id: identity, kind: 'channel',
    title: text(channel.metadata?.title, 4096) ?? text(header.author?.name, 4096) ?? text(view.title, 4096) ?? '',
    artwork_uri: artwork(channel.metadata?.avatar) ?? artwork(header.author?.thumbnails) ?? artwork(header.avatar) ??
      artwork(view.image?.avatar?.image) ?? artwork(view.image?.image),
    channel_tabs: Object.entries(TABS).filter(([, [property]]) => channel[property] === true).map(([tab]) => tab)};
  const fields = {
    handle: text(header.channel_handle) ?? parts.find(part => /^@\S+$/.test(part)),
    subscriber_count_text: text(header.subscribers) ?? parts.find(part => /\bsubscribers?\b/i.test(part)),
    video_count_text: text(header.videos_count) ?? parts.find(part => /\bvideos?\b/i.test(part)),
    description: text(channel.metadata?.description, 16384) ?? text(view.description?.description, 16384) ?? text(header.tagline?.content, 16384)
  };
  for (const [key, value] of Object.entries(fields)) if (value) result[key] = key === 'description' ? [...value].slice(0, 4096).join('') : value;
  return result;
}

function sortEntries(feed) {
  const entries = new Map();
  for (const [method, names] of [['filter', feed.filters ?? []], ['sort', feed.sort_filters ?? []]]) {
    for (const name of names) {
      if (typeof name !== 'string') continue;
      const key = Object.keys(SORTS).find(key => SORTS[key].includes(name.toLowerCase().trim()));
      if (key && !entries.has(key)) entries.set(key, {method, name});
    }
  }
  return entries;
}

export async function openChannelFeed(youtube, library, identity, options) {
  const channel = await youtube.getChannel(identity);
  const profile = channelProfile(channel, identity);
  const tab = profile.channel_tabs.includes(options.tab) ? options.tab :
    options.tab === 'videos' ? profile.channel_tabs[0] : null;
  if (!tab && profile.channel_tabs.length) throw new Error('Channel tab unavailable');
  if (!tab) return {feed: {videos: [], playlists: []}, profile: {...profile, channel_tab: options.tab,
    channel_sort: options.sort, channel_sorts: []}};
  let feed = await channel[TABS[tab][1]]();
  const sorts = sortEntries(feed);
  const sort = sorts.has(options.sort) ? options.sort : sorts.keys().next().value ?? options.sort;
  const selected = sorts.get(sort);
  if (selected?.method === 'sort') feed = await feed.applySort(selected.name);
  else if (selected) {
    // The pinned Channel.applyFilter supports only the newer chip bar. The
    // public FilterableFeed adapter also handles legacy FeedFilterChipBar rows.
    const filterable = new library.Mixins.FilterableFeed(youtube.actions, feed.page, true);
    feed = await filterable.getFilteredFeed(selected.name);
  }
  return {feed, profile: {...profile, channel_tab: tab, channel_sort: sort, channel_sorts: [...sorts.keys()]}};
}

export function channelRows(feed, tab) { return tab === 'playlists' ? feed.playlists ?? [] : feed.videos ?? []; }

export function channelCreator(profile) {
  if (!profile || !/^UC[A-Za-z0-9_-]{1,254}$/.test(profile.id ?? '')) return null;
  const name = text(profile.name ?? profile.title, 4096);
  if (!name) return null;
  return {id: profile.id, name, artwork_uri: artwork([{url: profile.artwork_uri}])};
}

export function fillChannelCreators(items, creator) {
  if (!creator) return;
  for (const item of items) if (['video', 'live'].includes(item.kind) && !item.creators?.some(person => person.id))
    item.creators = [{...creator}];
}

// A channel's own lockups can display collaboration credits without endpoints.
// Search exposes the collaborator dialog. Resolve each shared credit once, and
// accept identities only from the exact video and unchanged display credit.
export async function completeChannelCreators(items, creator, search) {
  fillChannelCreators(items, creator);
  if (!creator) return;
  const groups = new Map();
  for (const item of items) {
    if (!['video', 'live'].includes(item.kind) || !/^[A-Za-z0-9_-]{11}$/.test(item.id ?? '') || !item.byline?.includes(' and ') ||
        !item.byline.includes(creator.name) || item.creators.length > 1) continue;
    if (!groups.has(item.byline)) groups.set(item.byline, item);
  }
  for (const [byline, seed] of [...groups].slice(0, 2)) {
    try {
      const feed = await search(seed.id);
      const match = Array.from(feed.results ?? []).map(normalize).find(item =>
        item?.id === seed.id && item.byline === byline && item.creators.length > 1 &&
        item.creators.every(person => person.id) && item.creators.some(person => person.id === creator.id));
      if (match) for (const item of items) if (item.byline === byline)
        item.creators = match.creators.map(person => ({...person}));
    } catch { /* Missing optional credits must not hide a usable channel feed. */ }
  }
}
