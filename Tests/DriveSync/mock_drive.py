#!/usr/bin/env python3
"""A small stand-in for the Google Drive API and the Claude Messages API, enough for the app's code.

Drive: the calls DriveClient makes for the screenshot and configuration files (list with a query, metadata,
content, create folder, multipart create, media update, trash). Claude: POST /v1/messages as the documentation
describes it in November 2026 (platform.claude.com), streamed as server-sent events when `stream` is true.

Every path may start with /ns/<name>: each name is a Drive and a Claude log of its own, so that a test phase
works in its own state, alone or after the others. `/_dump` shows the files, `/_put` plants or changes one,
`/_fail` makes the next uploads of a file name fail, `/_claude` lists what the Claude stand-in was sent,
`/_drive` names a shared drive, `/_log` lists the requests.

For the folders of the library: "root" is the top of My Drive (files.get answers for it), a file may carry
driveId and ownedByMe, a "hidden" one answers 404 as Drive does for what the user may not see, a "forbidden" one
403; drives/<id> answers with the name of a shared drive.

For the library's folders in the app's folder: every file created through the API is the app's (isAppAuthorized);
one planted with "foreign": true is the user's, and Drive refuses the app every change to it (403). Trash reaches
what lies in a trashed folder (trashed, not explicitlyTrashed). files.update takes addParents/removeParents, a name
and trashed; appProperties are kept and can be asked for ("appProperties has { key=… and value=… }"); uploads may
be resumable. `/_writes` lists every change asked for (which file, and whether it was the user's), `/_failcall`
makes the next requests matching a method and path fail, `/_offline` drops every request after so many more.
`/_sorting` queues answers of the stand-in Claude to a sorting request (else it files by the first word of a name).

Errors as Drive gives them (developers.google.com/workspace/drive/api/guides/handle-errors): a refusal carries its
reason (appNotAuthorizedToFile for a change to the user's file, insufficientFilePermissions for a file the user may
not read, storageQuotaExceeded for a full storage); a file made in or moved into a folder that is not there (deleted,
"hidden") is a 404 "File not found: <id>." about that folder; made in a trashed folder it lies in the trash with it.
`about` tells the storage quota (`/_quota` sets the limit and what else is used; no limit: unlimited) and an upload
that would go beyond the limit is refused. What the app makes is the user's own (ownedByMe). Every file tells its
md5Checksum; modifiedTime is one fixed time unless planted ("modifiedTime") or its content was replaced through the API.
"""
import base64, hashlib, json, re, socket, sys, itertools, time
from collections import defaultdict
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

FILES = defaultdict(dict)          # namespace -> id -> file
COUNTER = itertools.count(1)
LOG = defaultdict(list)
CLAUDE = defaultdict(list)         # namespace -> what the Claude stand-in was sent
SEEN = defaultdict(int)            # (namespace, key) -> requests so far
FAIL = defaultdict(dict)           # namespace -> file name -> uploads still to fail
DRIVES = defaultdict(dict)         # namespace -> shared drive ID -> name
WRITES = defaultdict(list)         # namespace -> changes asked for: method, file ID, what, the user's file or not
FAILCALLS = defaultdict(list)      # namespace -> [method, path regex, times left, status]
OFFLINE = defaultdict(lambda: -1)  # namespace -> requests still answered (-1: always)
SESSIONS = {}                      # resumable upload ID -> what it uploads
SORTING = defaultdict(list)        # namespace -> answers queued for sorting requests
QUOTA = defaultdict(lambda: {"limit": None, "other": 0})  # namespace -> storage limit (None: unlimited), bytes used elsewhere
CUT = defaultdict(dict)            # namespace -> file name -> bytes of the next upload taken before the connection breaks
UPLOADS = defaultdict(list)        # namespace -> every PUT of bytes to an upload session: name, Content-Range, bytes
BASE_TIME = 1795000000

TRANSCRIPT = "## 3.1 Nahtstelle mit e^x\nGrenzwert für h → 0:\n$\\frac{0}{-h}=1$\n$a_[?n] = 2$\n[unlesbar]\n\nUnsichere Stellen: 2"
# The correction mode's answer (no answer format): prose, then the ```penpdf-korrektur block.
KORREKTUR = {"examples": [
    {"id": "b1", "title": "Beispiel 1", "image": 0, "box": [50, 50, 900, 300], "correct": True, "summary": "Stimmt.",
     "findings": [], "ok": [[100, 100, 500, 40], [100, 200, 500, 40]]},
    {"id": "b2", "title": "Beispiel 2", "image": 0, "box": [50, 400, 900, 500], "correct": False, "summary": "Bis Zeile 3 richtig.",
     "findings": [{"box": [120, 540, 400, 60], "kind": "error", "headline": "Vorzeichen", "text": "-3 statt 3.",
                   "steps": ["ΣF = 0", "F₁ − 3 = 0"]}],
     "sections": [{"title": "a)", "box": [50, 600, 900, 200],
                   "findings": [{"box": [100, 700, 300, 40], "kind": "hint", "headline": "Einheit", "text": "N fehlt."}]}]}]}
