#!/usr/bin/env python3
"""
doc_query.py - Fast, hackable CLI tool to query standard library documentation,
signatures, docstrings, and source code links for:
  - Rust (doc.rust-lang.org)
  - Odin (pkg.odin-lang.org)
  - Swift / Foundation (developer.apple.com/documentation/foundation)
with cross-language API comparison.

Usage:
  # Query Swift Foundation docs:
  ./Scripts/doc_query.py swift URL
  ./Scripts/doc_query.py swift Foundation.URL -d               # include docstrings
  ./Scripts/doc_query.py swift Foundation.URL -s               # include doc URLs
  ./Scripts/doc_query.py swift URL -f percentEncoded          # filter methods
  ./Scripts/doc_query.py swift URLComponents -d
  ./Scripts/doc_query.py swift Foundation.FileHandle
  ./Scripts/doc_query.py swift foundation/url/path(percentencoded:) -d

  # Query Rust docs (doc.rust-lang.org):
  ./Scripts/doc_query.py rust std::net::TcpStream
  ./Scripts/doc_query.py rust std::net::TcpStream -d -s -f connect
  ./Scripts/doc_query.py rust std::net -t                     # module exports

  # Query Odin docs (pkg.odin-lang.org):
  ./Scripts/doc_query.py odin core:net
  ./Scripts/doc_query.py odin core:net -f listen -d -s        # includes GitHub source links
  ./Scripts/doc_query.py odin core:net/listen_tcp -d
  ./Scripts/doc_query.py odin core:os -p                      # procedures only

  # Compare APIs across languages:
  ./Scripts/doc_query.py compare url                          # compares Rust, Odin, and Swift
  ./Scripts/doc_query.py compare tcp -d
  ./Scripts/doc_query.py compare read std::io core:io FileHandle

  # Unix Piping & JSON:
  ./Scripts/doc_query.py swift URL --json | jq .
  ./Scripts/doc_query.py odin core:net -p | grep "proc"
"""

import argparse
import hashlib
import html
import json
import os
import re
import subprocess
import sys
import time
import urllib.parse
import urllib.request

USER_AGENT = "curl/8.4.0 (doc-query-cli)"
CACHE_DIR = os.path.expanduser("~/.cache/doc_query")
CACHE_TTL = 86400 * 3  # 3 days cache


# ==============================================================================
# Terminal Colors & Styling
# ==============================================================================


def is_tty() -> bool:
    return sys.stdout.isatty() and "NO_COLOR" not in os.environ


def color(text: str, code: str) -> str:
    if not is_tty():
        return text
    return f"\033[{code}m{text}\033[0m"


def bold(text: str) -> str:
    return color(text, "1")


def cyan(text: str) -> str:
    return color(text, "36")


def green(text: str) -> str:
    return color(text, "32")


def yellow(text: str) -> str:
    return color(text, "33")


def gray(text: str) -> str:
    return color(text, "90")


def magenta(text: str) -> str:
    return color(text, "35")


# ==============================================================================
# Intelligent Markup & Text Cleaning
#
# Design principle: We prefer false negatives (leaving some formatting/markup)
# over false positives (accidentally dropping actual plaintext, code, parameters,
# or generic type arguments like <T> or <A: ToSocketAddrs>).
# ==============================================================================

# Explicitly known HTML tags so generic types like <T> or <Socket> are never stripped.
KNOWN_HTML_TAGS = (
    r"a|abbr|address|article|aside|b|bdi|bdo|blockquote|body|br|button|caption|cite|code|col|"
    r"colgroup|data|datalist|dd|del|details|dfn|dialog|div|dl|dt|em|fieldset|figcaption|figure|"
    r"footer|form|h[1-6]|head|header|hr|html|i|iframe|img|input|ins|kbd|label|legend|li|main|"
    r"map|mark|menu|meter|nav|noscript|ol|optgroup|option|output|p|picture|pre|progress|q|rp|"
    r"rt|ruby|s|samp|script|section|select|small|source|span|strong|style|sub|summary|sup|table|"
    r"tbody|td|template|textarea|tfoot|th|thead|time|title|tr|track|u|ul|var|video|wbr"
)
KNOWN_TAG_RE = re.compile(rf"</?(?:{KNOWN_HTML_TAGS})(?:\s+[^>]*)?/?>", re.IGNORECASE)


