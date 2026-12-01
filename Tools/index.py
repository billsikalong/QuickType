"""Compile OpenVanilla 1.8.2's UTF-8 simplex table, preserving upstream order."""
import hashlib
import pathlib
import plistlib
import sys
import unicodedata

source = pathlib.Path(__file__).resolve().parents[1] / "Data/simplex.cin"
data = source.read_bytes()
if hashlib.sha256(data).hexdigest() != "070bdabc6b1d46f61e8ac8fb40945c0b87fc48bc7d34f871969a360384e93868":
    raise ValueError("Unexpected OpenVanilla table revision")
rows = data.decode().split("%chardef begin", 1)[1].split("%chardef end", 1)[0]
table = {}
for line in rows.splitlines():
    parts = line.split()
    if len(parts) == 2:
        code, word = parts
        if code.isascii() and code.isalpha() and 1 <= len(code) <= 2:
            table.setdefault(code, {}).setdefault(unicodedata.normalize("NFC", word), word)
pathlib.Path(sys.argv[1]).write_bytes(plistlib.dumps(
    {code: list(words.values()) for code, words in table.items()}, fmt=plistlib.FMT_BINARY))

# Each CIN entry maps a committed prefix to its remaining text. Expand
# multi-character completions so the keyboard can offer one character per tap.
data_dir = source.parent
associations = {}

def add_completion(prefix, suffix):
    for character in suffix:
        associations.setdefault(prefix, {})[character] = None
        prefix += character

for phrase in (data_dir / "Phrases.txt").read_text(encoding="utf-8").splitlines():
    if phrase:
        add_completion(phrase[0], phrase[1:])

associated = (data_dir / "associated-phrases.cin").read_text(encoding="utf-8")
rows = associated.split("%chardef begin", 1)[1].split("%chardef end", 1)[0]
for line in rows.splitlines():
    if line.strip():
        add_completion(*line.split())

pathlib.Path(sys.argv[1]).with_name("Associations.plist").write_bytes(plistlib.dumps(
    {prefix: list(chars) for prefix, chars in associations.items()}, fmt=plistlib.FMT_BINARY))
