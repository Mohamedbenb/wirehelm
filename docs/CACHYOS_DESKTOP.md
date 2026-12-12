# Wirehelm on CachyOS and KDE Plasma

In Wirehelm, add a new device and choose **CachyOS · KDE Plasma** under **Command environment**. Enter the PC's LAN or tailnet address and use the SSH account already signed into Plasma. A fresh OS installation usually has a different SSH host key. Verify the new key on the PC if Wirehelm prompts you.

Enable OpenSSH on the PC if it is inactive. Use **Install identity** in Wirehelm while connected with a password to authorize your phone’s SSH public key. The Linux installer works with fish and other login shells that can launch `sh`.

```sh
sudo systemctl enable --now sshd
```

## Remote keyboard

Open **Remote keyboard** and tap a key or send a draft. On KDE Wayland, approve the desktop input prompt on the PC. The open keyboard page reuses its current session. Keys, modifiers and saved shortcuts go to the focused window.

**Send text** sets the PC clipboard through Klipper and presses Shift+Insert, a paste shortcut shared by Konsole and standard KDE text fields. For terminals configured to use Ctrl+Shift+V, tap **Paste in terminal**. Both retain the text in the PC clipboard, and Klipper may retain it in clipboard history. The phone clears the draft once the worker confirms it sent the shortcut. A receiving app can still decline paste.

Requires a running Plasma session, Python with GObject bindings, and the KDE XDG Desktop Portal. Typical CachyOS packages are `python-gobject` and `xdg-desktop-portal-kde`. On X11, Wirehelm uses `xdotool`. After a reboot, sign in on the PC once before using Remote keyboard or Live desktop. The Plasma login screen runs separately from your desktop. Once signed in, a locked session can be opened from **Controls → Power controls → Unlock PC**.

## First sign-in after a cold boot (experimental)

The optional [greeter setup](../scripts/plasma-login/setup.sh) allows one SSH account on the PC to run the Wirehelm sign-in helper. It requires Plasma Login Manager on Wayland and a single regular sign-in account.

1. In the checkout on the PC, run `sudo sh scripts/plasma-login/setup.sh YOUR_SSH_USERNAME`.
2. Save your normal PC password using **Set biometric password** in Wirehelm’s **Verify administrator prompt** tool.
3. Reboot the PC and leave it at the physical login screen. Connect to the PC in Wirehelm, tap **Controls → Power controls → Unlock PC**, and verify with Android biometrics. **Unlock PC** in the Edge panel uses the same behavior.
4. Check that the physical monitor opens your usual desktop. Run `sudo sh scripts/plasma-login/setup.sh remove` to remove the helper and its greeter configuration if needed.

The helper verifies the active physical greeter and uses pointer motion to dismiss its idle cover before acquiring focus. It fills the password field using the greeter’s accessibility connection and uses the login button when available, with a temporary Enter key as a fallback. It waits for Plasma to authenticate the password and start the physical desktop session. On build 360, the Edge panel flow was verified after a reboot with no physical interaction at the PC.

## Remember KDE approval

Open the shield in **Remote keyboard** or **Live desktop** and choose **Turn on**. Start that feature and check **Allow the application to do this without asking next time** in KDE’s prompt on the PC before approving. The phone saves the token in secure storage for the verified SSH host and account. Keyboard-only and live desktop approval are independent. KDE can ask again if the saved approval is no longer valid.

**Turn off and forget** in the same dialog clears the token from this phone. You can end current sharing from Plasma. Remote control requires the desktop user to have a running Plasma session.

## Verify an administrator prompt

Open **Tools → Security & privacy → Administrator password** to save, change, or remove the password for the selected SSH account. Wirehelm reuses the same biometric-protected password for administrator commands, power actions that require sudo, first sign-in, and KDE prompts. Actions that the PC already permits continue without requesting the password. Use **Verify administrator prompt** when the PC is already showing a KDE authentication dialog.

