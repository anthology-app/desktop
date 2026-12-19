import {searchSuggestions} from '../helpers/video/suggestions.js';
import {normalize, page, cursor, artwork, suggestionPage} from '../helpers/video/normalize.js';
import {channelLink, channelPath} from '../helpers/video/links.js';
import {commentPreview, commentFeed, commentPage} from '../helpers/video/comments.js';
import {channelOptions, channelScope, channelProfile, openChannelFeed, channelRows, channelCreator, fillChannelCreators, completeChannelCreators, expiredChannelContinuation} from '../helpers/video/channel.js';
const fixtures = JSON.parse(await Deno.readTextFile(new URL('./fixtures/video.json', import.meta.url)));
function assert(value) { if (!value) throw new Error('Assertion failed'); }

Deno.test('top comments use parsed text and omit avatars, replies and account actions', async () => {
  const {Parser, Log} = await import('youtubei.js'); Log.setLevel(0);
  const comment = Parser.parseItem({commentViewModel: {commentId: 'fixture-comment', pinnedText: {content: 'Pinned'}}});
  comment.applyMutations({properties: {content: {content: 'A public comment <b>& text</b> 🎵'}, publishedTime: '2 days ago'},
    author: {displayName: '@fixture-viewer', channelId: 'UCfixture', isCreator: true,
      avatarThumbnailUrl: 'https://yt3.ggpht.com/PRIVATE_AVATAR'}, toolbar: {likeCountNotliked: '1.2K'}});
  const feed = {contents: [{comment, replies: [{comment: {comment_id: 'reply'}}]}]};
  const result = commentPreview(feed);
  assert(result.comments.length === 1);
  const normalized = result.comments[0];
  assert(normalized.id === 'fixture-comment' && normalized.author === '@fixture-viewer');
  assert(normalized.text === 'A public comment <b>& text</b> 🎵' && normalized.like_count_text === '1.2K');
  assert(normalized.published_text === '2 days ago' && normalized.pinned && normalized.channel_owner);
  assert(!JSON.stringify(result).includes('PRIVATE_AVATAR') && !JSON.stringify(result).includes('reply'));
});

Deno.test('comment previews preserve top order, skip empty and duplicate rows, and stay bounded', () => {
  const comment = id => ({comment_id: id, content: {toString: () => 'Public comment ' + id}});
  const feed = {contents: [null, {}, {comment: comment('first')}, {comment: comment('first')},
    {comment: {comment_id: 'empty', content: {toString: () => '  '}}},
    ...Array.from({length: 10}, (_, index) => ({comment: comment('next-' + index)}))]};
  const result = commentPreview(feed);
  assert(result.comments.length === 5 && result.comments[0].id === 'first' && result.comments[4].id === 'next-3');
  assert(result.comments[0].author === '' && !result.comments[0].pinned);
  assert(commentPreview(feed, 1).comments.length === 1 && commentPreview(null).comments.length === 0);
  const long = commentPreview({contents: [{comment: {comment_id: 'long',
    content: {toString: () => '🎵'.repeat(9000)}, author: {name: 'é'.repeat(300)},
    published_time: 'x'.repeat(300), like_count: 'x'.repeat(300)}}]}).comments[0];
  assert([...long.text].length === 8192 && [...long.author].length === 256);
  assert(long.published_text.length === 128 && long.like_count_text.length === 64);
});

Deno.test('top comment pages preserve the unconsumed tail and scope the next provider token', async () => {
  const contents = Array.from({length: 13}, (_, index) => ({comment: {
    comment_id: `comment-${index}`, content: {toString: () => `Comment ${index}`}
  }}));
  const first = await commentPage({contents, continuation: 'next-provider-page'}, 'aaaaaaaaaaa');
  assert(first.comments.length === 5 && !first.complete);
  const state = await decodeCursor(first.continuation, 'comments', 'aaaaaaaaaaa');
  assert(state.slots.length === 8 && state.token === 'next-provider-page');
  const second = await bufferedPage(state.slots, state.token, 'comments', 'aaaaaaaaaaa', 5);
  const tail = await decodeCursor(second.continuation, 'comments', 'aaaaaaaaaaa');
  const third = await bufferedPage(tail.slots, tail.token, 'comments', 'aaaaaaaaaaa', 5);
  const ids = [...first.comments, ...second.items, ...third.items].map(comment => comment.id);
  assert(ids.length === 13 && new Set(ids).size === 13 && ids[12] === 'comment-12');
  const next = await decodeCursor(third.continuation, 'comments', 'aaaaaaaaaaa');
  assert(next.slots.length === 0 && next.token === 'next-provider-page');
  for (const [operation, identity] of [['related', 'aaaaaaaaaaa'], ['comments', 'bbbbbbbbbbb']]) {
    let rejected = false;
    try { await decodeCursor(first.continuation, operation, identity); } catch { rejected = true; }
    assert(rejected);
  }
  const last = await commentPage({contents: contents.slice(0, 1)}, 'aaaaaaaaaaa');
  assert(last.comments.length === 1 && last.continuation === null && last.complete);
});

