// Vercel Routing Middleware for juicedrive.sinke.me.
// Vercel Authentication (Deployment Protection) guards the whole site, so whoever reaches this
// code is already signed in to Vercel. API calls are passed through to the JuiceWeb server on the
// Mac (JUICEWEB_ORIGIN, reached through a tunnel) with the server's bearer token added here, so the
// token never reaches the browser.
import { rewrite } from '@vercel/functions';

export const config = { matcher: ['/api/:path*', '/s/:path*'] };

const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' } });

export default function middleware(request) {
  const url = new URL(request.url);
  // Signing in and out happens with Vercel, not with the drive token.
  if (url.pathname === '/api/login' || url.pathname === '/api/logout') return json(200, { ok: true, managedLogin: true });

  const origin = process.env.JUICEWEB_ORIGIN;
  const token = process.env.JUICEWEB_TOKEN;
  if (!origin || !token) return json(503, { error: 'The drive is not connected yet.' });

  const destination = new URL(origin.replace(/\/+$/, '') + url.pathname + url.search);   // origin may carry a path, e.g. a Tailscale Funnel mount
  const headers = new Headers(request.headers);
  headers.delete('cookie');                       // Vercel's session cookie stays here
  headers.set('authorization', `Bearer ${token}`);
  headers.set('x-juiceweb-proxy', 'vercel');
  headers.set('x-forwarded-host', url.host);
  headers.set('x-forwarded-proto', 'https');
  return rewrite(destination, { request: { headers } });
}
