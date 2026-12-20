"""Opt-in provisioning for the public Mac dialogue app. No account or API key."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import pwd
import shutil
import stat
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
BASE = Path(pwd.getpwuid(os.getuid()).pw_dir) / "Library/Application Support/FreefallDialogue"
MODELS = json.loads((ROOT / "models.json").read_text(encoding="utf-8"))
LABEL = {"asr": "Qwen3-ASR 复听", "owner": "CAM++ 说话人筛选",
         "kokoro": "Kokoro 朗读", "qwen-tts": "Qwen3-TTS 朗读"}


def directory(path):
    path.mkdir(mode=0o700, exist_ok=True)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise ValueError("需使用当前用户专属目录，不能使用符号链接或共享目录。")
    return path


def files(name):
    model = MODELS[name]
    for filename, record in model["files"].items():
        target = BASE / "models" / model["directory"] / filename
        yield target, model["source"] + filename, record


def present(path, record):
    return not path.is_symlink() and path.is_file() and path.stat().st_size == record["bytes"]


def fetch(path, url, record):
    if present(path, record):
        return
    if path.is_symlink() or path.exists():
        raise ValueError(f"{path.name} 已存在但大小或类型不符；请移开旧文件后重试。")
    # Fixed public release URLs only. Do not use curl's local configuration.
    with tempfile.TemporaryDirectory(prefix=".download-", dir=path.parent) as temp:
        part = Path(temp) / "pending"
        subprocess.run(["/usr/bin/curl", "-q", "-fLsS", "--proto", "=https", "--proto-redir", "=https",
                        "--retry", "2", "--connect-timeout", "20", "--max-time", "5400",
                        "--max-filesize", str(record["bytes"]), "-o", str(part), url], check=True)
        if not present(part, record):
            raise ValueError(f"{path.name} 下载不完整。")
        if "sha256" in record:
            with part.open("rb") as stream:
                digest = hashlib.sha256()
                for block in iter(lambda: stream.read(1024 * 1024), b""):
                    digest.update(block)
            if digest.hexdigest() != record["sha256"]:
                raise ValueError(f"{path.name} 与发布方的完整性校验值不符。")
        os.link(part, path)  # Atomic, never replace an existing file.


def interpreter(engine):
    return BASE / "runtime" / engine / "bin/python"


def create_env(engine):
    uv = shutil.which("uv")
    python = shutil.which("python3.13")
    if not uv or not python:
        raise ValueError("请先安装 uv 和 Python 3.13，详见连接步骤。")
    binary = interpreter(engine)
    dest = binary.parents[1]
    if dest.is_symlink():
        raise ValueError("运行环境不能是符号链接。")
    if not dest.exists():
        subprocess.run([uv, "--no-config", "venv", "--python", python, str(dest)], check=True)
    directory(dest)
    if not (dest / "pyvenv.cfg").is_file() or not binary.is_file():
        raise ValueError("运行环境不完整，请先移开对应的虚拟环境。")
    subprocess.run([uv, "--no-config", "pip", "install", "--python", str(binary), "--no-deps",
                    "-r", str(ROOT / ("requirements-" + engine + ".txt"))], check=True)


def make_cue():
    # Only a fixed synthesized “请讲”. The app can also generate a chime without this file.
    runtime = BASE / "runtime"
    cue = runtime / "PleaseSpeak.wav"
    if cue.exists() or cue.is_symlink():
        return
    home = str(directory(runtime / "home"))
    env = {"PATH": "/usr/bin:/bin", "HOME": home, "TMPDIR": home, "HF_HOME": home,
           "XDG_CACHE_HOME": home, "LC_ALL": "en_US.UTF-8", "HF_HUB_OFFLINE": "1",
           "TRANSFORMERS_OFFLINE": "1"}
    folder = BASE / "models" / MODELS["kokoro"]["directory"]
    cmd = [str(interpreter("mlx")), "-I", "-B", "-u", str(ROOT / "VoiceRead.py"),
           str(folder), "--prepare-cue"]
    audio = subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True, cwd=home,
                           env=env, timeout=90, check=True).stdout
    if not (44 < len(audio) <= 50000 and audio.startswith(b"RIFF") and audio[8:12] == b"WAVE"):
        raise ValueError("未能生成本机提示音。")
    with cue.open("xb") as stream:
        stream.write(audio)


def install(selection):
    names = {"standard": ["asr", "owner", "kokoro"], "owner": ["asr", "owner"]}.get(selection, [selection])
    commands = []
    if "kokoro" in names or "qwen-tts" in names:
        commands.append("ffplay")
    if "kokoro" in names:
        commands.append("espeak-ng")
    for tool in commands:
        if not os.access("/opt/homebrew/bin/" + tool, os.X_OK):
            raise ValueError(f"请先安装 {tool}，详见连接步骤。")
    directory(BASE)
    directory(BASE / "runtime")
    directory(BASE / "models")
    create_env("mlx")
    if "owner" in names:
        create_env("speaker")
    for name in names:
        for path, url, meta in files(name):
            parent = BASE / "models"
            for step in path.parent.relative_to(parent).parts:
                parent = directory(parent / step)
            if not present(path, meta):
                print(f"{LABEL[name]} · {path.name} ({meta['bytes'] / 1e6:.1f} MB)", flush=True)
            fetch(path, url, meta)
    if "kokoro" in names:
        try:
            make_cue()
        except (subprocess.SubprocessError, OSError, ValueError):
            print("未生成固定语音，唤醒时会播放提示音。请检查 Kokoro 依赖。", file=sys.stderr)
    print("安装步骤已结束。重新接通对话后加载。")


def status():
    print("仅检查文件，不下载、不加载模型、不开麦。")
    for name, label in LABEL.items():
        engine = "speaker" if name == "owner" else "mlx"
        ready = os.access(interpreter(engine), os.X_OK) and all(present(p, m) for p, _, m in files(name))
        print(label + "：" + ("文件齐全" if ready else "缺少运行环境或模型"))
    for tool in ("ffplay", "espeak-ng"):
        print(tool + "：" + ("已找到" if os.access("/opt/homebrew/bin/" + tool, os.X_OK) else "未找到"))


def main():
    parser = argparse.ArgumentParser(description="默认只检查组件。显式 --install 才联网安装。")
    parser.add_argument("--install", choices=["standard", *MODELS],
                        help="standard 含复听、只听我说和 Kokoro；owner 会同时安装复听。")
    args = parser.parse_args()
    if args.install:
        os.umask(0o077)
        install(args.install)
    status()


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        print(error, file=sys.stderr)
        sys.exit(2)
    except (OSError, subprocess.SubprocessError):
        print("准备未完成。请检查网络、可用空间和依赖，修正后重试；已下载的完整文件会复用。", file=sys.stderr)
        sys.exit(2)