def intelligent_clean(text: str) -> str:
    """
    Intelligently cleans HTML markup, styles, scripts, and noise into clean plaintext.
    Preserves generics (<T>), code blocks, lists, headings, and essential text.
    """
    if not text:
        return ""

    # 1. Strip script, style, svg, noscript and HTML comments completely along with their body
    text = re.sub(
        r"<(?:script|style|svg|noscript)[^>]*>[\s\S]*?</(?:script|style|svg|noscript)>",
        "",
        text,
        flags=re.IGNORECASE,
    )
    text = re.sub(r"<!--[\s\S]*?-->", "", text)

    # 2. Convert markdown-like structural elements
    text = re.sub(
        r"<h([1-6])[^>]*>([\s\S]*?)</h\1>", r"\n\n# \2\n", text, flags=re.IGNORECASE
    )
    text = re.sub(
        r"<(?:strong|b)[^>]*>([\s\S]*?)</(?:strong|b)>",
        r"**\1**",
        text,
        flags=re.IGNORECASE,
    )
    text = re.sub(
        r"<(?:em|i)[^>]*>([\s\S]*?)</(?:em|i)>", r"*\1*", text, flags=re.IGNORECASE
    )
    text = re.sub(r"<code[^>]*>([\s\S]*?)</code>", r"`\1`", text, flags=re.IGNORECASE)
    text = re.sub(r"<li[^>]*>", r"\n- ", text, flags=re.IGNORECASE)
    text = re.sub(
        r"<(?:p|div|section|article|blockquote)[^>]*>",
        r"\n\n",
        text,
        flags=re.IGNORECASE,
    )
    text = re.sub(
        r"</(?:p|div|section|article|blockquote)>", r"\n", text, flags=re.IGNORECASE
    )
    text = re.sub(r"<br\s*/?>", r"\n", text, flags=re.IGNORECASE)

    # 3. Strip remaining known HTML tags (leaving generics like <T>, <A: ToSocketAddrs> safe)
    text = KNOWN_TAG_RE.sub("", text)

    # 4. Unescape HTML entities
    text = html.unescape(text)

    # 5. Remove doc navigation artifacts (rustdoc anchors, info indicators)
    text = text.replace("¶", "").replace("ⓘ", "")
    text = re.sub(r"§Examples", "Examples:", text)

    # 6. Normalize whitespace (collapse excess blank lines, trim trailing space)
    lines = [line.strip() for line in text.splitlines()]
    result = []
    for line in lines:
        if line:
            result.append(line)
        elif result and result[-1] != "":
            result.append("")
    return "\n".join(result).strip()


# ==============================================================================
# HTTP & Caching
# ==============================================================================


def get_cached(url: str) -> str | None:
    h = hashlib.sha256(url.encode("utf-8")).hexdigest()
    path = os.path.join(CACHE_DIR, f"{h}.cache")
    if os.path.exists(path):
        mtime = os.path.getmtime(path)
        if (time.time() - mtime) < CACHE_TTL:
            try:
                with open(path, "r", encoding="utf-8", errors="replace") as f:
                    return f.read()
            except Exception:
                pass
    return None


def set_cached(url: str, content: str):
    try:
        os.makedirs(CACHE_DIR, exist_ok=True)
        h = hashlib.sha256(url.encode("utf-8")).hexdigest()
        path = os.path.join(CACHE_DIR, f"{h}.cache")
        with open(path, "w", encoding="utf-8") as f:
            f.write(content)
    except Exception:
        pass


def fetch_url(url: str, use_curl: bool = False, no_cache: bool = False) -> str:
    if not no_cache:
        cached = get_cached(url)
        if cached:
            return cached

    if use_curl:
        try:
            res = subprocess.run(
                ["curl", "-sSL", "-A", USER_AGENT, url],
                capture_output=True,
                text=True,
                check=True,
            )
            content = res.stdout
            if not no_cache:
                set_cached(url, content)
            return content
        except Exception as err:
            print(f"Error executing curl for {url}: {err}", file=sys.stderr)
            sys.exit(1)

    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    try:
        with urllib.request.urlopen(req, timeout=12) as resp:
            content = resp.read().decode("utf-8", errors="replace")
            if not no_cache:
                set_cached(url, content)
            return content
    except Exception as err:
        print(f"Error fetching {url}: {err}", file=sys.stderr)
        sys.exit(1)


# ==============================================================================
# Swift / Foundation Doc Processing (Apple DocC)
# ==============================================================================


