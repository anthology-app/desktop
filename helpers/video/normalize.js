// Select a useful display size, never a stream URL or arbitrary remote resource.
export function artwork(value) {
  const rows = Array.isArray(value) ? value : value?.thumbnails ?? value?.sources ?? [];
  if (!Array.isArray(rows)) return null;
  const candidates = rows.filter(row => {
    try {
      const uri = new URL(row.url?.startsWith('//') ? `https:${row.url}` : row.url);
      return uri.protocol === 'https:' && !uri.username && !uri.password && !uri.port &&
        ['ytimg.com', 'ggpht.com', 'googleusercontent.com'].some(host => uri.hostname === host || uri.hostname.endsWith(`.${host}`));
    } catch { return false; }
  }).sort((a, b) => (a.width ?? 0) - (b.width ?? 0));
  const selected = candidates.find(row => (row.width ?? 0) >= 480) ?? candidates.at(-1);
  return selected ? (selected.url.startsWith('//') ? `https:${selected.url}` : selected.url) : null;
}

// Parsed Text nodes may exist without text; do not let those hide author names.
function text(value) {
  const result = typeof value === 'string' ? value : value?.text ?? value?.content ?? value?.simpleText ??
    (Array.isArray(value?.runs) ? value.runs.map(run => run.text ?? '').join('') : null);
  return typeof result === 'string' && result.trim() && result !== 'N/A' ? result.trim() : null;
}

function channelId(endpoint) {
  const id = endpoint?.payload?.browseId;
  return typeof id === 'string' && /^UC[A-Za-z0-9_-]{1,254}$/.test(id) ? id : null;
}

function videoBadges(raw) {
  return [...(raw.badges ?? []), ...(raw.thumbnail_overlays ?? []),
    ...(raw.content_image?.overlays ?? []).flatMap(overlay => overlay.badges ?? []),
    ...(raw.content_image?.primary_thumbnail?.overlays ?? []).flatMap(overlay => overlay.badges ?? []),
    ...(raw.metadata?.metadata?.metadata_rows ?? []).flatMap(row => row.badges ?? [])];
}

