"""One foreground coding conversation ↔ one local menu app. JSON lines, no log."""
import argparse
from contextlib import ExitStack
import json
import os
from pathlib import Path
import pwd
import select
import stat
import subprocess
import sys
import tempfile
import termios
import time

APP = Path(__file__).resolve().parents[2]
BASE = Path(pwd.getpwuid(os.getuid()).pw_dir) / "Library/Application Support/FreefallDialogue"
FIELDS = set("event line apple qwen reason kind qwen_ms reply_ms speak_ms count".split())
TOOLS = {"codex": "codex", "agy": "agy", "antigravity": "agy",
         "claude": "claude", "claudecode": "claude"}


def private_dir(path):
    path.mkdir(mode=0o700, exist_ok=True)
    st = path.lstat()
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid() or st.st_mode & 0o077:
        raise ValueError("private directory required")
    return path


def encode(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


def emit(packet):
    print(encode(packet), flush=True)


def require(condition):
    if not condition:
        raise ValueError("invalid frame")


def text(value, maximum):
    return (type(value) is str and 0 < len(value) <= maximum and
            all(c.isprintable() or c == "\u3000" for c in value))


def tool(value):
    require(text(value, 32))
    key = "".join(c for c in value.lower() if c.isalnum())
    require(key in TOOLS)
    return TOOLS[key]


def catalog(message):
    """The caller provides an authorized list. Never discover sessions here."""
    require({"catalog", "origin"} <= message.keys() <= {"catalog", "origin", "origin_tool", "tools"})
    heads, states = message["catalog"], message.get("tools", {})
    home = tool(message.get("origin_tool", "codex"))
    require(isinstance(heads, list) and 1 <= len(heads) <= 24 and text(message["origin"], 200))
    require(isinstance(states, dict) and len(states) <= 3)
    rows = []
    for row in heads:
        require(isinstance(row, dict) and {"id", "title"} <= row.keys() <= {"id", "title", "tool"})
        require(text(row["id"], 200) and text(row["title"], 340))
        rows.append({"id": row["id"], "title": row["title"], "tool": tool(row.get("tool", "codex"))})
    keys = [(r["tool"], r["id"]) for r in rows]
    require(len(set(keys)) == len(keys) and (home, message["origin"]) in keys)
    require(all(sum(r["tool"] == t for r in rows) <= 10 for t in set(TOOLS.values())))
    clean = {tool(k): v for k, v in states.items()}
    require(len(clean) == len(states) and all(v in ("ready", "denied", "offline") for v in clean.values()))
    frame = {"catalog": encode(rows), "origin": message["origin"], "origin_tool": home}
    if clean:
        frame["tools"] = encode(clean)
    return frame


class Session:
    def __init__(self):
        self.active = False
        self.latest = None

    def event(self, packet):
        require(isinstance(packet, dict) and packet.keys() <= FIELDS)
        require(all(type(v) is str for v in packet.values()))
        event = packet.get("event")
        require(text(event, 40))
        if event in ("listening", "awake"):
            self.active = True
        if event in ("standby", "muted", "finished", "busy", "setup_failed"):
            self.active = False
        if not self.active or event in ("interrupted", "route", "link_check", "repeat_choices"):
            self.latest = None
        if {"apple", "qwen", "kind"} & packet.keys():
            require(self.active and event in ("heard", "recognized"))
        if event == "heard":
            require(packet.get("line", "").isdigit() and int(packet["line"]) > 0)
            require("apple" in packet and "qwen" not in packet)
            self.latest = packet["line"]
        if event == "recognized":
            require("qwen" in packet and "apple" not in packet)
            if self.latest is None or packet.get("line") != self.latest:
                return None
        return packet

    def answer(self, message):
        require(isinstance(message, dict))
        if not self.active and "catalog" in message:
            frame = catalog(message)
        else:
            require(self.active and self.latest is not None and str(message.get("line")) == self.latest)
            require({"line", "reply"} <= message.keys() <= {"line", "reply", "speak", "verdict", "options"})
            require(text(message["reply"], 210))
            frame = {"line": self.latest, "reply": message["reply"]}
            for key in ("speak", "verdict"):
                if key in message:
                    require(message[key] in ("yes", "no"))
                    frame[key] = message[key]
            if "options" in message:
                choices = message["options"]
                require(isinstance(choices, list) and 2 <= len(choices) <= 3)
                require(all(text(choice, 30) for choice in choices))
                frame["options"] = encode(choices)
        wire = encode(frame).encode("utf-8") + b"\n"
        require(len(wire) <= 6000)
        return wire


def fifo(path, mode):
    fd = os.open(path, mode | os.O_NONBLOCK | os.O_NOFOLLOW)
    st = os.fstat(fd)
    if not stat.S_ISFIFO(st.st_mode) or st.st_uid != os.getuid() or st.st_mode & 0o077:
        os.close(fd)
        raise ValueError("invalid pipe")
    return fd


def invite(root, folder):
    # Only a private rendezvous created by this exact running bundle is eligible.
    for gate in root.glob("resident-voice-*"):
        pid = gate.name.rsplit("-", 1)[-1]
        if not pid.isdecimal() or not 1 < int(pid) < 10_000_000:
            continue
        comm = subprocess.run(["/bin/ps", "-ww", "-p", pid, "-o", "comm="],
                              capture_output=True, text=True).stdout.strip()
        if not comm or not Path(comm).is_absolute() or not Path(comm).is_file():
            continue
        if not (APP / "Contents/MacOS/VoiceLab").samefile(comm):
            continue
        fd = fifo(gate, os.O_WRONLY)
        try:
            note = (folder.name + "\n").encode("ascii")
            require(os.write(fd, note) == len(note))
        finally:
            os.close(fd)
        return True
    return False


def frames(buffer, block, limit):
    buffer.extend(block)
    while b"\n" in buffer:
        n = buffer.index(10)
        require(n <= limit)
        line = bytes(buffer[:n])
        del buffer[:n + 1]
        if line.strip():
            yield line
    require(len(buffer) <= limit)


def relay(folder, args):
    ch, back = folder / "events", folder / "answers"
    session = Session()
    with ExitStack() as stack:
        for path in (ch, back):
            os.mkfifo(path, 0o600)
            stack.callback(path.unlink, missing_ok=True)
        fd = fifo(ch, os.O_RDONLY)
        stack.callback(os.close, fd)
        guard = os.fdopen(fifo(ch, os.O_WRONLY), "wb", buffering=0)
        stack.enter_context(guard)
        reply = fifo(back, os.O_RDWR)
        stack.callback(os.close, reply)
        attr = termios.tcgetattr(0)
        silent = termios.tcgetattr(0)
        silent[3] &= ~termios.ECHO
        stack.callback(termios.tcsetattr, 0, termios.TCSANOW, attr)
        termios.tcsetattr(0, termios.TCSANOW, silent)
        proc = None
        if invite(folder.parent, folder):
            emit({"event": "rejoined"})
        else:
            cmd = ["/usr/bin/open", "-g", "-n", "-W", str(APP), "--args", "--events", str(ch)]
            if args.owner_setup:
                cmd.append("--owner-setup")
            elif args.background:
                cmd.append("--background")
            proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                    stderr=subprocess.DEVNULL)

        data, buf = bytearray(), bytearray()
        opened = contact = time.monotonic()
        while True:
            ready, _, _ = select.select([fd, 0], [], [], 0.5)
            if not ready and proc is not None and proc.poll() is not None:
                return 0
            if not guard.closed and time.monotonic() - opened > 18:
                emit({"event": "no_menu_response"})
                return 3
            if time.monotonic() - contact > 180:
                emit({"event": "timeout"})
                return 0
            if fd in ready:
                block = os.read(fd, 8192)
                if not block:
                    return 0
                guard.close()
                for line in frames(data, block, 32768):
                    packet = session.event(json.loads(line))
                    if packet is None:
                        continue
                    emit(packet)
                    if packet["event"] in ("finished", "setup_failed", "busy"):
                        return 0 if packet["event"] == "finished" else 2
            if 0 in ready:
                more = os.read(0, 4096)
                if not more:
                    return 0
                contact = time.monotonic()
                for line in frames(buf, more, 8192):
                    try:
                        message = json.loads(line)
                        if message == {"disconnect": True}:
                            return 0
                        payload = session.answer(message)
                    except (ValueError, TypeError, RecursionError):
                        emit({"event": "rejected"})
                        continue
                    require(os.write(reply, payload) == len(payload))


