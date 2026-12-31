#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
# Labwc pipe-menu helper: emits <openbox_pipe_menu> for one submenu
# (games|emulators|accessories|multimedia|system|settings) built from
# the upstream labwc-menu-generator output plus direct .desktop
# parsing for the Emulators category.  Only installed applications
# are listed (Hidden/NoDisplay/TryExec honoured; no dead links).
import glob
import os
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape

MODE = sys.argv[1] if len(sys.argv) > 1 else "games"
LABELS = {
    "games": "Games",
    "graphics": "Graphics",
    "emulators": "Emulators",
    "accessories": "Accessories",
    "multimedia": "Multimedia",
    "system": "System",
    "settings": "Settings",
}
GEN_ID = {
    "games": "Games",
    "accessories": "Accessories",
    "multimedia": "Multimedia",
    "system": "System",
    "settings": "Settings",
}


def generator_menus():
    env = dict(os.environ)
    env["LANG"] = "C.UTF-8"
    out = subprocess.run(
        ["labwc-menu-generator", "-p", "-n", "-I"],
        capture_output=True, text=True, env=env,
    ).stdout
    i = out.find("<openbox_pipe_menu>")
    if i >= 0:
        out = out[i:]
    try:
        root = ET.fromstring(out)
    except ET.ParseError:
        return {}
    menus = {}
    for m in root.iter("menu"):
        mid = m.get("id")
        if mid:
            menus[mid] = m
    return menus


def item_xml(label, command, icon=None):
    icon_attr = f' icon="{escape(icon, {chr(34): "&quot;"})}"' if icon else ""
    return (
        f'    <item label="{escape(label, {chr(34): "&quot;"})}"{icon_attr}>\n'
        f'      <action name="Execute"><command>{escape(command)}</command></action>\n'
        f'    </item>'
    )


def menu_items_xml(menu_el):
    parts = []
    for item in menu_el.iter("item"):
        cmd_el = item.find(".//command")
        if cmd_el is None or not (cmd_el.text or "").strip():
            continue
        parts.append(item_xml(item.get("label", "?"), cmd_el.text.strip(), item.get("icon")))
    return parts


def parse_desktop(path):
    data = {}
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            in_main = False
            for line in f:
                line = line.strip()
                if line.startswith("["):
                    in_main = line == "[Desktop Entry]"
                    continue
                if in_main and "=" in line:
                    k, v = line.split("=", 1)
                    data[k.strip()] = v.strip()
    except OSError:
        return None
    return data


def clean_exec(exec_line):
    tokens = [t for t in exec_line.split() if not re.fullmatch(r"%[fFuUick]", t)]
    return " ".join(tokens).strip()


def emulator_items():
    items = []
    seen = set()
    paths = sorted(glob.glob("/usr/share/applications/*.desktop"))
    paths += sorted(glob.glob(os.path.expanduser("~/.local/share/applications/*.desktop")))
    for path in paths:
        d = parse_desktop(path)
        if not d:
            continue
        if d.get("Hidden") == "true" or d.get("NoDisplay") == "true":
            continue
        cats = d.get("Categories", "")
        if "Emulator" not in cats:
            continue
        tryexec = d.get("TryExec", "")
        if tryexec and not shutil.which(tryexec):
            continue
        exe = clean_exec(d.get("Exec", ""))
        if not exe:
            continue
        dedup = exe.split()[0]
        if dedup in seen:
            continue
        seen.add(dedup)
        arch = ""
        if "*.desktop" in path:
            arch = ""
        items.append(item_xml(d.get("Name", "?"), exe, d.get("Icon")))
    return items


T7G_DIR = os.environ.get("T7G_APPS_DIR", "/usr/share/applications/t7g")
T7G_CATEGORY = "X-T7G-Category"