KORREKTUR_TEXT = "Aufgabe 2: Vorzeichenfehler in Zeile 3.\n\n```penpdf-korrektur\n" + json.dumps(KORREKTUR, ensure_ascii=False) + "\n```"
# A re-check: the error of b2 is fixed, a new one appeared.
RECHECK = {"examples": [{"id": "b2", "correct": False, "fixed": ["b2.1"], "box": [0, 0, 1000, 1000],
                         "findings": [{"box": [100, 500, 300, 50], "kind": "error", "headline": "Neu", "text": "Einheit kN."}]}]}
RECHECK_TEXT = "Der Vorzeichenfehler ist behoben, aber neu: kN.\n```penpdf-korrektur\n" + json.dumps(RECHECK, ensure_ascii=False) + "\n```"

REVIEW = {"feedback": "Aufgabe 2: Vorzeichenfehler in Zeile 3.",
          "marks": [{"image": 0, "x": 120, "y": 340, "width": 400, "height": 60, "kind": "error", "text": "-3 statt 3"}]}

# A page template as Claude would answer "Cornell-Notizen mit 5-mm-Karo rechts, Titelzeile oben" (TemplateAI.swift), and
# one with values far out of range. Keys for templates: notemplate (JSON, but no template), nojson (prose only).
TEMPLATE = {"penpdf_template": 1, "name": "Cornell mit Karo", "format": "A4", "orientation": "portrait", "paper": "#FFFFFF",
            "layers": [{"type": "rect", "x": 0, "y": 0, "w": 210, "h": 25, "unit": "mm", "stroke": None, "fill": "#F1F4F8", "width": 0.3},
                       {"type": "grid", "spacing": 5, "width": 0.2, "color": "#B9C7D8", "major_every": 0, "major_width": 0.4,
                        "major_color": "#B9C7D8", "area": {"x": 60, "y": 25, "w": 150, "h": 215, "unit": "mm"}},
                       {"type": "line", "x1": 60, "y1": 25, "x2": 60, "y2": 240, "unit": "mm", "width": 0.4, "color": "#E07A7A"}]}
TEMPLATE_HOSTILE = {"penpdf_template": 1, "name": "x" * 500, "format": {"width": 1e9, "height": 0}, "orientation": "portrait",
                    "paper": "rot", "layers": [{"type": "dots", "spacing": 0.0001, "radius": 50, "color": "#000000",
                                                "area": {"x": -5, "y": -5, "w": 1e12, "h": 1e12, "unit": "mm"}}] * 40}

# The current models as the documentation lists them; claude-opus-4-8 only answers after a fallback here.
MODELS = {"claude-fable-5-2": "high", "claude-opus-5-5": "medium", "claude-sonnet-5-5": "high", "claude-haiku-5-5": "medium",
          "claude-opus-4-8": "high"}
EFFORTS = ["low", "medium", "high", "xhigh", "max"]
MAX_OUTPUT = 128000
# Tokens the stand-in thinks at each strength before it writes (all four models think by default).
THINKING = {"low": 60, "medium": 400, "high": 1500, "xhigh": 6000, "max": 12000}
VERSIONS = {"2023-06-01", "2026-10-21"}
FALLBACK_BETA = "server-side-fallback-2026-07-01"

# Keys that make the stand-in misbehave. Made up for the tests: no real model does this on its own.
#   bad: 401 · broke: 400 credit balance · spendcap: 429 spend limit, no retry-after · down: 529 every time
#   flaky: 529 twice, then fine · busy: 429 with retry-after: 1 once, then fine · echo…: 400 that repeats the key
#   noeffort / nofallback / nothinking: 400 when the request carries an effort / the fallback option / thinking off
#   fellback: a server-side fallback in the middle of the answer · refuse: a refusal after some text
#   verbose: an answer longer than any max_tokens · overload: an error event in the middle of the answer
#   drop: the connection breaks off in the middle · silent: 3 s of silence after the start · hang: no answer for 3 s
#   pings: 2 s of pings before the answer (each gap shorter than a second)


def tokens(text):
    return len(text) // 4 + 1


class Reply(Exception):
    def __init__(self, status, kind, message, headers=None, details=None):
        self.status, self.kind, self.message, self.headers, self.details = status, kind, message, headers or {}, details


