# Security

Freefall can see your screen and, in `--live` mode, control your mouse and keyboard. Treat it like any tool with those powers.

## Reporting a vulnerability

Please report privately to the maintainers (open a private security advisory on the repository once it is public). Do not open a public issue for vulnerabilities. We aim to reply within 7 days.

## Mac local session (一起做)

- Grant Accessibility to the installed Freefall app, not the shell that launched it. The app checks its own trust and requires a working stop tap before control. Rechecking a permission does not enable the microphone or submit a pending command.
- An explicit tab request matches local tab titles in a single running browser. It only uses native tab controls in visible, unprotected windows, not page text, screen captures, browser automation scripts or a web search. It requires a unique match and checks the selected state before continuing.
- Correcting a target invalidates outstanding approvals. A new browser title after a failed match must not revive dropped clicks, scrolling, input, or app switches. A display check can restore just the tab request as an editable draft; it cannot execute it.
- Explicit detours keep up to five pending tasks in memory. The queue uses short action labels, not input or selected text. To resume, the Mac compares the original process, window and available document identifier or title. Missing or changed identity stops that return. A window title is not proof that its content is unchanged: targets are looked up again and earlier click or input approvals never transfer.
- A Stage Manager thumbnail may justify reactivation only for one unambiguous, non-minimized window with its original process, window number and document identity. A thumbnail cannot authorize a target lookup or action. After activation the full-size window must pass the original geometry, sharing and document checks.
- Only successful completion unwinds the queue automatically. A failed or cancelled detour waits for a decision. Stop, session end and leaving operate mode discard pending tasks.

<a id="dialogue-218"></a>
## Mac dialogue companion (随声·对话, build 218)

- This separate menu app is a microphone and text bridge, not the desktop executor. It neither reads screen pixels nor injects input. Launching it or pairing the bridge does not start recording. The user starts a call or enrolment explicitly. Standby **still listens locally** for a double wake. Mute or hang up to close the microphone. Lock-related signals are not an infallible lock detector.
- Pair only from a dedicated, trusted interactive terminal. The bridge uses per-user directories and named pipes, no HTTP server or API keys. Transcripts and timing events go to that terminal. The terminal, coding assistant or cloud provider may log them. The local pipes do not authenticate another process running as the same macOS user. Do not read out secrets or treat voice as permission to run commands.
- Session titles are optional input from the caller. The app does not scan account histories. Choosing a different target previews it locally; the bridge does not forward messages to that target. Closing the bridge or losing the heartbeat ends the paired call.
- Enrolment is local. Only explicit save stores a speaker template in the local Keychain under a separate service; raw enrolment audio is not saved. The app uses a preference to remember whether filtering is required. When enabled, the filter runs before transcription. Missing or unreadable required components must not silently turn filtering off. Nearby voices, overlap and replay can defeat speaker matching: it is not identity verification.
- The public download is ad-hoc signed, not notarized. Model weights and Python environments are separate opt-in downloads. Review [installation and data flow](dialogue/README.md) and use only trusted local dependencies.

## Mac voice companion (随声, build 215)

- This is a separate app identity, not an update to Freefall.app. On-demand Mandarin dictation and the Qwen3.5 text model run on the Mac. The child process is the installed Homebrew llama-server in offline mode on a private Unix socket, not a TCP listener. No API key, chat provider or connection to the Python brain is used.
- Only an explicit mic gesture starts audio. A provisional transcript can stop a task or precompute a plan, never operate the computer. A changed transcript or foreground invalidates a precomputed plan. Double Esc is available while the control tap is armed. Closing the panel stops listening and clears the conversation. Local model caches can remain in the private child process until it exits after inactivity or the app quits.
- The planner has a closed tool vocabulary. It never receives page text or generated drafts. The separate text-generation call has no tools. It may receive selected text or a bounded excerpt from the current window and the user's request. A short excerpt can support follow-ups on the active topic. Changing topic, clearing the conversation or two minutes of inactivity discards that reference. Arithmetic uses a closed numeric expression parser; check the choice of quantities and the units, not just the computed results. Drafts, pending confirmations and return addresses are in memory for this session, not a persistent history. Treat generated answers as suggestions.
- While a click or insertion is pending, a text-only classifier may propose a detour, an edit, replacement, dismissal or waiting. It sees the new utterance and type of action, not the field contents. It cannot authorize the pending action. A revised draft must be previewed in the original document. Returning from a detour rechecks the document and retires the old approval.
- Real switching, scrolling, media and appearance actions can occur without a preview. A click or normal insertion requires a fresh confirmation. Continuous dictation is a separate, explicit mode bound to a verified field; stop it before moving elsewhere. A spoken confirmation is not speaker authentication. Do not leave the microphone open around untrusted audio.
- No automatic send, synthetic Return, model-generated shell commands, background chat search, network toggle or payment tool. Copying an answer to the system pasteboard is an explicit user action. Window content shown to a user may still be sensitive; double-check the destination and text before confirming.

## Offline Mac practice

`make practice` builds a separate application with an in-memory desktop. It shares the parser and session runner, not the live Mac adapters. The optional local narration consists of fixed sample sentences generated at build time. It starts muted. No microphone, real window content, clipboard, account, model, or Python service is needed.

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
- For the CLI, grant Screen Recording, Accessibility and Input Monitoring only to the terminal you run it from.
