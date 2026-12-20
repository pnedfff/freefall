#!/bin/bash
# A synthetic run never uses a real microphone, Keychain, terminal conversation or screen.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if [[ $# != 1 || "$1" != /* || ! -x "$1/Contents/MacOS/VoiceLab" ]]; then
    echo "用法：scripts/test.sh /绝对路径/随声·对话.app" >&2
    exit 2
fi
app="$1"
root="$HOME/work/freefall/dialogue-check"
root="${DIALOGUE_TEST_ROOT:-$root}"
[[ "$root" = /* ]] || exit 2
mkdir -p "$root"
scratch="$(mktemp -d "$root/check.XXXXXXXX")"
mkdir -p "$scratch/tmp" "$scratch/render" "$scratch/home"
export TMPDIR="$scratch/tmp"
python="python3"
python="${DIALOGUE_TEST_PYTHON:-$python}"
"$python" -I -B -c 'import numpy' || { echo "请用安装了 NumPy 的 Python 运行测试。" >&2; exit 2; }
"$python" -I -B "$app/Contents/Resources/bridge.py" --check
"$python" -I -B Tests/test_bridge.py
"$python" -I -B Tests/test_VoiceRead.py
"$python" -I -B Tests/test_speaker_gate.py
CFFIXED_USER_HOME="$scratch/home" HOME="$scratch/home" \
  "$app/Contents/MacOS/VoiceLab" --synthetic "$scratch" >"$scratch/synthetic.txt"
"$python" -I -B Tests/check-route-trace.py "$scratch/synthetic.txt"
grep '^PASS ' "$scratch/synthetic.txt"
printf '模拟界面：%s/render\n' "$scratch"
