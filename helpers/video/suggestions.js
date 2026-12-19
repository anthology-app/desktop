// Only detached query text crosses the helper boundary.
export function searchSuggestions(values, limit = 8) {
  const suggestions = [], seen = new Set();
  for (const value of Array.isArray(values) ? values.slice(0, 50) : []) {
    if (typeof value !== 'string') continue;
    const text = value.trim(), key = text.toLocaleLowerCase('en-US');
    if (!text || [...text].length > 256 || /[\x00-\x1f\x7f]/.test(text) || seen.has(key)) continue;
    seen.add(key); suggestions.push(text);
    if (suggestions.length === Math.min(limit, 8)) break;
  }
  return {suggestions};
}