def resolve_swift_target(target: str) -> tuple[str, str, str | None]:
    """
    Resolves a Swift/Foundation target to (json_url, doc_url, optional_filter).
    Examples:
      URL                  -> (tutorials/.../foundation/url.json, .../url, None)
      Foundation.URL       -> (tutorials/.../foundation/url.json, .../url, None)
      URLComponents        -> (tutorials/.../foundation/urlcomponents.json, .../urlcomponents, None)
      URL/path             -> (tutorials/.../foundation/url.json, .../url, 'path')
      https://developer... -> resolves directly
    """
    target = target.strip()
    filter_item = None

    if target.startswith("http://") or target.startswith("https://"):
        if "developer.apple.com/documentation/" in target:
            path = target.split("developer.apple.com/documentation/")[1].strip("/")
            json_url = f"https://developer.apple.com/tutorials/data/documentation/{path.lower()}.json"
            doc_url = f"https://developer.apple.com/documentation/{path}"
            return json_url, doc_url, None
        return target, target, None

    clean = target.lower().replace("::", "/").replace(".", "/").strip("/")

    # If starts with swift/ or apple/, strip it
    if clean.startswith("swift/"):
        clean = clean[6:]
    if clean.startswith("apple/"):
        clean = clean[6:]

    parts = clean.split("/")
    if len(parts) >= 2:
        if parts[0] == "foundation":
            if len(parts) == 2:
                pkg_path = f"foundation/{parts[1]}"
            else:
                pkg_path = f"foundation/{parts[1]}"
                filter_item = parts[2]
        else:
            pkg_path = f"foundation/{parts[0]}"
            filter_item = parts[1]
    else:
        name = parts[0]
        if name == "foundation":
            pkg_path = "foundation"
        else:
            pkg_path = f"foundation/{name}"

    json_url = (
        f"https://developer.apple.com/tutorials/data/documentation/{pkg_path}.json"
    )
    doc_url = f"https://developer.apple.com/documentation/{pkg_path}"
    return json_url, doc_url, filter_item


def render_docc_inline(inlines: list[dict]) -> str:
    """Recursively converts DocC inlineContent AST nodes into clean markdown."""
    out = []
    for item in inlines:
        t = item.get("type", "")
        if t == "text":
            out.append(item.get("text", ""))
        elif t == "codeVoice":
            code_text = item.get("code", "")
            out.append(f"`{code_text}`")
        elif t in ("emphasis", "strong"):
            wrap = "*" if t == "emphasis" else "**"
            nested = render_docc_inline(item.get("inlineContent", []))
            out.append(f"{wrap}{nested}{wrap}")
        elif t == "reference":
            title = (
                item.get("title")
                or item.get("text")
                or item.get("identifier", "").split("/")[-1]
            )
            out.append(f"`{title}`")
        elif "text" in item:
            out.append(item["text"])
    return "".join(out)


def render_docc_content(content_nodes: list[dict]) -> str:
    """Converts DocC structured discussion/content AST nodes into formatted text."""
    lines = []
    for node in content_nodes:
        t = node.get("type", "")
        if t == "paragraph":
            lines.append(render_docc_inline(node.get("inlineContent", [])))
        elif t == "heading":
            level = node.get("level", 2)
            h_text = render_docc_inline(node.get("inlineContent", [])) or node.get(
                "text", ""
            )
            prefix = "#" * min(level, 4)
            lines.append(f"{prefix} {h_text}")
        elif t == "codeListing":
            code = "\n".join(node.get("code", []))
            syntax = node.get("syntax", "swift")
            lines.append(f"```{syntax}\n{code}\n```")
        elif t in ("unorderedList", "orderedList"):
            for item in node.get("items", []):
                sub = render_docc_content(item.get("content", []))
                lines.append(f"- {sub}")
        elif t == "aside":
            style = node.get("style", "note").capitalize()
            sub = render_docc_content(node.get("content", []))
            lines.append(f"> [{style}] {sub}")
    return "\n\n".join(lines).strip()


