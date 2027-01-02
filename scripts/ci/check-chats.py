"""See check-chats.sh. Use: check-chats.py <server> [chats] [seed]"""
import http.server, json, os, random, subprocess, sys, threading, time, uuid

server, chats, seed = sys.argv[1], int((sys.argv[2:3] or ["100"])[0]), int((sys.argv[3:4] or [str(time.time_ns())])[0])
random.seed(seed)
print(f"{chats} chats, seed {seed}")
trial = "trial-" + uuid.uuid4().hex[:8]


class Claude(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["content-length"])))
        time.sleep(random.random() * 0.3)
        text = json.dumps(body["messages"][-1]["content"])
        if random.random() < 0.05: return self.send(529, {"error": {"message": "Overloaded"}})
        last = body["messages"][-1]["content"]
        if isinstance(last, list) and last[0]["type"] == "text" and "refund" in text:
            content, stop = [{"type": "tool_use", "id": "t1", "name": "refund", "input": {"order": "7", "cents": 5, "reason": "late"}}], "tool_use"
        elif isinstance(last, list) and last[0]["type"] == "tool_result":
            content, stop = [{"type": "text", "text": "Done"}], "end_turn"
        else:
            content, stop = [{"type": "text", "text": "You said: " + last[0]["text"]}], "end_turn"
        if body.get("stream"): return self.stream(body["model"], content[0], stop)
        self.send(200, {"model": body["model"], "stop_reason": stop, "content": content, "usage": {"input_tokens": 10, "output_tokens": 10}})

    def send(self, status, body):
        data = json.dumps(body).encode()
        try:
            self.send_response(status)
            self.send_header("content-type", "application/json")
            self.send_header("content-length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError): pass

    def stream(self, model, block, stop):
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.end_headers()
        def event(**data): self.wfile.write(f"event: {data['type']}\ndata: {json.dumps(data)}\n\n".encode()); self.wfile.flush(); time.sleep(0.01)
        event(type="message_start", message={"model": model, "content": [], "usage": {"input_tokens": 10}})
        if block["type"] == "text":
            event(type="content_block_start", index=0, content_block={"type": "text", "text": ""})
            for word in block["text"].split(" "): event(type="content_block_delta", index=0, delta={"type": "text_delta", "text": word + " "})
        else:
            event(type="content_block_start", index=0, content_block={**block, "input": {}})
            event(type="content_block_delta", index=0, delta={"type": "input_json_delta", "partial_json": json.dumps(block["input"])})
        event(type="content_block_stop", index=0)
        event(type="message_delta", delta={"stop_reason": stop}, usage={"output_tokens": 10})
        event(type="message_stop")

    def log_message(self, *_): pass


web = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Claude)
threading.Thread(target=web.serve_forever, daemon=True).start()
os.environ.update(CLAUDE_URL=f"http://127.0.0.1:{web.server_port}", ANTHROPIC_API_KEY="test")


def ask(*words): return json.loads(subprocess.run([server, *words], stdout=subprocess.PIPE).stdout or "null")


# One message whose answer arrives word by word.
first = ask("chat", "shop_helper", "hello there", "--chat", trial)
if first.get("reply") != "You said: hello there ": sys.exit(f"✘ The streamed answer was {first}")
print("✔ An answer arrived word by word")

messages = [(f"{trial}-{chat}", f"m{number}", f"refund {chat}-{number}" if number == 3 else f"text {chat}-{number}") for number in range(6) for chat in range(chats)]
workers = [subprocess.Popen([server, "work"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) for _ in range(3)]
kills = 0
stop = threading.Event()


def kill():
    global kills
    while not stop.is_set():
        time.sleep(0.3 + random.random() * 2)
        index = random.randrange(len(workers))
        workers[index].kill()
        workers[index].wait()
        kills += 1
        workers[index] = subprocess.Popen([server, "work"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


killer = threading.Thread(target=kill)
killer.start()

# The receiver is killed too. Like a messaging service, this sends again whatever wasn't confirmed.
waiting = list(messages)
while waiting:
    receiver = subprocess.Popen([server, "receive"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    count = random.randrange(20, 120)
    batch = waiting[:count]
    for message in batch: receiver.stdin.write("\t".join(message) + "\n")
    receiver.stdin.flush()
    confirmed = 0
    while confirmed < len(batch) and receiver.stdout.readline():
        confirmed += 1
        if random.random() < 0.02: break
    receiver.kill()
    receiver.wait()
    kills += 1
    waiting = waiting[confirmed:]
print(f"All {len(messages)} messages were received")

mine, answered, begun = set(), set(), time.time()
while len(answered) < chats and time.time() - begun < 240:
    for question in ask("questions", "--person", "owner"):
        if question["id"].startswith(f"chat_{trial}"):
            mine.add(question["id"].split(".")[0].rsplit("_", 1)[0])
            if ask("answer", question["id"], "yes", "--person", "owner") is not None: answered.add(question["id"])
    time.sleep(0.5)
stop.set()
killer.join()
print(f"{kills} processes were killed")

problems = []
end = time.time() + 240
for chat in range(chats):
    name = f"{trial}-{chat}"
    while True:
        lines = ask("chats", name)
        began = {line["run"] for line in lines if "Turn" in line.get("note", "")}
        ended = [line["run"] for line in lines if "agent" in line or "problem" in line]
        covered = max([int(line["note"].split()[-1]) for line in lines if "Turn" in line.get("note", "")], default=0)
        newest = max([line["line"] for line in lines if "person" in line], default=0)
        if covered >= newest and began <= set(ended) or time.time() > end: break
        time.sleep(0.5)
    said = [line["person"] for line in lines if "person" in line]
    want = [text for one, _, text in messages if one == name]
    if sorted(said) != sorted(want): problems.append(f"{name}: {len(said)} messages saved, and {len(want)} were sent")
    if covered < newest or not began <= set(ended): problems.append(f"{name}: a message has no answer")
    if len(ended) != len(set(ended)): problems.append(f"{name}: a turn was answered twice")
    if any("problem" in line for line in lines): problems.append(f"{name}: {[line['problem'] for line in lines if 'problem' in line]}")
    if not any("asked owner" in line for line in lines): problems.append(f"{name}: the owner was never asked")
for worker in workers: worker.terminate()
codes = [worker.wait() for worker in workers]
if any(codes): problems.append(f"workers ended with {codes}")
for problem in problems[:20]: print("✘", problem)
if problems: sys.exit(1)
print(f"✔ Every message was answered once, and the owner was asked about all {len(mine)} refunds")
