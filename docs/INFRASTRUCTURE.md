# Infrastructure and flight recorder

Open **Home → Infrastructure** and select a saved Linux host, or use **Device → Tools → Device & network → Infrastructure**. Existing SSH sessions are reused. A disconnected host goes through the normal connection and host-key checks. Refresh on demand. SSH latency measures a transport ping.

## Recording

Without the service, a query samples the host on demand. **Enable flight recorder** installs a Python user service through SSH. Requires Linux, Python 3.9+, SQLite with JSON functions and a working systemd user manager. Recording starts at user login and follows the user manager's lifetime. It survives a reboot on disk but cannot observe the interval before that manager starts. No new port, root daemon, Android poller or AI service is needed. **Stop recording** disables auto-start and keeps history.

Default sampling is every 30 seconds, accelerating to 5 seconds above 85% CPU or at the configured RAM threshold. Configure 10–300 seconds, 1–30 days (default 7), RAM, CPU temperature and disk thresholds from the tuning button. Retention is applied at collection time. SQLite reuses freed pages, starts trimming at 230 MiB and limits the main file to 245 MiB. Temporary WAL files and user exports are separate. Trend charts show interval peaks, with at most 100 recent events per view. Tap an event for samples within two minutes either side. Empty intervals provide no evidence. Alerts appear in the dashboard when queried.

The service stores process names, PIDs, resource readings and event categories, excluding command lines, window titles and raw journal messages. Kernel and service events depend on journal permissions. Shutdown evidence can be unavailable even after a clean reboot. Btrfs counters include past errors across mounted filesystems. An increase warrants investigation. SMART and root scrub status are separate, administrator-approved, read-only commands that require smartctl and btrfs-progs. GPU readings prefer the first NVIDIA device and otherwise support AMD sysfs on hosts without the NVIDIA driver.

## Workflows

Open **Devices → Linux host → Tools → Device & network → Workflows**. Enable or update the recorder if prompted. Choose **New workflow**, give it a name and choose a trigger. Add up to eight ordered actions. Tap an existing workflow to edit it, the play icon to run immediately, or the bin to delete it. A host stores up to 20 workflows and the last 40 runs. Refresh to view scheduled results.

For example, select **Memory threshold reached**, add **Record system health** and **Record top memory users**, then **Notify on the Linux desktop**. The notification includes the previous step’s result, which can include process names. **Check SSH and Ollama in parallel** records both service states. An inactive service is a valid observation. A failed step stops the run. Read-only steps can retry once. Conditions compare RAM with the recorder threshold using the same sample for the entire run.

Hourly and 24-hour schedules start from the last save and run at the first eligible sample. Missed intervals coalesce into one run. Events include detected boots, rising threshold crossings, new Btrfs errors, GPU failures and OOM events. Journal access determines which events are available. The recorder must be running for automatic triggers. Manual runs take a fresh sample. The host executes a fixed catalog of actions with its regular user privileges. The Android Pi wake and desktop workflows retain their own interactive sign-in and approval flow.

## Administration and privacy

Process CPU is per core. Termination requires phone authentication, a matching process start time and a Linux pidfd. Wirehelm sends SIGTERM only to a process owned by the SSH account. System services lists loaded system units. Logs are requested separately and can contain sensitive text. Confirm service actions carefully, especially SSH and networking. They use the shared administrator credential flow. A dropped SSH connection can leave the result unknown.

**Export report on host** writes a private JSON snapshot, trends and event list under `~/.local/state/wirehelm/recorder/`. Exports are retained until manually deleted. The service database is `history.db` in the same directory. To inspect or stop the user service locally, use `systemctl --user status wirehelm-recorder` or `systemctl --user disable --now wirehelm-recorder`. To redeploy from the repository run `sh assets/desktop/install_recorder.sh < assets/desktop/recorder.py`. This preserves history. A newer database schema rejects old readers.

Run `python3 -m unittest test.recorder_test` and `flutter test test/infrastructure_test.dart` for focused checks.
