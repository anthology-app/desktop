import {page, artwork, normalize, suggestionPage} from './normalize.js';
import {decodeCursor, boundedPage, bufferedPage} from './pagination.js';
import {channelPath, channelLink} from './links.js';
import {commentFeed, commentPage} from './comments.js';
import {searchSuggestions} from './suggestions.js';
import {videoPreview} from './preview.js';
import {proxyFetch, RateLimit} from './network.js';
import {channelOptions, channelScope, channelProfile, openChannelFeed, channelRows, channelCreator, completeChannelCreators, expiredChannelContinuation} from './channel.js';

const operations = ['capabilities', 'video_search', 'search_suggestions', 'video_preview', 'related', 'comments', 'video_playlist', 'channel', 'channel_link', 'channel_profile'];
class Failure extends Error {
  constructor(code) { super(code); this.code = code; }
}
async function dispatch(request) {
  if (request?.version !== 1 || typeof request.id !== 'string' || !request.id.length || request.id.length > 128 ||
      !operations.includes(request.operation) || typeof request.params !== 'object' || request.params === null || Array.isArray(request.params))
    throw new Failure('invalid_request');
  const value = request.params.value ?? '';
  const limit = request.params.limit ?? 20;
  if (typeof value !== 'string' || value.length > 1024 || !Number.isInteger(limit) || limit < 1 || limit > 50)
    throw new Failure('invalid_request');
  let options;
  try { if (request.operation === 'channel') options = channelOptions(request.params); }
  catch { throw new Failure('invalid_request'); }
  if (options && !/^UC[A-Za-z0-9_-]{1,254}$/.test(value)) throw new Failure('invalid_request');
  let cursorIdentity = options ? channelScope(value, options) : value;
  const runtime = Deno.version.deno.match(/^(\d+)\.(\d+)\.(\d+)$/)?.slice(1).map(Number);
  if (!runtime || runtime[0] !== 2 || runtime[1] < 9 || (runtime[1] === 9 && runtime[2] < 8))
    throw new Failure('missing_dependency');
  let library;
  try { library = await import('youtubei.js'); }
  catch { throw new Failure('missing_dependency'); }
  const {Innertube, Log} = library;
  Log.setLevel(0);
  if (request.operation === 'capabilities')
    return {operations, versions: {'youtubei.js': '18.3.0', deno: Deno.version.deno}, account_free: true};
  if (!value.trim()) throw new Failure('invalid_request');
  if (request.operation === 'channel_link' && !channelPath(value)) throw new Failure('invalid_request');
  if (['comments', 'video_preview'].includes(request.operation) &&
      !/^[A-Za-z0-9_-]{11}$/.test(value)) throw new Failure('invalid_request');
  if (request.operation === 'video_preview' && request.params.continuation != null) throw new Failure('invalid_request');
  let state;
  try { state = await decodeCursor(request.params.continuation, request.operation, cursorIdentity); }
  catch { throw new Failure('invalid_request'); }
  if (options) state.context = channelCreator(state.context);
  let buffered = null;
  if (state.slots.length)
    buffered = await bufferedPage(state.slots, state.token, request.operation, cursorIdentity,
      request.operation === 'comments' ? Math.min(5, limit) : limit, state.context);
  if (buffered && !options) return request.operation === 'comments' ?
    {comments: buffered.items, continuation: buffered.continuation, complete: buffered.complete} : buffered;
  let routedFetch;
  try { routedFetch = proxyFetch(request.params); }
  catch { throw new Failure('invalid_request'); }
  const youtube = await Innertube.create({fetch: routedFetch, retrieve_player: false, enable_session_cache: false,
    generate_session_locally: true, lang: 'en', location: 'US'});
  if (request.operation === 'video_preview') return videoPreview(youtube, value);
  if (request.operation === 'search_suggestions') {
    if ([...value].length > 256 || [...value.trim()].length < 2 || request.params.continuation != null) throw new Failure('invalid_request');
    return searchSuggestions(await youtube.getSearchSuggestions(value), limit);
  }
  if (request.operation === 'comments') {
    const feed = state.token ? commentFeed(await youtube.actions.execute('/next', {continuation: state.token, parse: true})) :
      await youtube.getComments(value, 'TOP_COMMENTS');
    return await commentPage(feed, value, limit);
  }
  if (buffered) {
    if (options) await completeChannelCreators(buffered.items, state.context, id => youtube.search(id, {type: 'video'}));
    return buffered;
  }
  if (request.operation === 'channel_link') return await channelLink(youtube, value);
  if (request.operation === 'channel_profile') {
    if (!/^UC[A-Za-z0-9_-]+$/.test(value)) throw new Failure('invalid_request');
    const channel = await youtube.getChannel(value);
    return {...page([]), ...channelProfile(channel, value)};
  }
  if (request.operation === 'related') {
    if (!/^[A-Za-z0-9_-]{11}$/.test(value)) throw new Failure('invalid_request');
    const response = await youtube.actions.execute('/next', state.token ? {continuation: state.token} : {videoId: value});
    const result = suggestionPage(response.data, row => library.Parser.parseItem(row), 500);
    return await bufferedPage(result.items.map(item => ({item, safe: true})), result.continuation, request.operation, value, limit);
  }
  let feed;
  let profile = null;
  if (state.token) {
    let data;
    try {
      data = await youtube.actions.execute(request.operation === 'video_search' ? '/search' : '/browse',
        {continuation: state.token, parse: true});
    } catch (error) {
      if (request.operation === 'channel' && expiredChannelContinuation(error)) throw new Failure('invalid_request');
      throw error;
    }
    // A base Feed preserves provider row order and continuation metadata.
    feed = request.operation === 'video_search' ? new library.YT.Search(youtube.actions, data, true) :
      request.operation === 'video_playlist' ? new library.YT.Playlist(youtube.actions, data, true) :
      new library.Mixins.Feed(youtube.actions, data, true);
  } else if (request.operation === 'video_search') {
    const type = request.params.filter ?? 'all';
    if (!['all', 'video', 'channel', 'playlist'].includes(type)) throw new Failure('invalid_request');
    feed = await youtube.search(value, {type, features: request.params.live_only === true ? ['live'] : []});
  } else if (request.operation === 'channel') {
    if (!/^UC[A-Za-z0-9_-]+$/.test(value)) throw new Failure('invalid_request');
    ({feed, profile} = await openChannelFeed(youtube, library, value, options));
    cursorIdentity = channelScope(value, {tab: profile.channel_tab, sort: profile.channel_sort});
    state.context = channelCreator(profile);
  } else feed = await youtube.getPlaylist(value);
  const rows = request.operation === 'video_search' ?
    (feed.results ?? feed.page_contents?.contents?.flatMap(row => row.contents ?? [row]) ?? feed.videos) :
    (request.operation === 'video_playlist' ? (feed.items ?? feed.videos) : channelRows(feed, profile?.channel_tab ?? options?.tab));
  const result = await boundedPage(rows, feed, state, request.operation, cursorIdentity, limit);
  result.artwork_uri = artwork(feed.info?.thumbnails ?? feed.info?.thumbnail);
  if (options) await completeChannelCreators(result.items, state.context, id => youtube.search(id, {type: 'video'}));
  if (profile) Object.assign(result, profile);
  if (request.operation === 'video_playlist') {
    result.id = value;
    result.kind = 'playlist';
    if (feed.info?.title) result.title = String(feed.info.title);
    if (feed.info?.author) {
      const metadata = normalize({type: 'Playlist', id: value, title: result.title, author: feed.info.author});
      if (metadata.byline) {
        metadata.byline = Array.from(metadata.byline).slice(0, 1024).join('');
        result.metadata = metadata;
      }
    }
    if (typeof feed.info?.description === 'string' && feed.info.description.trim())
      result.description = Array.from(feed.info.description.trim()).slice(0, 4096).join('');
    const count = String(feed.info?.total_items ?? '').replaceAll(',', '').match(/^(\d+)(?: videos?)?$/);
    if (count) result.total_items = Number(count[1]);
    // The service can hide private/deleted rows. Never infer removal from a
    // snapshot which advertises hidden videos.
    if (feed.messages?.length) { result.complete = false; result.snapshot_safe = false; }
  }
  return result;
}

