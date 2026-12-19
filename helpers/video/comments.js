import {bufferedPage} from './pagination.js';

function text(value, limit) {
  if (typeof value !== 'string') return '';
  return [...value.replace(/\r\n?/g, '\n')].slice(0, limit).join('').trim();
}

// Keep text-only rows in YouTube's top-comment order. Never pass
// avatar URLs, account actions, or replies across the helper boundary.
function commentRows(feed, limit) {
  const comments = [];
  const seen = new Set();
  if ((feed?.contents?.length ?? 0) > 500) throw new Error('Comment page exceeds bounds');
  for (const thread of (feed?.contents ?? [])) {
    const comment = thread?.comment;
    const id = text(comment?.comment_id, 256);
    const content = text(comment?.content?.toString(), 8192);
    if (!id || !content || seen.has(id)) continue;
    seen.add(id);
    comments.push({id, text: content, author: text(comment.author?.name, 256),
      published_text: text(comment.published_time, 128), like_count_text: text(comment.like_count, 64),
      pinned: comment.is_pinned === true, channel_owner: comment.author_is_channel_owner === true});
    if (comments.length >= limit) break;
  }
  return {comments};
}
export function commentPreview(feed, limit = 5) {
  return commentRows(feed, Math.min(5, limit));
}

// Read only top-level actions. A reply continuation belongs to its thread and
// must never become the next page of top comments.
export function commentFeed(page) {
  if (!Array.isArray(page?.on_response_received_endpoints)) throw new Error('Missing comments page');
  const rows = page.on_response_received_endpoints.flatMap(action => action.contents ?? []);
  const next = rows.find(row => row.type === 'ContinuationItem');
  return {contents: rows.filter(row => row.type === 'CommentThread'),
    continuation: next?.endpoint?.payload?.token ?? next?.endpoint?.payload?.continuation ?? null};
}

export async function commentPage(feed, identity, limit = 5) {
  const {comments} = commentRows(feed, 500);
  const next = feed?.continuation ?? (feed?.page ? commentFeed(feed.page).continuation : null);
  const page = await bufferedPage(comments.map(item => ({item, safe: true})), next, 'comments', identity, Math.min(5, limit));
  return {comments: page.items, continuation: page.continuation, complete: page.complete};
}