def validate(body, version, beta, key):
    """The documented 400s and 404s, before anything is generated."""
    if version not in VERSIONS:
        raise Reply(400, "invalid_request_error", "anthropic-version: unknown version " + str(version))
    model = body.get("model")
    if model not in MODELS:
        raise Reply(404, "not_found_error", "model: " + str(model))
    sampling = [name for name in ("temperature", "top_p", "top_k") if name in body]
    if sampling and version == "2026-10-21":
        raise Reply(400, "invalid_request_error", sampling[0] + ": Extra inputs are not permitted")
    if sampling and (body.get("temperature", 1) != 1 or "top_k" in body or body.get("top_p", 0.99) != 0.99
                     or ("temperature" in body and "top_p" in body)):
        # 2023-06-01: the current models take only the defaults.
        raise Reply(400, "invalid_request_error", sampling[0] + ": only the default value is supported on this model")
    max_tokens = body.get("max_tokens")
    if not isinstance(max_tokens, int) or max_tokens < 1 or max_tokens > MAX_OUTPUT:
        raise Reply(400, "invalid_request_error", "max_tokens: must be between 1 and %d" % MAX_OUTPUT)
    output = body.get("output_config") or {}
    effort = output.get("effort", MODELS[model])
    if effort not in EFFORTS:
        raise Reply(400, "invalid_request_error", "output_config.effort: unknown value " + str(effort))
    thinking = body.get("thinking")
    if thinking is not None:
        kind = thinking.get("type")
        if kind == "enabled":
            raise Reply(400, "invalid_request_error", "thinking.type.enabled: use adaptive thinking on this model")
        if kind == "disabled" and (model != "claude-haiku-5-5" or effort in ("xhigh", "max")):
            raise Reply(400, "invalid_request_error", "thinking: thinking cannot be disabled on this model")
        if kind not in ("adaptive", "disabled") or thinking.get("display", "omitted") not in ("summarized", "omitted"):
            raise Reply(400, "invalid_request_error", "thinking: invalid configuration")
    if "fallbacks" in body:
        if beta != FALLBACK_BETA:
            raise Reply(400, "invalid_request_error", "fallbacks: Extra inputs are not permitted")
        if model == "claude-haiku-5-5" and body["fallbacks"] != "default":
            raise Reply(400, "invalid_request_error", "fallbacks: not supported for this model")
    if "nofallback" in key and "fallbacks" in body:
        raise Reply(400, "invalid_request_error", "fallbacks: Extra inputs are not permitted")
    if "noeffort" in key and "effort" in output:
        raise Reply(400, "invalid_request_error", "output_config.effort: Extra inputs are not permitted")
    if "nothinking" in key and (thinking or {}).get("type") == "disabled":
        raise Reply(400, "invalid_request_error", "thinking: thinking cannot be disabled on this model")
    return model, effort, thinking or {}


