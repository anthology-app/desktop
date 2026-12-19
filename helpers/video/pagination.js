import {normalize, cursor, isShort} from './normalize.js';

async function pack(data) {
  const bytes = new TextEncoder().encode(JSON.stringify(data));
  const compressed = new Uint8Array(await new Response(new Blob([bytes]).stream().pipeThrough(new CompressionStream('deflate'))).arrayBuffer());
  const encoded = btoa(String.fromCharCode(...compressed));
  if (encoded.length > 16000) throw new Error('Cursor too large');
  return encoded;
}

export async function decodeCursor(value, operation, identity) {
  if (value == null) return {token: null, slots: []};
  if (typeof value !== 'string' || value.length > 16000) throw new Error('Invalid cursor');
  const compressed = Uint8Array.from(atob(value), char => char.charCodeAt(0));
  const reader = new Blob([compressed]).stream().pipeThrough(new DecompressionStream('deflate')).getReader();
  const chunks = [];
  let length = 0;
  try {
    while (true) {
      const {value: chunk, done} = await reader.read();
      if (done) break;
      length += chunk.length;
      if (length > 512 * 1024) throw new Error('Cursor exceeds bounds');
      chunks.push(chunk);
    }
  } finally { await reader.cancel(); }
  const data = JSON.parse(await new Blob(chunks).text());
  if (data.operation !== operation || data.identity !== identity ||
      !(data.token === null || typeof data.token === 'string' && data.token.length <= 12000) ||
      !Array.isArray(data.slots) || data.slots.length > 500 ||
      !data.slots.every(slot => typeof slot.safe === 'boolean' && (slot.item === null || typeof slot.item === 'object')))
    throw new Error('Invalid cursor');
  return data;
}

// Carry only normalized public records in a bounded compressed cursor. Reissuing
// a search to recover an unconsumed tail can change its order between requests.
export async function bufferedPage(slots, next, operation, identity, limit, context = null) {
  if (slots.length > 500) throw new Error('Provider page exceeds bounds');
  const selected = slots.slice(0, limit);
  const tail = slots.slice(limit);
  const continuation = tail.length || next ? await pack({operation, identity, token: next, slots: tail, context}) : null;
  const safe = selected.every(slot => slot.safe);
  return {items: selected.map(slot => slot.item).filter(Boolean), continuation,
    source_count: selected.length, snapshot_safe: safe, complete: continuation === null && safe};
}

export async function boundedPage(rows, feed, state, operation, identity, limit) {
  const slots = Array.from(rows).map(row => {
    const item = normalize(row);
    return {item, safe: item !== null || isShort(row)};
  });
  return await bufferedPage(slots, cursor(feed), operation, identity, limit, state.context ?? null);
}
