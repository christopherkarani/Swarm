"""See check-bot.sh. Use: check-bot.py [--whatsapp] <bot> [people] [seed]"""
import collections, hashlib, hmac, http.server, json, os, random, signal, socket, subprocess, sys, threading, time, urllib.request

whatsapp = "--whatsapp" in sys.argv
if whatsapp: sys.argv.remove("--whatsapp")

bot, people, seed = sys.argv[1], int((sys.argv[2:3] or ["20"])[0]), int((sys.argv[3:4] or [str(time.time_ns())])[0])
random.seed(seed)
print(f"{people} people, seed {seed}")
# New people each time, also with the same seed.
lock, first = threading.RLock(), time.time_ns() // 10**6 * 1000
owner = first + 999
updates, sent, rounds = [], collections.defaultdict(list), 5
calm = False
counts = collections.Counter()


class Server(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *_): pass
    def send(self, status, body):
        data = json.dumps(body).encode()
        try:
            self.send_response(status)
            self.send_header("content-type", "application/json")
            self.send_header("content-length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError): pass


class Claude(Server):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["content-length"])))
        time.sleep(random.random() * 0.5)
        if not calm and random.random() < 0.05: return self.send(529, {"error": {"message": "Overloaded"}})
        last = body["messages"][-1]["content"]
        if isinstance(last, str): last = [{"type": "text", "text": last}]
        if last[0]["type"] == "tool_result": content, stop = {"type": "text", "text": "Done"}, "end_turn"
        elif "refund" in last[0]["text"]: content, stop = {"type": "tool_use", "id": "t1", "name": "refund", "input": {"order": last[0]["text"].split()[1], "amount": "0.05 EUR"}}, "tool_use"
        else: content, stop = {"type": "text", "text": "You said: " + last[0]["text"]}, "end_turn"
        if not body.get("stream"):
            return self.send(200, {"model": body["model"], "stop_reason": stop, "content": [content], "usage": {"input_tokens": 1, "output_tokens": 1}})
        self.close_connection = True
        try:
            self.send_response(200)
            self.send_header("content-type", "text/event-stream")
            self.end_headers()
            def event(**data): self.wfile.write(f"event: {data['type']}\ndata: {json.dumps(data)}\n\n".encode()); self.wfile.flush()
            event(type="message_start", message={"model": body["model"], "content": [], "usage": {"input_tokens": 1}})
            if content["type"] == "text":
                event(type="content_block_start", index=0, content_block={"type": "text", "text": ""})
                event(type="content_block_delta", index=0, delta={"type": "text_delta", "text": content["text"]})
            else:
                event(type="content_block_start", index=0, content_block={**content, "input": {}})
                event(type="content_block_delta", index=0, delta={"type": "input_json_delta", "partial_json": json.dumps(content["input"])})
            event(type="content_block_stop", index=0)
            event(type="message_delta", delta={"stop_reason": stop}, usage={"output_tokens": 1})
            event(type="message_stop")
        except (BrokenPipeError, ConnectionResetError): pass


def update(body):
    with lock: updates.append({"update_id": len(updates) + 1, **body})


def says(person, text):
    if not whatsapp:
        return update({"message": {"message_id": len(updates) + 1, "chat": {"id": person, "type": "private"}, "from": {"id": person, "first_name": "Ada"}, "text": text}})
    webhook(person, {"type": "text", "text": {"body": text}})


def presses(data, number, text):
    """The owner presses the first button."""
    if not whatsapp:
        return update({"callback_query": {"id": f"p{number}", "from": {"id": owner}, "data": data,
            "message": {"message_id": number, "chat": {"id": owner, "type": "private"}, "text": text}}})
    webhook(owner, {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": data, "title": "Yes"}}})


def paid(text): return any(line.startswith("Refund") and line.split()[1][:-1] in text for line in open("bot.log", errors="replace"))


def webhook(person, message):
    """Meta sends again until something answers 200, through a load balancer that knows nothing of the two processes."""
    with lock: counts["webhooks"] += 1; id = f"wamid.{first}.{counts['webhooks']}"
    body = json.dumps({"object": "whatsapp_business_account", "entry": [{"changes": [{"field": "messages", "value": {
        "metadata": {"phone_number_id": "1"}, "contacts": [{"wa_id": str(person), "profile": {"name": "Ada"}}],
        "messages": [{"from": str(person), "id": id, **message}]}}]}]}).encode()
    def post():
        times = 2 if not calm and random.random() < 0.1 else 1
        if times == 2: counts["repeats"] += 1
        while times:
            try:
                urllib.request.urlopen(urllib.request.Request(f"http://127.0.0.1:{random.choice(ports)}/whatsapp", body,
                    {"X-Hub-Signature-256": "sha256=" + hmac.new(b"secret", body, hashlib.sha256).hexdigest()}), timeout=25).read()
                times -= 1
            except OSError: time.sleep(0.2)
    threading.Thread(target=post, daemon=True).start()


class WhatsApp(Server):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["content-length"])))
        if "status" in body: return self.send(200, {"success": True})
        if not calm and random.random() < 0.03:
            counts["outages"] += 1
            if random.random() < 0.5: return self.send(400, {"error": {"code": 130429, "message": "Rate limit hit"}})
            return self.send(502, {"error": {"code": 2, "message": "Service temporarily unavailable"}})
        text = body["text"]["body"] if body["type"] == "text" else body["interactive"]["body"]["text"]
        with lock:
            sent[int(body["to"])].append(text)
            number = sum(map(len, sent.values()))
        if int(body["to"]) == owner and body["type"] == "interactive":
            yes = [one["reply"]["id"] for one in body["interactive"]["action"].get("buttons", []) if one["reply"]["title"] in ("Yes", "It did" if paid(text) else "It didn't")]
            if yes: presses(yes[0], number, text)
        self.send(200, {"messages": [{"id": f"out{number}"}]})