def main():
    parser = argparse.ArgumentParser(description="接通当前编程会话；接通前不开麦。")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--owner-setup", action="store_true", help="首次启动时显示声纹登记说明，不自动登记")
    mode.add_argument("--background", action="store_true", help="首次启动时仅显示菜单栏图标")
    parser.add_argument("--check", action="store_true", help="只核对本地应用签名和文件，不打开窗口")
    args = parser.parse_args()
    require(APP.suffix == ".app" and (APP / "Contents/MacOS/VoiceLab").is_file())
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "--deep", str(APP)],
                   check=True, capture_output=True)
    if args.check:
        emit({"event": "bundle_ok"})
        return 0
    if not os.isatty(0) or not os.isatty(1):
        print("请使用当前会话的专用交互终端 (PTY)，不要将转写重定向到文件。", file=sys.stderr)
        return 2
    os.umask(0o077)
    root = private_dir(private_dir(BASE) / "tmp")
    with tempfile.TemporaryDirectory(prefix="trial-", dir=root) as name:
        return relay(Path(name), args)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(0)
    except (OSError, ValueError, subprocess.SubprocessError, termios.error, RecursionError):
        print("连接已关闭。请检查应用签名、专用终端和私有目录权限。", file=sys.stderr)
        sys.exit(2)