def parse_swift_docc(data: dict, base_doc_url: str) -> list[dict]:
    """Parses a DocC JSON response into a list of documented items."""
    items = []
    metadata = data.get("metadata", {})
    page_title = metadata.get("title", "")
    role_heading = metadata.get("roleHeading", "")
    abstract_nodes = data.get("abstract", [])
    abstract = render_docc_inline(abstract_nodes)

    # 1. Leaf page check: if primaryContentSections has declarations
    primary_secs = data.get("primaryContentSections", [])
    has_declarations = any(s.get("kind") == "declarations" for s in primary_secs)

    if has_declarations and not data.get("topicSections"):
        sig = ""
        for s in primary_secs:
            if s.get("kind") == "declarations":
                for d in s.get("declarations", []):
                    sig = "".join(t.get("text", "") for t in d.get("tokens", []))

        doc_parts = []
        if abstract:
            doc_parts.append(abstract)

        # Parameters
        for s in primary_secs:
            if s.get("kind") == "parameters":
                doc_parts.append("\nParameters:")
                for p in s.get("parameters", []):
                    pname = p.get("name", "")
                    pdesc = render_docc_content(p.get("content", []))
                    doc_parts.append(f"  - `{pname}`: {pdesc}")

        # Discussions & Return Values
        for s in primary_secs:
            if s.get("kind") == "content":
                rendered = render_docc_content(s.get("content", []))
                if rendered:
                    doc_parts.append(f"\n{rendered}")

        full_doc = intelligent_clean("\n".join(doc_parts))
        items.append(
            {
                "lang": "swift",
                "kind": role_heading.lower() or "symbol",
                "name": page_title,
                "signature": sig or page_title,
                "source": base_doc_url,
                "doc": full_doc,
            }
        )
        return items

    # 2. Container page (Struct, Class, Protocol, or Module index)
    # Add top-level summary of the type itself
    if abstract:
        type_sig = ""
        if metadata.get("fragments"):
            type_sig = "".join(f.get("text", "") for f in metadata.get("fragments", []))
        if not type_sig:
            type_sig = f"{role_heading} {page_title}".strip()
        items.append(
            {
                "lang": "swift",
                "kind": role_heading.lower() or "type",
                "name": page_title,
                "signature": type_sig,
                "source": base_doc_url,
                "doc": intelligent_clean(abstract),
            }
        )

    # Parse all topic items
    refs = data.get("references", {})
    topic_sections = data.get("topicSections", [])

    for topic in topic_sections:
        topic_title = topic.get("title", "")
        for ident in topic.get("identifiers", []):
            ref = refs.get(ident)
            if not ref:
                continue

            name = ref.get("title", "")
            kind = ref.get("roleHeading") or ref.get("kind", "symbol")

            # Signature tokens
            sig = ""
            if ref.get("fragments"):
                sig = "".join(f.get("text", "") for f in ref.get("fragments", []))
            if not sig:
                sig = name

            item_abstract = ""
            if ref.get("abstract"):
                item_abstract = render_docc_inline(ref.get("abstract", []))

            rel_url = ref.get("url", "")
            item_url = (
                f"https://developer.apple.com{rel_url}" if rel_url else base_doc_url
            )

            items.append(
                {
                    "lang": "swift",
                    "kind": kind.lower(),
                    "topic": topic_title,
                    "name": name,
                    "signature": sig,
                    "source": item_url,
                    "doc": intelligent_clean(item_abstract),
                }
            )

    return items


# ==============================================================================
# Rust Doc Processing
# ==============================================================================


def resolve_rust_url(
    target: str, use_curl: bool = False, no_cache: bool = False
) -> str:
    if target.startswith("http://") or target.startswith("https://"):
        return target

    path = target.replace("::", "/").strip("/")

    # Probe module directory
    mod_url = f"https://doc.rust-lang.org/nightly/{path}/index.html"
    try:
        req = urllib.request.Request(
            mod_url, headers={"User-Agent": USER_AGENT}, method="HEAD"
        )
        with urllib.request.urlopen(req, timeout=4) as resp:
            if resp.status == 200:
                return mod_url
    except Exception:
        pass

    # Check parent module to find item type
    parts = target.split("::")
    if len(parts) > 1:
        parent_path = "/".join(parts[:-1])
        item_name = parts[-1]
        parent_url = f"https://doc.rust-lang.org/nightly/{parent_path}/index.html"
        try:
            parent_html = fetch_url(parent_url, use_curl=use_curl, no_cache=no_cache)
            match = re.search(
                r'href="([^"]*(?:struct|enum|trait|type|fn)\.'
                + re.escape(item_name)
                + r'\.html)"',
                parent_html,
            )
            if match:
                return (
                    f"https://doc.rust-lang.org/nightly/{parent_path}/{match.group(1)}"
                )
        except Exception:
            pass

        return (
            f"https://doc.rust-lang.org/nightly/{parent_path}/struct.{item_name}.html"
        )

    return f"https://doc.rust-lang.org/nightly/{target}/index.html"


def parse_rust_module(html_text: str, base_url: str) -> list[dict]:
    items = []
    # Modern rustdoc dl.item-table
    dl_pattern = re.compile(
        r'<dt><a class="([^"]+)" href="([^"]+)" title="([^"]*)">[\s\S]*?</a></dt>\s*<dd>([\s\S]*?)</dd>'
    )
    for kind, href, title, doc in dl_pattern.findall(html_text):
        name = title.split("::")[-1] if "::" in title else title
        clean_doc = intelligent_clean(doc)
        src = urllib.parse.urljoin(base_url, href)
        items.append(
            {
                "lang": "rust",
                "kind": kind,
                "name": name,
                "title": title,
                "signature": f"{kind} {name}",
                "source": src,
                "doc": clean_doc,
            }
        )

    # Legacy table row support
    if not items:
        matches = re.finditer(
            r'<a class="([a-z]+)" href="([^"]+)" title="([^"]*)">([^<]+)</a>(?:\s*<div class="desc docblock-short">([^<]*)</div>)?',
            html_text,
        )
        for m in matches:
            kind, href, title, name, doc = m.groups()
            src = urllib.parse.urljoin(base_url, href)
            items.append(
                {
                    "lang": "rust",
                    "kind": kind,
                    "name": name,
                    "title": title or name,
                    "signature": f"{kind} {name}",
                    "source": src,
                    "doc": intelligent_clean(doc or ""),
                }
            )
    return items