def t7g_items(category, exclude=None):
    """Items from the read-only test-profile .desktop directory.

    Entries are registered only when they are visible and their launcher
    exists; missing/undiscovered applications must not appear in the menu.
    """
    items = []
    seen = set()
    exclude = exclude or set()
    for path in sorted(glob.glob(os.path.join(T7G_DIR, "*.desktop"))):
        d = parse_desktop(path)
        if not d:
            continue
        if d.get("Hidden") == "true" or d.get("NoDisplay") == "true":
            continue
        if d.get(T7G_CATEGORY) != category:
            continue
        exe = clean_exec(d.get("Exec", ""))
        if not exe:
            continue
        tryexec = d.get("TryExec", "")
        if tryexec:
            if not (shutil.which(tryexec) or os.path.exists(tryexec)):
                continue
        else:
            first = exe.split()[0]
            if not (shutil.which(first) or os.path.exists(first)):
                continue
        dedup = exe.split()[0]
        if dedup in seen or exe in exclude:
            continue
        seen.add(dedup)
        items.append(item_xml(d.get("Name", "?"), exe, d.get("Icon")))
    return items


def static_item(label, command, icon=None):
    return item_xml(label, command, icon)


TERMINAL = os.environ.get("LABWC_TERMINAL") or next(
    (t for t in ("xfce4-terminal", "weston-terminal") if shutil.which(t)), ""
)


def terminal_command(*args):
    """Wayland-native terminal command.

    DISPLAY is unset so the terminal cannot fall back to Xwayland and
    GDK_BACKEND=wayland forces the native backend.  labwc exports the
    actual compositor socket to its children, so the socket name is not
    hardcoded here.
    """
    if not TERMINAL:
        return "true"
    prefix = "env -u DISPLAY GDK_BACKEND=wayland"
    if TERMINAL == "xfce4-terminal":
        cmd = f"{prefix} {TERMINAL} --disable-server"
    else:
        cmd = f"{prefix} {TERMINAL}"
    if args:
        cmd += " " + " ".join(args)
    return cmd


def wrap_terminal_commands(xml):
    """Wrap terminal commands that came from .desktop Exec lines."""

    def repl(m):
        cmd = m.group(1)
        toks = cmd.split()
        if not toks:
            return m.group(0)
        if toks[0] == "env" and "-u" in toks and "GDK_BACKEND=wayland" in toks:
            return m.group(0)
        exe = toks[0]
        terminal = None
        if exe == "env":
            terminal = next(
                (t for t in toks[1:]
                 if t.endswith("xfce4-terminal") or t.endswith("weston-terminal")),
                None,
            )
        elif exe.endswith("xfce4-terminal") or exe.endswith("weston-terminal"):
            terminal = exe
        if not terminal:
            return m.group(0)
        if terminal.endswith("xfce4-terminal") and "--disable-server" not in toks:
            cmd = cmd.replace(terminal, terminal + " --disable-server", 1)
        return f"<command>env -u DISPLAY GDK_BACKEND=wayland {cmd}</command>"

    return re.sub(r"<command>(.*?)</command>", repl, xml, flags=re.S)


