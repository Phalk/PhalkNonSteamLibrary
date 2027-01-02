"""Edit a non-Steam shortcut's play time while Steam is closed.

Usage: edit_playtime.py <steam_path> <account> <appid> [game name]
"""
import ctypes
import os
import re
import shutil
import subprocess
import sys
import time
import tkinter as tk
from datetime import datetime
from tkinter import messagebox

BG, INPUT, BUTTON, LABEL, TEXT = "#171d25", "#282d36", "#474c58", "#b0b4ba", "#dfe3e6"
FONT = ("Segoe UI", 11)
DATE = "%d/%m/%Y %H:%M"
TOKEN = re.compile(r'"((?:\\.|[^"\\])*)"|([{}])')
APPS = ["userlocalconfigstore", "software", "valve", "steam", "apps"]

steam, account, appid = sys.argv[1], sys.argv[2], int(sys.argv[3])
name = sys.argv[4] if len(sys.argv) > 4 else str(appid)
key = str(appid - 2**32)
exe = os.path.join(steam, "steam.exe")
vdf = os.path.join(steam, "userdata", account, "config", "localconfig.vdf")


def read():
    with open(vdf, encoding="utf-8", errors="surrogateescape", newline="") as f:
        return f.read()


def find(data):
    """Return (game block open, game block close, apps block close)."""
    stack, last, start = [], None, None
    for match in TOKEN.finditer(data):
        word, brace = match.groups()
        if word is not None:
            last = word.lower()
        elif brace == "{":
            stack.append(last)
            if stack == APPS + [key]:
                start = match.start()
        else:
            if stack == APPS + [key]:
                return start, match.start(), None
            if stack == APPS:
                return None, None, match.start()
            stack.pop()
    raise ValueError("Steam apps section not found in localconfig.vdf.")


def get(block, field):
    match = re.search(r'"%s"\s+"(\d+)"' % field, block, re.I)
    return int(match.group(1)) if match else 0


def shortcut_last_played():
    path = os.path.join(steam, "userdata", account, "config", "shortcuts.vdf")
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError:
        return 0
    lower = data.lower()
    pos = lower.find(b"\x02appid\x00")
    while pos >= 0:
        following = lower.find(b"\x02appid\x00", pos + 11)
        if int.from_bytes(data[pos + 7:pos + 11], "little") == appid:
            tag = b"\x02lastplaytime\x00"
            at = lower.find(tag, pos, following if following >= 0 else len(data))
            if at < 0:
                return 0
            return int.from_bytes(data[at + len(tag):at + len(tag) + 4], "little")
        pos = following
    return 0


def update(data, values):
    start, end, apps_end = find(data)
    nl = "\r\n" if "\r\n" in data else "\n"
    if start is None:
        pos = data.rfind("\n", 0, apps_end) + 1
        indent = data[pos:apps_end] + "\t"
        entry = f'{indent}"{key}"{nl}{indent}{{{nl}'
        entry += "".join(f'{indent}\t"{k}"\t\t"{v}"{nl}' for k, v in values.items())
        return data[:pos] + entry + indent + "}" + nl + data[pos:]
    block = data[start:end]
    for field, value in values.items():
        block, count = re.subn(r'("%s"\s+")\d+(")' % field,
                               lambda m: m.group(1) + str(value) + m.group(2),
                               block, count=1, flags=re.I)
        if not count:
            cut = block.rfind("\n") + 1
            indent = block[cut:] + "\t"
            block = block[:cut] + f'{indent}"{field}"\t\t"{value}"{nl}' + block[cut:]
    return data[:start] + block + data[end:]


def steam_running():
    out = subprocess.run(["tasklist", "/FI", "IMAGENAME eq steam.exe", "/NH"],
                         capture_output=True, creationflags=subprocess.CREATE_NO_WINDOW)
    return b"steam.exe" in out.stdout.lower()


def write(values):
    data = read()
    updated = update(data, values)
    shutil.copy2(vdf, vdf + ".phalk-backup")
    with open(vdf + ".phalk-tmp", "w", encoding="utf-8",
              errors="surrogateescape", newline="") as f:
        f.write(updated)
    os.replace(vdf + ".phalk-tmp", vdf)


def save():
    try:
        minutes = int(entries[0].get())
        recent = int(entries[1].get())
        text = entries[2].get().strip()
        last = int(datetime.strptime(text, DATE).timestamp()) if text else 0
        if not all(0 <= n <= 2147483647 for n in (minutes, recent, last)):
            raise ValueError
    except (ValueError, OverflowError, OSError):
        messagebox.showerror("Play time", "Use whole minutes and dd/mm/yyyy hh:mm.")
        return
    button.config(state="disabled")
    status.config(text="Closing Steam...")
    if steam_running():
        subprocess.Popen([exe, "-shutdown"])
    values = {"Playtime": minutes, "Playtime2wks": recent}
    if last:
        values["LastPlayed"] = last
    wait(values, time.time() + 90)