def parse_rust_methods(
    html_text: str, base_url: str, include_all: bool = False
) -> list[dict]:
    methods = []
    split_idx = html_text.find('id="trait-implementations-list"')
    if split_idx == -1:
        split_idx = html_text.find('id="implementations-list"')

    sections = re.split(r'<section id="(method\.[^"]+)"', html_text)
    for i in range(1, len(sections), 2):
        mid = sections[i]
        content = sections[i + 1]

        # Signature
        m_sig = re.search(r'<h4 class="code-header">([\s\S]*?)</h4>', content)
        if not m_sig:
            continue
        sig = re.sub(r"<[^>]+>", "", m_sig.group(1)).strip()
        sig = html.unescape(re.sub(r"\s+", " ", sig))
        if not (
            sig.startswith("pub fn ")
            or sig.startswith("pub const fn ")
            or sig.startswith("fn ")
        ):
            continue

        m_name = re.search(r"(?:fn|const fn)\s+([a-zA-Z0-9_]+)", sig)
        name = m_name.group(1) if m_name else mid.replace("method.", "")

        # Source URL
        m_src = re.search(r'<a class="src" href="([^"]+)">Source</a>', content)
        src = urllib.parse.urljoin(base_url, m_src.group(1)) if m_src else ""

        # Docblock
        m_doc = re.search(
            r'<div class="docblock">([\s\S]*?)(?:</div>|<details)', content
        )
        doc = intelligent_clean(m_doc.group(1)) if m_doc else ""

        is_trait = "trait" in mid or (
            split_idx != -1 and html_text.find(mid) > split_idx
        )
        if is_trait and not include_all:
            continue

        methods.append(
            {
                "lang": "rust",
                "kind": "method",
                "name": name,
                "id": mid,
                "signature": sig,
                "source": src,
                "doc": doc,
                "is_trait": is_trait,
            }
        )
    return methods


# ==============================================================================
# Odin Doc Processing
# ==============================================================================


def resolve_odin_target(target: str) -> tuple[str, str | None]:
    if target.startswith("http://") or target.startswith("https://"):
        return target, None

    clean = target.replace("core:", "core/").replace("::", "/").strip("/")
    parts = clean.split("/")

    entity = None
    if len(parts) >= 2:
        if parts[0] == "core" and len(parts) == 3:
            pkg_path = f"core/{parts[1]}"
            entity = parts[2]
        elif parts[0] == "core":
            pkg_path = clean
        else:
            pkg_path = f"core/{parts[0]}"
            entity = parts[1]
    else:
        pkg_path = f"core/{clean}" if not clean.startswith("core") else clean

    url = f"https://pkg.odin-lang.org/{pkg_path}/"
    return url, entity


def parse_odin_page(html_text: str) -> list[dict]:
    entities = []
    chunks = html_text.split('<div class="pkg-entity">')[1:]

    for c in chunks:
        m_id = re.search(r'<h3 id="([^"]+)">', c)
        if not m_id:
            continue
        name = m_id.group(1)

        m_src = re.search(r'<div class="doc-source"><a href="([^"]+)">', c)
        source_url = m_src.group(1) if m_src else ""

        m_code = re.search(r'<pre class="doc-code">([\s\S]*?)</pre>', c)
        sig = ""
        if m_code:
            raw_sig = m_code.group(1)
            sig = re.sub(r"<[^>]+>", "", raw_sig).strip()
            sig = html.unescape(sig)

        kind = "proc" if ":: proc" in sig else "entity"
        if ":: struct" in sig:
            kind = "struct"
        elif ":: union" in sig:
            kind = "union"
        elif ":: enum" in sig:
            kind = "enum"
        elif ":: distinct" in sig:
            kind = "distinct"
        elif ":: bit_set" in sig:
            kind = "bit_set"

        doc = ""
        m_details = re.search(
            r'<details class="odin-doc-toggle"[^>]*>([\s\S]*?)</details>', c
        )
        if m_details:
            details_content = m_details.group(1)
            if "Related Procedures" not in details_content:
                doc = intelligent_clean(details_content)

        entities.append(
            {
                "lang": "odin",
                "kind": kind,
                "name": name,
                "signature": sig,
                "source": source_url,
                "doc": doc,
            }
        )
    return entities


# ==============================================================================
# Presentation
# ==============================================================================


