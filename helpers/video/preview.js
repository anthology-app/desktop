import {artwork} from './normalize.js';

// Player metadata already contains public storyboard sheets. No media format
// selection, player JavaScript, manifests or playback extraction is needed.
export function storyboardPreview(info, identity) {
  if (!/^[A-Za-z0-9_-]{11}$/.test(identity) || info?.basic_info?.id !== identity || info.basic_info.is_live)
    throw new Error('Preview unavailable');
  const boards = Array.isArray(info.storyboards?.boards) ? info.storyboards.boards.slice(0, 16) : [];
  const candidates = [];
  for (const board of boards) {
    const {thumbnail_width: width, thumbnail_height: height, thumbnail_count: count,
      columns, rows, storyboard_count: sheets, template_url: template} = board ?? {};
    if (board?.type !== 'vod' || ![width, height, count, columns, rows, sheets].every(Number.isInteger) ||
        width < 1 || width > 512 || height < 1 || height > 512 || count < 1 || count > 1000000 ||
        columns < 1 || columns > 20 || rows < 1 || rows > 20 ||
        width * columns > 2048 || height * rows > 2048 || sheets !== Math.ceil(count / (columns * rows)) ||
        typeof template !== 'string' || template.length > 4096) continue;
    // Prefer a complete sheet near the first third, rather than the often
    // sparse final one. Short videos may have just one partial sheet.
    const index = Math.min(Math.floor(sheets / 3), Math.max(0, sheets - 2));
    const url = template.replaceAll('$M', String(index));
    if (/\$[A-Za-z]/.test(url) || new TextEncoder().encode(url).length > 4096) continue;
    const uri = artwork([{url}]);
    if (!uri) continue;
    candidates.push({width, result: {id: identity, uri, columns, rows,
      frames: Math.min(columns * rows, count - index * columns * rows)}});
  }
  candidates.sort((a, b) => Math.abs(a.width - 160) - Math.abs(b.width - 160) || a.width - b.width);
  if (!candidates.length) throw new Error('Preview unavailable');
  return candidates[0].result;
}

export async function videoPreview(youtube, identity) {
  if (!/^[A-Za-z0-9_-]{11}$/.test(identity)) throw new Error('Invalid preview identity');
  return storyboardPreview(await youtube.getBasicInfo(identity, {client: 'ANDROID'}), identity);
}