Deno.test('parsed comment continuations retain text mutations and ignore nested reply cursors', async () => {
  const {Parser, Log} = await import('youtubei.js'); Log.setLevel(0);
  const page = Parser.parseResponse({onResponseReceivedEndpoints: [{appendContinuationItemsAction: {
    continuationItems: [
      {commentThreadRenderer: {commentViewModel: {commentViewModel: {commentId: 'public-comment', commentKey: 'comment-key'}},
        replies: {commentRepliesRenderer: {contents: [
          {continuationItemRenderer: {continuationEndpoint: {continuationCommand: {token: 'reply-token'}}}}
        ]}}}},
      {continuationItemRenderer: {continuationEndpoint: {continuationCommand: {token: 'top-comment-token'}}}}
    ]}}], frameworkUpdates: {entityBatchUpdate: {mutations: [{payload: {commentEntityPayload: {
      key: 'comment-key', properties: {content: {content: 'A public continuation comment'}, publishedTime: '1 day ago'},
      author: {displayName: '@fixture-viewer', channelId: 'UCfixture'}, toolbar: {likeCountNotliked: '3'}
    }}}]}}});
  const feed = commentFeed(page);
  assert(feed.contents.length === 1 && feed.continuation === 'top-comment-token');
  const result = await commentPage(feed, 'aaaaaaaaaaa');
  assert(result.comments[0].text === 'A public continuation comment');
  assert(result.comments[0].author === '@fixture-viewer');
  const next = await decodeCursor(result.continuation, 'comments', 'aaaaaaaaaaa');
  assert(next.token === 'top-comment-token' && !JSON.stringify(result).includes('reply-token'));
});

Deno.test('expired channel continuations recognize pinned HTTP error messages with string response bodies', () => {
  for (const status of [400, 404, 410]) {
    const error = new Error(`Request to https://www.youtube.com/youtubei/v1/browse failed with status code ${status}`);
    error.info = '{"error":{"message":"Synthetic expired continuation"}}';
    assert(expiredChannelContinuation(error));
  }
});

Deno.test('channel continuation recovery excludes throttles, outages and unrelated errors', () => {
  const message = status => `Request to https://www.youtube.com/youtubei/v1/browse failed with status code ${status}`;
  for (const status of [403, 408, 429, 500, 502, 503, 4000]) assert(!expiredChannelContinuation(new Error(message(status))));
  for (const error of [new TypeError('Network request failed'), new TypeError(message(400)),
    new Error(message(400) + '\nSynthetic response body'), new Error('Unexpected provider response: 400'),
    new Error('Request to invalid endpoint failed with status code 400'),
    {message: message(404)}, message(410), null, {}]) assert(!expiredChannelContinuation(error));
});

function collaboratorCommand() {
  const channels = [{id: 'UCuploader', name: 'Uploader & Co'}, {id: 'UCguest', name: 'Guest <Artist>'},
    {id: 'UCguest', name: 'Guest <Artist>'}, {id: 'VLplaylist', name: 'Not a channel'}];
  return {showDialogCommand: {panelLoadingStrategy: {inlineContent: {dialogViewModel: {
    customContent: {listViewModel: {listItems: channels.map(channel => ({listItemViewModel: {
      title: {content: channel.name}, leadingImage: {sources: [{url: 'https://yt3.ggpht.com/' + channel.id + '=s480', width: 480}]},
      rendererContext: {commandContext: {onTap: {innertubeCommand: {browseEndpoint: {browseId: channel.id}}}}}
    }}))}}
  }}}}};
}

Deno.test('collaborator dialog channels retain separate identities and the original byline', async () => {
  const {Parser, Log} = await import('youtubei.js'); Log.setLevel(0);
  const byline = 'Uploader & Co and Guest <Artist>';
  const owner = {runs: [{text: byline, navigationEndpoint: collaboratorCommand()}]};
  const raws = [
    {videoRenderer: {videoId: 'aaaaaaaaaaa', title: {simpleText: 'Collaboration'}, ownerText: owner}},
    {compactVideoRenderer: {videoId: 'aaaaaaaaaaa', title: {simpleText: 'Collaboration'}, longBylineText: owner}},
    {lockupViewModel: {contentId: 'aaaaaaaaaaa', contentType: 'LOCKUP_CONTENT_TYPE_VIDEO',
      metadata: {lockupMetadataViewModel: {title: {content: 'Collaboration'}, metadata: {contentMetadataViewModel: {
        metadataRows: [{metadataParts: [{text: {content: byline,
          commandRuns: [{startIndex: 0, length: byline.length, onTap: collaboratorCommand()}]}}]}]
      }}}}}}
  ];
  for (const raw of raws) {
    const item = normalize(Parser.parseItem(raw));
    assert(item.byline === byline && item.creators.length === 2);
    assert(item.creators[0].id === 'UCuploader' && item.creators[0].name === 'Uploader & Co');
    assert(item.creators[1].id === 'UCguest' && item.creators[1].name === 'Guest <Artist>');
    assert(item.creators[1].artwork_uri === 'https://yt3.ggpht.com/UCguest=s480');
  }
});

Deno.test('short bylines keep each linked channel and leave unknown names as display text', async () => {
  const {Parser, Log} = await import('youtubei.js'); Log.setLevel(0);
  const raw = {compactVideoRenderer: {videoId: 'aaaaaaaaaaa', title: {simpleText: 'Collaboration'}, shortBylineText: {runs: [
    {text: 'Uploader', navigationEndpoint: {browseEndpoint: {browseId: 'UCuploader'}}}, {text: ' and '},
    {text: 'Guest', navigationEndpoint: {browseEndpoint: {browseId: 'UCguest'}}}, {text: ' with Unlinked guest'}
  ]}}};
  const response = {contents: {twoColumnWatchNextResults: {secondaryResults: {secondaryResults: {results: [raw]}}}}};
  const item = suggestionPage(response, row => Parser.parseItem(row)).items[0];
  assert(item.byline === 'Uploader and Guest with Unlinked guest');
  assert(item.creators.length === 2 && item.creators[1].id === 'UCguest');
});