def print_item(
    item: dict, show_doc: bool = False, show_source: bool = False, indent: str = ""
):
    sig = item.get("signature", item.get("name", ""))
    kind = item.get("kind", "").upper()
    lang = item.get("lang", "")

    tag = f"[{gray(lang)}:{green(kind)}]" if lang else f"[{green(kind)}]"
    print(f"{indent}{tag} {bold(sig)}")

    if show_source and item.get("source"):
        if "github.com" in item["source"]:
            src_label = "GitHub"
        elif "developer.apple.com" in item["source"]:
            src_label = "Apple Docs"
        else:
            src_label = "Source"
        print(f"{indent}  {cyan('↳ ' + src_label)}: {item['source']}")

    if show_doc and item.get("doc"):
        doc_lines = item["doc"].splitlines()
        for dline in doc_lines:
            print(f"{indent}  {gray('│')} {dline}")
        print()


# ==============================================================================
# Compare Mode (Rust, Odin, Swift)
# ==============================================================================


def run_compare(
    query: str,
    rust_target: str,
    odin_target: str,
    swift_target: str,
    show_doc: bool,
    show_source: bool,
    as_json: bool,
    use_curl: bool,
    no_cache: bool,
):
    q_lower = query.lower()

    # Smart defaults based on query domain
    if not rust_target or not odin_target or not swift_target:
        if any(
            k in q_lower
            for k in ["url", "uri", "http", "query", "percent", "component"]
        ):
            rust_target = rust_target or "std::net"
            odin_target = odin_target or "core:net"
            swift_target = swift_target or "URL"
        elif any(
            k in q_lower
            for k in [
                "tcp",
                "udp",
                "socket",
                "net",
                "listen",
                "accept",
                "connect",
                "addr",
                "port",
                "ip",
            ]
        ):
            rust_target = rust_target or "std::net"
            odin_target = odin_target or "core:net"
            swift_target = swift_target or "URL"
        elif any(
            k in q_lower for k in ["file", "dir", "path", "fs", "open", "write", "read"]
        ):
            rust_target = rust_target or "std::fs"
            odin_target = odin_target or "core:os"
            swift_target = swift_target or "FileHandle"
        elif any(k in q_lower for k in ["process", "exec", "fork", "pipe"]):
            rust_target = rust_target or "std::process"
            odin_target = odin_target or "core:os"
            swift_target = swift_target or "Process"
        else:
            rust_target = rust_target or "std::net"
            odin_target = odin_target or "core:net"
            swift_target = swift_target or "URL"

    q_re = re.compile(re.escape(query), re.IGNORECASE)

    # 1. Fetch Odin
    odin_items = []
    odin_url, _ = resolve_odin_target(odin_target)
    try:
        odin_html = fetch_url(odin_url, use_curl=use_curl, no_cache=no_cache)
        odin_items = parse_odin_page(odin_html)
    except Exception as e:
        print(f"Warning: Odin fetch failed: {e}", file=sys.stderr)

    # 2. Fetch Rust
    rust_items = []
    rust_url = resolve_rust_url(rust_target, use_curl=use_curl, no_cache=no_cache)
    try:
        rust_html = fetch_url(rust_url, use_curl=use_curl, no_cache=no_cache)
        if rust_url.endswith("index.html"):
            mod_items = parse_rust_module(rust_html, rust_url)
            rust_items.extend(mod_items)
            for m in mod_items:
                if query.lower() in m["name"].lower() or any(
                    k in m["name"].lower() for k in ["stream", "listener", "socket"]
                ):
                    try:
                        sub_html = fetch_url(
                            m["source"], use_curl=use_curl, no_cache=no_cache
                        )
                        methods = parse_rust_methods(sub_html, m["source"])
                        for met in methods:
                            met["signature"] = f"{m['name']}::{met['signature']}"
                        rust_items.extend(methods)
                    except Exception:
                        pass
        else:
            rust_items = parse_rust_methods(rust_html, rust_url)
    except Exception as e:
        print(f"Warning: Rust fetch failed: {e}", file=sys.stderr)

    # 3. Fetch Swift Foundation
    swift_items = []
    swift_json_url, swift_doc_url, _ = resolve_swift_target(swift_target)
    try:
        swift_content = fetch_url(swift_json_url, use_curl=use_curl, no_cache=no_cache)
        swift_json = json.loads(swift_content)
        swift_items = parse_swift_docc(swift_json, swift_doc_url)
    except Exception as e:
        print(f"Warning: Swift fetch failed: {e}", file=sys.stderr)

    matched_rust = [
        it
        for it in rust_items
        if q_re.search(it.get("name", ""))
        or q_re.search(it.get("signature", ""))
        or q_re.search(it.get("doc", ""))
    ]
    matched_odin = [
        it
        for it in odin_items
        if q_re.search(it.get("name", ""))
        or q_re.search(it.get("signature", ""))
        or q_re.search(it.get("doc", ""))
    ]
    matched_swift = [
        it
        for it in swift_items
        if q_re.search(it.get("name", ""))
        or q_re.search(it.get("signature", ""))
        or q_re.search(it.get("doc", ""))
    ]

    if as_json:
        out = {
            "query": query,
            "rust": {"target": rust_target, "url": rust_url, "matches": matched_rust},
            "odin": {"target": odin_target, "url": odin_url, "matches": matched_odin},
            "swift": {
                "target": swift_target,
                "url": swift_doc_url,
                "matches": matched_swift,
            },
        }
        print(json.dumps(out, indent=2))
        return

    print(bold(f"=== API Comparison for '{query}' ==="))
    print(f"Rust  : {cyan(rust_target)} ({gray(rust_url)})")
    print(f"Odin  : {cyan(odin_target)} ({gray(odin_url)})")
    print(f"Swift : {cyan(swift_target)} ({gray(swift_doc_url)})\n")

    print(bold(f"── Rust Matches ({len(matched_rust)}) ──"))
    if not matched_rust:
        print(gray("  (No direct matches found)"))
    for it in matched_rust[:12]:
        print_item(it, show_doc=show_doc, show_source=show_source, indent="  ")

    print(bold(f"\n── Odin Matches ({len(matched_odin)}) ──"))
    if not matched_odin:
        print(gray("  (No direct matches found)"))
    for it in matched_odin[:12]:
        print_item(it, show_doc=show_doc, show_source=show_source, indent="  ")

    print(bold(f"\n── Swift Foundation Matches ({len(matched_swift)}) ──"))
    if not matched_swift:
        print(gray("  (No direct matches found)"))
    for it in matched_swift[:12]:
        print_item(it, show_doc=show_doc, show_source=show_source, indent="  ")


