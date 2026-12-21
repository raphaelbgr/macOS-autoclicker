#!/usr/bin/env python3
"""Fail when an interactive SwiftUI control has no `.help(` tooltip.

Usage:
    check-tooltips.py DIR_OR_FILE [DIR_OR_FILE ...]
    check-tooltips.py --self-test

A control is a Button, Toggle, Picker, Slider, Stepper, TextField,
SecureField, Menu, Link, DatePicker, ColorPicker or HelpLink construct (or one
of the project's own button wrappers listed in CUSTOM_CONTROLS). Its construct
plus the chain of modifiers that follows it must contain `.help(`.

Exemptions:
  * `// tooltip-exempt: <reason>` on the control's first line, on the line
    above it, or anywhere inside its construct/modifier chain. Use only where
    macOS genuinely shows no tooltip (alert and confirmation-dialog buttons).
  * Controls lexically inside a `CommandGroup`, `CommandMenu` or `.commands`
    block are menu-bar items. They are not views with a hover area, so they
    are skipped and counted separately (printed on the `info:` line).
    Context-menu items are NOT skipped.

Output: one `file:line control` line per miss, then `TOOLTIPS_OK checked=<n>`
or `TOOLTIPS_FAIL missing=<n>`. Exit status is nonzero on failure.
"""
import os
import re
import sys

CONTROLS = ["Button", "Toggle", "Picker", "Slider", "Stepper", "TextField",
            "SecureField", "Menu", "Link", "DatePicker", "ColorPicker",
            "HelpLink"]
# Third-party and project controls that are checked like the built-in ones.
# (Project wrappers such as HelpButton and MainEmptyState draw their own Button
# with a `.help(...)` from a tooltip parameter, so the Button inside is checked.)
CUSTOM_CONTROLS = ["KeyboardShortcuts.Recorder"]
MENU_CONTAINERS = ["CommandGroup", "CommandMenu", "commands"]

EXEMPT_RE = re.compile(r"//\s*tooltip-exempt:\s*\S")
IDENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


def mask(src):
    """Return src with comment text and string contents blanked (same length,
    newlines kept) so brace/paren matching and keyword search ignore them."""
    out = list(src)
    n = len(src)

    def blank(a, b):
        for k in range(a, b):
            if out[k] != "\n":
                out[k] = " "

    def string(i):
        """src[i] is the opening quote. Returns index after the closing quote."""
        triple = src.startswith('"""', i)
        j = i + (3 if triple else 1)
        start = j
        while j < n:
            c = src[j]
            if c == "\\" and j + 1 < n:
                if src[j + 1] == "(":
                    # interpolation: skip balanced parens, honouring nested strings
                    depth, k = 1, j + 2
                    while k < n and depth:
                        ck = src[k]
                        if ck == '"':
                            k = string(k)
                            continue
                        depth += (ck == "(") - (ck == ")")
                        k += 1
                    blank(j, k)
                    j = k
                    continue
                blank(j, j + 2)
                j += 2
                continue
            if triple and src.startswith('"""', j):
                blank(start, j)
                return j + 3
            if not triple and c == '"':
                blank(start, j)
                return j + 1
            if not triple and c == "\n":
                return j
            if c != "\n":
                out[j] = " "
            j += 1
        return j

    i = 0
    while i < n:
        c = src[i]
        if c == "/" and i + 1 < n and src[i + 1] == "/":
            j = src.find("\n", i)
            j = n if j < 0 else j
            blank(i, j)
            i = j
        elif c == "/" and i + 1 < n and src[i + 1] == "*":
            j = src.find("*/", i + 2)
            j = n if j < 0 else j + 2
            blank(i, j)
            i = j
        elif c == '"':
            i = string(i)
        else:
            i += 1
    return "".join(out)


def match_close(m, i, open_c, close_c):
    """m[i] == open_c. Return index just after the matching close_c."""
    depth, n = 0, len(m)
    while i < n:
        if m[i] == open_c:
            depth += 1
        elif m[i] == close_c:
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    return n


def skip_ws(m, i):
    while i < len(m) and m[i] in " \t\r\n":
        i += 1
    return i


def construct_end(m, i):
    """i is just after the control's name. Consume `(args)` and any trailing
    closures (including labelled ones such as `label: { }`)."""
    n = len(m)
    j = i
    if j < n and m[j] == "(":
        j = match_close(m, j, "(", ")")
    while True:
        k = skip_ws(m, j)
        if k < n and m[k] == "{":
            j = match_close(m, k, "{", "}")
            continue
        lab = IDENT.match(m, k)
        if lab and m.startswith(":", lab.end()) and skip_ws(m, lab.end() + 1) < n \
                and m[skip_ws(m, lab.end() + 1)] == "{":
            j = match_close(m, skip_ws(m, lab.end() + 1), "{", "}")
            continue
        return j


def modifier_chain_end(m, i):
    """Consume `.modifier(args) { closure }` links that follow the construct."""
    n = len(m)
    j = i
    while True:
        k = skip_ws(m, j)
        if k + 1 < n and m[k] == "." and (m[k + 1].isalpha() or m[k + 1] == "_"):
            ident = IDENT.match(m, k + 1)
            e = ident.end()
            if e < n and m[e] == "(":
                e = match_close(m, e, "(", ")")
            while True:
                t = skip_ws(m, e)
                if t < n and m[t] == "{" and m[k:e].lstrip(".").split("(")[0] != "":
                    e = match_close(m, t, "{", "}")
                else:
                    break
            j = e
        else:
            return j