Deno.test('channel lockups recover endpoint-free collaboration credits once per shared byline', async () => {
  const {Parser, Log} = await import('youtubei.js'); Log.setLevel(0);
  const creator = {id: 'UCuploader', name: 'Uploader & Co'};
  const byline = 'Uploader & Co and Guest <Artist>';
  const items = ['aaaaaaaaaaa', 'bbbbbbbbbbb'].map(id => ({id, kind: 'video', byline,
    creators: [{id: null, name: byline}]}));
  let calls = 0;
  await completeChannelCreators(items, creator, async id => {
    calls++; assert(id === 'aaaaaaaaaaa');
    return {results: [Parser.parseItem({videoRenderer: {videoId: id, title: {simpleText: 'Fixture'},
      ownerText: {runs: [{text: byline, navigationEndpoint: collaboratorCommand()}]}}})]};
  });
  assert(calls === 1 && items.every(item => item.creators.length === 2 && item.creators[1].id === 'UCguest'));
  await completeChannelCreators(items, creator, () => { throw new Error('Already complete'); });
  const sparse = {id: 'ccccccccccc', kind: 'video', byline, creators: []};
  await completeChannelCreators([sparse], creator, async () => { throw new Error('Offline'); });
  assert(sparse.creators.length === 1 && sparse.creators[0].id === creator.id && sparse.byline === byline);
  for (const mismatch of [null, 'different credit']) {
    const candidate = Parser.parseItem({videoRenderer: {videoId: mismatch === null ? 'wrong-video' : sparse.id,
      title: {simpleText: 'Fixture'}, ownerText: {runs: [{text: mismatch ?? byline,
        navigationEndpoint: collaboratorCommand()}]}}});
    await completeChannelCreators([sparse], creator, async () => ({results: [candidate]}));
    assert(sparse.creators.length === 1);
  }
});
Deno.test('public channel handles resolve to canonical IDs without forwarding raw URLs', async () => {
  const calls = [];
  const youtube = {
    async resolveURL(value) { calls.push(value); return {payload: {browseId: 'UCfixture'}}; },
    async getChannel(value) { calls.push(value); return {metadata: {title: 'Fixture channel',
      avatar: [{url: 'https://yt3.ggpht.com/fixture=s480', width: 480}]}}; }
  };
  const result = await channelLink(youtube, '@fixture');
  assert(calls.join('|') === 'https://www.youtube.com/@fixture|UCfixture');
  assert(result.items[0].id === 'UCfixture' && result.items[0].kind === 'channel');
  assert(result.items[0].title === 'Fixture channel' && result.items[0].artwork_uri === 'https://yt3.ggpht.com/fixture=s480');
  for (const value of ['https://example.invalid/PRIVATE', '@bad/name', 'user/../../PRIVATE', 'c/name?token=PRIVATE']) {
    assert(!channelPath(value));
    const previous = calls.length;
    let failed = false;
    try { await channelLink(youtube, value); } catch { failed = true; }
    assert(failed && calls.length === previous);
  }
  let failed = false;
  try { await channelLink({async resolveURL() { return {payload: {browseId: 'NOT_A_CHANNEL'}}; }}, '@fixture'); }
  catch { failed = true; }
  assert(failed);
});
Deno.test('artwork selects a useful public CDN thumbnail and rejects arbitrary URIs', () => {
  const thumbnails = [{url: 'https://i.ytimg.com/small.jpg', width: 120},
    {url: '//i.ytimg.com/cover.jpg', width: 480}, {url: 'https://i.ytimg.com/large.jpg', width: 1280}];
  assert(artwork(thumbnails) === 'https://i.ytimg.com/cover.jpg');
  assert(normalize({type: 'Video', id: 'aaaaaaaaaaa', thumbnails}).artwork_uri === 'https://i.ytimg.com/cover.jpg');
  assert(artwork({sources: thumbnails}) === 'https://i.ytimg.com/cover.jpg');
  for (const url of ['file:///private', 'http://i.ytimg.com/cover.jpg', 'https://i.ytimg.com.evil.invalid/image',
    'https://user@i.ytimg.com/image', 'https://i.ytimg.com:444/image']) assert(artwork([{url}]) === null);
});
Deno.test('filter provider-recognized Shorts and preserve brief regular videos', () => {
  const result = page(fixtures, 'opaque-fixture-cursor');
  assert(result.items.length === 3);
  assert(result.items[0].id === 'aaaaaaaaaaa');
  assert(result.items[0].duration_seconds === 12);
  assert(result.items[1].kind === 'live');
  assert(result.items[2].kind === 'playlist');
  assert(!result.complete);
  assert(result.continuation === 'opaque-fixture-cursor');
});
Deno.test('Shorts markers are filtered consistently without breaking page completion', async () => {
  const regular = {type: 'Video', id: 'aaaaaaaaaaa', title: 'Shorts explained in eight seconds', duration: {seconds: 8}};
  const markers = [{is_short: true}, {isShort: true}, {content_type: 'SHORTS'}, {thumbnail_overlays: [{style: 'SHORTS'}]},
    {thumbnail_overlays: [{icon_type: 'SHORTS_LOGO'}]}, {badges: [{label: 'Shorts'}]},
    {endpoint: {metadata: {url: 'https://www.youtube.com/shorts/bbbbbbbbbbb'}}},
    {renderer_context: {command_context: {on_tap: {name: 'reelWatchEndpoint', payload: {videoId: 'bbbbbbbbbbb'}}}}},
    {renderer_context: {command_context: {on_tap: {metadata: {url: '/shorts/bbbbbbbbbbb'}}}}},
    {content_image: {overlays: [{badges: [{icon_name: 'SHORTS_LOGO'}]}]}},
    {content_image: {primary_thumbnail: {overlays: [{badges: [{text: 'Shorts'}]}]}}}];
  for (const marker of markers) {
    const short = {...regular, id: 'bbbbbbbbbbb', ...marker};
    assert(normalize(short) === null);
    const result = await boundedPage([short, regular], {}, {}, 'channel', 'UCfixture', 20);
    assert(result.complete && result.snapshot_safe && result.source_count === 2);
    assert(result.items.length === 1 && result.items[0].id === regular.id && result.items[0].duration_seconds === 8);
  }
});
Deno.test('pinned classic and modern channel renderers reject Shorts endpoints and badges', async () => {
  const {Parser, Log} = await import('youtubei.js'); Log.setLevel(0);
  const rows = [
    {videoRenderer: {videoId: 'bbbbbbbbbbb', title: {simpleText: 'Fixture'},
      navigationEndpoint: {watchEndpoint: {videoId: 'bbbbbbbbbbb'}},
      thumbnailOverlays: [{thumbnailOverlayTimeStatusRenderer: {style: 'SHORTS', icon: {iconType: 'SHORTS_LOGO'}}}]}},
    {lockupViewModel: {contentId: 'ccccccccccc', contentType: 'LOCKUP_CONTENT_TYPE_VIDEO',
      rendererContext: {commandContext: {onTap: {innertubeCommand: {reelWatchEndpoint: {videoId: 'ccccccccccc'}}}}}}},
    {lockupViewModel: {contentId: 'ddddddddddd', contentType: 'LOCKUP_CONTENT_TYPE_VIDEO',
      contentImage: {thumbnailViewModel: {overlays: [{thumbnailOverlayBadgeViewModel: {
        thumbnailBadges: [{thumbnailBadgeViewModel: {icon: {sources: [{clientResource: {imageName: 'SHORTS_LOGO'}}]}}}]
      }}]}}}}
  ].map(row => Parser.parseItem(row));
  assert(rows.every(row => normalize(row) === null));
  const result = await boundedPage(rows, {}, {}, 'channel', 'UCfixture', 20);
  assert(result.complete && result.snapshot_safe && result.items.length === 0);
});
Deno.test('unknown content and missing IDs are not invented', () => {
  assert(normalize({type: 'Unknown', id: 'x'}) === null);
  assert(normalize({type: 'Video'}) === null);
});
Deno.test('explicit access restrictions are unavailable while sparse public videos remain playable', () => {
  const video = {type: 'Video', id: 'aaaaaaaaaaa', title: 'A public video about members only content'};
  assert(!normalize(video).unavailable);
  for (const restriction of [{is_playable: false}, {is_upcoming: true}, {upcoming: new Date(Date.now() + 86400000)},
    {availability: 'subscriber_only'}, {availability: 'premium_only'}, {availability: 'needs_auth'},
    {title: '[Private video]'}, {title: '[Deleted video]'},
    {badges: [{style: 'BADGE_STYLE_TYPE_MEMBERS_ONLY'}]}, {badges: [{icon_type: 'SPONSORSHIP_STAR'}]},
    {badges: [{label: 'Members only'}]}, {badges: [{label: 'Join to watch'}]},
    {badges: [{label: 'Buy or rent'}]}, {badges: [{label: 'Age-restricted'}]},
    {thumbnail_overlays: [{style: 'UPCOMING'}]}]) assert(normalize({...video, ...restriction}).unavailable);
  for (const badge of ['LIVE', '4K', 'CC', 'New', 'PREMIERE', 'Fundraiser'])
    assert(!normalize({...video, badges: [{label: badge}]}).unavailable);
  assert(normalize({type: 'PlaylistVideo', id: video.id, is_playable: true}).kind === 'video');
});
Deno.test('pinned classic and lockup parsers preserve members-only restrictions', async () => {
  const {Parser, Log} = await import('youtubei.js'); Log.setLevel(0);
  for (const renderer of ['videoRenderer', 'compactVideoRenderer']) {
    const item = normalize(Parser.parseItem({[renderer]: {videoId: 'aaaaaaaaaaa', title: {simpleText: 'Fixture'},
      badges: [{metadataBadgeRenderer: {style: 'BADGE_STYLE_TYPE_MEMBERS_ONLY', label: 'Members only'}}]}}));
    assert(item.unavailable);
  }
  for (const contentImage of [{thumbnailViewModel: {overlays: [{thumbnailOverlayBadgeViewModel: {
    thumbnailBadges: [{thumbnailBadgeViewModel: {text: 'Members only', badgeStyle: 'THUMBNAIL_BADGE_STYLE_DEFAULT'}}]}}]}}, null]) {
    const item = normalize(Parser.parseItem({lockupViewModel: {contentId: 'aaaaaaaaaaa', contentType: 'LOCKUP_CONTENT_TYPE_VIDEO',
      ...(contentImage ? {contentImage} : {}), metadata: {lockupMetadataViewModel: {title: {content: 'Fixture'},
        metadata: {contentMetadataViewModel: {metadataRows: [{metadataParts: [],
          badges: [{badgeViewModel: {badgeText: 'Members only', badgeStyle: 'BADGE_STYLE_TYPE_MEMBERS_ONLY'}}]}]}}}}}}));
    assert(item.unavailable);
  }
});
Deno.test('provider continuation is passed through', () => {
  assert(cursor({memo: new Map([['ContinuationItem', [{endpoint: {payload: {token: 'fixture'}}}]]])}) === 'fixture');
});
Deno.test('classify real renderer shapes parsed by the pinned provider', async () => {
  const {Parser, Log} = await import('youtubei.js');
  Log.setLevel(0);
  const renderers = JSON.parse(await Deno.readTextFile(new URL('./fixtures/renderers.json', import.meta.url)));
  const result = page(renderers.map(raw => Parser.parseItem(raw)));
  assert(result.items.length === 1);
  assert(result.items[0].id === 'aaaaaaaaaaa');
  assert(result.items[0].duration_seconds === 12);
  assert(result.items[0].kind === 'video');
});
Deno.test('preserve artwork and titles from pinned Video, Lockup, Playlist and Channel parsers', async () => {
  const {Parser, Log} = await import('youtubei.js');
  Log.setLevel(0);
  const cover = {url: 'https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg', width: 480, height: 270};
  const avatar = {url: 'https://yt3.ggpht.com/channel-fixture=s480', width: 480, height: 480};
  const thumbnail = {thumbnails: [cover]};
  const video = normalize(Parser.parseItem({videoRenderer: {videoId: 'aaaaaaaaaaa',
    title: {simpleText: 'Video with artwork'}, thumbnail}}));
  assert(video.title === 'Video with artwork' && video.artwork_uri === cover.url);
  const lockup = normalize(Parser.parseItem({lockupViewModel: {contentId: 'bbbbbbbbbbb',
    contentType: 'LOCKUP_CONTENT_TYPE_VIDEO',
    contentImage: {thumbnailViewModel: {image: {sources: [cover]}}},
    metadata: {lockupMetadataViewModel: {title: {content: 'Lockup video'},
      metadata: {contentMetadataViewModel: {metadataRows: [{metadataParts: [{text: {content: 'Fixture channel',
        commandRuns: [{startIndex: 0, length: 15, onTap: {innertubeCommand: {browseEndpoint: {browseId: 'UCfixture'}}}}]}}]}]}},
      image: {decoratedAvatarViewModel: {avatar: {avatarViewModel: {image: {sources: [avatar]}}}}}}}}}));
  assert(lockup.title === 'Lockup video' && lockup.artwork_uri === cover.url);
  assert(lockup.creators.length === 1 && lockup.creators[0].id === 'UCfixture');
  assert(lockup.creators[0].name === 'Fixture channel' && lockup.creators[0].artwork_uri === avatar.url);
  const collection = normalize(Parser.parseItem({lockupViewModel: {contentId: 'PLfixture',
    contentType: 'LOCKUP_CONTENT_TYPE_PLAYLIST',
    contentImage: {collectionThumbnailViewModel: {primaryThumbnail: {thumbnailViewModel: {image: {sources: [cover]}}}}},
    metadata: {lockupMetadataViewModel: {title: {content: 'Collection playlist'}}}}}));
  assert(collection.kind === 'playlist' && collection.title === 'Collection playlist' && collection.artwork_uri === cover.url);
  const playlist = normalize(Parser.parseItem({playlistRenderer: {playlistId: 'PLfixture',
    title: {simpleText: 'Classic playlist'}, thumbnail, videos: []}}));
  assert(playlist.kind === 'playlist' && playlist.title === 'Classic playlist' && playlist.artwork_uri === cover.url);
  const channel = normalize(Parser.parseItem({channelRenderer: {channelId: 'UCfixture',
    title: {simpleText: 'Fixture channel'}, thumbnail: {thumbnails: [avatar]},
    navigationEndpoint: {browseEndpoint: {browseId: 'UCfixture'}}}}));
  assert(channel.kind === 'channel' && channel.title === 'Fixture channel' && channel.artwork_uri === avatar.url);
});
Deno.test('live badge metadata is preserved without duration guesses', () => {
  const item = normalize({type: 'LockupView', content_id: 'eeeeeeeeeee', content_type: 'VIDEO',
    content_image: {overlays: [{badges: [{badge_style: 'THUMBNAIL_BADGE_STYLE_LIVE'}]}]}});
  assert(item.kind === 'live');
  assert(item.is_live);
});

