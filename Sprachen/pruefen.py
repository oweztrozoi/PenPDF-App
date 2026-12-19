#!/usr/bin/env python3
"""Compares the texts of the code, `tr("…")`, with Sprachen/en.json.

  Sprachen/pruefen.py            what is missing, left over or does not fit; exit code 1 when something is
  Sprachen/pruefen.py --missing  the missing texts as JSON, to be translated
  Sprachen/pruefen.py --add F    takes translations (F: [{"de", "en"}, …]) into en.json, in the order of the code,
                                 and drops those the code no longer has
"""
import glob, json, os, re, sys

here = os.path.dirname(os.path.abspath(__file__))
sources = os.path.join(here, "..", "Sources", "PenPDF")
table = os.path.join(here, "en.json")

# Files whose German texts are meant to stay: the self test, the diagnostics, requests to an AI, formats.
GERMAN = re.compile(r"SelfTest|^(CorrectionPrompt|LaunchJournal|ReaderPalm|SyncLogic|ReaderPaging|LanguageAI|Language|EnglishPrompts)\.swift$")
# Single German texts elsewhere that are no interface text: requests to an AI, names kept in files.
KEEP = re.compile("|".join([
    r"Zusätzliche Wünsche", r"Frühere Durchgänge", r"Das sind alle Seiten des Dok", r"Das ist der Ausschnitt, der",
    r"Dokumente, je Zeile", r"Neues Dokument: Nummer", r"Über diesen Ordner\.txt", r"Setze diese Seite", r"Setze im", r"Schreibe (ganz|direkt)",
    r"Wunsch:", r"Block \{\} von \{\} der Bibliothek", r"Korrigiere", r"Schreib vor", r"\[Schl", r"Zeichne", r"Gehe von", r"Erstelle eine Vorlage",
    r".*Antworte (nur|ausschließlich|mit|in|auf)", r"\[Transkript abgeschnitten", r"(jänner|märz|füllung|größe|blöcke|einträge|[äöüß„“…])$",
    r"\(noch keine\)", r"Gibt es noch keine Ordner, nach", r"Den Namen der Vorlage und Besch", r"aus dem Papierkorb$", r"nicht angemeldet$",
    r"Transkribiere diese", r"Import von außen", r".*in parents", r".*trashed =",
]), re.S)


class Literals:
    """Every string literal of a Swift file, outside comments, nested ones in interpolations too."""

    def __init__(self, source):
        self.source, self.found = source, []  # (position, key, inside tr(), multiline)
        i, n = 0, len(source)
        while i < n:
            if source.startswith("//", i):
                i = source.find("\n", i)
                if i < 0: break
            elif source.startswith("/*", i):
                depth, i = 1, i + 2
                while depth and i < n:
                    if source.startswith("/*", i): depth, i = depth + 1, i + 2
                    elif source.startswith("*/", i): depth, i = depth - 1, i + 2
                    else: i += 1
            elif source[i] == '"' or (source[i] == "#" and re.match(r'#+"', source[i:i + 6])):
                i = self.literal(i)
            else:
                i += 1

    def literal(self, i):
        s, start, raw = self.source, i, 0
        while s[i] == "#": raw, i = raw + 1, i + 1
        multi = s.startswith('"""', i)
        quote = '"""' if multi else '"'
        i += len(quote)
        end, escape = quote + "#" * raw, "\\" + "#" * raw
        parts, text, count = [], "", 0
        while True:
            if s.startswith(end, i):
                i += len(end)
                break
            if s.startswith(escape, i):
                j = i + len(escape)
                if s[j] == "(":
                    depth, j = 1, j + 1
                    while depth:
                        if s[j] == '"':
                            j = self.literal(j)
                            continue
                        depth += {"(": 1, ")": -1}.get(s[j], 0)
                        j += 1
                    count += 1
                    text += "{%d}" % count
                    i = j
                elif s[j] == "u":
                    close = s.index("}", j)
                    text += chr(int(s[j + 2:close], 16))
                    i = close + 1
                elif s[j] == "\n":  # the line goes on: its indentation is taken away below
                    text += "\0"
                    i = j + 1
                else:
                    text += {"n": "\n", "t": "\t", "r": "\r", "0": "\x01"}.get(s[j], s[j])
                    i = j + 1
                continue
            text += s[i]
            i += 1
        if multi:
            closing = s.rfind("\n", 0, i) + 1
            indent = len(s[closing:i]) - len(s[closing:i].lstrip(" "))
            body = text[1:].replace("\0", "\0\n").split("\n")[:-1]
            text = "\n".join(line[indent:] if line[:indent].strip(" ") == "" else line for line in body).replace("\0\n", "")
        self.found.append((start, text, s[max(0, start - 3):start] == "tr(", multi))
        return i


