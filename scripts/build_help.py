#!/usr/bin/env python3
"""Converts README.md into PinSaver/Help.html, which the app shows in its Help window.

Supports the Markdown used in the README: headings, paragraphs, lists, tables,
quotes, bold, code and links. No third-party packages are needed.
"""
import html
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parent.parent
REPO = "https://github.com/gudehus/PinSaver/blob/main/"

STYLE = """
:root { color-scheme: light dark; }
body { font: 14px/1.55 -apple-system, sans-serif; margin: 28px auto; max-width: 660px; padding: 0 24px; }
h1 { font-size: 26px; } h2 { font-size: 19px; margin-top: 32px; } h3 { font-size: 15px; }
table { border-collapse: collapse; width: 100%; }
th, td { border-bottom: 1px solid color-mix(in srgb, currentColor 18%, transparent); padding: 6px 8px; text-align: left; vertical-align: top; }
code { font-family: ui-monospace, monospace; font-size: 12.5px; }
blockquote { margin: 0; padding: 8px 14px; border-left: 3px solid #c8232c; }
a { color: #c8232c; }
"""


def inline(text):
    text = html.escape(text, quote=False)
    text = re.sub(r"`([^`]+)`", r"<code>\1</code>", text)
    text = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", text)

    def link(match):
        target = match[2]
        if not target.startswith(("http", "#")):
            target = REPO + target
        return f'<a href="{target}">{match[1]}</a>'

    return re.sub(r"\[([^\]]+)\]\(([^)]+)\)", link, text)


def slug(text):
    return re.sub(r"[^a-z0-9 -]", "", text.lower()).replace(" ", "-")


def convert(markdown):
    out = []
    for block in re.split(r"\n\s*\n", markdown.strip()):
        lines = block.split("\n")
        first = lines[0]
        if first.startswith("#"):
            level = len(first) - len(first.lstrip("#"))
            title = first[level:].strip()
            out.append(f'<h{level} id="{slug(title)}">{inline(title)}</h{level}>')
        elif first.startswith("|"):
            rows = [[c.strip() for c in line.strip("|").split("|")] for line in lines]
            head = "".join(f"<th>{inline(c)}</th>" for c in rows[0])
            body = "".join("<tr>" + "".join(f"<td>{inline(c)}</td>" for c in r) + "</tr>" for r in rows[2:])
            out.append(f"<table><tr>{head}</tr>{body}</table>")
        elif first.startswith("- ") or re.match(r"\d+\. ", first):
            tag = "ul" if first.startswith("- ") else "ol"
            items = "".join(f"<li>{inline(re.sub(r'^(- |[0-9]+[.] )', '', line))}</li>" for line in lines)
            out.append(f"<{tag}>{items}</{tag}>")
        elif first.startswith("> "):
            out.append(f"<blockquote>{inline(' '.join(line[2:] for line in lines))}</blockquote>")
        else:
            out.append(f"<p>{inline(' '.join(lines))}</p>")
    return "\n".join(out)


page = (
    '<!DOCTYPE html>\n<html lang="en"><head><meta charset="utf-8"><title>PinSaver Help</title>'
    f"<style>{STYLE}</style></head><body>\n{convert((ROOT / 'README.md').read_text(encoding='utf-8'))}\n</body></html>\n"
)
(ROOT / "PinSaver" / "Help.html").write_text(page, encoding="utf-8")
print("wrote PinSaver/Help.html")
