import {storyboardPreview, videoPreview} from '../helpers/video/preview.js';

function assert(value) { if (!value) throw new Error('Assertion failed'); }
function rejects(call) { try { call(); } catch { return; } throw new Error('Expected rejection'); }
const id = 'aaaaaaaaaaa';
const board = {type: 'vod', thumbnail_width: 160, thumbnail_height: 90, thumbnail_count: 225,
  columns: 5, rows: 5, storyboard_count: 9,
  template_url: 'https://i.ytimg.com/sb/aaaaaaaaaaa/storyboard3_L2/M$M.jpg?sigh=fixture'};
function info(boards = [board]) { return {basic_info: {id, is_live: false}, storyboards: {boards}}; }

Deno.test('preview chooses a useful bounded full sheet near the first third', () => {
  const tiny = {...board, thumbnail_width: 48, thumbnail_height: 27};
  const large = {...board, thumbnail_width: 320, thumbnail_height: 180};
  const result = storyboardPreview(info([tiny, large, board]), id);
  assert(result.id === id && result.uri.endsWith('/M3.jpg?sigh=fixture'));
  assert(result.columns === 5 && result.rows === 5 && result.frames === 25);
  assert(Object.keys(result).sort().join() === 'columns,frames,id,rows,uri');
  const short = storyboardPreview(info([{...board, thumbnail_count: 9, storyboard_count: 1}]), id);
  assert(short.frames === 9 && short.uri.endsWith('/M0.jpg?sigh=fixture'));
});

Deno.test('preview consumes the pinned parser storyboard shape without player extraction', async () => {
  const {Parser, Log} = await import('youtubei.js'); Log.setLevel(0);
  const storyboards = Parser.parseItem({playerStoryboardSpecRenderer: {
    spec: 'https://i.ytimg.com/sb/aaaaaaaaaaa/storyboard3_L$L/$N.jpg|160#90#225#5#5#5000#M$M#fixture'
  }});
  const result = storyboardPreview({basic_info: {id, is_live: false}, storyboards}, id);
  assert(result.uri.includes('storyboard3_L0/M3.jpg') && result.frames === 25);
});

Deno.test('preview rejects wrong identities, live and malformed or untrusted sheets', () => {
  rejects(() => storyboardPreview({...info(), basic_info: {id: 'bbbbbbbbbbb'}}, id));
  rejects(() => storyboardPreview({...info(), basic_info: {id, is_live: true}}, id));
  rejects(() => storyboardPreview(info(), 'https://private.invalid/path'));
  for (const patch of [{type: 'live'}, {columns: 21}, {rows: 0}, {columns: 1.5}, {thumbnail_count: 0},
    {thumbnail_count: 1000001}, {storyboard_count: 1}, {thumbnail_width: 513}, {thumbnail_width: 512, columns: 20},
    {template_url: 'http://i.ytimg.com/sb/M$M.jpg'}, {template_url: 'https://private.invalid/M$M.jpg'},
    {template_url: 'https://user@i.ytimg.com/M$M.jpg'}, {template_url: 'https://i.ytimg.com:444/M$M.jpg'},
    {template_url: 'https://i.ytimg.com/sb/$L/M$M.jpg'}, {template_url: 'x'.repeat(4097)}])
    rejects(() => storyboardPreview(info([{...board, ...patch}]), id));
  rejects(() => storyboardPreview(info([]), id));
  rejects(() => storyboardPreview(info([...Array.from({length: 16}, () => null), board]), id));
});

Deno.test('preview makes exactly one basic-info request and rejects invalid IDs before requesting', async () => {
  const calls = [];
  const youtube = {getBasicInfo: async (identity, options) => {
    calls.push(identity); assert(options?.client === 'ANDROID'); return info();
  }};
  const result = await videoPreview(youtube, id);
  assert(result.id === id && calls.join() === id);
  try { await videoPreview(youtube, 'invalid'); throw new Error('Expected rejection'); }
  catch (error) { assert(error.message === 'Invalid preview identity'); }
  assert(calls.length === 1);
});