// Use explicit provider markers, never duration, portrait artwork or title text.
// Modern lockups keep their navigation in the renderer context.
export function isShort(raw) {
  if (raw.is_short === true || raw.isShort === true || ['SHORT', 'SHORTS'].includes(raw.content_type) || /Shorts|Reel/.test(raw.type ?? '')) return true;
  const endpoints = [raw.endpoint, raw.navigation_endpoint, raw.renderer_context?.command_context?.on_tap];
  if (endpoints.some(endpoint => endpoint?.name === 'reelWatchEndpoint' || endpoint?.payload?.reelWatchEndpoint != null ||
    endpoint?.reelWatchEndpoint != null || /^(?:https:\/\/(?:www\.|m\.|music\.)?youtube\.com)?\/shorts(?:[/?#]|$)/.test(endpoint?.metadata?.url ?? ''))) return true;
  return videoBadges(raw).some(badge => [badge.style, badge.badge_style, badge.icon_type, badge.icon_name]
    .some(value => typeof value === 'string' && /(?:^|_)SHORTS(?:_|$)/i.test(value)) ||
    /^Shorts$/i.test(text(badge.text) ?? text(badge.label) ?? ''));
}

// Listings do not prove that extraction will succeed, but explicit access
// restrictions must never become playable cards in this account-free client.
function unavailableVideo(raw, badges) {
  if (raw.is_playable === false || raw.is_upcoming === true || raw.upcoming > new Date()) return true;
  if (['private', 'premium_only', 'subscriber_only', 'needs_auth', 'unavailable'].includes(raw.availability)) return true;
  if (/^\[(?:Private|Deleted) video\]$/i.test(text(raw.title) ?? '')) return true;
  return badges.some(badge => {
    const styles = [badge.style, badge.badge_style, badge.icon_type, badge.icon_name];
    if (styles.some(style => typeof style === 'string' &&
      /(?:MEMBERS_ONLY|SPONSORSHIP_STAR|YPC|PREMIUM|PAID|PURCHASE|RENTAL|AGE_RESTRICTED|UNAVAILABLE|UPCOMING)(?:_|$)/.test(style))) return true;
    return [badge.label, badge.text, badge.tooltip, badge.accessibility_label].map(text).some(value => value &&
      /^(?:members[\s-]*only|join to watch|premium(?: only)?|paid(?: content)?|buy(?: or rent)?|rent|purchase|private(?: video)?|deleted(?: video)?|(?:video )?unavailable|age[\s-]*restricted|sign in to (?:watch|confirm your age)|upcoming|scheduled)(?:\b|$)/i.test(value));
  });
}

// Collaboration bylines open an inline channel list instead of linking to a
// single author. Keep those identities separate from the combined display text.
function bylineCreators(values, fallbackAvatar) {
  const creators = [];
  const seen = new Set();
  function add(id, name, avatar) {
    if (!id || !name || seen.has(id)) return;
    seen.add(id); creators.push({id, name, artwork_uri: avatar});
  }
  function endpointCreators(endpoint) {
    const command = endpoint?.command;
    if (command?.type !== 'ShowDialogCommand' || command.inline_content?.type !== 'DialogView') return;
    const content = command.inline_content.custom_content;
    if (content?.type !== 'ListView') return;
    for (const row of content.items ?? []) {
      if (row.type !== 'ListItemView') continue;
      add(channelId(row.renderer_context?.command_context?.on_tap), text(row.title),
        artwork(row.leading_image) ?? artwork(row.leading_accessory?.image));
    }
  }
  for (const value of values.filter(Boolean)) {
    endpointCreators(value.endpoint);
    for (const run of value.runs ?? []) {
      endpointCreators(run.endpoint);
      add(channelId(run.endpoint), text(run), creators.length === 0 ? fallbackAvatar : null);
    }
  }
  return creators;
}

export function normalize(raw) {
  const type = raw.type ?? '';
  const contentType = String(raw.content_type ?? '');
  const url = raw.endpoint?.metadata?.url ?? '';
  if (isShort(raw)) return null;
  const id = raw.id ?? raw.video_id ?? raw.channel_id ?? raw.content_id;
  if (typeof id !== 'string' && !(raw.type === 'PlaylistVideo' && raw.is_playable === false)) return null;
  let kind = (/Playlist/.test(type) && !/Video/.test(type)) || contentType === 'PLAYLIST' ? 'playlist' :
    /Channel/.test(type) || contentType === 'CHANNEL' ? 'channel' : 'video';
  if (!/Video|Playlist|Channel|Lockup/.test(type)) return null;
  const badges = videoBadges(raw);
  const unavailable = kind === 'video' && unavailableVideo(raw, badges);
  const isLive = (Object.hasOwn(raw, 'is_live') && raw.is_live === true) || badges.some(badge =>
    [badge.style, badge.badge_style].some(style => typeof style === 'string' && /LIVE(_NOW)?$/.test(style)));
  if (isLive) kind = 'live';
  const avatar = artwork(raw.metadata?.image?.avatar?.image);
  const byline = raw.long_byline_text ?? raw.short_byline_text;
  const authorName = text(raw.author?.name) ?? text(raw.author) ?? text(byline);
  const metadataParts = (raw.metadata?.metadata?.metadata_rows ?? []).flatMap(row => row.metadata_parts ?? []);
  const bylines = [raw.author, byline, raw.byline_text, ...metadataParts.map(part => part.text), raw.metadata?.image?.text];
  let creators = kind === 'channel' ? [] : bylineCreators(bylines, avatar ?? artwork(raw.author?.thumbnails));
  if (!creators.length && kind !== 'channel' && authorName) creators = [{id: raw.author?.id ?? raw.author?.endpoint?.payload?.browseId ?? byline?.endpoint?.payload?.browseId ?? null,
    name: authorName, artwork_uri: artwork(raw.author?.thumbnails)}];
  const metadataText = metadataParts.flatMap(part => [text(part.text),
    text(part.text?.accessibility?.accessibilityData?.label), text(part.accessibility?.accessibilityData?.label)]).filter(Boolean);
  const numericViews = Number.isSafeInteger(raw.view_count) && raw.view_count >= 0 ? `${raw.view_count.toLocaleString('en-US')} views` : null;
  // Some watch-next lockups omit the channel link but retain its display name.
  // Preserve that text without inventing a channel identity.
  if (!creators.length && kind !== 'channel') {
    const name = text(raw.metadata?.metadata?.metadata_rows?.[0]?.metadata_parts?.[0]?.text);
    const identity = raw.metadata?.image?.renderer_context?.command_context?.on_tap?.payload?.browseId;
    if (name && !/\bviews?\b|\bwatching\b|\bago\b/i.test(name)) creators.push({
      id: typeof identity === 'string' && identity.startsWith('UC') ? identity : null, name, artwork_uri: avatar});
  }
  const abbreviatedViews = metadataText.find(value => /^\d[\d.,\s]*[KMBT]?$/i.test(value));
  const views = text(raw.short_view_count) ?? text(raw.view_count) ?? numericViews ??
    metadataText.find(value => /\bviews?\b|\bwatching\b/i.test(value)) ??
    (abbreviatedViews ? `${abbreviatedViews} views` : null);
  const published = text(raw.published) ?? metadataText.find(value =>
    /\bago\b|^(?:Streamed|Premiered|Scheduled)\b/i.test(value)) ?? null;
  const displayByline = kind === 'channel' ? null : authorName ?? metadataParts.map(part => text(part.text))
    .find(value => value && creators.some(creator => value.includes(creator.name))) ?? null;
  return {id: id ?? 'unavailable', kind, unavailable, upstream_id: raw.set_video_id ?? null,
    title: text(raw.title) ?? text(raw.metadata?.title) ?? (kind === 'channel' ? text(raw.author?.name) ?? text(raw.display_name) : null) ?? 'Untitled',
    view_count_text: views, published_text: published,
    artwork_uri: artwork(raw.thumbnails) ?? artwork(raw.thumbnail) ?? artwork(raw.content_image?.image) ??
      artwork(raw.content_image?.primary_thumbnail?.image) ?? artwork(raw.avatar) ?? artwork(raw.author?.thumbnails),
    creators,
    byline: displayByline,
    duration_seconds: raw.duration?.seconds ?? null, is_live: isLive,
    shorts_status: url.startsWith('/watch?') ? 'regular' : 'unknown'};
}

export function page(rows, continuation = null) {
  return {items: Array.from(rows ?? []).map(normalize).filter(Boolean),
    continuation, complete: continuation === null};
}

// Only expose provider-issued opaque cursors; never serialize whole provider objects.
export function cursor(feed) {
  const nodes = [...(feed?.memo?.get?.('ContinuationItem') ?? []), ...(feed?.memo?.get?.('ContinuationItemView') ?? [])];
  for (const node of nodes) {
    const token = node.endpoint?.payload?.token ?? node.endpoint?.payload?.continuation;
    if (typeof token === 'string') return token;
  }
  return typeof feed?.continuation === 'string' ? feed.continuation : null;
}

// Keep raw watch-next display fields that the pinned CompactVideo parser omits
// when YouTube supplies only shortBylineText (or omits that field altogether).
export function suggestionPage(response, parseItem, limit = 20) {
  const root = response?.contents?.twoColumnWatchNextResults?.secondaryResults?.secondaryResults ??
    response?.onResponseReceivedEndpoints ?? response?.onResponseReceivedActions ?? response?.continuationContents;
  const items = [];
  let truncated = false;
  let continuation = null;
  function visit(value, depth = 0) {
    if (!value || typeof value !== 'object' || depth > 16) return;
    const token = value.continuationItemRenderer?.continuationEndpoint?.continuationCommand?.token;
    if (typeof token === 'string' && token.length <= 12000) continuation = token;
    const raw = value.compactVideoRenderer;
    if (raw || value.lockupViewModel || value.videoRenderer) {
      if (items.length >= limit) { truncated = true; return; }
      const parsed = parseItem(value);
      if (raw && parsed) {
        const fallback = raw.longBylineText ?? raw.shortBylineText;
        const plain = value => value?.simpleText ?? value?.runs?.map(run => run.text ?? '').join('');
        if (!text(parsed.author?.name) && plain(fallback)) parsed.author = {
          name: plain(fallback), id: fallback.runs?.[0]?.navigationEndpoint?.browseEndpoint?.browseId,
          thumbnails: raw.channelThumbnail?.thumbnails ?? []
        };
        parsed.view_count ??= plain(raw.viewCountText);
        parsed.short_view_count ??= plain(raw.shortViewCountText);
      }
      const item = parsed ? normalize(parsed) : null;
      if (item) items.push(item);
      return;
    }
    for (const child of Object.values(value)) {
      if (Array.isArray(child)) child.forEach(row => visit(row, depth + 1));
      else visit(child, depth + 1);
    }
  }
  visit(root);
  return {items, continuation, complete: !continuation && !truncated};
}
