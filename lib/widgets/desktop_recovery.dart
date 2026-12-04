import 'package:flutter/material.dart';

import '../models/device.dart';
import '../screens/remote_keyboard_screen.dart';
import '../screens/terminal_screen.dart';
import '../ssh/ssh_session.dart';

class DesktopRecovery extends StatelessWidget {
  const DesktopRecovery({
    super.key,
    required this.device,
    required this.session,
    required this.stage,
    required this.details,
    required this.onRetry,
  });

  final Device device;
  final SshSession? session;
  final String stage;
  final String details;
  final VoidCallback onRetry;

  bool get _connected =>
      session?.isConnected == true &&
      session?.deviceId == device.id &&
      session?.client != null;

  void _open(BuildContext context, {required bool keyboard}) {
    final target = session;
    if (target == null || !_connected) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Reconnect over SSH to use this tool.')),
      );
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => keyboard
            ? RemoteKeyboardScreen(device: device, session: target)
            : TerminalScreen(device: device, session: target),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final connected = _connected;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Live desktop unavailable',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        Text(
          'Stopped at · $stage',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        SelectableText(details),
        if (!connected) ...[
          const SizedBox(height: 8),
          const Text(
            'Remote keyboard and Terminal need a connection to this PC.',
          ),
        ],
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
            OutlinedButton.icon(
              onPressed: connected
                  ? () => _open(context, keyboard: true)
                  : null,
              icon: const Icon(Icons.keyboard_outlined),
              label: const Text('Remote keyboard'),
            ),
            OutlinedButton.icon(
              onPressed: connected
                  ? () => _open(context, keyboard: false)
                  : null,
              icon: const Icon(Icons.terminal),
              label: const Text('Terminal'),
            ),
          ],
        ),
      ],
    );
  }
}
