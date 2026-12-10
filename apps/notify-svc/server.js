const http = require("node:http");

const server = http.createServer((req, res) => {
  const path = req.url.split("?")[0];
  let status = 404;
  let body = { error: "not found" };

  if (req.method === "GET" && path === "/health") {
    status = 200;
    body = { status: "ok" };
  } else if (req.method === "GET" && path === "/notify") {
    status = 200;
    body = { message: "notification logged" };
  }

  // One JSON line per request: CloudWatch Logs Insights can query the fields
  console.log(JSON.stringify({ time: new Date().toISOString(), method: req.method, path, status }));

  res.writeHead(status, { "Content-Type": "application/json" });
  res.end(JSON.stringify(body));
});

// Keep idle connections open longer than the ALB does (60s), or the ALB reuses a closed one and returns 502
server.keepAliveTimeout = 65000;
// Node wants the header timeout above the keep-alive timeout (its default is 60s)
server.headersTimeout = 66000;

// Listen only when run directly, so the test can start the server on a random port
if (require.main === module) {
  server.listen(3000, () => console.log(JSON.stringify({ message: "notify-svc listening on 3000" })));
  // ECS stops tasks with SIGTERM: stop taking new connections and exit cleanly
  process.on("SIGTERM", () => server.close());
}

module.exports = server;