import {boundedPage, decodeCursor, bufferedPage} from '../helpers/video/pagination.js';
Deno.test('bounded pagination preserves every row across provider pages', async () => {
  const rows = Array.from({length: 43}, (_, i) => ({type: 'Video', id: String(i), title: 'Fixture'}));
  let state = {token: null, slots: []};
  const ids = [];
  for (let index = 0; index < 3; index++) {
    const result = index === 0 ? await boundedPage(rows, {continuation: 'provider-next'}, state, 'channel', 'UCfixture', 20) :
      await bufferedPage(state.slots, state.token, 'channel', 'UCfixture', 20);
    ids.push(...result.items.map(item => item.id));
    assert(result.continuation !== null);
    state = await decodeCursor(result.continuation, 'channel', 'UCfixture');
  }
  assert(ids.length === 43 && new Set(ids).size === 43);
  assert(state.token === 'provider-next' && state.slots.length === 0);
  const final = await boundedPage([{type: 'Video', id: 'last'}], {}, state, 'channel', 'UCfixture', 20);
  assert(final.complete && final.continuation === null);
});
Deno.test('unknown rows prevent complete snapshots; unavailable rows remain visible', async () => {
  let result = await boundedPage([{type: 'Unknown', id: 'x'}], {}, {token: null, offset: 0}, 'video_playlist', 'PLfixture', 20);
  assert(!result.complete && !result.snapshot_safe);
  result = await boundedPage([{type: 'PlaylistVideo', is_playable: false, title: '[Private video]', set_video_id: 'entry-fixture'}], {},
    {token: null, offset: 0}, 'video_playlist', 'PLfixture', 20);
  assert(result.complete && result.items[0].unavailable && result.items[0].upstream_id === 'entry-fixture');
  result = await boundedPage([{type: 'ReelItem', id: 'short'}, {type: 'Video', id: 'regular', duration: {seconds: 8}}], {},
    {token: null, offset: 0}, 'channel', 'UCfixture', 20);
  assert(result.complete && result.items.length === 1 && result.items[0].id === 'regular');
});
Deno.test('continuations are bounded and scoped to the original feed', async () => {
  for (const cursor of ['[]', '{}', 'x'.repeat(16001), JSON.stringify({operation: 'channel', identity: 'Other', token: null, offset: 0})]) {
    let rejected = false;
    try { await decodeCursor(cursor, 'channel', 'UCfixture'); } catch { rejected = true; }
    assert(rejected);
  }
});

