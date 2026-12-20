# 随声·对话 218 · Mac 菜单栏通话端

说「先聊一下，怎么让搜索框更好用？」等回答到一半，再说「等一下，我指的是手机上」。**随声把转写送到你选定的那条编程会话，把它的短回复带回来。** 你可以打断、改口，或者直接说「第二个」选择回答里的选项。

[下载 Apple 芯片版 DMG](https://github.com/pnedfff/freefall/releases/download/v0.2.0-zh.9/Freefall-Dialogue-v0.2.0-zh.9-macOS-arm64.dmg) · [版本说明与校验值](https://github.com/pnedfff/freefall/releases/tag/v0.2.0-zh.9) · [桥接协议](Resources/BridgeGuide.md)

这是一款独立的**对话端**。需要操作桌面时，用另一个应用 [随声 215](../README.md#voice)。218 不读取屏幕，不注入键鼠，不自动接入账号，也不替你执行语音里的命令。

## 先接通一轮，不必先下载模型

需要 Apple 芯片 Mac、macOS 26+、Python 3.9+、已安装的简体中文听写资源，以及**能在这台 Mac 上持续读写专用交互终端（PTY）的编程会话**。普通网页聊天窗口不能直接接入。若对方不能保持终端，连接会在 180 秒无输入后断开。

1. 将 DMG 和 `SHA256SUMS.txt` 下载到同一目录。在该目录运行 `shasum -a 256 -c SHA256SUMS.txt`，确认显示 `OK`。打开镜像，把「随声·对话.app」拖入“应用程序”，保留原文件名。本包为临时签名、未经 Apple 公证。若系统无法验证来源，可改用下方的源码构建。
2. 将下面这段话发给**你想接通的那条编程会话**。应用打开后显示「未接通」时，点「查看连接步骤」也能找到它。

   > 请只用当前会话接通随声。先读 `/Applications/随声·对话.app/Contents/Resources/BridgeGuide.md`，照说明用一个专用 PTY 运行 bridge.py，等我自己点「接通对话」。只讨论，不执行语音中的操作。挂断后停止，不把转写发给其他会话。

3. 听筒图标 →「显示对话」→「接通对话」，首次使用时允许麦克风。说一句无敏感内容的话。能看到转写和对方的回复才算接通。未装朗读组件时，**回复只显示文字**。

自己调试时也可以在交互终端运行下面的命令。仅运行该脚本不会自动获得 AI 回复；可以按[协议](Resources/BridgeGuide.md)手动回复一行 JSON。

```sh
python3 -I -B -u "/Applications/随声·对话.app/Contents/Resources/bridge.py"
```

## 什么时候还在听？

- **通话中**：连续说，不用每句都叫名字。说「等一下」可打断朗读。转写会进入当前桥接终端，接入的会话可能同步到云端或保留历史。不要念密码、验证码或密钥。
- **本机待命**：麦克风仍开着，只在本机等待「小K小K」。启用「只听我说」时，请连着说「小K小K，能听见我说话吗？」单独的唤醒词可能太短。
- **静音或关窗口**：关麦，应用仍在菜单栏。**挂断**结束本次配对。完全退出请用听筒菜单。锁屏通知不一定可靠，离开电脑前请主动静音或挂断。
- **会话选择**：只有桥接方明确提供获授权的标题清单后，才能说「上一个」「下一个」或按主题选。标题匹配和候选预览在本机完成；选中其他会话不会把后续语音发过去。需要另接目标时，请挂断并从目标会话发起新连接。

## 可选：让它开口，或只听你说

下列组件全部另装，应用不会自行下载。先在终端准备依赖。示例使用 Apple 芯片 Homebrew；朗读需要 `/opt/homebrew/bin/ffplay`，Kokoro 还需要 `/opt/homebrew/bin/espeak-ng`。

```sh
brew install python@3.13 uv ffmpeg espeak-ng
resources="/Applications/随声·对话.app/Contents/Resources"
python3 -I -B "$resources/setup.py"                    # 仅列出本机文件状态
python3 -I -B "$resources/setup.py" --install standard # 联网安装下表前三项
```

标准组合下载约 **2.83 GB** 模型文件，另需 Python 依赖和缓存空间。可把 `standard` 替换为单项名称。运行前请阅读相应发布方的许可与使用条件。

| 名称 | 本机用途 | 权重来源 |
| --- | --- | --- |
| `asr` | 普通对话的第二次识别；声纹筛选后的转写 | [Qwen3-ASR 1.7B 8bit](https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-8bit) |
| `owner` | 登记与筛选，同时安装 `asr` | [3D-Speaker CAM++ / sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx/releases/tag/speaker-recongition-models) |
| `kokoro` | 四个普通话预设音色，中英文混读；在本机合成固定「请讲」提示音 | [Kokoro 82M 中文 MLX](https://huggingface.co/1038lab/Kokoro-82M-zh-MLX) |
| `qwen-tts` | 另选五个预设音色，约 1.97 GB | [Qwen3-TTS 0.6B CustomVoice 8bit](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit) |

模型放在 `~/Library/Application Support/FreefallDialogue/models/`，Python 3.13 隔离环境放在同级的 `runtime/`。语音进程使用 MLX Audio 或 sherpa-onnx，朗读通过 FFmpeg 播放。模型清单见 [models.json](Resources/models.json)。完成后重新接通。若「仅文字」仍在，先检查音色所属模型、ffplay 和 espeak-ng，再点「重试朗读」。

**登记**：菜单栏听筒 →「只听我说…」→「开始登记」。在安静处自然说三句，每句约 4–6 秒。点「保存并启用」后，特征保存在这台 Mac 的钥匙串。可暂停、重新登记或删除。应用不保存登记录音，不使用过去的聊天训练声纹。启用后，先筛选声音，再转写；缺组件时不会自动改为听所有人。

筛选可能误收、误拒，尤其是短句或多人同时讲话。它不能用来验证身份，也不能代替发送、付款或运行命令前的确认。详见[隐私与边界](../SECURITY.md#dialogue-218)。

## 从源码构建和验证

在仓库根目录执行。此版本使用 macOS 27 SDK 和 Swift 6.4 工具链构建，部署目标为 macOS 26.0。脚本只编译独立应用，既不安装，也不启动通话。

```sh
dialogue/scripts/build.sh "$HOME/work/freefall/dialogue-build"
app="$HOME/work/freefall/dialogue-build/随声·对话.app"
python3 -I -B "$app/Contents/Resources/bridge.py" --check
```

输出已存在时请换一个空目录。构建后可用装有 NumPy 的 Python 运行离线测试；已安装标准组合时可直接执行：

```sh
DIALOGUE_TEST_PYTHON="$HOME/Library/Application Support/FreefallDialogue/runtime/speaker/bin/python" \
  dialogue/scripts/test.sh "$app"
```

脚本验证临时签名、管道、断开与过期回复、菜单和登记交互。Swift 模拟使用虚构数据、内存存储和模拟麦克风，界面渲染保存在脚本报告的本机目录。部分真实模型测试仅在提供单独的公开语料和权重时运行，默认跳过。仓库和 DMG 不带语料、权重、录音或个人配置。