# ==============================================================================
# Language Detection & CLI Driver
# ==============================================================================


def detect_lang(args_list: list[str]) -> tuple[str, list[str]]:
    if not args_list:
        return "help", []

    first = args_list[0].lower()
    if first in ("rust", "odin", "swift", "apple", "foundation", "compare", "help"):
        mode = "swift" if first in ("apple", "foundation") else first
        return mode, args_list[1:]

    target = args_list[0]
    # Swift / Foundation heuristics
    if (
        target.startswith("swift:")
        or target.startswith("apple:")
        or target.startswith("Foundation.")
        or target.startswith("foundation/")
        or "developer.apple.com" in target
        or target
        in (
            "URL",
            "URLComponents",
            "FileHandle",
            "Data",
            "Process",
            "FileManager",
            "Bundle",
        )
    ):
        return "swift", args_list

    # Odin heuristics
    if (
        target.startswith("core:")
        or target.startswith("core/")
        or "odin-lang.org" in target
    ):
        return "odin", args_list

    # Rust heuristics
    if (
        target.startswith("std::")
        or target.startswith("alloc::")
        or target.startswith("core::")
        or "rust-lang.org" in target
    ):
        return "rust", args_list

    if "::" in target:
        return "rust", args_list
    if ":" in target:
        return "odin", args_list

    return "rust", args_list