Deno.test('channel titles fall back past empty Text nodes and channels have no self byline', async () => {
  const {Parser, Log} = await import('youtubei.js');
  Log.setLevel(0);
  for (const renderer of ['channelRenderer', 'gridChannelRenderer']) {
    const channel = normalize(Parser.parseItem({[renderer]: {channelId: 'UCfixture',
      title: {runs: [{text: 'Actual channel name'}]},
      navigationEndpoint: {browseEndpoint: {browseId: 'UCfixture'}}}}));
    assert(channel.title === 'Actual channel name');
    assert(channel.creators.length === 0);
  }
  const channel = normalize({type: 'Channel', id: 'UCfixture', title: {text: ''}, author: {name: 'Actual channel name'}});
  assert(channel.title === 'Actual channel name' && channel.creators.length === 0);
  const compact = normalize(Parser.parseItem({compactChannelRenderer: {channelId: 'UCfixture', title: {simpleText: 'Compact channel'}}}));
  assert(compact.id === 'UCfixture' && compact.title === 'Compact channel');
});

Deno.test('video views and publication text survive classic and lockup parsers', async () => {
  const {Parser, Log} = await import('youtubei.js');
  Log.setLevel(0);
  const classic = normalize(Parser.parseItem({videoRenderer: {videoId: 'aaaaaaaaaaa',
    title: {simpleText: 'Fixture video'}, viewCountText: {simpleText: '1,234,567 views'},
    shortViewCountText: {simpleText: '1.2M views'}, publishedTimeText: {simpleText: '3 days ago'}}}));
  assert(classic.view_count_text === '1.2M views' && classic.published_text === '3 days ago');
  const lockup = normalize(Parser.parseItem({lockupViewModel: {contentId: 'aaaaaaaaaaa', contentType: 'LOCKUP_CONTENT_TYPE_VIDEO',
    metadata: {lockupMetadataViewModel: {title: {content: 'Fixture video'}, metadata: {contentMetadataViewModel: {
      metadataRows: [{metadataParts: [{text: {content: '25K views'}}, {text: {content: 'Streamed 2 hours ago'}}]}]}}}}}}));
  assert(lockup.view_count_text === '25K views' && lockup.published_text === 'Streamed 2 hours ago');
  const unknown = normalize({type: 'Video', id: 'aaaaaaaaaaa'});
  assert(unknown.view_count_text === null && unknown.published_text === null);
});

