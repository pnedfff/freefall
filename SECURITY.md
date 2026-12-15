# Security

Freefall can see your screen and, in `--live` mode, control your mouse and keyboard. Treat it like any tool with those powers.

## Reporting a vulnerability

Please report privately to the maintainers (open a private security advisory on the repository once it is public). Do not open a public issue for vulnerabilities. We aim to reply within 7 days.

## Mac form assistant

- The normal paste, drop and file-picker paths run locally. They do not search chats or start screen capture. Paste accepts a single file or a native Office representation, never a path copied as plain text.
- The separate experimental WeChat search screen explicitly initiates real app actions, including possible file download and clipboard replacement. It is not a dry-run command. It stops at protected windows and ambiguous targets; automatic retrieval has not been validated end to end in a real WeChat conversation.
- Generating a draft requires a separate confirmation. The form assistant submits the selected field IDs and labels, instructions and reference text through the ChatGPT-authenticated Codex CLI. Check both text boxes before sharing. The form worker does not attach the original file or screen image and does not fall back to an API key.
- Review proposed values before saving a new copy. The assistant preserves the other parts of the original document; do not treat the result as a sanitized document.

## CLI guarantees

- **Dry-run by default.** Nothing is injected unless you pass `--live` and confirm at the prompt.
- **Kill switch.** Esc twice within 1 s stops the run and releases held keys. Real mouse or keyboard input pauses the agent. `--live` refuses to start if the listen-only input tap cannot be installed.
- **Confirmation for irreversible actions.** Sends, deletes, purchases and similar actions need a terminal confirmation in live mode. See the Safety section of the README.
- **No remote telemetry.** Timing logs are local JSONL files under `runs/`. Nothing is sent anywhere except the model and decision providers you configure.
- **No keys on disk.** Keys are read from environment variables at call time. Config files only name the variable. Logs record variable names, never values. Provider error messages are reduced to the error text.
- **Pinned dependencies.** Exact versions in `pyproject.toml`.

## What you should know

- Screenshots of your screen are sent to the model provider you choose, and to the decision provider for risk and verification checks. Use a local server (`ollama:`, `lmstudio:`) if that is not acceptable.
- `runs/*.jsonl` contains the prompts, typed text and model output. Keep it private.
- Exclude apps from capture with `--exclude-app <bundle id>` (for example a password manager).
- Grant Screen Recording, Accessibility and Input Monitoring only to the terminal you run it from.