def claude(handler, ns):
    """The Messages API, as far as the app uses it. The key decides what goes wrong."""
    raw = handler.body()
    body = json.loads(raw)
    key = handler.headers.get("x-api-key", "")
    version = handler.headers.get("anthropic-version")
    beta = handler.headers.get("anthropic-beta")
    content = body["messages"][0]["content"]
    images = [c for c in content if c["type"] == "image"]
    output = body.get("output_config") or {}
    CLAUDE[ns].append({"key": key, "version": version, "model": body.get("model"), "max_tokens": body.get("max_tokens"),
                       "temperature": body.get("temperature"), "sampling": [n for n in ("temperature", "top_p", "top_k") if n in body],
                       "effort": output.get("effort"), "system": body.get("system"), "images": len(images),
                       "sizes": [len(base64.b64decode(i["source"]["data"])) for i in images],
                       "media": [i["source"]["media_type"] for i in images],
                       "text": [c["text"] for c in content if c["type"] == "text"],
                       "format": (output.get("format") or {}).get("type"), "fallbacks": body.get("fallbacks"), "beta": beta,
                       "stream": body.get("stream", False), "thinking": body.get("thinking"), "at": time.time(),
                       "body_keys": sorted(body.keys()), "content_types": [c["type"] for c in content],
                       "schema": (output.get("format") or {}).get("schema"), "raw": raw.decode("utf-8")})
    SEEN[(ns, key)] += 1
    seen = SEEN[(ns, key)]
    try:
        if key == "hang":
            time.sleep(3)
            handler.close_connection = True
            return
        if key == "bad":
            raise Reply(401, "authentication_error", "invalid x-api-key")
        if key == "broke":
            raise Reply(400, "invalid_request_error", "Your credit balance is too low to access the Anthropic API.")
        if key == "spendcap":
            raise Reply(429, "rate_limit_error", "You have reached your API usage limits.",
                        details={"error_code": "enforced_spend_limit_reached"})
        if key == "down" or (key == "flaky" and seen <= 2):
            raise Reply(529, "overloaded_error", "Overloaded")
        if key == "busy" and seen == 1:
            raise Reply(429, "rate_limit_error", "Number of request tokens has exceeded your per-minute rate limit",
                        headers={"retry-after": "1"})
        if key.startswith("echo"):
            raise Reply(400, "invalid_request_error", "the key " + key + " is not allowed here")
        model, effort, thinking = validate(body, version, beta, key)
    except Reply as reply:
        error = {"type": reply.kind, "message": reply.message}
        if reply.details:
            error["details"] = reply.details
        return handler.send(reply.status, {"type": "error", "error": error, "request_id": "req_test"}, headers=reply.headers)

    schema = (output.get("format") or {}).get("schema") or {}
    properties = schema.get("properties") or {}
    if "layers" in properties or "penpdf_template" in str(body.get("system") or ""):
        text = {"notemplate": json.dumps({"feedback": "Keine Vorlage", "marks": []}),
                "nojson": "Leider kann ich dir dabei nicht helfen."}.get(key, json.dumps(TEMPLATE_HOSTILE if key == "hostile" else TEMPLATE))
    elif "folders" in properties or "path" in properties:
        text = sorting_answer(ns, properties, content)
    elif "texts" in properties:
        text = translation(key, seen, content)
    else:
        text = (json.dumps(REVIEW) if output.get("format") else TRANSCRIPT) if images or output.get("format") else "ok"
        if "penpdf-korrektur" in str(body.get("system") or "") and not output.get("format"):
            text = RECHECK_TEXT if any("Nachkontrolle" in c.get("text", "") for c in content if c["type"] == "text") else KORREKTUR_TEXT
    if key == "verbose":
        text = TRANSCRIPT * (body["max_tokens"] * 4 // len(TRANSCRIPT) + 2)
    thought = THINKING[effort]
    room = body["max_tokens"]
    stop = "end_turn"
    if room <= thought:
        # All of max_tokens went into thinking: no text at all.
        thought, text, stop = room, "", "max_tokens"
    elif tokens(text) > room - thought:
        text, stop = text[:(room - thought) * 4], "max_tokens"
    if key == "refuse":
        text, stop = text[:len(text) // 2], "refusal"
    usage = {"input_tokens": 1200 * len(images) + 300, "output_tokens": thought + tokens(text)}

    if not body.get("stream"):
        blocks = [{"type": "thinking", "thinking": "", "signature": "sig"}] + ([{"type": "text", "text": text}] if text else [])
        return handler.send(200, {"id": "msg_test", "type": "message", "role": "assistant", "model": model,
                                  "content": blocks, "stop_reason": stop, "stop_details": None, "usage": usage})
    stream(handler, key, model, text, stop, usage, thinking.get("display") == "summarized")


def translation(key, seen, content):
    """A language for the app: the English in guillemets. "gaps" leaves every fifth text out the first three times,
    "slots" breaks the placeholders of every text that has some."""
    asked = content[0]["text"]
    rows = json.loads(asked[asked.index("["):])
    texts = [{"n": r["n"], "t": "«" + r["en"].strip() + "»"} for r in rows if not (key == "gaps" and seen <= 3 and r["n"] % 5 == 0)]
    if key == "slots":
        texts = [{"n": t["n"], "t": t["t"].replace("{1}", "eins")} for t in texts]
    return json.dumps({"texts": texts}, ensure_ascii=False)


def stream(handler, key, model, text, stop, usage, summarized):
    """The answer as server-sent events, in the order the documentation shows."""
    handler.send_response(200)
    handler.send_header("Content-Type", "text/event-stream")
    handler.send_header("Cache-Control", "no-cache")
    handler.send_header("Transfer-Encoding", "chunked")
    handler.send_header("request-id", "req_test")
    handler.end_headers()

    def event(name, data):
        # Raw UTF-8, as the API sends it.
        chunk = ("event: %s\ndata: %s\n\n" % (name, json.dumps(data, ensure_ascii=False))).encode()
        handler.wfile.write(b"%x\r\n" % len(chunk) + chunk + b"\r\n")
        handler.wfile.flush()

    def end():
        handler.wfile.write(b"0\r\n\r\n")
        handler.wfile.flush()

    try:
        event("message_start", {"type": "message_start", "message": {
            "id": "msg_test", "type": "message", "role": "assistant", "content": [], "model": model, "stop_reason": None,
            "stop_sequence": None, "usage": {"input_tokens": usage["input_tokens"], "output_tokens": 1}}})
        if key == "silent":
            time.sleep(3)
        if key == "pings":
            for _ in range(7):
                time.sleep(0.3)
                event("ping", {"type": "ping"})
        # Thinking first: with "summarized" its summary streams, with "omitted" one empty delta.
        event("content_block_start", {"type": "content_block_start", "index": 0,
                                      "content_block": {"type": "thinking", "thinking": "", "signature": ""}})
        event("ping", {"type": "ping"})
        for part in (["Ich lese die Seite Zeile für Zeile.", "\nDie Zeichen in der zweiten Zeile sind unsicher."] if summarized else [""]):
            event("content_block_delta", {"type": "content_block_delta", "index": 0, "delta": {"type": "thinking_delta", "thinking": part}})
        event("content_block_delta", {"type": "content_block_delta", "index": 0, "delta": {"type": "signature_delta", "signature": "EqQBCgIYAhIM"}})
        event("content_block_stop", {"type": "content_block_stop", "index": 0})
        if key == "overload":
            event("error", {"type": "error", "error": {"type": "overloaded_error", "message": "Overloaded"}})
            return end()
        index = 1
        iterations = None
        if text:
            if key == "fellback":
                # Declined in the middle of the answer: the open block closes, a fallback block marks the boundary,
                # the fallback model continues from the partial text.
                half = len(text) // 2
                text_block(event, index, text[:half])
                event("content_block_start", {"type": "content_block_start", "index": index + 1, "content_block": {
                    "type": "fallback", "from": {"model": model}, "to": {"model": "claude-opus-4-8"},
                    "trigger": {"type": "refusal", "category": "cyber"}}})
                event("content_block_stop", {"type": "content_block_stop", "index": index + 1})
                text_block(event, index + 2, text[half:])
                iterations = [{"type": "message", "model": model, "input_tokens": usage["input_tokens"], "output_tokens": 40},
                              {"type": "fallback_message", "model": "claude-opus-4-8", "input_tokens": usage["input_tokens"],
                               "output_tokens": usage["output_tokens"]}]
            elif key == "drop":
                event("content_block_start", {"type": "content_block_start", "index": index, "content_block": {"type": "text", "text": ""}})
                event("content_block_delta", {"type": "content_block_delta", "index": index,
                                              "delta": {"type": "text_delta", "text": text[:len(text) // 2]}})
                handler.close_connection = True
                handler.connection.shutdown(2)
                return
            else:
                text_block(event, index, text)
        delta = {"type": "message_delta", "delta": {"stop_reason": stop, "stop_sequence": None,
                                                    "stop_details": {"type": "refusal", "category": "cyber", "explanation": "declined"}
                                                    if stop == "refusal" else None},
                 "usage": {"output_tokens": usage["output_tokens"]}}
        if iterations:
            delta["usage"]["iterations"] = iterations
        event("message_delta", delta)
        event("message_stop", {"type": "message_stop"})
        end()
    except (BrokenPipeError, ConnectionResetError, OSError):
        # The app hung up (the key test does after the first answer, a timeout does).
        handler.close_connection = True


def sorting_answer(ns, properties, content):
    """A queued answer, else one that files every document by the first word of its name under "Sortiert"."""
    if SORTING[ns]:
        return SORTING[ns].pop(0)
    groups = {}
    for line in "\n".join(c["text"] for c in content if c["type"] == "text").split("\n"):
        m = re.match(r"^(\d+)\t([^\t]*)", line)
        if m:
            word = (m.group(2).split() or ["Sonstiges"])[0]
            groups.setdefault(word, []).append(int(m.group(1)))
    if "path" in properties:
        return json.dumps({"path": ["Sortiert", next(iter(groups), "Sonstiges")]}, ensure_ascii=False)
    return json.dumps({"folders": [{"path": ["Sortiert", word], "docs": docs} for word, docs in groups.items()]}, ensure_ascii=False)


def text_block(event, index, text):
    event("content_block_start", {"type": "content_block_start", "index": index, "content_block": {"type": "text", "text": ""}})
    # Small pieces, as the API sends them; a long answer in larger ones, to keep the tests quick.
    size = 7 if len(text) < 2000 else 500
    for start in range(0, len(text), size):
        event("content_block_delta", {"type": "content_block_delta", "index": index, "delta": {"type": "text_delta", "text": text[start:start + size]}})
    event("content_block_stop", {"type": "content_block_stop", "index": index})


def new_file(ns, name, mime, parents, data=b"", fid=None, owned=False):
    """A file; `owned`: made through the API, so the user's own (ownedByMe), as all the app makes in My Drive."""
    n = next(COUNTER)
    fid = fid or "id%04d" % n
    FILES[ns][fid] = {"id": fid, "name": name, "mimeType": mime, "parents": parents, "trashed": False,
                      "data": data, "order": n, "ns": ns,
                      "createdTime": time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(BASE_TIME + n)) + ".000Z"}
    if owned:
        FILES[ns][fid]["ownedByMe"] = True
    return FILES[ns][fid]


def touched(f):
    """The content changed: a modifiedTime of its own, later than any before."""
    f["modifiedTime"] = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(BASE_TIME + 10 ** 6 + next(COUNTER))) + ".000Z"


def not_granted(f):
    return drive_error(403, "The user has not granted the app 1234 write access to the file %s." % f["id"], "appNotAuthorizedToFile")


def full():
    return drive_error(403, "The user's Drive storage quota has been exceeded.", "storageQuotaExceeded")


def effective_trashed(f):
    """Trashed itself, or in a trashed folder (as Drive has it)."""
    files = FILES[f.get("ns", "")]
    seen, stack = set(), [f]
    while stack:
        g = stack.pop()
        if g["trashed"]:
            return True
        for p in g.get("parents") or []:
            if p not in seen and p in files:
                seen.add(p)
                stack.append(files[p])
    return False


def public(f):
    out = {"id": f["id"], "name": f["name"], "mimeType": f["mimeType"], "trashed": effective_trashed(f),
           "explicitlyTrashed": f["trashed"], "isAppAuthorized": not f.get("foreign", False),
           "createdTime": f.get("createdTime"),
           "size": str(len(f["data"])), "modifiedTime": f.get("modifiedTime", "2026-11-21T10:00:00.000Z"),
           "md5Checksum": hashlib.md5(f["data"]).hexdigest()}
    if f["parents"] is not None:
        out["parents"] = f["parents"]
    for key in ("driveId", "ownedByMe", "appProperties"):
        if key in f:
            out[key] = f[key]
    return out


def unquote(s):
    return s.replace("\\'", "'").replace("\\\\", "\\")


APP_PROPERTY = re.compile(r"appProperties has \{ key='((?:[^'\\]|\\.)*)' and value='((?:[^'\\]|\\.)*)' \}")


def matches(f, q):
    if f.get("hidden") or f.get("forbidden"):
        return False
    wanted = [(unquote(m.group(1)), unquote(m.group(2))) for m in APP_PROPERTY.finditer(q)]
    q = APP_PROPERTY.sub("APPPROPERTY", q)
    for key, value in wanted:
        if (f.get("appProperties") or {}).get(key) != value:
            return False
    for clause in re.split(r"\s+and\s+", q):
        clause = clause.strip()
        if clause == "APPPROPERTY":
            continue
        m = re.fullmatch(r"'((?:[^'\\]|\\.)*)' in parents", clause)
        if m:
            if unquote(m.group(1)) not in (f["parents"] or []):
                return False
            continue
        m = re.fullmatch(r"(name|mimeType) (=|!=) '((?:[^'\\]|\\.)*)'", clause)
        if m:
            same = f[m.group(1)] == unquote(m.group(3))
            if same != (m.group(2) == "="):
                return False
            continue
        m = re.fullmatch(r"trashed = (true|false)", clause)
        if m:
            if effective_trashed(f) != (m.group(1) == "true"):
                return False
            continue
        raise ValueError("unknown clause: " + clause)
    return True


def failing(ns, name):
    """True when an upload of `name` is to fail now."""
    left = FAIL[ns].get(name, 0)
    if left > 0:
        FAIL[ns][name] = left - 1
        return True
    return False


def drive_error(status, message, reason):
    """An error body as Drive writes it."""
    return {"error": {"code": status, "message": message,
                      "errors": [{"domain": "global", "reason": reason, "message": message}]}}


def used(ns):
    """Bytes the user's Drive holds: the files (the trash counts) and what lies elsewhere."""
    return QUOTA[ns]["other"] + sum(len(f["data"]) for f in FILES[ns].values() if not f.get("hidden"))


def no_room(ns, more):
    limit = QUOTA[ns]["limit"]
    return limit is not None and used(ns) + more > limit


def missing_parent(ns, parents):
    """The first of `parents` that is not there (deleted, or never was): Drive answers 404 about it."""
    for p in parents or []:
        if p == "root":
            continue
        f = FILES[ns].get(p)
        if not f or f.get("hidden"):
            return p
    return None


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def send(self, status, body=b"", ctype="application/json", headers=None):
        # A request answered before its body was read: the body goes, or it would be taken for the next request.
        self.body()
        if isinstance(body, (dict, list)):
            body = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)

    def body(self):
        if getattr(self, "_body", None) is None:
            self._body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        return self._body

    def missing(self):
        self.send(404, {"error": {"code": 404, "message": "File not found."}})

    def write(self, ns, method, f, what):
        WRITES[ns].append({"method": method, "id": f["id"], "name": f["name"], "what": what, "foreign": bool(f.get("foreign"))})

    def route(self, method):
        self._body = None
        url = urlparse(self.path)
        query = {k: v[0] for k, v in parse_qs(url.query).items()}
        path = url.path
        ns = ""
        m = re.match(r"/ns/([^/]+)(/.*)", path)
        if m:
            ns, path = m.group(1), m.group(2)
        files = FILES[ns]
        LOG[ns].append(method + " " + path)
        if path == "/_dump":
            return self.send(200, [dict(public(f), text=f["data"].decode("utf-8", "replace") if len(f["data"]) < 20000 and not f["mimeType"].startswith("image/") else None,
                                        b64=base64.b64encode(f["data"]).decode() if len(f["data"]) < 2000 else None)
                                   for f in sorted(files.values(), key=lambda f: f["order"])])
        if path == "/_put":
            spec = json.loads(self.body())
            data = base64.b64decode(spec["b64"]) if "b64" in spec else spec.get("text", "").encode()
            if spec.get("id") and spec["id"] in files:
                f = files[spec["id"]]
                if "text" in spec or "b64" in spec:
                    f["data"] = data
                for key in ("trashed", "name", "parents", "hidden", "forbidden", "ownedByMe", "driveId", "foreign", "createdTime", "appProperties", "modifiedTime"):
                    if key in spec:
                        f[key] = spec[key]
            else:
                f = new_file(ns, spec["name"], spec["mimeType"], spec.get("parents"), data, spec.get("id"))
                for key in ("hidden", "forbidden", "ownedByMe", "driveId", "foreign", "createdTime", "appProperties", "modifiedTime"):
                    if key in spec:
                        f[key] = spec[key]
            return self.send(200, public(f))
        if path == "/_drive":
            spec = json.loads(self.body())
            DRIVES[ns][spec["id"]] = spec["name"]
            return self.send(200, {})
        if path == "/_fail":
            spec = json.loads(self.body())
            FAIL[ns][spec["name"]] = spec.get("times", 1)
            return self.send(200, {})
        if path == "/_log":
            return self.send(200, LOG[ns])
        if path == "/_writes":
            return self.send(200, WRITES[ns])
        if path == "/_failcall":
            spec = json.loads(self.body())
            if spec.get("clear"):
                FAILCALLS[ns] = []
                return self.send(200, {})
            FAILCALLS[ns].append([spec["method"], spec["path"], spec.get("times", 1), spec.get("status", 500),
                                  spec.get("message", "Backend Error"), spec.get("reason")])
            return self.send(200, {})
        if path == "/_offline":
            OFFLINE[ns] = json.loads(self.body()).get("after", -1)
            return self.send(200, {})
        if path == "/_sorting":
            SORTING[ns].extend(json.loads(self.body())["answers"])
            return self.send(200, {})
        if path == "/_cut":
            spec = json.loads(self.body())
            CUT[ns][spec["name"]] = spec.get("after", 0)
            return self.send(200, {})
        if path == "/_uploads":
            return self.send(200, UPLOADS[ns])
        if path == "/_quota":
            spec = json.loads(self.body())
            QUOTA[ns] = {"limit": spec.get("limit"), "other": spec.get("other", 0)}
            return self.send(200, {"usage": used(ns)})
        if path == "/_claude":
            return self.send(200, CLAUDE[ns])
        if path == "/v1/messages" and method == "POST":
            return claude(self, ns)

        # Going offline in the middle: every request after the next so many is dropped.
        if OFFLINE[ns] == 0:
            self.close_connection = True
            return
        if OFFLINE[ns] > 0:
            OFFLINE[ns] -= 1
        for rule in FAILCALLS[ns]:
            if rule[2] > 0 and rule[0] == method and re.search(rule[1], path):
                rule[2] -= 1
                error = {"code": rule[3], "message": rule[4]}
                if rule[5]:
                    error["errors"] = [{"reason": rule[5], "message": rule[4]}]
                return self.send(rule[3], {"error": error})

        m = re.fullmatch(r"/drive/v3/drives/([^/]+)", path)
        if m and method == "GET":
            if m.group(1) not in DRIVES[ns]:
                return self.missing()
            return self.send(200, {"id": m.group(1), "name": DRIVES[ns][m.group(1)]})
        if path == "/drive/v3/about" and method == "GET":
            quota = {"usage": str(used(ns)), "usageInDrive": str(used(ns))}
            if QUOTA[ns]["limit"] is not None:
                quota["limit"] = str(QUOTA[ns]["limit"])
            return self.send(200, {"storageQuota": quota, "user": {"emailAddress": "student@example.org"}})

        m = re.fullmatch(r"/(upload/)?drive/v3/files(?:/([^/]+))?", path)
        if not m:
            return self.missing()
        upload, fid = bool(m.group(1)), m.group(2)
        if method == "GET" and not fid:
            found = [f for f in files.values() if matches(f, query.get("q", ""))]
            found.sort(key=lambda f: (f.get("createdTime") or "", f["order"]))
            return self.send(200, {"files": [public(f) for f in found]})
        if method == "GET":
            f = files.get(fid)
            if not f and fid == "root":
                # The top of My Drive: a folder of its own, with no parents.
                return self.send(200, {"id": "root", "name": "Meine Ablage", "mimeType": "application/vnd.google-apps.folder",
                                       "ownedByMe": True, "trashed": False})
            if not f or f.get("hidden"):
                return self.missing()
            if f.get("forbidden"):
                return self.send(403, drive_error(403, "The user does not have sufficient permissions for file %s." % fid, "insufficientFilePermissions"))
            if query.get("alt") == "media":
                return self.send(200, f["data"], f["mimeType"])
            return self.send(200, public(f))
        if upload and query.get("upload_id") and method == "PUT":
            # A resumable upload (developers.google.com/workspace/drive/api/guides/manage-uploads): the bytes in one or
            # more pieces ("Content-Range: bytes a-b/n"), "bytes */n" asks how many arrived (308 with "Range"), the
            # session lasts until the last byte; `/_cut` breaks the connection off after so many bytes.
            sid = query["upload_id"]
            session = SESSIONS.get(sid)
            if not session:
                self.body()
                return self.missing()
            name = files[session["fid"]]["name"] if session["fid"] and session["fid"] in files else session["meta"].get("name", "")
            got = session.setdefault("received", b"")
            span = self.headers.get("Content-Range") or ""
            if span.startswith("bytes */"):
                self.body()
                UPLOADS[ns].append({"name": name, "range": span, "bytes": 0})
                return self.send(308, b"", headers={"Range": "bytes=0-%d" % (len(got) - 1)} if got else {})
            cut = CUT[ns].pop(name, None)
            if cut is not None:
                part = self.rfile.read(cut)
                session["received"] = got + part if span else part
                UPLOADS[ns].append({"name": name, "range": span, "bytes": len(part), "cut": True})
                self._body = b""
                self.close_connection = True
                try:
                    self.connection.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                return
            data = self.body()
            UPLOADS[ns].append({"name": name, "range": span, "bytes": len(data)})
            total = None
            m = re.fullmatch(r"bytes (\d+)-(\d+)/(\d+)", span)
            if m:
                start, total = int(m.group(1)), int(m.group(3))
                if start != len(got):
                    return self.send(308, b"", headers={"Range": "bytes=0-%d" % (len(got) - 1)} if got else {})
                data = got + data
            if total is not None and len(data) < total:
                session["received"] = data
                return self.send(308, b"", headers={"Range": "bytes=0-%d" % (len(data) - 1)})
            SESSIONS.pop(sid, None)
            if session["fid"]:
                f = files.get(session["fid"])
                if not f:
                    return self.missing()
                if f.get("foreign"):
                    return self.send(403, not_granted(f))
                if failing(ns, f["name"]):
                    return self.send(500, {"error": {"code": 500, "message": "Backend Error"}})
                if no_room(ns, len(data) - len(f["data"])):
                    return self.send(403, full())
                f["data"] = data
                touched(f)
                self.write(ns, "PATCH", f, "content")
                return self.send(200, public(f))
            meta = session["meta"]
            if failing(ns, meta["name"]):
                return self.send(500, {"error": {"code": 500, "message": "Backend Error"}})
            if no_room(ns, len(data)):
                return self.send(403, full())
            f = new_file(ns, meta["name"], meta.get("mimeType", "application/pdf"), meta.get("parents", ["root"]), data, owned=True)
            if meta.get("appProperties"):
                f["appProperties"] = meta["appProperties"]
            self.write(ns, "POST", f, "create")
            return self.send(200, public(f))
        if upload and query.get("uploadType") == "resumable" and method in ("POST", "PATCH"):
            meta = json.loads(self.body() or b"{}")
            if fid and fid not in files:
                return self.missing()
            gone = missing_parent(ns, meta.get("parents"))
            if gone:
                return self.send(404, drive_error(404, "File not found: %s." % gone, "notFound"))
            sid = "up%d" % next(COUNTER)
            SESSIONS[sid] = {"fid": fid, "meta": meta}
            prefix = "/ns/" + ns if ns else ""
            location = "http://%s%s/upload/drive/v3/files?uploadType=resumable&upload_id=%s" % (self.headers["Host"], prefix, sid)
            return self.send(200, b"", headers={"Location": location})
        if method == "POST" and not upload:
            spec = json.loads(self.body())
            gone = missing_parent(ns, spec.get("parents"))
            if gone:
                return self.send(404, drive_error(404, "File not found: %s." % gone, "notFound"))
            f = new_file(ns, spec["name"], spec["mimeType"], spec.get("parents", ["root"]), owned=True)
            if spec.get("appProperties"):
                f["appProperties"] = spec["appProperties"]
            self.write(ns, "POST", f, "create")
            return self.send(200, public(f))
        if method == "POST" and query.get("uploadType") == "multipart":
            boundary = re.search(r"boundary=(.+)", self.headers["Content-Type"]).group(1).strip('"').encode()
            parts = self.body().split(b"--" + boundary)
            meta = json.loads(parts[1].split(b"\r\n\r\n", 1)[1].rsplit(b"\r\n", 1)[0])
            content = parts[2].split(b"\r\n\r\n", 1)[1].rsplit(b"\r\n", 1)[0]
            assert parts[3].startswith(b"--"), "multipart end"
            if failing(ns, meta["name"]):
                return self.send(500, {"error": {"code": 500, "message": "Backend Error"}})
            gone = missing_parent(ns, meta.get("parents"))
            if gone:
                return self.send(404, drive_error(404, "File not found: %s." % gone, "notFound"))
            if no_room(ns, len(content)):
                return self.send(403, full())
            return self.send(200, public(new_file(ns, meta["name"], meta["mimeType"], meta["parents"], content, owned=True)))
        if method == "PATCH":
            f = files.get(fid)
            if not f or f.get("hidden"):
                return self.missing()
            if f.get("foreign"):
                self.write(ns, "PATCH", f, "refused")
                return self.send(403, not_granted(f))
            if upload and query.get("uploadType") == "media":
                data = self.body()
                if failing(ns, f["name"]):
                    return self.send(500, {"error": {"code": 500, "message": "Backend Error"}})
                if no_room(ns, len(data) - len(f["data"])):
                    return self.send(403, full())
                f["data"] = data
                touched(f)
                self.write(ns, "PATCH", f, "content")
            else:
                spec = json.loads(self.body() or b"{}")
                gone = missing_parent(ns, [p for p in query.get("addParents", "").split(",") if p])
                if gone:
                    # The folder it is to go into is not there: nothing is changed.
                    return self.send(404, drive_error(404, "File not found: %s." % gone, "notFound"))
                what = []
                if "trashed" in spec:
                    f["trashed"] = spec["trashed"]
                    what.append("trash" if spec["trashed"] else "untrash")
                if "name" in spec:
                    f["name"] = spec["name"]
                    what.append("rename")
                parents = list(f["parents"] or [])
                for p in [p for p in query.get("removeParents", "").split(",") if p]:
                    if p in parents:
                        parents.remove(p)
                for p in [p for p in query.get("addParents", "").split(",") if p]:
                    if p not in parents:
                        parents.append(p)
                if query.get("addParents") or query.get("removeParents"):
                    if len(parents) != 1:
                        return self.send(400, {"error": {"code": 400, "message": "A file can only have one parent folder."}})
                    f["parents"] = parents
                    what.append("move")
                self.write(ns, "PATCH", f, "+".join(what) or "nothing")
            return self.send(200, public(f))
        return self.send(400, {"error": {"code": 400, "message": "unsupported"}})

    def do_GET(self):
        self.route("GET")

    def do_POST(self):
        self.route("POST")

    def do_PATCH(self):
        self.route("PATCH")

    def do_PUT(self):
        self.route("PUT")


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        # A client that hung up on purpose (the key test, a timeout) is no error worth printing.
        pass


if __name__ == "__main__":
    Server(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