Deno.test('watch-next suggestions retain short bylines, views and continuation metadata', async () => {
  const {Parser, Log} = await import('youtubei.js'); Log.setLevel(0);
  const response = {contents: {twoColumnWatchNextResults: {secondaryResults: {secondaryResults: {results: [
    {compactVideoRenderer: {videoId: 'aaaaaaaaaaa', title: {simpleText: 'Fixture suggestion'},
      shortBylineText: {runs: [{text: 'Fixture channel', navigationEndpoint: {browseEndpoint: {browseId: 'UCfixture'}}}]},
      viewCountText: {simpleText: '120,000 views'}, publishedTimeText: {simpleText: '2 days ago'}}},
    {compactVideoRenderer: {videoId: 'bbbbbbbbbbb', title: {simpleText: 'No byline'}, viewCountText: {simpleText: '42 views'}}},
    {continuationItemRenderer: {continuationEndpoint: {continuationCommand: {token: 'fixture-next'}}}}
  ]}}}}};
  const result = suggestionPage(response, row => Parser.parseItem(row));
  assert(result.items.length === 2 && result.continuation === 'fixture-next');
  assert(result.items[0].creators[0].name === 'Fixture channel' && result.items[0].creators[0].id === 'UCfixture');
  assert(result.items[0].view_count_text === '120,000 views' && result.items[0].published_text === '2 days ago');
  assert(result.items[1].view_count_text === '42 views');
  const more = suggestionPage({onResponseReceivedEndpoints: [{appendContinuationItemsAction: {
    continuationItems: response.contents.twoColumnWatchNextResults.secondaryResults.secondaryResults.results.slice(0, 1)
  }}]}, row => Parser.parseItem(row));
  assert(more.items.length === 1 && more.continuation === null && more.complete);
});

