// Redirect each pool file to the GitHub Release asset that holds its bytes.
//
// A Pages _redirects rule cannot do this: Pages decodes rule sources but
// matches the raw request path, and APT percent-encodes the "~" and "+" that
// Debian versions contain (for example "%7ebpo13%2b0"). Decoding here lets
// one map entry serve every spelling of a path.
export async function onRequest({ request, env, next }) {
  const url = new URL(request.url);
  let path;
  try {
    path = decodeURIComponent(url.pathname.slice("/apt/".length));
  } catch {
    return new Response("Bad request\n", { status: 400 });
  }
  const map = await env.ASSETS.fetch(new URL("/apt/pool-redirects.json", url));
  if (!map.ok) {
    return new Response("Archive map unavailable\n", { status: 503 });
  }
  const target = (await map.json())[path];
  return typeof target === "string" ? Response.redirect(target, 302) : next();
}