Open **Tools → Security & privacy → Verify administrator prompt** on the CachyOS device while the expected KDE prompt is focused. Enter the PC administrator password and press Enter on the phone. Use **Show password** to check it before submitting. Wirehelm checks the focused KDE authentication window and sends the password and Enter through KDE's keyboard portal. The existing keyboard access approval is shared with **Remote keyboard**. KDE may request it on the PC the first time. Wirehelm reads Plasma’s active keyboard map using `xkbcli` (provided by `libxkbcommon` on CachyOS) and sends physical keycodes, including Shift and AltGr when needed. Each character must be directly available in the PC’s active layout. The phone reports when the keys were sent. KDE determines whether authentication succeeded.

**Set biometric password** lets you configure the password in advance. Android encrypts it for the verified SSH host and account. Later, opening the same tool checks for a focused prompt and asks for biometrics before entering the password and submitting it. You can update or forget the saved password from the same screen. The saved password survives a normal reboot and stays usable after the phone's first unlock. The PC needs a signed-in Plasma session.

Enable **Show in Edge panel** in the same tool. **Edge panel → Controls → Verify administrator prompt** shows Android’s biometric dialog over your current screen. Set or update the password from the device tool. The Edge shortcut reuses a matching verified SSH connection or connects with the saved SSH credentials and host key.

## Wake and open the desktop through the Pi

In the Raspberry Pi’s **Network & Pi health** screen, choose the saved computer in **Target PC**. **PC actions** is immediately below the picker. **Wake & open desktop** sends a Wake-on-LAN packet from the Pi and waits for SSH. An already reachable PC shows **Open desktop**. Use **Wake PC** to send the wake packet only, or **Connect to PC** to open the reachable PC’s device screen. **Wake setup** saves the PC’s Ethernet MAC, and route and health details are further down.

Wirehelm connects to the PC with its saved SSH account and uses the same checks as **Unlock PC** before opening **Live desktop**. At the physical Plasma login screen, approve access to the saved PC password using biometrics. An existing locked session asks for phone authentication. An already unlocked session only needs a display check.

Both wake actions show step progress. A timed-out Pi route check retries once. Wirehelm waits up to 60 seconds for the PC’s SSH port after sending a wake packet. The SSH connection step allows 60 seconds and Plasma preparation allows two minutes. **Stop waiting** prevents later steps. The PC may still wake if the Pi already sent the packet. **Retry** starts a new run with a fresh reachability check.

**Run history** keeps the last 20 finished runs on the phone for each Pi and target PC. Expand a run to see step outcomes and retries. History contains the start time and fixed action labels, with no SSH output or credentials. A completed launch means the Live desktop screen opened. That screen handles stream startup and any video errors.

Tap **Check remote access** to check the Pi’s current route to the PC’s SSH port, confirm that the greeter helper is installed and that sudo lists it for the SSH account, and see whether this phone has a saved approval for **Live desktop**. KDE validates that approval when a Live desktop session starts.

Use **Unlock PC** to sign in at the physical Plasma login screen, unlock an existing session and wake the display, or wake the display of an already unlocked desktop. Wirehelm checks the PC’s state over the verified SSH connection. The cold-boot path needs the greeter helper and a saved biometric PC password. The regular unlock uses phone authentication. An already unlocked session needs no prompt.

## Power, text size and displays

**Controls → Power controls** includes Lock, Unlock PC, Sleep, Lock & sleep, Restart and Shut down. Live desktop also offers **Lock & sleep** under its options. Lock & sleep waits for Plasma to report the lock before requesting suspend.

Under **Controls → Display configuration → Plasma text size**, update the General, menu, toolbar, taskbar, window title, fixed-width and small font roles while preserving their families and styles. Plasma’s GTK integration can sync the General font to GTK apps. Apps with their own fonts may need to be reopened or configured separately.

In **Display configuration**, choose **Extend**, **Mirror**, or **Use one display**. For Extend, select the main display, the second display, and its side. Wirehelm enables the selected displays and calculates positions from their resolution, scale, and orientation. **Advanced display settings** contains the individual resolution, refresh rate, scaling, orientation, mirroring, and position controls. Changes apply immediately. **Restore previous settings** is available for 15 seconds.