Deno.test('watch-next abbreviated counts and avatar channel commands retain display metadata', async () => {
  const {Parser, Log} = await import('youtubei.js'); Log.setLevel(0);
  const avatar = {url: 'https://yt3.ggpht.com/channel-fixture=s480', width: 480, height: 480};
  const parsed = Parser.parseItem({lockupViewModel: {contentId: 'aaaaaaaaaaa', contentType: 'LOCKUP_CONTENT_TYPE_VIDEO',
    metadata: {lockupMetadataViewModel: {title: {content: 'Fixture suggestion'},
      image: {decoratedAvatarViewModel: {avatar: {avatarViewModel: {image: {sources: [avatar]}}},
        rendererContext: {commandContext: {onTap: {innertubeCommand: {browseEndpoint: {browseId: 'UCfixture'}}}}}}},
      metadata: {contentMetadataViewModel: {metadataRows: [
        {metadataParts: [{text: {content: 'Fixture channel'}}]},
        {metadataParts: [{text: {content: '4.2M'}}, {text: {content: '13d ago'}}]}
      ]}}
    }}
  }});
  const item = normalize(parsed);
  assert(item.view_count_text === '4.2M views' && item.published_text === '13d ago');
  assert(item.creators[0].id === 'UCfixture' && item.creators[0].artwork_uri === avatar.url);
});

Deno.test('view counts accept alternate text nodes, accessibility metadata and numeric zero', () => {
  const base = {type: 'Video', id: 'aaaaaaaaaaa', title: 'Fixture'};
  assert(normalize({...base, view_count: {simpleText: '1,234 views'}}).view_count_text === '1,234 views');
  assert(normalize({...base, view_count: 0}).view_count_text === '0 views');
  const lockup = {...base, type: 'LockupView', metadata: {metadata: {metadata_rows: [
    {metadata_parts: [{text: {content: '3 hours ago'}}, {text: {accessibility: {accessibilityData: {label: '42,000 views'}}}}]}
  ]}}};
  assert(normalize(lockup).view_count_text === '42,000 views');
  assert(normalize(lockup).published_text === '3 hours ago');
  assert(normalize(base).view_count_text === null);
});

Deno.test('channel profile normalizes classic and modern public header metadata', async () => {
  const {Parser, Log} = await import('youtubei.js'); Log.setLevel(0);
  const avatar = {url: 'https://yt3.ggpht.com/channel-fixture=s480', width: 480, height: 480};
  const classic = Parser.parseItem({c4TabbedHeaderRenderer: {title: 'Fixture channel', avatar: {thumbnails: [avatar]},
    channelHandleText: {simpleText: '@fixture'}, subscriberCountText: {simpleText: '123K subscribers'},
    videosCountText: {simpleText: '456 videos'}}});
  const original = channelProfile({header: classic, metadata: {description: 'A public channel description'},
    has_videos: true, has_live_streams: true, has_playlists: false}, 'UCfixture');
  assert(original.title === 'Fixture channel' && original.artwork_uri === avatar.url);
  assert(original.handle === '@fixture' && original.subscriber_count_text === '123K subscribers');
  assert(original.video_count_text === '456 videos' && original.description === 'A public channel description');
  assert(original.channel_tabs.join(',') === 'videos,live');
  const header = Parser.parseItem({pageHeaderRenderer: {pageTitle: 'Fixture channel', content: {pageHeaderViewModel: {
    title: {dynamicTextViewModel: {text: {content: 'Modern channel'}, maxLines: '1'}},
    image: {decoratedAvatarViewModel: {avatar: {avatarViewModel: {image: {sources: [avatar]}}}}},
    metadata: {contentMetadataViewModel: {metadataRows: [{metadataParts: [
      {text: {content: '@modern'}}, {text: {content: '789K subscribers'}}, {text: {content: '1,234 videos'}}]}]}},
    description: {descriptionPreviewViewModel: {description: {content: 'A modern public description'}, rendererContext: {}}}
  }}}});
  const modern = channelProfile({header, has_videos: true, has_playlists: true}, 'UCmodern');
  assert(modern.title === 'Modern channel' && modern.artwork_uri === avatar.url);
  assert(modern.handle === '@modern' && modern.subscriber_count_text === '789K subscribers');
  assert(modern.video_count_text === '1,234 videos' && modern.description === 'A modern public description');
  const bounded = channelProfile({metadata: {title: 'é'.repeat(4096), description: 'é'.repeat(9000)},
    header: {channel_handle: '@' + 'é'.repeat(300)}}, 'UCfixture');
  assert(new TextEncoder().encode(bounded.title).length <= 4096);
  assert(new TextEncoder().encode(bounded.handle).length <= 256 && [...bounded.description].length === 4096);
  assert(!Object.hasOwn(channelProfile({}, 'UCfixture'), 'subscriber_count_text'));
});