class Telegram(Server):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("content-length") or 0)) or b"{}")
        method = self.path.rsplit("/", 1)[-1]
        if not calm and random.random() < 0.03:
            counts["outages"] += 1
            if random.random() < 0.5: return self.send(429, {"ok": False, "description": "Too Many Requests", "parameters": {"retry_after": 1}})
            return self.send(502, {"ok": False, "description": "Bad Gateway"})
        if method == "getUpdates":
            offset = body.get("offset", 0)
            if not calm and random.random() < 0.1: offset, _ = max(offset - 5, 0), counts.update(["repeats"])
            end = time.time() + 1
            while time.time() < end:
                with lock: found = [one for one in updates if one["update_id"] >= offset][:100]
                if found: break
                time.sleep(0.05)
            return self.send(200, {"ok": True, "result": found})
        if method == "sendMessage":
            with lock:
                sent[body["chat_id"]].append(body["text"])
                number = sum(map(len, sent.values()))
            buttons = [button for row in (body.get("reply_markup") or {}).get("inline_keyboard", []) for button in row]
            # After a kill in the middle of a refund the owner is asked if it happened, and looks it up.
            yes = [button for button in buttons if button["text"] in ("Yes", "It did" if paid(body["text"]) else "It didn't")]
            if body["chat_id"] == owner and yes: presses(yes[0]["callback_data"], number, body["text"])
            return self.send(200, {"ok": True, "result": {"message_id": number}})
        self.send(200, {"ok": True, "result": True})


def serve(handler):
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return f"http://127.0.0.1:{server.server_port}"


# The first part of the token names the bot, and each trial has its own.
os.environ.update(CLAUDE_URL=serve(Claude), TELEGRAM_URL=serve(Telegram), ANTHROPIC_API_KEY="test", TELEGRAM_TOKEN=f"{first}:test",
    OWNER=f"{'whatsapp' if whatsapp else 'telegram'}:{owner}", POSTGRES_HOST=os.environ.get("POSTGRES_HOST", "localhost"), POSTGRES_PASSWORD="swarm",
    WHATSAPP_URL=serve(WhatsApp), WHATSAPP_TOKEN="test", WHATSAPP_NUMBER_ID="1", WHATSAPP_APP_SECRET="secret", WHATSAPP_VERIFY_TOKEN="test")
def free():
    with socket.socket() as one: one.bind(("127.0.0.1", 0)); return one.getsockname()[1]
ports = [free(), free()]
log = open("bot.log", "w")
def start(index): return subprocess.Popen([bot], stdout=log, stderr=log, env={**os.environ, "PORT": str(ports[index])})


def text(person, number): return f"{'refund' if number == 2 else 'text'} {person}-{number}"
def answer(person, number): return "Done" if number == 2 else "You said: " + text(person, number)
def has(person, number): return answer(person, number) in sent[person]


# Two processes: one is connected, and the other waits to take over.
bots, kills, asked = [start(0), start(1)], 0, {person: 0 for person in range(first, first + people)}
if whatsapp: says(owner, "hello")
kill, end, heard = time.time() + 4, time.time() + 60, 0
while time.time() < end:
    # Ends when nothing has come for a minute.
    if (now := sum(map(len, sent.values()))) > heard: heard, end = now, time.time() + 60
    for person, number in asked.items():
        if number and not has(person, number - 1) or number == rounds: continue
        says(person, text(person, number))
        asked[person] += 1
    if all(number == rounds and has(person, rounds - 1) for person, number in asked.items()): break
    if time.time() > kill and kills < 12:
        index = random.randrange(2)
        bots[index].kill()
        bots[index].wait()
        bots[index], kills, kill = start(index), kills + 1, time.time() + 1 + random.random() * 4
    time.sleep(0.05)
calm = True
time.sleep(3)
for one in bots: one.send_signal(signal.SIGTERM)
codes = [one.wait(timeout=40) for one in bots]

problems, twice = [], 0
for person in asked:
    got = collections.Counter(sent[person])
    for number in range(rounds):
        count = got.pop(answer(person, number), 0)
        if count == 0: problems.append(f"{person} got no answer to {text(person, number)}")
        twice += max(count - 1, 0)
    twice += max(got.pop("I've asked about that. I'll write as soon as there's an answer.", 0) - 1, 0)
    if got: problems.append(f"{person} also got {dict(got)}")
refunds = collections.Counter(line.split()[1][:-1] for line in open("bot.log", errors="replace") if line.startswith("Refund"))
if refunds != collections.Counter(f"{person}-2" for person in asked): problems.append(f"Refunds were paid for {dict(refunds)}")
if any(codes): problems.append(f"The bots ended with {codes}")
# Neither service can be told to ignore a repeated message, so a process killed between sending and saving sends one again.
if twice > kills: problems.append(f"{twice} messages were sent twice, with {kills} kills")
print(f"{people * rounds} messages, {kills} kills, {counts['outages']} failed calls, {counts['repeats']} repeated deliveries, {twice} sent twice")
for problem in problems[:20]: print("✘", problem)
if problems: sys.exit(1)
print("✔ Every message got its answer, and every refund was paid once after the owner's yes")
