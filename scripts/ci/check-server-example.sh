#!/usr/bin/env bash
# Runs the server example end to end: real processes, real Postgres on localhost:5432 (user, password and
# database `swarm`), real HTTP to a stand-in for Claude, a kill -9 and a SIGTERM.
set -euo pipefail
cd "$(dirname "$0")/../../Examples/SchoolLetter"
swift build --product server
server=$(swift build --show-bin-path)/server
work=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$work"' EXIT

cat > "$work/claude.py" <<'PY'
import http.server, json, os, sys, time
class Claude(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["content-length"])))
        assert self.headers["anthropic-version"] and self.headers["x-api-key"] == "test" and body["output_config"]["format"]
        with open(sys.argv[2], "a") as log: log.write("request\n")
        time.sleep(2)
        letter = {"dates": [{"title": "Museum", "day": "2027-01-31"}], "summary": "A trip"}
        reply = json.dumps({"id": "msg_1", "type": "message", "role": "assistant", "model": body["model"], "stop_reason": "end_turn",
            "content": [{"type": "text", "text": json.dumps(letter)}], "usage": {"input_tokens": 1, "output_tokens": 1}}).encode()
        try:
            self.send_response(200); self.send_header("content-type", "application/json")
            self.send_header("content-length", str(len(reply))); self.end_headers(); self.wfile.write(reply)
        except BrokenPipeError: pass
    def log_message(self, *_): pass
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Claude).serve_forever()
PY
python3 "$work/claude.py" 8931 "$work/requests" &
export CLAUDE_URL=http://127.0.0.1:8931 ANTHROPIC_API_KEY=test
fail() { echo "✘ $1"; exit 1; }
until (exec 3<>/dev/tcp/127.0.0.1/8931) 2>/dev/null; do sleep 0.2; done

# 1. A process dies in the middle of the model call.
"$server" run school_letter '"Museum on 31 January."' > "$work/first" 2>&1 & first=$!
until [[ -s "$work/requests" ]]; do sleep 0.1; done
kill -9 $first; wait $first 2>/dev/null || true

# 2. Two workers take over once the dead process's lease runs out, and stop at the question.
"$server" work > "$work/one" 2>&1 & one=$!
"$server" work > "$work/two" 2>&1 & two=$!
question=""
for _ in $(seq 60); do
    question=$("$server" questions | python3 -c 'import json,sys; q=json.load(sys.stdin); print(q[0]["id"] if q else "")')
    [[ -n $question ]] && break; sleep 1
done
[[ -n $question ]] || { cat "$work/one"; fail "no worker picked up the run of the dead process"; }
echo "✔ Another process carried on the run of a killed one"

# 3. Yes, and the change is made.
"$server" answer "$question" yes > "$work/answer" || { cat "$work/answer"; fail "the answer was not accepted"; }
grep -q '"status" : "done"' "$work/answer" || { cat "$work/answer"; fail "the run did not finish"; }
echo "✔ The run finished after the answer"

# 4. SIGTERM ends both workers, cleanly and quickly.
kill -TERM $one $two
for worker in $one $two; do wait $worker || { cat "$work/one" "$work/two"; fail "a worker did not stop cleanly"; }; done
echo "✔ Both workers stopped cleanly on SIGTERM"