Deno.test('channel tabs and sorting use available provider endpoints without inventing filters', async () => {
  const calls = [];
  const videos = [{type: 'Video', id: 'aaaaaaaaaaa', title: 'Fixture video'}];
  const playlists = [{type: 'Playlist', id: 'PLfixture', title: 'Fixture playlist'}];
  const videoFeed = {filters: ['Latest', 'Popular', 'Oldest', 'Members only'], sort_filters: [], page: {videos}, videos};
  const playlistFeed = {filters: [], sort_filters: ['Date added (newest)', 'Most popular'], playlists,
    async applySort(name) { calls.push(name); return {playlists}; }};
  const channel = {metadata: {title: 'Fixture channel'}, has_videos: true, has_live_streams: false, has_playlists: true,
    async getVideos() { calls.push('videos'); return videoFeed; },
    async getPlaylists() { calls.push('playlists'); return playlistFeed; }};
  const youtube = {actions: {}, async getChannel(id) { assert(id === 'UCfixture'); return channel; }};
  const library = {Mixins: {FilterableFeed: class {
    constructor(actions, page, parsed) { assert(actions === youtube.actions && page === videoFeed.page && parsed); }
    async getFilteredFeed(name) { calls.push(name); return {videos}; }
  }}};
  let result = await openChannelFeed(youtube, library, 'UCfixture', channelOptions({channel_sort: 'oldest'}));
  assert(result.profile.channel_tab === 'videos' && result.profile.channel_sort === 'oldest');
  assert(result.profile.channel_sorts.join(',') === 'newest,popular,oldest' && calls.join('|') === 'videos|Oldest');
  assert(channelRows(result.feed, 'videos')[0] === videos[0]);
  result = await openChannelFeed(youtube, library, 'UCfixture', channelOptions({channel_tab: 'playlists', channel_sort: 'popular'}));
  assert(result.profile.channel_sorts.join(',') === 'newest,popular' && calls.at(-1) === 'Most popular');
  assert(channelRows(result.feed, 'playlists')[0] === playlists[0]);
  let rejected = false;
  try { await openChannelFeed(youtube, library, 'UCfixture', channelOptions({channel_tab: 'live'})); } catch { rejected = true; }
  assert(rejected);
  for (const params of [{channel_tab: 'shorts'}, {channel_sort: 'random'}, {channel_tab: '__proto__'}, {channel_sort: {}}, {channel_tab: ['videos']}]) {
    rejected = false;
    try { channelOptions(params); } catch { rejected = true; }
    assert(rejected);
  }
  const empty = await openChannelFeed({async getChannel() { return {}; }}, library, 'UCfixture', channelOptions({}));
  assert(empty.profile.channel_tabs.length === 0 && channelRows(empty.feed, 'videos').length === 0);
});

Deno.test('channel continuations retain parent bylines and reject different tabs or sort orders', async () => {
  const creator = channelCreator({id: 'UCfixture', title: 'Fixture channel', artwork_uri: 'https://yt3.ggpht.com/channel=s480'});
  const rows = [{type: 'Video', id: 'aaaaaaaaaaa', title: 'Fixture video'},
    {type: 'Video', id: 'bbbbbbbbbbb', title: 'Later fixture'}];
  const options = channelOptions({channel_tab: 'live', channel_sort: 'oldest'});
  const identity = channelScope('UCfixture', options);
  const first = await boundedPage(rows, {continuation: 'provider-next'}, {context: creator}, 'channel', identity, 1);
  fillChannelCreators(first.items, creator);
  assert(first.items[0].creators[0].id === creator.id && first.items[0].creators[0].artwork_uri === creator.artwork_uri);
  const state = await decodeCursor(first.continuation, 'channel', identity);
  const tail = await bufferedPage(state.slots, state.token, 'channel', identity, 1, state.context);
  fillChannelCreators(tail.items, channelCreator(state.context));
  assert(tail.items[0].creators[0].name === 'Fixture channel');
  for (const change of [{tab: 'videos', sort: 'oldest'}, {tab: 'live', sort: 'popular'}]) {
    let rejected = false;
    try { await decodeCursor(first.continuation, 'channel', channelScope('UCfixture', change)); } catch { rejected = true; }
    assert(rejected);
  }
  const credited = {kind: 'video', creators: [{id: 'UCother', name: 'Other channel'}]};
  const playlist = {kind: 'playlist', creators: []};
  fillChannelCreators([credited, playlist], creator);
  assert(credited.creators[0].id === 'UCother' && playlist.creators.length === 0);
  assert(channelCreator({id: 'private URL', title: 'No'}) === null);
});

Deno.test('search suggestions contain bounded unique plain text queries only', () => {
  const result = searchSuggestions([' Fixture ', 'fixture', null, '', 'bad\nquery', 'x'.repeat(257),
    ...Array.from({length: 20}, (_, i) => 'next ' + i)]);
  assert(result.suggestions.length === 8 && result.suggestions[0] === 'Fixture');
  assert(Object.keys(result).join() === 'suggestions');
  assert(searchSuggestions(['one', 'two'], 1).suggestions.length === 1);
  assert(searchSuggestions(null).suggestions.length === 0);
});