let request = {};
let response;
try {
  const chunks = [];
  let length = 0;
  for await (const chunk of Deno.stdin.readable) {
    length += chunk.length;
    if (length > 65536) throw new Failure('invalid_request');
    chunks.push(chunk);
  }
  const data = new Uint8Array(length);
  let offset = 0;
  for (const chunk of chunks) { data.set(chunk, offset); offset += chunk.length; }
  let text;
  try { text = new TextDecoder('utf-8', {fatal: true}).decode(data); }
  catch { throw new Failure('invalid_request'); }
  if (!text.endsWith('\n') || text.trim().includes('\n')) throw new Failure('invalid_request');
  request = JSON.parse(text);
  const result = await dispatch(request);
  response = {version: 1, id: request.id, ok: true, result};
} catch (error) {
  const code = error instanceof RateLimit ? 'rate_limited' : error instanceof Failure ? error.code : error instanceof SyntaxError ? 'invalid_request' :
    error instanceof TypeError ? 'network' : 'provider';
  response = {version: 1, id: request?.id ?? '', ok: false,
    error: {code, message: 'Helper request failed', retryable: ['network', 'provider', 'rate_limited'].includes(code),
      ...(error instanceof RateLimit ? {retry_after_seconds: error.seconds} : {})}};
}
let output = JSON.stringify(response);
if (new TextEncoder().encode(output).length + 1 > 4 * 1024 * 1024)
  output = JSON.stringify({version: 1, id: response.id, ok: false,
    error: {code: 'provider', message: 'Response too large', retryable: false}});
console.log(output);
