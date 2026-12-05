"""Render the public legal pages from the App's bundled Markdown."""
import argparse
import subprocess
from html import escape
from pathlib import Path

RESOURCES = Path(__file__).resolve().parents[1] / "FiveEggs" / "Resources"
DOCUMENTS = {
    "privacy": ("PRIVACY", "隐私政策", "Privacy Policy"),
    "terms": ("TERMS", "用户服务协议", "Terms of Service"),
}


def page(title, language, base, navigation, body):
    return f"""<!doctype html>
<html lang="{language}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{escape(title)}</title>
<link rel="stylesheet" href="{base}style.css">
</head>
<body>
<header><a href="{base}">FiveEggs</a>{navigation}</header>
<main>{body}</main>
</body>
</html>
"""


def build(output):
    output.mkdir(parents=True, exist_ok=True)
    (output / "style.css").write_bytes(Path(__file__).with_name("style.css").read_bytes())
    links = []
    for route, (filename, chinese_title, english_title) in DOCUMENTS.items():
        links.append(
            f'<li><a href="{route}/">{chinese_title}</a> · '
            f'<a href="{route}/en/" lang="en">{english_title}</a></li>'
        )
        for english, title in ((False, chinese_title), (True, english_title)):
            folder = output / route / "en" if english else output / route
            folder.mkdir(parents=True, exist_ok=True)
            base = "../../" if english else "../"
            suffix = ".en" if english else ""
            markdown = (RESOURCES / f"{filename}{suffix}.md").read_text(encoding="utf-8")
            markdown = markdown.replace(
                f"](PRIVACY{suffix}.md)", f"]({base}privacy/{'en/' if english else ''})"
            ).replace("](LICENSE)", f"]({base}license.txt)")
            language = "en" if english else "zh-Hans"
            switch = (
                '<a href="../" lang="zh-Hans" hreflang="zh-Hans">简体中文</a>'
                if english else '<a href="en/" lang="en" hreflang="en">English</a>'
            )
            navigation = f'<nav aria-label="Language">{switch}</nav>'
            body = subprocess.run(
                ["cmark-gfm", "--extension", "table"],
                input=markdown, capture_output=True, encoding="utf-8", check=True,
            ).stdout
            html = page(f"FiveEggs {title}", language, base, navigation, body)
            (folder / "index.html").write_text(html, encoding="utf-8")
    home = page(
        "FiveEggs", "zh-Hans", "./", "",
        '<h1>五颗蛋 · FiveEggs</h1><ul>' + "".join(links) + '</ul>',
    )
    (output / "index.html").write_text(home, encoding="utf-8")
    (output / "license.txt").write_bytes((RESOURCES / "AGPL-3.0.txt").read_bytes())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    build(parser.parse_args().output)