def full_menu_xml():
    """Emit the complete root menu.xml (static items + embedded
    generator category submenus).  Used at session start instead of
    labwc pipe menus, whose spawning proved unreliable in 0.8.3."""
    menus = generator_menus()
    out = ['<?xml version="1.0" encoding="UTF-8"?>', "<openbox_menu>", '  <menu id="root-menu">']
    out.append(static_item("Terminal", terminal_command(), "utilities-terminal"))
    out.append(static_item("Files", "thunar", "org.xfce.filemanager"))
    if shutil.which("chromium"):
        out.append(static_item("Web Browser", "chromium", "chromium"))
    # Games (generator Games items + conditional launchers)
    games_items = []
    if shutil.which("steam"):
        games_items.append(static_item("Steam", "steam", "steam"))
    wine = shutil.which("wine") or shutil.which("wine64")
    if wine:
        games_items.append(static_item("Wine Applications", f"{wine}cfg", "wine"))
    if "Games" in menus:
        games_items += menu_items_xml(menus["Games"])
        _games_cmds = set()
        for _it in menus["Games"].iter("item"):
            _c = _it.find(".//command")
            if _c is not None and _c.text:
                _games_cmds.add(_c.text.strip())
    else:
        _games_cmds = set()
    games_items.extend(t7g_items("Games", exclude=_games_cmds))
    if shutil.which("gamepad_tester"):
        games_items.append(static_item("Gamepad Test", "gamepad_tester", "input-gaming"))
    if games_items:
        out.append('    <menu id="games" label="Games">')
        out += ["    " + i.replace("\n", "\n    ") for i in games_items]
        out.append("    </menu>")
    t7g_graphics = t7g_items("Graphics Tests")
    if t7g_graphics:
        out.append('    <menu id="graphics" label="Graphics">')
        out += ["    " + i.replace("\n", "\n    ") for i in t7g_graphics]
        out.append("    </menu>")
    # Emulators (direct .desktop scan; omit submenu when empty)
    emu_items = emulator_items()
    if emu_items:
        out.append('    <menu id="emulators" label="Emulators">')
        out += ["    " + i.replace("\n", "\n    ") for i in emu_items]
        out.append("    </menu>")
    for mode, gen_id, label in [
        ("accessories", "Accessories", "Accessories"),
        ("multimedia", "Multimedia", "Multimedia"),
        ("system", "System", "System"),
        ("settings", "Settings", "Settings"),
    ]:
        if gen_id not in menus:
            continue
        items = menu_items_xml(menus[gen_id])
        if mode == "system":
            web_port = os.environ.get("LVI_CSRF_WEB_PORT", "47990")
            items.append(static_item("Sunshine Web UI",
                                     f"chromium --no-sandbox --disable-gpu --no-first-run https://127.0.0.1:{web_port}/",
                                     "dev.lizardbyte.app.Sunshine"))
            if TERMINAL == "xfce4-terminal":
                diag = terminal_command("-e", "/usr/local/bin/vinput-diagnostics")
            else:
                diag = terminal_command("--shell=/usr/local/bin/vinput-diagnostics")
            items.append(static_item("System Diagnostics", diag, "utilities-terminal"))
        if not items:
            continue
        out.append(f'    <menu id="{mode}" label="{label}">')
        out += ["    " + i.replace("\n", "\n    ") for i in items]
        out.append("    </menu>")
    out.append("    <separator/>")
    # NOTE: labwc's built-in client-list-combined-menu already exists;
    # redeclaring it errors ("menu id ... already exists") and a
    # ShowMenu action inside a menu item is invalid in labwc.  Window
    # switching is covered by the default Alt+Tab keybinds instead.
    out.append(static_item("Reconfigure", "labwc -r") if False else
               '    <item label="Reconfigure">\n      <action name="Reconfigure"/>\n    </item>')
    out.append("  </menu>")
    out.append("</openbox_menu>")
    return wrap_terminal_commands("\n".join(out) + "\n")


def main():
    if MODE == "full":
        sys.stdout.write(full_menu_xml())
        return
    label = LABELS.get(MODE, MODE)
    items = []
    menus = generator_menus()
    if MODE == "graphics":
        items = t7g_items("Graphics Tests")
        if not items:
            items = [item_xml("No graphics tests installed", "true")]
    elif MODE == "emulators":
        items = emulator_items()
        if not items:
            items = [item_xml("No emulators installed", "true")]
    else:
        gen_id = GEN_ID.get(MODE)
        if gen_id and gen_id in menus:
            items = menu_items_xml(menus[gen_id])
        if MODE == "games":
            # Conditional static launchers first (only when installed).
            if shutil.which("steam"):
                items.insert(0, item_xml("Steam", "steam", "steam"))
            if shutil.which("wine") or shutil.which("wine64"):
                wine = shutil.which("wine") or shutil.which("wine64")
                items.insert(1 if items and "Steam" in items[0] else 0,
                             item_xml("Wine Applications", f"{wine}cfg", "wine"))
            if shutil.which("gamepad_tester"):
                items.append(item_xml("Gamepad Test", "gamepad_tester", "input-gaming"))
    out = ['<openbox_pipe_menu>', f'  <menu id="{MODE}" label="{escape(label)}">']
    out += items
    out += ['  </menu>', '</openbox_pipe_menu>']
    sys.stdout.write(wrap_terminal_commands("\n".join(out) + "\n"))


if __name__ == "__main__":
    main()