**Gaming** and **Work** use both displays, make the 180 Hz monitor primary, set Plasma text to its 10 pt default, and add a taskbar on either display that lacks one. **Watching** uses only HDMI with 16 pt text and at least 150% display scaling. Scaling enlarges application controls as well as text. **Restore original display and text settings** restores the original arrangement and fonts saved on the PC. Preset changes can also be undone during the same 15-second window.

**Advanced display settings** offers scaling from 50% to 400% in 5-point increments. Use **Apply and save to preset** to apply the edited display settings and save the resulting arrangement and current Plasma fonts to a chosen preset. A preset’s menu also offers **Save current settings** and, for a customized preset, **Reset to default**. Reset removes the saved customization for the next time that preset is applied. The original layout and font snapshot stays separate.

## Local model

Tap the paperclip beside the message field to insert a UTF-8 text file from Android Files. Wirehelm appends the filename and contents to the editable draft. Each file can be up to 32 KiB. The text is sent to the PC when you send the message and counts toward the selected model context.

In **Chat**, open the **Chat compaction** menu for **Compact now** or enable **Auto-compact** for that PC. The selected Ollama model summarizes older turns and keeps the last two exchanges verbatim, including text files inserted in those exchanges. The full transcript stays visible. Future replies use the summary and recent messages. Automatic compaction uses an estimate and starts before the selected context budget fills. The summary is saved only when chat history is enabled.

Open **Tools → Remote access → Local model** on the connected Linux PC. Tap **Model and context** to choose an installed model for that PC. Refresh checks Ollama and shows whether the selected model is installed or loaded in memory. Wirehelm uses the existing SSH connection and the PC’s loopback Ollama service at `127.0.0.1:11434`. The initial choice is `huihui_ai/qwen2.5-coder-abliterate:14b-instruct`. Choose a token limit for Chat and Agent from the **Max context** dropdown in the model picker. Wirehelm saves it per PC and sends it to Ollama on the next request. Use a value that suits the selected model and the PC’s available memory.

Select output in Terminal or text in an SFTP file preview, then tap **Ask local model**. The excerpt appears in an editable draft. Replies support Markdown, horizontally scrollable code blocks, **Copy code**, and **Paste into terminal**, which opens the command composer. Completed replies show available prompt-token counts, model load time and generation speed.

Each PC keeps its own conversation, draft and active reply while moving between tools. **Stop reply** keeps the text already received. **New chat** clears the conversation. Enable **Save conversation on this phone** in the model picker to retain chat history in encrypted storage across app restarts. Turning it off deletes the saved copy.

### OpenCode on the PC

Open **Tools → Remote access → Local model → OpenCode** on a connected Linux PC. Enter the remote project directory, such as `~/Projects/Wirehelm`, and tap **Open**. Wirehelm remembers the folder for that PC and opens a dedicated terminal through its current SSH connection. OpenCode shows replies, tool progress, and approval requests in the terminal. Use OpenCode’s session picker to reopen a conversation.

Wirehelm starts the `ollama/wirehelm-nemotron-bolt:8k` profile on the PC. Keep the Ollama endpoint on loopback. The launcher prompts through OpenCode before file edits and shell commands. Select another configured local model within OpenCode if needed.

To set up the profile on another PC, install OpenCode, then create the short-context alias in Ollama:

```sh
ollama pull nemotron-3.5-bolt:e4b
printf '%s\n' 'FROM nemotron-3.5-bolt:e4b' 'PARAMETER num_ctx 8192' > /tmp/wirehelm-bolt.Modelfile
ollama create wirehelm-nemotron-bolt:8k -f /tmp/wirehelm-bolt.Modelfile
```

For OpenCode 1, add `wirehelm-nemotron-bolt:8k` to the local `ollama` provider with tool calling enabled, a context limit of 8192, and an output limit of 2048. Use `http://127.0.0.1:11434/v1` as the provider base URL. The PC’s OpenCode permissions still govern each operation.

### PC jobs and model memory