def german(text):
    return bool(re.search("[äöüÄÖÜß„“]", text)) or bool(
        re.search(r"\b(und|oder|nicht|kein|keine|der|die|das|ein|eine|von|mit|ist|sind|auf|aus|für|zum|zur|im|am|Seiten?|Dokumente?|Ordner|Notizen)\b", text)
        and re.search(r"[A-Za-z]{2,} [A-Za-z]{2,}|\{\d\} [A-Z]", text))


def slots(text): return sorted(re.findall(r"\{(\d+)\}", text))


def read():
    keys, unwrapped = [], []
    for path in sorted(glob.glob(os.path.join(sources, "*.swift"))):
        name = os.path.basename(path)
        source = open(path, encoding="utf-8").read()
        for position, text, wrapped, multi in sorted(Literals(source).found):
            line = source.count("\n", 0, position) + 1
            if wrapped:
                if text not in keys: keys.append(text)
            elif not GERMAN.search(name) and german(text) and not multi:
                start = source.rfind("\n", 0, position) + 1
                if "fatalError(" in source[start:position] or KEEP.match(re.sub(r"\{\d+\}", "{}", text).strip()): continue
                unwrapped.append((name, line, text))
    return keys, unwrapped


def main():
    keys, unwrapped = read()
    pairs = json.load(open(table, encoding="utf-8")) if os.path.exists(table) else []
    known = {p["de"]: p["en"] for p in pairs}
    if "--missing" in sys.argv:
        print(json.dumps([k for k in keys if k not in known], ensure_ascii=False, indent=0))
        return 0
    if "--add" in sys.argv:
        for pair in json.load(open(sys.argv[sys.argv.index("--add") + 1], encoding="utf-8")): known[pair["de"]] = pair["en"]
        with open(table, "w", encoding="utf-8") as out:
            rows = [json.dumps({"de": k, "en": known[k]}, ensure_ascii=False) for k in keys if k in known]
            out.write("[\n" + ",\n".join(rows) + "\n]\n")
        pairs = [{"de": k, "en": known[k]} for k in keys if k in known]
        known = {p["de"]: p["en"] for p in pairs}
    problems = []
    problems += ["fehlt in en.json: %r" % k for k in keys if k not in known]
    problems += ["nicht mehr im Code: %r" % k for k in known if k not in keys]
    for k, v in known.items():
        if slots(k) != slots(v): problems.append("andere Platzhalter: %r → %r" % (k, v))
        if not v.strip(): problems.append("leer: %r" % k)
        lead, trail = lambda t: t[:len(t) - len(t.lstrip())], lambda t: t[len(t.rstrip()):]
        if (lead(k), trail(k)) != (lead(v), trail(v)): problems.append("anderer Leerraum am Rand: %r → %r" % (k, v))
    problems += ["deutscher Text ohne tr(): %s:%d %r" % u for u in unwrapped]
    print("\n".join(problems[:80]))
    if len(problems) > 80: print("… und %d weitere" % (len(problems) - 80))
    print("%d Texte, %d übersetzt, %d Meldungen" % (len(keys), len(known), len(problems)))
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
