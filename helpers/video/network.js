// The native caller resolves platform policy before sending this explicit route.
export class RateLimit extends Error {
  constructor(seconds) { super('HTTP rate limit'); this.seconds = seconds; }
}

export function checkRateLimit(response, now = Date.now()) {
  const header = response.headers.get('Retry-After');
  if (response.status !== 429 && !(response.status === 503 && header !== null)) return response;
  const value = header?.trim() ?? '';
  const seconds = /^\d+$/.test(value) ? Number(value) : value ? (Date.parse(value) - now) / 1000 : NaN;
  throw new RateLimit(Number.isNaN(seconds) ? 30 : Math.max(1, Math.min(604800, Math.ceil(seconds))));
}

export function proxyOptions(value) {
  if (typeof value !== 'string' || value.length > 16384 || /[\x00-\x1f\x7f]/.test(value)) throw new Error('Invalid proxy');
  if (!value) return {};
  const uri = new URL(value);
  if (uri.protocol !== 'http:' || !uri.hostname || uri.port === '0' || uri.search || uri.hash || !['', '/'].includes(uri.pathname))
    throw new Error('Unsupported proxy');
  const basicAuth = uri.username || uri.password ? {username: decodeURIComponent(uri.username), password: decodeURIComponent(uri.password)} : undefined;
  uri.username = ''; uri.password = '';
  return {proxy: {url: uri.origin, ...(basicAuth ? {basicAuth} : {})}};
}

export function proxyFetch(params) {
  if (!Object.hasOwn(params, 'proxy')) return async (input, init) => checkRateLimit(await fetch(input, init));
  const options = proxyOptions(params.proxy);
  for (const name of ['http_proxy', 'https_proxy', 'all_proxy', 'no_proxy', 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY'])
    Deno.env.delete(name);
  const client = Deno.createHttpClient(options);
  return async (input, init) => checkRateLimit(await fetch(input, {...init, client}));
}
