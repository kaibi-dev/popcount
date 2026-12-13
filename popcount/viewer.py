"""A loopback-only viewer. The browser owns each trace, the reference engine owns play."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import webbrowser

from .episodes import demo_policy, explain_demo, matches_metadata, replay_prefix, rollout, summary
from .local import Popcount, read, ruleset

ASSETS = Path(__file__).with_name("web")
FILES = {"/": ("index.html", "text/html"), "/viewer.css": ("viewer.css", "text/css"),
         "/viewer.js": ("viewer.js", "text/javascript"), "/board.js": ("board.js", "text/javascript")}
MAX_BYTES = 4 * 1024 * 1024


class Recorder(Popcount):
    """Keep animation data separate from canonical decision summaries."""

    def __init__(self, *args):
        super().__init__(*args)
        self.shots = []
        self.frames = []
        self.ends = [0]
        self.samples = 0
        self.record()

    def _fire(self, tower):
        hit = super()._fire(tower)
        if hit:
            self.shots.append([tower["id"], *hit["pos"], hit["hp"] == 0])

    def record(self):
        self.samples += len(self.enemies) + len(self.shots)
        if len(self.frames) >= 30000 or self.samples > 250000:
            raise ValueError("Run exceeds the viewer limit of 30,000 frames or 250,000 units and hits")
        units = [[round(x, 3), round(y, 3), e["hp"], e["lane"]]
                 for e in self.enemies for x, y in [e["pos"]]]
        self.frames.append(dict(tick=self.tick, wave=self.round, lives=self.lives, cash=self.cash,
                                units=units, shots=self.shots))
        self.shots = []

    def step(self, action):
        if len(self.ends) > 256:
            raise ValueError("Viewer supports up to 256 decisions")
        self.apply(action)
        if not self.active:
            self.record()
        while self.active:
            self.advance()
            self.record()
        self.ends.append(len(self.frames) - 1)
        return self.state()


class Viewer:
    def __init__(self, scenarios):
        self.scenarios = scenarios
        self.names = [f'{layout["map"]} · {rules["version"]}' for rules, layout in scenarios]

    def run(self, request):
        """Load, trim or extend a trace. No action can mutate another tab's game."""
        trace = request.get("trace")
        index = request.get("scenario")
        if index is None and trace is not None:
            index = next((i for i, pair in enumerate(self.scenarios)
                          if matches_metadata(Popcount(*pair), trace["meta"])), None)
            if index is None:
                raise ValueError("No matching map and patch. Launch view with the matching layout and rules.")
        if index is None:
            index = 0
        if type(index) is not int or not 0 <= index < len(self.scenarios):
            raise ValueError("Unknown scenario")
        rules, layout = self.scenarios[index]
        env = Recorder(rules, layout)
        if trace is None:
            trace = rollout(env, demo_policy, inspect=explain_demo)
        else:
            if not isinstance(trace["steps"], list) or len(trace["steps"]) > 256:
                raise ValueError("Expected up to 256 steps")
            count = request.get("count", len(trace["steps"]))
            replay_prefix(env, trace, count)
            trace = dict(schema=1, meta=env.meta, initial=trace["initial"], steps=trace["steps"][:count])
            if "action" in request:
                action = request["action"]
                after = summary(env.step(action))
                trace["steps"].append(dict(action=action, after=after, policy=dict(name="Human")))
        return dict(trace=trace, layout=layout, towers=rules["towers"], waves=len(rules["waves"]),
                    frames=env.frames, ends=env.ends, scenarios=self.names, scenario=index)


def make_server(viewer, port=0, initial=None):
    first = viewer.run({} if initial is None else {"trace": initial})

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def send_bytes(self, status, content_type, data):
            self.send_response(status)
            self.send_header("Content-Type", content_type + "; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Content-Security-Policy", "default-src 'self'; style-src 'self' 'unsafe-inline'; "
                             "frame-ancestors 'none'; object-src 'none'; base-uri 'none'")
            self.end_headers()
            self.wfile.write(data)

        def send_json(self, status, body):
            data = json.dumps(body, allow_nan=False, separators=(",", ":")).encode()
            self.send_bytes(status, "application/json", data)

        def allowed(self):
            host = f"127.0.0.1:{self.server.server_port}"
            return self.headers.get("Host") == host and self.headers.get("Origin") in (None, "http://" + host)

        def do_GET(self):
            if not self.allowed():
                return self.send_error(403)
            if self.path == "/api":
                return self.send_json(200, first)
            if self.path not in FILES:
                return self.send_error(404)
            name, mime = FILES[self.path]
            self.send_bytes(200, mime, (ASSETS / name).read_bytes())

        def do_POST(self):
            if not self.allowed() or self.path != "/api" or self.headers.get_content_type() != "application/json":
                return self.send_error(403)
            try:
                size = int(self.headers.get("Content-Length", 0))
                if not 0 < size <= MAX_BYTES:
                    return self.send_json(413, {"error": "Choose a run smaller than 4 MiB."})
                obj = json.loads(self.rfile.read(size))
                if not isinstance(obj, dict):
                    raise ValueError("Expected a JSON object")
                self.send_json(200, viewer.run(obj))
            except (KeyError, TypeError, AttributeError, IndexError, OverflowError, RecursionError):
                self.send_json(400, {"error": "Invalid trace or action."})
            except ValueError as exc:
                self.send_json(400, {"error": str(exc)})

    return ThreadingHTTPServer(("127.0.0.1", port), Handler)


def serve(args, examples):
    base = examples / "rules.json"
    scenarios = [(ruleset(base, patch), read(examples / f"{name}.json"))
                 for name in ("courtyard", "terrace") for patch in (None, examples / "rebalance.json")]
    if args.rules or args.layout or args.patch:
        pair = (ruleset(args.rules or base, args.patch), read(args.layout or examples / "courtyard.json"))
        scenarios = [pair] + [item for item in scenarios if item != pair]
    if not 0 <= args.port <= 65535:
        raise ValueError("Invalid port")
    with make_server(Viewer(scenarios), args.port, read(args.trace) if args.trace else None) as server:
        url = f"http://127.0.0.1:{server.server_port}/"
        print(f"Popcount viewer  {url}   (Ctrl+C to stop)", flush=True)
        if not args.no_open:
            webbrowser.open(url)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
