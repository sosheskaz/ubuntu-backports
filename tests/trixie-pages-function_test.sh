#!/usr/bin/env bash
# Exercise the Pages Function that redirects pool files, including the
# percent-encoded spelling APT requests.
set -euo pipefail
cd "$(dirname "$0")/.."
mise exec node -- node --input-type=module - "$PWD/packaging/trixie/pages/functions/apt/pool/[[path]].js" <<'JS'
import assert from "node:assert/strict";
import { pathToFileURL } from "node:url";

const { onRequest } = await import(pathToFileURL(process.argv[2]));
const asset = "https://github.com/example/archive/releases/download/trixie-1-1/digest";
const pool = "pool/main/h/htop/htop_3.5.3-1~bpo13+0.sosheskaz1_amd64.deb";

async function get(path, map = { [pool]: asset }) {
  const env = {
    ASSETS: {
      async fetch(url) {
        assert.equal(new URL(url).pathname, "/apt/pool-redirects.json");
        return map ? Response.json(map) : new Response("", { status: 404 });
      },
    },
  };
  const next = async () => new Response("static", { status: 404 });
  return onRequest({ request: new Request(`https://archive.example/apt/${path}`), env, next });
}

for (const spelling of [
  pool,
  "pool/main/h/htop/htop_3.5.3-1%7ebpo13%2b0.sosheskaz1_amd64.deb",
  "pool/main/h/htop/htop_3.5.3-1%7Ebpo13%2B0.sosheskaz1_amd64.deb",
]) {
  const response = await get(spelling);
  assert.equal(response.status, 302, spelling);
  assert.equal(response.headers.get("location"), asset, spelling);
}

const missing = await get("pool/main/h/htop/missing.deb");
assert.equal(missing.status, 404);
assert.equal(await missing.text(), "static");
assert.equal((await get("pool/main/h/htop/bad%zz.deb")).status, 400);
assert.equal((await get(pool, null)).status, 503);
assert.equal((await get(pool, { [pool]: 7 })).status, 404);
console.log("ok   redirect literal and APT-encoded pool paths to their release assets");
JS