def menu_ranges(m):
    ranges = []
    for name in MENU_CONTAINERS:
        for hit in re.finditer(r"(?<![A-Za-z0-9_])" + name + r"(?![A-Za-z0-9_])", m):
            k = skip_ws(m, hit.end())
            if k < len(m) and m[k] == "(":
                k = skip_ws(m, match_close(m, k, "(", ")"))
            if k < len(m) and m[k] == "{":
                ranges.append((k, match_close(m, k, "{", "}")))
    return ranges


def scan_text(src, label):
    """Return (checked, misses[(line, name)], exempted, menu_skipped)."""
    m = mask(src)
    lines = src.split("\n")
    menus = menu_ranges(m)
    names = CONTROLS + CUSTOM_CONTROLS
    pat = re.compile(r"(?<![A-Za-z0-9_.])(" + "|".join(re.escape(x) for x in names)
                     + r")(?![A-Za-z0-9_])\s*[({]")
    checked, misses, exempted, menu_skipped = 0, [], 0, 0
    for hit in pat.finditer(m):
        start = hit.start(1)
        # a declaration (`struct Button`, `func Button`) is not a use
        before = m[max(0, start - 12):start].split()
        if before and before[-1] in ("struct", "class", "enum", "func", "extension", "typealias"):
            continue
        if any(a < start < b for a, b in menus):
            menu_skipped += 1
            continue
        line_no = m.count("\n", 0, start) + 1
        cend = construct_end(m, hit.end(1))
        end = modifier_chain_end(m, cend)
        checked += 1
        if ".help(" in m[start:end]:
            continue
        end_line = m.count("\n", 0, end) + 1
        window = lines[max(0, line_no - 2):end_line]
        if any(EXEMPT_RE.search(l) for l in window):
            exempted += 1
            continue
        misses.append((line_no, hit.group(1)))
    return checked, misses, exempted, menu_skipped


FIXTURE_MISS = """
struct A: View {
    var body: some View {
        Button("Go") { run() }
            .buttonStyle(.bordered)
    }
}
"""
FIXTURE_HELPED = """
struct B: View {
    var body: some View {
        Toggle("On", isOn: $on)
            .toggleStyle(.switch)
            .help("Turns it on")
        Button { run() } label: { Text("Go") }
            .help("Go")
    }
}
"""
FIXTURE_MENU = """
struct D: Scene {
    var body: some Scene {
        WindowGroup { Text("x") }
            .commands {
                CommandGroup(replacing: .help) {
                    Button("Docs") { open() }
                }
            }
    }
}
"""
FIXTURE_RECORDER = """
struct E: View {
    var body: some View {
        KeyboardShortcuts.Recorder("Toggle:", name: .toggle)
    }
}
"""
FIXTURE_EXEMPT = """
struct C: View {
    var body: some View {
        // tooltip-exempt: dialog buttons never show tooltips on macOS
        Button("OK") { run() }
    }
}
"""


def self_test():
    ok = True
    c, miss, ex, _ = scan_text(FIXTURE_MISS, "miss")
    print("fixture planted-miss: checked=%d misses=%d" % (c, len(miss)))
    ok &= (c == 1 and len(miss) == 1)
    c, miss, ex, _ = scan_text(FIXTURE_HELPED, "helped")
    print("fixture helped: checked=%d misses=%d" % (c, len(miss)))
    ok &= (c == 2 and len(miss) == 0)
    c, miss, ex, _ = scan_text(FIXTURE_EXEMPT, "exempt")
    print("fixture exempt: checked=%d misses=%d exempted=%d" % (c, len(miss), ex))
    ok &= (c == 1 and len(miss) == 0 and ex == 1)
    c, miss, ex, ms = scan_text(FIXTURE_MENU, "menu")
    print("fixture menu-bar: checked=%d misses=%d menu-skipped=%d" % (c, len(miss), ms))
    ok &= (c == 0 and len(miss) == 0 and ms == 1)
    c, miss, ex, _ = scan_text(FIXTURE_RECORDER, "recorder")
    print("fixture recorder-miss: checked=%d misses=%d" % (c, len(miss)))
    ok &= (c == 1 and len(miss) == 1)
    print("SELFTEST_OK" if ok else "SELFTEST_FAIL")
    return 0 if ok else 1


def swift_files(paths):
    for p in paths:
        if os.path.isfile(p):
            yield p
            continue
        for root, _, files in os.walk(p):
            for f in sorted(files):
                if f.endswith(".swift"):
                    yield os.path.join(root, f)


def main(argv):
    if "--self-test" in argv:
        return self_test()
    paths = [a for a in argv if not a.startswith("--")]
    if not paths:
        print(__doc__)
        return 2
    total, missing, exempted, skipped = 0, 0, 0, 0
    for path in sorted(swift_files(paths)):
        with open(path, encoding="utf-8") as fh:
            src = fh.read()
        c, misses, ex, ms = scan_text(src, path)
        total += c
        exempted += ex
        skipped += ms
        for line_no, name in misses:
            print("%s:%d %s" % (path, line_no, name))
        missing += len(misses)
    print("info: exempt=%d menu-items-skipped=%d" % (exempted, skipped))
    if missing:
        print("TOOLTIPS_FAIL missing=%d" % missing)
        return 1
    print("TOOLTIPS_OK checked=%d" % total)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
