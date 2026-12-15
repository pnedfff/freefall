<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/freefall-logo-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/freefall-logo-light.png">
    <img src="assets/freefall-logo-light.png" alt="Freefall" width="320">
  </picture>
</h1>

## Freefall 中文版 · macOS / Windows

**Mac 填表（预发布版 208）**：复制一份已下载的 Excel 或 Word 文件，点菜单栏水滴 → **粘贴表格**。在本机核对字段，再决定是否用 ChatGPT 订阅生成草稿。[下载 Mac 预发布包](https://github.com/pnedfff/freefall/releases/tag/v0.2.0-zh.7) · [填写步骤与导入故障排查](#mac-forms)

在 Mac 上，先用 **本机识屏 → 识屏练习** 找到练习窗口里的“搜索”。Windows 用户可打开带有“搜索”按钮的窗口，试一句 **「查找 搜索」**。两端都可以先预演，不需要 API Key。

| 平台 | 识别方式 | 从这里开始 |
| --- | --- | --- |
| macOS 14+ | Apple Vision 读取主屏幕上的文字，普通话用设备端听写 | [Mac 安装与试用](#mac-quickstart) |
| Windows 10/11 x64 | UI Automation 读取目标窗口的控件，普通话用系统语音识别 | [Windows 安装与使用](windows/README.md) |

这是 [walidboulanouar/freefall](https://github.com/walidboulanouar/freefall) 的 MIT 分支。两端的本机模式都按**单步口令**工作，不需要运行云端大模型。Mac 保留了上游的多模型规划、Live 和 MCP；Windows 使用独立的原生客户端，不依赖 Mac 服务端。

<a id="mac-quickstart"></a>
### Mac 安装与试用

Apple 芯片 Mac 可直接从 [Releases](https://github.com/pnedfff/freefall/releases) 下载 DMG，把 Freefall 拖进“应用程序”后从那里启动。预发布包采用 ad hoc 签名，未经 Apple 公证，更新后 macOS 可能要求重新授权。

从源码构建时，准备 Swift 6 命令行工具和 Python 3.11+ 或 uv。第一次构建会下载依赖。`make app` 会安装表格组件，开发版使用项目的 `.venv`；预发布 DMG 内置 Python，不依赖源码目录。

```bash
git clone https://github.com/pnedfff/freefall.git
cd freefall
make app
open app/build/Freefall.app
```

1. 在引导第 4 步选择 **本机识屏**，第 5 步点 **开始预演**。已完成引导？点菜单栏水滴 → **识屏练习**。这次练习只读取练习窗口；请把窗口完整放在一块屏幕内。看到文字周围的橙色标记即表示已定位。
2. 按住 **Control + Option + 空格** 说话，松开检查草稿。如果首选快捷键已被输入法或其他应用占用，Freefall 会尝试 **Control + Shift + 空格**，以弹窗显示为准。首次允许麦克风和语音识别后再按一次。若系统没有设备端普通话识别，直接打字。每次听写最长 20 秒。
3. 在其他应用中试用时，保留 **预演**，把目标文字放在主屏幕上。例如页面中有“搜索”，就输入 **查找 搜索**。默认不会识别 Freefall 自己的窗口。查找允许部分匹配，只移动提示标记。点击要求完整、唯一的匹配。
4. 需要实际操作时才启用后台或前台模式，并按系统提示允许辅助功能和输入监控。试用时先用空白测试窗口。连按两次 **Esc** 可停止。

**重试一条历史口令。** 点菜单栏水滴，在「最近」中点整行或右侧的 **重试**。Freefall 切换到预演，按当前画面重新定位，不沿用上次的坐标、执行模式或确认。结果会另记一条，输入框里的草稿不会被覆盖。点 **历史** 可重试更早的记录。

- **改后重试**：在独立编辑框里把不支持的请求改成单步口令，再点 **预演重试**。取消不会改变原记录。
- **确认重试**：选择其他模型时先核对内容；云模型可能收到口令和画面。任务运行、听写或实时模式开启时，重试会暂时停用。

**为什么有些长指令不能直接执行？** 本机识屏一次只做一个动作。填表是独立入口：历史记录中的微信填表请求可点 **微信取表**，其他文档请求可点 **交给 Codex**。打开窗口不会启动录屏或把原话发到云端。

**录屏开关已打开，Freefall 仍然提示未授权？** 在引导第 2 步或 Freefall 的 **设置 → 隐私 → 屏幕录制** 点 **重新检测**。它只向系统查询有没有可共享的屏幕，不截取画面。首次使用请点 **请求录屏权限** 并在系统弹窗中允许。

如果刚换过安装包，请完全退出并重新打开 Freefall。若仍然无效，在系统设置的 **隐私与安全性 → 录屏与系统录音** 中移除旧的 Freefall 条目，再添加你实际启动的 Freefall.app。请允许录制屏幕，而不是仅录制系统音频。

**端口冲突无需手动处理。** Mac 的“本机识屏”先尝试首选端口（默认 8765）。若被占用，由系统分配空闲端口；应用只使用自己启动的子进程报告的地址，不探测、不接管原来的服务，也不改写首选设置。实际端口可在“设置 → 模型”查看。手动启动的 CLI 仍使用指定端口，不会自行换端口。

| 口令 | Mac 本机识屏的行为 |
| --- | --- |
| `查找 搜索` | 定位屏幕文字，不点击 |
| `点击 搜索` | 定位唯一同名目标，实际点击前再次确认 |
| `向下滚动` / `向上滚动` | 在主屏幕中心滚动；真实模式下提交口令即执行 |
| `输入 你好` | 仅向可识别的普通文本框输入，不按回车。真实输入前再次确认 |

**隐私与边界**：本机识屏只用本机服务和离线判定器；草稿提交后才开始采集。不要在敏感窗口使用，或在口令中写入密码。OCR 会读错、漏读，文字也未必是按钮；操作回执不等于目标应用已完成任务。常见发送、支付、删除等按钮会被拒绝，其他重要操作也请手动完成。选择云端规划器可能传输屏幕和请求；Live 可能传输持续音频并产生费用。

<a id="mac-forms"></a>
### Mac：用附件生成填表草稿

1. **导入。** 在微信或访达中复制一个已下载的 .xlsx 或 .docx 文件，点菜单栏水滴 → **粘贴表格**。也可以点 **交给 Codex → 从微信取表**，把文件拖入虚线框。支持普通表格，优先用左边有字段名、右边留空的版式；每个文件最大 12 MB，最多 80 个候选字段。
2. **核对。** 检查文件名和字段，去掉不想分享的字段。在右侧补充填写要求和必要资料，或添加一份 Word、Excel、文字版 PDF、TXT、CSV 或 MD。取消勾选字段不会自动删改右侧文字。没有现成文件时，可以在本机选表页点 **试用虚构示例**。
3. **生成。** 只有点 **确认并交给 Codex** 才会通过本机的 Codex CLI 发送选中字段的编号与名称、填写要求和资料摘录，消耗 ChatGPT 订阅额度。不会附上源文件、文件路径或微信画面。请先删除不想分享的内容。
4. **另存。** 逐项核对建议值和原文依据。缺信息、引用不匹配或来源冲突时留空，可手动补充并勾选。点 **另存副本**，使用新文件名；不覆盖原件，不自动发送。

**粘贴失败时**，先确认复制的是附件本身，而不是文字或链接。如果地址过期或没有读取权限，把表格另存到“下载”，在同一窗口点 **选择文件继续**，不用重输任务。旧版或加密文档须先用原应用另存为未加密的 .xlsx 或 .docx；只改后缀无效。

**生成条件**：另行安装 [Codex CLI](https://developers.openai.com/codex/cli/)，使用 ChatGPT 登录，可用 `codex login status` 查看登录方式。此版请求 `gpt-6.3-astra`，需要账号具备相应模型访问和额度；CLI 需支持临时会话、只读沙盒和结构化输出。订阅不可用时不改走 API Key。导入和预览不需要模型。

**自动查找 · 待实测**：只有在独立的自动查找页点 **打开微信并取表** 或 **检查当前聊天** 才会实际操作微信，区别于单步口令的预演。自动查找可能切换窗口、搜索、滚动、下载并替换剪贴板；按 Esc 可停止。只在本机识别微信窗口，遇到受保护窗口或无法确认的会话会停止。真实微信的自动取件尚未完成端到端验证，建议使用复制或拖入，无需关闭微信的窗口保护。

### 上游功能说明 · Advanced Mac features

The illustrations and comparison below come from the upstream Mac project. They show its original English UI. This fork defaults to local single-step commands and dry-run. The streaming behavior described below depends on the chosen backend and mode.

## How it works

<p align="center">
  <img src="assets/freefall-feature-how-it-works.png" alt="How Freefall works: the screen stream and voice feed a planner model that writes one command per line, a fast decision model answers quick questions, each line passes a safety gate and goes to the executor on your Mac, and fresh frames flow back. Esc twice stops everything; touching the mouse or keyboard pauses it.">
</p>

```mermaid
flowchart LR
    S[Screen stream<br/>change-gated, timestamped] --> P
    V[Voice<br/>partial transcripts] --> D
    D{Decision model<br/>for me? done? risky?} --> P
    P[Planner model<br/>one command per line] -->|each line as it is written| G
    D --> G
    G[Safety gate<br/>rules, risk, confirmation] --> E[Executor<br/>mouse and keyboard]
    E --> M[Your Mac]
    M -->|fresh frames| S
    U[You: Esc twice,<br/>mouse or keyboard] -.->|stop or pause| E
```

## Features

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/freefall-readme-hero-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/freefall-readme-hero-light.png">
    <img src="assets/freefall-readme-hero-light.png" alt="Talk, it clicks. A spoken request, &quot;Find Jev in Directory&quot;, and the Freefall cursor moving to the search field of a contacts app on a Mac.">
  </picture>
</p>

- **Native macOS app.** A menu-bar app with push to talk (hold ⌃⌥Space), an on-screen companion that shows where it is about to act, and three input modes: Dry-run, Background (works inside another app while your pointer stays put) and Drive. See [The macOS app](#the-macos-app).
- **Any model.** One `vendor:model` string picks the planner: OpenAI, Anthropic, Gemini, OpenRouter, Ollama, LM Studio, vLLM or any OpenAI-compatible server. No vendor SDKs; every adapter is a thin HTTP client.
- **Continuous screen.** ScreenCaptureKit capture that only sends changed frames, downscaled and timestamped. Retina and multi-display aware. Hide any app from capture with `--exclude-app <bundle id>`.
- **CLI voice input.** Live microphone or a WAV file. Partial transcripts are checked while you speak, and the agent starts as soon as the request is complete.
- **Commands run as they stream.** The planner writes one command per line (`click`, `type`, `press`, `drag`, `scroll`, ...) and each line runs the moment it is complete.
- **Fast decision model.** Bounded questions (is this speech for me, is the step done, is this action risky, is the plan stale) go to a typed decision backend: OpenAI Decisions, structured output from any provider, TypeSafe, or an offline heuristic.
- **Realtime and computer-use models.** OpenAI Realtime, Gemini Live and Gemini Computer Use are supported providers.
- **Live mode (preview).** An always-on voice and screen session: one realtime model hears you, watches the screen and acts through tools while you talk. See [Live mode](#live-mode-preview).
- **Six clocks.** Every action logs observation, transport, inference, dispatch, app response and feedback time to local JSONL. `freefall replay` prints the table; `freefall bench` measures capture and provider latency.
- **MCP server.** `freefall mcp` lets other agents (Claude Code, Codex, Cursor) watch the screen, start tasks and send commands through the same safety gate. See [Use it from other agents](#use-it-from-other-agents-mcp).
- **Brain server.** `freefall serve` runs the planner, decision model, safety gate and task list behind a local WebSocket. The macOS app sends frames, text and (in Live mode) audio to it.
- **Safe by default.** Dry-run unless you pass `--live`. See [Safety](#safety).

## Command line

`make app` (or `make brain-only` to skip the app) puts the `freefall` command in `.venv`. To install by hand instead:

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -e ".[dev,forms]"            # add ,voice for the microphone: ".[dev,forms,voice]"
```

Grant Screen Recording, Accessibility and Input Monitoring to the terminal you run it from, then check your setup. `doctor` shows permissions, which API keys it can see (names only, never values) and which models answer, then lists what to fix in plain words, with the exact System Settings page to open:

```bash
freefall doctor
```

Dry run on your real screen. It prints the commands and the OS events they would cause, and injects nothing:

```bash
export OPENROUTER_API_KEY=...       # and OPENAI_API_KEY for the decision model
freefall run --dry-run --text "search for Jev in the browser" \
  --provider openrouter:anthropic/claude-haiku-5.5 --decider openai:gpt-6-luna
```

When the dry run looks right, go live. Freefall asks you to confirm first. Press **Esc twice** within one second to stop everything; touching the mouse or keyboard pauses the agent.

```bash
freefall run --live --text "search for Jev in the browser" \
  --provider openrouter:anthropic/claude-haiku-5.5 --decider openai:gpt-6-luna
```

Talk instead of typing:

```bash
freefall run --voice --provider gemini:gemini-3.1-flash-lite           # microphone
freefall run --voice-file hello.wav --provider gemini:gemini-3.1-flash-lite
freefall replay runs/                                                  # timing table of the last run
```

## Live mode (preview)

Live mode keeps one realtime multimodal model connected: it hears you continuously, sees the screen as it changes (about one frame per second while you talk, fewer when idle) and acts through tool calls while you are still speaking. It is separate from the `--live` flag, which only turns off dry-run.

- **Tools.** `act` runs command lines, `find` resolves a described target from the target app's accessibility tree first and falls back to a grounding model, `check` asks the decision model whether something is done, `say` shows text in the speech bubble, and `task` hands longer multi-step work to the regular planner.
- **Same safety.** Every action goes through the same gate as the rest of Freefall: risk check, confirmation for sends and deletes, dry-run, Background and Drive modes, and Esc twice. Raw coordinates are only accepted near something `find` returned.
- **Privacy.** With a target app set, only that app is captured and read: accessibility lookups read the target app only, password field values are never read, and anything outside the target app's windows is masked out of the frames.
- **Providers.** `live_provider` in `freefall.toml`: `gemini-live:<model>` (default) or `openai-realtime:<model>`. `qwen:<model>` (Qwen Omni realtime) is experimental and untested: the CLI can use it, the app never offers it. `fake:fixture` runs offline for tests.

Turn it on with **Live** in the app's popover, or headless with `app/build/freefall-client connect --target-app FixtureApp --mode background --live`. `freefall bench live` compares Live mode with the planner loop on `FixtureApp`.

Live mode is a preview. Results with real models are still being measured, and the OpenAI Realtime backend has not been run against the live API yet.

## The macOS app

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/freefall-app-popover-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/freefall-app-popover-light.png">
    <img src="assets/freefall-app-popover-light.png" alt="The Freefall menu-bar popover: a field to ask Freefall to do something with a Control-Space hint, the Dry-run, Background and Drive mode switch, and a running task, Search for Jev, with its finished steps, a Press Search step waiting 3 seconds, and a Stop button." width="360">
  </picture>
  <img src="assets/freefall-app-onboarding-light.png" alt="Freefall onboarding, step 4 of 6: Pick a model, with a provider menu, the model name, a field to paste the key into the Keychain, and a link to use the Demo model instead." width="440">
</p>

Freefall for Mac is a menu-bar app in `app/` (Swift, macOS 14 or later). It captures the screen and sends commands to a Python service. Push-to-talk uses on-device transcription. Live audio is a separate opt-in mode. Build it with the Command Line Tools; Xcode is not needed.

```bash
make app                             # .venv brain + app/build/Freefall.app, ad-hoc signed
make app-debug                       # same with a faster debug build
```

When nothing answers at the brain URL (`ws://127.0.0.1:8765/v1/session` by default), the app starts the brain from this folder's `.venv` (or with `uv run`) using the model you picked, and stops it when you quit. API keys you paste in onboarding or Settings are stored in your login Keychain and handed only to that brain process, never written to files. If something is missing, the popover says what to run. The brain's log is `~/Library/Logs/Freefall/brain.log`.

For non-Vision providers, to run the brain yourself (another port, a remote machine, your own keys from the environment), start it first and the app uses it as is, or turn off "Start the brain automatically" in Settings:

```bash
freefall serve --provider openrouter:anthropic/claude-haiku-5.5 --decider openai:gpt-6-luna
```

Hold ⌃⌥Space to dictate a draft, then review it before submitting. You can also type.

**Permissions.** Onboarding walks you through each one and opens the right System Settings page.

| Permission | Why |
|---|---|
| Screen Recording | frames for the model |
| Accessibility | pressing buttons, focusing fields and inserting text; posting input; noticing when you touch the mouse or keyboard |
| Microphone | on-device dictation (also needs Speech Recognition); Live uses continuous audio |
| Input Monitoring | only if macOS refuses the listen-only input tap without it |

**Three modes.** Pick one in the popover.

<p align="center">
  <img src="assets/freefall-feature-modes.png" alt="Three modes. Dry-run shows what it would do and clicks nothing. Background works inside the target app and your pointer never moves. Drive uses your real mouse and keyboard, and you move to take over. Esc twice stops everything.">
</p>

| Mode | What it does | Your pointer | When you touch the mouse or keyboard |
|---|---|---|---|
| Dry-run (app default) | Plans the input and shows the companion at the target. Posts nothing. | untouched | the current command stops |
| Background | Acts inside the target app through Accessibility (press, focus, insert text), else sends input to that app only. Another app can stay in front. | never moves | nothing: keep working in other apps |
| Drive | Uses the real mouse and keyboard, like a person. Needs "Allow Drive mode" in Settings. | moves | you take over: the command stops and held keys and buttons are released |

In every mode, **Esc twice** within one second stops everything. Actions that need your confirmation show a prompt for explicit approval. Timeout cancels the action:

<p align="center">
  <img src="assets/freefall-app-confirm-light.png" alt="A confirmation pill over a Directory window: Press Search in 30 seconds, with Cancel and Now buttons, while the paused Freefall companion waits on the Search button." width="600">
</p>

The companion shows what Freefall is doing at a glance:

<p align="center">
  <img src="assets/freefall-app-states-dark.png" alt="The Freefall companion in seven states: Idle follows your cursor, Listening shows rings that follow your voice, Thinking shimmers, Working flies and leaves a trail, Paused is amber and still, Error shakes once with a plain message, Done has landed and verified.">
</p>

The upstream project reports an end-to-end background test against `FixtureApp`, a small test app in the package: Freefall typed into its search field and pressed Search, the result label read back "Results for Jev" through Accessibility, and the frontmost app stayed the same.

For scripts and CI there is a headless client with the same stack and no UI:

```bash
app/build/freefall-client doctor           # permissions, displays, keyboard layout
app/build/freefall-client connect --brain ws://127.0.0.1:8765 --mode background --target-app FixtureApp
```

Swift tests run offline (no capture, no microphone, no posted input; one test starts the brain from `.venv` on a free local port when it exists):

```bash
cd app && ./scripts/test.sh                # use this rather than plain `swift test` with only the Command Line Tools
```

## Use it from other agents (MCP)

`freefall mcp` serves MCP over stdio. For HTTP, set `FREEFALL_MCP_TOKEN` to a random secret generated with `openssl rand -hex 32`, start `freefall mcp --http 127.0.0.1:8766`, and send `Authorization: Bearer <token>` on every request to `http://127.0.0.1:8766/mcp`. Put your provider keys in the environment the server starts in. If a client cannot find `freefall`, use the full path from `command -v freefall`.

Claude Code:

```bash
claude mcp add freefall -- freefall mcp
```

Codex (`~/.codex/config.toml`):

```toml
[mcp_servers.freefall]
command = "freefall"
args = ["mcp"]
```

Cursor (`.cursor/mcp.json`):

```json
{ "mcpServers": { "freefall": { "command": "freefall", "args": ["mcp"] } } }
```

Tools:

| Tool | What it does |
|---|---|
| `freefall_observe` | Latest screen frame plus label, mode and tasks |
| `freefall_run_task` | Start a task (`text`, `mode`, optional `provider` and `decider`); returns a task id |
| `freefall_task_status`, `freefall_tasks` | Follow one task or list them |
| `freefall_act` | Send command lines, validated and passed through the safety gate |
| `freefall_decide` | Ask the decision model typed questions about the current frame |
| `freefall_point` | Hand one mouse step (`Click the "Apply" button`) to the optional pointer lane |
| `freefall_stop` | Stop the planner and cancel pending commands |
| `freefall_set_mode` | Switch between `dry-run`, `background` and `drive` while idle |

Run `freefall serve` with the app connected and the MCP server drives the app through the same brain. With no app connected, it captures the screen itself and runs in dry-run only.

## Use any model

| Provider string | Uses |
|---|---|
| `openai:<model>` | OpenAI Responses API, streamed |
| `openai-realtime:<model>` | OpenAI Realtime over WebSocket |
| `anthropic:<model>` | Anthropic Messages API, streamed |
| `gemini:<model>` | Google Gemini, streamed |
| `gemini-live:<model>` | Gemini Live API (audio and frames in) |
| `gemini-computer-use:<model>` | Gemini Computer Use, actions converted to commands |
| `openrouter:<model id>` | any model on OpenRouter, e.g. `openrouter:anthropic/claude-haiku-5.5` |
| `ollama:<model>`, `lmstudio:<model>`, `vllm:<model>`, `openai-compatible:<model>` | local or self-hosted servers |

Decision models (`--decider`): `openai:gpt-6-luna` (OpenAI Decisions API), `structured:<provider string>` (JSON answers from any provider above), `jev` (TypeSafe), `local` (offline heuristics, used when no key is set).

Keys are read from environment variables (`OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY`, `OPENROUTER_API_KEY`, ...) at call time and never written to disk. Use another variable name with `--key-env anthropic=MY_CLAUDE_KEY`. See `.env.example`.

Pointer lane (optional): with `FREEFALL_POINTER=dexter` and `FREEFALL_DEXTER_URL=ws://host:port/ws` pointing at a running Dexter-1 server, the planner can write `point "Click the \"Apply\" button"` and a small pointer model finds the target. The clicks, scrolls and drags it returns go through the same safety gate and modes. It only sees frames of the one app the client targets. On an M1 Pro (MLX) a step takes about 0.95 s; a 4090-class GPU is built for about 0.13 s. `freefall doctor` checks the connection. The instruction text and the app's frames go to that server: for a remote one use `wss://` or an SSH tunnel and set `DEXTER_SERVER_KEY` (server) and `FREEFALL_DEXTER_KEY` (Freefall); `ws://` to another host is refused unless `FREEFALL_DEXTER_ALLOW_CLEARTEXT=1`.

## Why it feels fast

- **Continuous screen, not screenshot turns.** Frames stream in as the screen changes, so the planner always sees a recent picture without waiting for a capture step.
- **Commands dispatched line by line.** The first click runs while the model is still writing the second line.
- **Quick judgments on a decision model.** Yes/no and pick-one questions go to a model built for them instead of the planner. On one screenshot, five typed judgments took 736 ms on the OpenAI Decisions API versus 2,619 ms to first text on the Responses API (single run, not a benchmark).
- **Risk checks overlap with streaming.** Each command is assessed as soon as its line arrives, so safety does not wait for the whole reply.

## Freefall compared

<p align="center">
  <img src="assets/freefall-feature-compare.png" alt="Freefall compared with the two products in the table below on open source, models, platforms and price. Freefall: MIT, any model, macOS, free apart from your model usage.">
</p>

| | Freefall | OpenAI Skydive | HeyClicky |
|---|---|---|---|
| Open source | Yes, MIT | No | No (an old MIT snapshot exists) |
| Models | Any: OpenAI, Anthropic, Gemini, OpenRouter, local | OpenAI only | Chosen by the vendor |
| Platforms | macOS + separate Windows client | macOS | macOS and Windows |
| Price | Free, you pay your model usage | ChatGPT Pro, from $100 a month | Free tier, $20 and $100 plans |

Details for other products as of December 2026.

## Command grammar

```
move X Y            click X Y [left|right|middle] [xN]     double X Y
drag X1 Y1 X2 Y2    scroll X Y DX DY                        type "text"
press KEY[+KEY]     hold KEY | release KEY                  wait MS
hold mouse [left|right|middle] | release mouse
inspect X Y W H     say "short spoken reply"                done "summary"
task add "..." | task activate ID | task done ID | note "..."
point "Click the \"Apply\" button"   (pointer lane, when configured)
```

Coordinates are screenshot pixels; the executor maps them to screen points.

## Safety

Freefall can see your screen and, in live mode, use your mouse and keyboard. It is built so you stay in charge:

- **Dry-run is the CLI default.** Nothing is injected unless you pass `--live` and confirm. In the app you pick the mode, and Drive mode needs its own opt-in in Settings.
- **Esc twice stops everything.** Press it twice within one second; held keys are released. `--live` refuses to start if it cannot listen for this.
- **Your input wins.** In the CLI and in the app's Drive and Dry-run modes, moving the mouse or typing stops the agent. In Background mode you keep working in other apps while it acts, and Esc twice still stops it.
- **Confirmation before irreversible actions.** Sending, deleting, buying and similar actions need your confirmation in live mode.
- **No telemetry.** Timing logs stay on your machine under `runs/`. Screenshots go only to the model providers you choose; use a local model if that is not acceptable.
- **MCP stays local.** HTTP binds to `127.0.0.1` and requires a bearer token. Anyone with the token can use the same brain and see screen images. Share it only with trusted clients.

Report vulnerabilities privately; see [SECURITY.md](SECURITY.md).

## FAQ

**Do I need an API key?** No for 本机识屏 or Windows. For the other modes: the Demo model is scripted and runs offline, and a local model through Ollama needs no key. For real work, one OpenRouter key gives you most models; OpenAI, Anthropic and Gemini keys work directly.

**Where do my keys go?** The app keeps them in your login Keychain and passes them to the brain it starts, as environment variables of that one process. The command line reads them from your environment. They are never written to files or logs.

**What leaves my Mac?** The separate form assistant sends the fields and text you confirm to Codex. In the Mac app, 本机识屏 uses local Vision and a local decision engine. Push-to-talk uses on-device speech recognition. Other providers can receive images and text, and Live or CLI voice can send audio. Dry-run only prevents input injection.

**Will it take over my mouse?** Only in Drive mode, which you have to allow in Settings. Dry-run posts nothing, and Background acts inside the target app while your pointer stays put. Esc twice stops everything in every mode.

**Do I need Xcode?** No. The Command Line Tools build and test everything.

**The app says it cannot find its brain.** Run `make app` in the Freefall folder (it records where the brain lives), then click Retry. `make doctor` explains anything else that is missing.

**Windows or Linux?** See the [native Windows client](windows/README.md). Linux is not supported.

## Roadmap

- Signed and notarized app downloads, so you do not need to build the app yourself.
- MCP server: more tools and remote brains.
- More providers and decision backends.
- Published latency benchmarks across models.

## Contributing

Pull requests are welcome. Tests run offline with no network and no real input. Read [CONTRIBUTING.md](CONTRIBUTING.md) for setup and the rules that keep this safe to run on people's machines.

```bash
make test                     # Python tests, then Swift tests (CI runs the same on macOS)
```

## License

MIT. See [LICENSE](LICENSE).

The optional pointer lane talks to [Dexter-1 0.8B](https://huggingface.co/SteelmanLabs/Dexter-1-0.8B) by Steelman Labs, whose model and [server code](https://github.com/Steelman-Labs/dexter) are licensed under Apache 2.0. Neither is bundled; you run the server yourself.