def main():
    raw_args = sys.argv[1:]
    mode, remaining_args = detect_lang(raw_args)

    if mode == "help" or (not remaining_args and mode != "compare"):
        print(__doc__.strip())
        sys.exit(0)

    parser = argparse.ArgumentParser(
        description="Query Rust, Odin & Swift Foundation documentation, signatures, and source links.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__,
    )

    if mode == "compare":
        parser.add_argument(
            "query", help="Keyword or concept to compare (e.g. url, tcp, read, socket)"
        )
        parser.add_argument(
            "rust_target", nargs="?", default="", help="Rust target (e.g. std::net)"
        )
        parser.add_argument(
            "odin_target", nargs="?", default="", help="Odin target (e.g. core:net)"
        )
        parser.add_argument(
            "swift_target",
            nargs="?",
            default="",
            help="Swift target (e.g. URL, FileHandle)",
        )
    else:
        parser.add_argument(
            "target",
            help="Target module, type, or function (e.g. URL, core:net, std::net::TcpStream)",
        )

    parser.add_argument(
        "-d", "--doc", action="store_true", help="Display docstrings/comments"
    )
    parser.add_argument(
        "-s",
        "--source",
        action="store_true",
        help="Display source code or documentation URLs",
    )
    parser.add_argument("-f", "--filter", help="Regex or substring filter")
    parser.add_argument(
        "-p",
        "--procs",
        action="store_true",
        help="Only show procedures/functions/methods",
    )
    parser.add_argument(
        "-t",
        "--types",
        action="store_true",
        help="Only show types/structs/unions/enums/classes",
    )
    parser.add_argument(
        "-a", "--all", action="store_true", help="Include trait implementations (Rust)"
    )
    parser.add_argument("--json", action="store_true", help="Output results as JSON")
    parser.add_argument(
        "--url", action="store_true", help="Print resolved documentation URL only"
    )
    parser.add_argument("--raw", action="store_true", help="Print raw fetched content")
    parser.add_argument(
        "--curl", action="store_true", help="Use curl subprocess instead of urllib"
    )
    parser.add_argument(
        "--no-cache", action="store_true", help="Bypass local disk cache"
    )

    args = parser.parse_args(remaining_args)

    if mode == "compare":
        run_compare(
            query=args.query,
            rust_target=args.rust_target,
            odin_target=args.odin_target,
            swift_target=args.swift_target,
            show_doc=args.doc,
            show_source=args.source,
            as_json=args.json,
            use_curl=args.curl,
            no_cache=args.no_cache,
        )
        return

    def compile_filter(pattern: str | None) -> re.Pattern | None:
        if not pattern:
            return None
        try:
            return re.compile(pattern, re.IGNORECASE)
        except re.error:
            return re.compile(re.escape(pattern), re.IGNORECASE)

    filter_re = compile_filter(args.filter)

    # Swift / Foundation Mode
    if mode == "swift":
        json_url, doc_url, path_filter = resolve_swift_target(args.target)
        if args.url:
            print(doc_url)
            return

        content = fetch_url(json_url, use_curl=args.curl, no_cache=args.no_cache)
        if args.raw:
            sys.stdout.write(content)
            return

        doc_json = json.loads(content)
        items = parse_swift_docc(doc_json, doc_url)

        if path_filter:
            items = [
                it for it in items if path_filter.lower() in it.get("name", "").lower()
            ]
            if not args.doc:
                args.doc = True
            if not args.source:
                args.source = True

        if filter_re:
            items = [
                it
                for it in items
                if filter_re.search(it.get("name", ""))
                or filter_re.search(it.get("signature", ""))
                or filter_re.search(it.get("doc", ""))
            ]

        if args.procs:
            items = [
                it
                for it in items
                if any(
                    k in it.get("kind", "")
                    for k in ("method", "func", "initializer", "init")
                )
            ]
        elif args.types:
            items = [
                it
                for it in items
                if any(
                    k in it.get("kind", "")
                    for k in (
                        "structure",
                        "struct",
                        "class",
                        "protocol",
                        "enum",
                        "type",
                    )
                )
            ]

        if args.json:
            out = {
                "lang": "swift",
                "target": args.target,
                "url": doc_url,
                "count": len(items),
                "items": items,
            }
            print(json.dumps(out, indent=2))
        else:
            for it in items:
                print_item(it, show_doc=args.doc, show_source=args.source)
        return

    # Odin Mode
    if mode == "odin":
        url, entity_filter = resolve_odin_target(args.target)
        if args.url:
            print(url)
            return

        html_content = fetch_url(url, use_curl=args.curl, no_cache=args.no_cache)
        if args.raw:
            sys.stdout.write(html_content)
            return

        items = parse_odin_page(html_content)

        if entity_filter:
            items = [it for it in items if it["name"].lower() == entity_filter.lower()]
            if not args.doc:
                args.doc = True
            if not args.source:
                args.source = True

        if filter_re:
            items = [
                it
                for it in items
                if filter_re.search(it["name"])
                or filter_re.search(it["signature"])
                or filter_re.search(it["doc"])
            ]

        if args.procs:
            items = [it for it in items if it["kind"] == "proc"]
        elif args.types:
            items = [it for it in items if it["kind"] != "proc"]

        if args.json:
            out = {
                "lang": "odin",
                "target": args.target,
                "url": url,
                "count": len(items),
                "items": items,
            }
            print(json.dumps(out, indent=2))
        else:
            for it in items:
                print_item(it, show_doc=args.doc, show_source=args.source)
        return

    # Rust Mode
    if mode == "rust":
        url = resolve_rust_url(args.target, use_curl=args.curl, no_cache=args.no_cache)
        if args.url:
            print(url)
            return

        html_content = fetch_url(url, use_curl=args.curl, no_cache=args.no_cache)
        if args.raw:
            sys.stdout.write(html_content)
            return

        is_mod = url.endswith("index.html")
        items = []

        if is_mod or args.types:
            items = parse_rust_module(html_content, url)
        else:
            items = parse_rust_methods(html_content, url, include_all=args.all)

        if filter_re:
            items = [
                it
                for it in items
                if filter_re.search(it.get("name", ""))
                or filter_re.search(it.get("signature", ""))
                or filter_re.search(it.get("doc", ""))
            ]

        if args.procs:
            items = [it for it in items if it.get("kind") in ("fn", "method")]
        elif args.types and not is_mod:
            items = [it for it in items if it.get("kind") not in ("fn", "method")]

        if args.json:
            out = {
                "lang": "rust",
                "target": args.target,
                "url": url,
                "count": len(items),
                "items": items,
            }
            print(json.dumps(out, indent=2))
        else:
            for it in items:
                print_item(it, show_doc=args.doc, show_source=args.source)


if __name__ == "__main__":
    main()
