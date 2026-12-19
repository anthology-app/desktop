import {proxyOptions} from '../helpers/video/network.js';

function assert(value) { if (!value) throw new Error('Proxy fixture assertion failed'); }

Deno.test('HTTP proxy credentials use explicit client authentication and never remain in endpoint URL', () => {
  const options = proxyOptions('http://fixture%40user:fixture%3Asecret@127.0.0.1:3128');
  assert(options.proxy.url === 'http://127.0.0.1:3128');
  assert(options.proxy.basicAuth.username === 'fixture@user' && options.proxy.basicAuth.password === 'fixture:secret');
  assert(!options.proxy.url.includes('fixture'));
  assert(Object.keys(proxyOptions('')).length === 0);
});

Deno.test('unsupported endpoints are rejected instead of becoming a direct connection', () => {
  for (const value of ['https://proxy.invalid:443', 'socks5://proxy.invalid:1080', 'http://proxy.invalid:0', 'http://proxy.invalid/path',
    'http://proxy.invalid?private=query', 'http://proxy.invalid\n', 42, null]) {
    let failed = false;
    try { proxyOptions(value); } catch { failed = true; }
    assert(failed);
  }
});
