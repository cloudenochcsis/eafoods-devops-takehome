const { test, before, after } = require("node:test");
const assert = require("node:assert");
const server = require("./server");

let url;

before(async () => {
  await new Promise((resolve) => server.listen(0, resolve));
  url = `http://localhost:${server.address().port}`;
});

after(() => server.close());

test("GET /health returns ok", async () => {
  const res = await fetch(`${url}/health`);
  assert.strictEqual(res.status, 200);
  assert.deepStrictEqual(await res.json(), { status: "ok" });
});

test("GET /notify returns 200", async () => {
  const res = await fetch(`${url}/notify`);
  assert.strictEqual(res.status, 200);
});

test("unknown path returns 404", async () => {
  const res = await fetch(`${url}/nope`);
  assert.strictEqual(res.status, 404);
});