def wait(values, deadline):
    if steam_running():
        if time.time() < deadline:
            root.after(1000, wait, values, deadline)
        else:
            status.config(text="Steam did not close. Nothing was changed.")
            button.config(state="normal")
        return
    try:
        write(values)
        status.config(text="Saved. Restarting Steam...")
        root.after(2000, root.destroy)
    except (OSError, ValueError) as error:
        status.config(text=f"Could not save: {error}")
        button.config(state="normal")
    subprocess.Popen([exe])


try:
    ctypes.windll.shcore.SetProcessDpiAwareness(1)
except (AttributeError, OSError):
    pass

root = tk.Tk()
root.title(f"Edit Play Times - {name}")
root.overrideredirect(True)
root.configure(bg=BG, padx=24, pady=16)


def user32():
    return ctypes.windll.user32


def window_handle():
    return user32().GetParent(root.winfo_id())


def start_drag(event):
    root.drag = (event.x_root - root.winfo_x(), event.y_root - root.winfo_y())


def drag(event):
    root.geometry(f"+{event.x_root - root.drag[0]}+{event.y_root - root.drag[1]}")


header = tk.Frame(root, bg=BG)
header.pack(fill="x", pady=(0, 20))
for symbol, action, hover in (
        ("\u2715", root.destroy, "#e81123"),
        ("\u2013", lambda: user32().ShowWindow(window_handle(), 6), BUTTON)):
    control = tk.Label(header, text=symbol, bg=BG, fg=LABEL, font=FONT, width=3)
    control.pack(side="right", anchor="n")
    control.bind("<Button-1>", lambda e, run=action: run())
    control.bind("<Enter>", lambda e, color=hover: e.widget.config(bg=color))
    control.bind("<Leave>", lambda e: e.widget.config(bg=BG))
title = tk.Label(header, text=name.upper(), bg=BG, fg="#1a9fff",
                 font=("Segoe UI", 13, "bold"), anchor="w", justify="left",
                 wraplength=420)
title.pack(side="left", fill="x", expand=True)
for widget in (header, title):
    widget.bind("<Button-1>", start_drag)
    widget.bind("<B1-Motion>", drag)

try:
    content = read()
    start, end, _ = find(content)
except (OSError, ValueError) as error:
    root.withdraw()
    messagebox.showerror("Play time", str(error))
    sys.exit(1)

current = content[start:end] if start is not None else ""
played = get(current, "LastPlayed") or shortcut_last_played()
fields = [
    ("TOTAL MINUTES", get(current, "Playtime")),
    ("MINUTES IN THE LAST TWO WEEKS", get(current, "Playtime2wks")),
    ("LAST PLAYED (DD/MM/YYYY HH:MM)",
     datetime.fromtimestamp(played).strftime(DATE) if played else ""),
]
entries = []
for label, value in fields:
    tk.Label(root, text=label, bg=BG, fg=LABEL, font=FONT, anchor="w").pack(fill="x")
    box = tk.Frame(root, bg=INPUT, padx=12, pady=12)
    box.pack(fill="x", pady=(6, 24))
    entry = tk.Entry(box, bg=INPUT, fg=TEXT, insertbackground=TEXT,
                     relief="flat", font=FONT, width=55)
    entry.insert(0, value)
    entry.pack(fill="x")
    entries.append(entry)

button = tk.Button(root, text="Save and restart Steam", command=save, bg=BUTTON,
                   fg="white", activebackground="#5a606e", activeforeground="white",
                   relief="flat", font=FONT + ("bold",), pady=6)
button.pack(fill="x")
status = tk.Label(root, text="Steam will close to save, then open again.",
                  bg=BG, fg=LABEL, font=FONT, anchor="w")
status.pack(fill="x", pady=(16, 0))


def show():
    root.update_idletasks()
    x = (root.winfo_screenwidth() - root.winfo_reqwidth()) // 2
    y = (root.winfo_screenheight() - root.winfo_reqheight()) // 2
    root.geometry(f"+{x}+{y}")
    hwnd = window_handle()
    # Keep a taskbar button even though the native title bar is gone.
    style = user32().GetWindowLongW(hwnd, -20)
    user32().SetWindowLongW(hwnd, -20, (style & ~0x80) | 0x40000)
    root.withdraw()
    root.deiconify()
    # Rounded corners and a thin border (Windows 11; ignored on Windows 10).
    for attribute, value in ((33, 2), (34, 0x0050443D)):
        setting = ctypes.c_int(value)
        ctypes.windll.dwmapi.DwmSetWindowAttribute(
            hwnd, attribute, ctypes.byref(setting), ctypes.sizeof(setting))
    # A synthetic Alt press lets a background process take the foreground.
    root.attributes("-topmost", True)
    user32().keybd_event(0x12, 0, 0, 0)
    user32().keybd_event(0x12, 0, 2, 0)
    user32().SetForegroundWindow(hwnd)
    entries[0].focus_force()
    root.after(500, root.attributes, "-topmost", False)


root.after(10, show)
root.mainloop()