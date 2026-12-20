<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/freefall-logo-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/freefall-logo-light.png">
    <img src="assets/freefall-logo-light.png" alt="Freefall" width="320">
  </picture>
</h1>

## Freefall 中文版 · macOS / Windows

**Mac 随声·对话 218 · 预发布版**　[下载 DMG](https://github.com/pnedfff/freefall/releases/download/v0.2.0-zh.9/Freefall-Dialogue-v0.2.0-zh.9-macOS-arm64.dmg) · [接通编程会话与登记声纹](dialogue/README.md) · [版本说明和校验值](https://github.com/pnedfff/freefall/releases/tag/v0.2.0-zh.9)

想边说边改需求，用 **218 对话端**；想让电脑执行操作，用 **215 执行端**。两款应用独立运行。218 需要能持续读写本机交互终端的编程会话，点接通才开麦。普通话听写可先试，朗读和「只听我说」需要另装本机模型。Apple 芯片、macOS 26+，临时签名，未公证。

**Mac 随声 215 · 预发布版**　[下载 DMG](https://github.com/pnedfff/freefall/releases/download/v0.2.0-zh.8/Freefall-Voice-v0.2.0-zh.8-macOS-arm64.dmg) · [安装与使用](#voice) · [版本说明和校验值](https://github.com/pnedfff/freefall/releases/tag/v0.2.0-zh.8)

点一次麦克风，可以接着说、改口、打断。支持等待确认时临时插入其他任务，做完再回来。普通话在本机转写，由 Qwen3.5‑4B 规划操作或处理文字。仅适用于 **Apple 芯片、macOS 26+**。需另装 llama.cpp 并下载约 2.74 GB 模型。独立运行，不替换下方的 Freefall 填表版。

**Mac 源码预览 213 · [一起做](#together)**：临时来了两件事？点 **插队**，做完会先回到上一件，再回到最初的任务。[离线练习](#practice)能直接看三件事怎样接上。下方的 208 下载包未包含此功能。

**Mac 填表（预发布版 208）**：复制一份已下载的 Excel 或 Word 文件，点菜单栏水滴 → **粘贴表格**。在本机核对字段，再决定是否用 ChatGPT 订阅生成草稿。[下载 Mac 预发布包](https://github.com/pnedfff/freefall/releases/tag/v0.2.0-zh.7) · [填写步骤与导入故障排查](#mac-forms)

Mac 上可以用 **识屏练习** 找到练习窗口里的“搜索”。Windows 上打开带有“搜索”按钮的窗口，预演「查找 搜索」。两端都不需要 API Key。

| 平台 | 识别方式 | 从这里开始 |
| --- | --- | --- |
| 随声·对话 218 · macOS 26+，Apple 芯片 | 连续对话、打断、双呼唤醒，可选本机复听、朗读与声纹筛选 | [先接通一轮](dialogue/README.md) |
| 随声 · macOS 26+，Apple 芯片 | 本机普通话听写 + Qwen3.5‑4B 文本模型 | [随声安装与试用](#voice) |
| 经典版 · macOS 14+ | 普通话在设备端识别；连续会话优先读取辅助功能控件，必要时用 Apple Vision 识别目标窗口 | [Mac 安装与试用](#mac-quickstart) |
| Windows 10/11 x64 | UI Automation 读取目标窗口的控件，普通话用系统语音识别 | [Windows 安装与使用](windows/README.md) |

这是 [walidboulanouar/freefall](https://github.com/walidboulanouar/freefall) 的 MIT 分支。两端都保留了本机单步口令，Mac 还提供连续会话、上游的多模型规划、Live 和 MCP。Windows 使用独立的原生客户端，不依赖 Mac 服务端。

<a id="voice"></a>
### Mac：用自己的话试试随声

**安装预发布包**（Apple 芯片，macOS 26+）

1. 打开 [215 的发布页](https://github.com/pnedfff/freefall/releases/tag/v0.2.0-zh.8)，下载 DMG，把 `Freefall-Voice.app` 拖入“应用程序”。此包采用临时签名，未经 Apple 公证。
2. 安装 [llama.cpp](https://formulae.brew.sh/formula/llama.cpp)（已装 Homebrew 时可运行 `brew install llama.cpp`）。程序使用 `/opt/homebrew/bin/llama-server`，无需自己启动服务。
3. 下载 [Qwen3.5-4B-Q4_K_M.gguf](https://huggingface.co/unsloth/Qwen3.5-4B-GGUF/blob/main/Qwen3.5-4B-Q4_K_M.gguf)，原名放在 `~/work/freefall/models/`。可用 `mkdir -p ~/work/freefall/models` 创建目录。DMG 不含权重，也不会自动下载。无需视觉投影文件。
4. 语音需系统已安装普通话听写资源。不方便开麦时，直接用文字。要核对本机模型能否启动，可以运行 `/Applications/Freefall-Voice.app/Contents/MacOS/FreefallVoice --verify-local`。该检查只用虚构文字，不会开麦或操作桌面。

**已知限制**：转写可能听错人名、数字和否定；长对话会丢失早期条件，排期、排序和数量要人工核对。215 只保留当前会话的有限上下文，不跨会话保存纠错，也不会据此训练模型。应用切换、滚动和部分系统控制可能直接生效。只在需要时打开麦克风。

先试一件无需读屏的事。打开 **Freefall 随声**，点蓝色麦克风（快捷键可用时为 **⌥⇧空格**），说完一句稍停，接着说即可。也可以打字后回车。麦克风只有在你主动打开后才会听；首次允许麦克风后再点一次。

- **试试改稿**：“帮我写条读书会邀请，周六下午三点在二楼。” → “再短点。” → “用英文，时间地点别丢。” → “回到第一版，地点改到四楼。”
- **处理手头的内容**：在普通文稿里选几行，问“选中的这几行有什么前后矛盾的地方？”在浏览器里可以说“我只有一分钟，这一页最重要的结论是什么？”只分析当前能读取的内容，长文会节选。
- **跨应用**：先在目标文稿里放好光标，再回来源文稿选中文字。“把我选的几行整理成三条待办，写进备忘录。”看清目标和预览后再确认。切到应用不等于定位了指定文档；找不到可核对的窗口或输入框时会停下。没有合适的输入框时，可复制结果卡的内容。
- **改听错的字**：结果卡显示识别原话。点“改一下”，修正人名、数字或要求后再回车。只改输入框不会自动重做。涉及计算时，若出现“核对算式”，可展开查看本机计算的式子；注意数量、单位和选用的条件是否符合原意。
- **还没写入，想再改一版**：在生成稿的确认框前说“能再精简一点吗？保留日期和数量”。只会出现新的待核对稿，原来的确认失效。不想写就说“取消”。
- **临时有事**：等待点击或写入确认时，试试“这一步先留着，我先去看下日历，一会儿再回来”。不用先说“插队”，也可用原来的“插队，先……”或按钮。只切换应用时会留两秒给你看。可以继续插入一件事；完成后从最近的一件往回接，每次都会核对原窗口，再次等你确认。只说新任务而没说要暂存，可能被理解为改做新任务。
- **停或接手**：说“停”中止当前任务，仍可继续说。暂存的步骤可点“继续”恢复；“结束聆听”或关闭浮窗结束会话。连续听写是例外：点好输入位置再说“开始听写”，普通句子会直接写入该输入框；说“停止听写”退出。

语言理解是开放的，操作工具有边界。随声能切换应用、定位页面元素、滚动、操作支持的播放器或外观、起草和加工文字。消息只起草，不代发。它不能代办付款、删文件、改网络或读取受保护的聊天。转写和模型都可能出错，尤其是同音人名、数字、否定和指代。请核对结果。

#### 从源码构建（可选）

1. 先按上面的第 2、3 步准备运行环境和模型。构建使用带 macOS 26 或更高 SDK 的 Swift 工具链。
2. 在仓库根目录运行 `make voice`。默认产物为 `~/work/freefall/voice-build/out/Freefall-Voice.app`，不会覆盖已存在的同名文件。可用 `FREEFALL_VOICE_DIR` 指定新的绝对输出目录。运行 `Freefall-Voice.app/Contents/MacOS/FreefallVoice --verify-local` 可用虚构文字检测模型，不开麦、不操作窗口。
3. 打开应用。模型初次载入需要几秒。按实际用途从齿轮菜单为 **Freefall 随声** 单独授权：麦克风用于说话，辅助功能用于控件与输入，屏幕录制用于核对窗口和识别可见内容；系统拦截停止监听时再检查输入监控。操作音乐或外观可能另需自动化权限。不需要重置原 Freefall 的权限。

本机临时签名，未公证。语音版不依赖 Python 服务、端口 8765、API Key 或云端订阅。隐私与会话保留规则见 [SECURITY.md](SECURITY.md)。

<a id="practice"></a>
### Mac：试一次连续插队

在这份源码的根目录运行 `make practice`（macOS 14+，Swift 6 命令行工具），打开 `app/build/Freefall-Practice.app`。这是一个独立的模拟桌面，不会替换已安装的 Freefall，也不依赖 Python、账号或模型。

1. **看一次**：选 **连续插队 → 看演示**。浏览器找「搜索」时，先切到日历找「明天」，再去 AGY 找「项目」。留意「待续」一栏：先回日历，最后回浏览器。实际标出的顺序应是 **项目 → 明天 → 搜索**。
2. **自己插队**：点 **填入示例**，按回车开始。在查找中点 **日历 · 明天**，再点 **插队**；等日历开始查找，选 **AGY · 项目**，再次点 **插队**。打字时会先暂停，不必赶在输入过程中提交。
3. **中途改变计划**：点待续任务旁的 **×**，只跳过这一件。点 **暂停** 可以稍后继续；点 **停止** 清空所有待续任务。**改做这句** 用新指令替换当前任务，不再恢复被替换的步骤。

还可以试 **中途改口**、**找回网页**、**先找再点** 和 **摘录文字**。点击或写入会停下来等你核对。想自己试，输入「你能做什么」或点示例填入，再按回车。

默认只用分段文字模拟语音。若本机已装 Tingting 声音，可用 `FREEFALL_NARRATION=1 make practice` 为个人练习生成本地示例配音；启动练习后点 **开启配音**。只播放预制的示例，不朗读草稿。练习不录音、不读取真实窗口、标签页或剪贴板。

<a id="together"></a>
### Mac：在两个应用间接着做

在 **本机识屏** 下打开菜单栏水滴。先试 **先找再点**：让一个「搜索」按钮出现在屏幕上，点 **填入**，也可以把「搜索」换成眼前的按钮名。点 **开始** 后只会标出位置。看到「接着试：点它」后，点一次填入，再提交、核对并确认，才会真的点击。已有手写草稿不会被示例覆盖。

浮窗里点 **试一试**，或者用文字问「你能做哪些事情？」即可看示例。查看示例不需要授权，也不会启动麦克风。想连续说话时，主动点 **开始说话**；「等一下」可以打断正在做的事。语音期间开始打字会停止收音，迟到的语音不会抢回操作权。

**临时插队**：在查找、暂停或等待确认时，输入「切到日历，查找明天」，点 **插队**（⌘↩）。语音或打字也可以直接说「插队，切到日历，查找明天」。最多暂存 5 件。回车提交普通的新指令仍是改做，不是插队。

- 临时任务完成后，从最近暂存的任务继续，只重新定位还没完成的步骤。返回时会复核原应用、窗口及可用的文档标识或窗口标题；无法核对就停下。之前的点击或输入确认作废，回来要重新确认。
- **前台调度**：原应用缩到屏幕侧边时，只有能确定是原来的单个窗口，才会把它切回来。窗口展开后会再次核对，不会在缩略图上点击。若切换了文档，或多个窗口无法区分，请手动切回目标，再发起这一步。
- 临时任务失败、被取消或确认超时，不会自动切回。看过提示再点 **继续**，或者移除不需要的待续任务。**停止**、**结束** 或连按两次 **Esc** 会清空整组任务。

- **切换应用**：使用已运行应用的显示名，例如「切到 Antigravity」。Antigravity 已在运行时，也可以说「切到 AGY」。它只切到桌面应用，不运行终端命令。
- **找回网页**：说「打开浏览器的项目看板网页」，把「项目看板」换成已打开的标签标题；也可以指定「打开 Chrome 里的项目看板标签页」。先找完整标题，再找唯一包含关键词的标签。匹配多处时，点 **修改标签名**，补充关键词后再试。不会重放后续步骤，不新开网页、不搜索。
- **中途改口**：先打开日历，说「切到日历，查找今天」。应用名明确后可以先切过去，不必等整句话说完。接着说「改成明天」，或先说「选错了」，等它停下来问，再答「明天」。改口会撤销旧的点击或输入确认，换目标后需要重新核对。
- **暂停或结束**：「等一下」暂停，「继续」按当前界面重新定位。手动接管会打断操作。点 **结束** 或连按两次 Esc，取消未执行的步骤并关麦；已经执行的动作不会撤销。
- **摘录文字**：先在目标应用里点好普通文本框，回来源应用选中文字，说「把选中的文字放到备忘录」。核对应用和内容后确认。通过辅助功能读取选区，不借用剪贴板，不按回车。

切换应用、选择已开的标签和滚动直接执行。点击或输入前会先请你确认。「点它」会重新定位，而不是复用旧坐标。

**找不到想要的标签？** 没指定浏览器时，先用前台浏览器，其次是 Chrome，再其次是唯一运行的受支持浏览器。只在该浏览器当前桌面上可见、允许共享的窗口里核对标签栏。若无法核实共享状态，在浮窗点 **重新检测**。它只检查录屏授权与可共享的屏幕，不截取画面。检测通过且输入框为空时，点 **取回口令** 可以填回找标签的那一句，核对后自行提交；不会恢复后续滚动或输入。明确未共享的窗口请手动操作。

**已打开辅助功能，仍然无法操作？** 在浮窗点 **请求授权**，到「系统设置 → 隐私与安全性 → 辅助功能」打开 Freefall。回来会自动检测。若开关已开仍无效，移除旧的 Freefall，再用「＋」添加“应用程序”里的 Freefall。看到「辅助功能已生效」后再提交草稿，授权本身不会执行指令或打开麦克风。若提示「输入监控」，请按该提示单独处理。

「一起做」使用本机普通话识别和指令解析，按步骤查询目标应用的辅助功能控件，必要时只识别目标窗口。它不连接云端 Live，不用 API Key。它能组合切换、查找、点击、滚动、输入和选区传递。文档理解和填表请用[表格助手](#mac-forms)。受保护窗口需要手动交接内容，发送、付款、删除等操作请自行完成。

要试用不执行的操作，点 **单步工具** 或 **识屏练习**；历史重试仍只预演。未打开协作浮窗时，按住说话快捷键是原来的单步听写。浮窗打开时，按一次快捷键可开关连续语音。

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

以下是原有的单步工具用法。

1. 在引导第 4 步选择 **本机识屏**，第 5 步点 **开始预演**。已完成引导？点菜单栏水滴 → **识屏练习**。这次练习只读取练习窗口；请把窗口完整放在一块屏幕内。看到文字周围的橙色标记即表示已定位。
2. 按住 **Control + Option + 空格** 说话，松开检查草稿。如果首选快捷键已被输入法或其他应用占用，Freefall 会尝试 **Control + Shift + 空格**，以弹窗显示为准。首次允许麦克风和语音识别后再按一次。若系统没有设备端普通话识别，直接打字。每次听写最长 20 秒。
3. 在其他应用中试用时，保留 **预演**，把目标文字放在主屏幕上。例如页面中有“搜索”，就输入 **查找 搜索**。默认不会识别 Freefall 自己的窗口。查找允许部分匹配，只移动提示标记。点击要求完整、唯一的匹配。
4. 需要实际操作时才启用后台或前台模式，并按系统提示允许辅助功能和输入监控。试用时先用空白测试窗口。连按两次 **Esc** 可停止。

**重试一条历史口令。** 点菜单栏水滴，在「最近」中点整行或右侧的 **重试**。Freefall 切换到预演，按当前画面重新定位，不沿用上次的坐标、执行模式或确认。结果会另记一条，输入框里的草稿不会被覆盖。点 **历史** 可重试更早的记录。

- **改后重试**：在独立编辑框里把不支持的请求改成单步口令，再点 **预演重试**。取消不会改变原记录。
- **确认重试**：选择其他模型时先核对内容；云模型可能收到口令和画面。任务运行、听写或实时模式开启时，重试会暂时停用。

**为什么有些长指令不能直接执行？** 单步工具一次只做一个动作。要串联多个动作，请回到 **一起做**。填表是独立入口：历史记录中的微信填表请求可点 **微信取表**，其他文档请求可点 **交给 Codex**。打开窗口不会启动录屏或把原话发到云端。

**录屏开关已打开，Freefall 仍然提示未授权？** 在引导第 2 步或 Freefall 的 **设置 → 隐私 → 屏幕录制** 点 **重新检测**。它只向系统查询有没有可共享的屏幕，不截取画面。首次使用请点 **请求录屏权限** 并在系统弹窗中允许。

如果刚换过安装包，请完全退出并重新打开 Freefall。若仍然无效，在系统设置的 **隐私与安全性 → 录屏与系统录音** 中移除旧的 Freefall 条目，再添加你实际启动的 Freefall.app。请允许录制屏幕，而不是仅录制系统音频。

**端口冲突无需手动处理。** Mac 的“本机识屏”先尝试首选端口（默认 8765）。若被占用，由系统分配空闲端口；应用只使用自己启动的子进程报告的地址，不探测、不接管原来的服务，也不改写首选设置。实际端口可在“设置 → 模型”查看。手动启动的 CLI 仍使用指定端口，不会自行换端口。

| 口令 | Mac 单步识屏的行为 |
| --- | --- |
| `查找 搜索` | 定位屏幕文字，不点击 |
| `点击 搜索` | 定位唯一同名目标，实际点击前再次确认 |
| `向下滚动` / `向上滚动` | 在主屏幕中心滚动；真实模式下提交口令即执行 |
| `输入 你好` | 仅向可识别的普通文本框输入，不按回车。真实输入前再次确认 |

**单步识屏的隐私与边界**：只用本机服务和离线判定器；草稿提交后才开始采集。不要在敏感窗口使用，或在口令中写入密码。OCR 会读错、漏读，文字也未必是按钮；操作回执不等于目标应用已完成任务。常见发送、支付、删除等按钮会被拒绝，其他重要操作也请手动完成。选择云端规划器可能传输屏幕和请求；Live 可能传输持续音频并产生费用。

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

The illustrations and comparison below come from the upstream Mac project. They show its original English UI. The Mac fork offers on-device Together sessions alongside the original single-step dry run. The streaming behavior described below depends on the chosen backend and mode.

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