Switch **Local model** from **Chat** to **Agent** and send a task. Open **Agent jobs** from the toolbar to return to its conversation and action history. The same worker handles all prompts and Qwen chooses which tools to call. Each action records its arguments, a result preview, and the path to its full output on the PC.

The agent can list directories, search text and read numbered excerpts under `~/Projects`, run the existing PC and Android diagnostics, and search public results via Brave Search with a Wikipedia fallback. Public search sends search terms to the active provider and returns result titles and links. The PC saves conversations and tool results under `~/.local/state/wirehelm/model-jobs/`, and the worker can finish after the Pixel disconnects. Use absolute project paths or paths relative to `~/Projects`. The host can choose a different project root via `WIREHELM_AGENT_ROOT` in its SSH environment.

Job conversations summarize older turns when they approach the selected context budget. The worker reserves room for tool calls and a reply using a conservative UTF-8 size estimate, retains the current prompt, and keeps the originals on disk. Temporary chat continues to use the existing phone-side conversation.

Inside an Agent job, the model and context buttons set the options for the next turn. The job remembers the latest primary model and context it used. A completed reply shows the model and the prompt tokens Ollama reported when available. Use **Stop job** to interrupt the active turn and **Retry** to submit the latest unsuccessful turn with its original prompt and preceding history.

Tap **Request second opinion** on a completed reply and choose a second model. Wirehelm gives that model the original request and excerpts from recorded tool results. The reviewer can inspect further and saves its answer as a labeled turn in the same job. The next ordinary follow-up uses the job's primary model.

Tap the model name for **Load now**, **Unload now**, the idle timeout, context size, and available GPU memory usage and expiry for loaded models. The default idle timeout is five minutes. An unload requested while a PC job is using that model takes effect after its last active job. With immediate unloading after replies selected, explicit preload keeps the model ready for five minutes.

## Other desktop tools

| Tool | CachyOS backend |
|---|---|
| Live desktop | Approve screen and input sharing in Plasma. Wirehelm uses PipeWire for the selected view, the portal for mouse and keyboard, and GStreamer to send JPEG over SSH. Requires `gst-plugin-pipewire` and either `gst-plugins-good` or `gst-libav`. |
| Screenshot | KDE Spectacle captures a full desktop screenshot. FFmpeg or ImageMagick can resize the preview. |
| Clipboard shelf | Text can use Klipper. Install `wl-clipboard` for image transfers. |
| Camera and audio | FFmpeg and V4L2 for cameras. PipeWire's PulseAudio service supplies microphone sources and desktop output monitors. ALSA remains available when the PulseAudio service is absent. |
| Saved controls | Lock the desktop, check displays, turn displays on and off, and check or mute PipeWire output. Linux power and system templates are available in the device editor. |
| Terminal, SFTP, remote downloads | The existing Linux paths apply. Remote downloads use Python 3. |
| Rooted OTA preparation | Use the Linux avbroot and KernelSU tools in the selected host folder with the existing signing keys. |

The port targets the signed-in KDE Wayland session. Windows display presets, adapter switching and text size controls have no CachyOS controls in this pass.

## Verification

The CachyOS PC granted a keyboard-only portal session and the worker closed it on disconnect. A second approved session produced a PipeWire JPEG in memory and delivered Enter to a focused temporary window. With persistent approval, new keyboard and live desktop workers restored their sessions on the same PC without another prompt. The restored desktop produced a fresh JPEG. The tests discarded the captured pixels and did not exercise the Android app connection.

## Smart bulb

Open the Linux device in Wirehelm and select **Controls → Accessories → Smart bulb**. The SSH host talks to the bulb over its LAN. Use an always-on host such as a Raspberry Pi when you need control while the desktop sleeps.

On a new host, tap **Install TinyTuya** and **Set up bulb**. Enter the bulb's LAN IPv4 address, Smart Life Virtual ID, and Tuya local key. The host verifies the connection before saving the configuration in its private Wirehelm settings. The current screen supports standard Tuya RGB and tunable-white bulbs with data points 20–24. Power and mode changes apply immediately. Moving a slider sends live updates, and releasing it sends the final setting.
