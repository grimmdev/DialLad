import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../state/android_audio_io.dart';

/// Displays a sleek Material 3 bottom sheet explaining required Android permissions.
Future<void> showPermissionsSheet(BuildContext context) async {
  if (kIsWeb || !Platform.isAndroid) return;
  var status = await AndroidPermissions.getStatus();
  if (!context.mounted) return;

  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheetState) {
        final theme = Theme.of(ctx);
        Future<void> refresh() async {
          final next = await AndroidPermissions.getStatus();
          if (ctx.mounted) setSheetState(() => status = next);
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Finish Setup',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Allow these permissions so DialLad can place calls, alert you in the background, and stay connected.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 18),
                _PermRow(
                  icon: Icons.mic_outlined,
                  title: 'Microphone',
                  subtitle: 'Required for voice calls and recording',
                  granted: status.microphone,
                ),
                const SizedBox(height: 10),
                _PermRow(
                  icon: Icons.notifications_outlined,
                  title: 'Notifications',
                  subtitle: 'Required for incoming call alerts',
                  granted: status.notifications,
                ),
                const SizedBox(height: 10),
                _PermRow(
                  icon: Icons.battery_saver_outlined,
                  title: 'Unrestricted Battery',
                  subtitle: 'Keeps incoming calls reliable when locked',
                  granted: status.batteryUnrestricted,
                  onAction: status.batteryUnrestricted
                      ? null
                      : () async {
                          await AndroidPermissions.requestBatteryUnrestricted();
                          await Future<void>.delayed(
                            const Duration(milliseconds: 400),
                          );
                          await refresh();
                        },
                ),
                const SizedBox(height: 20),
                if (!status.allCoreGranted)
                  FilledButton.icon(
                    onPressed: () async {
                      final next = await AndroidPermissions.requestMissing();
                      if (ctx.mounted) setSheetState(() => status = next);
                      if (next.allCoreGranted &&
                          next.batteryUnrestricted &&
                          ctx.mounted) {
                        Navigator.pop(ctx);
                      }
                    },
                    icon: const Icon(Icons.check_circle_outline),
                    label: const Text('Allow Permissions'),
                  )
                else
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Done'),
                  ),
                if (!status.allCoreGranted) ...[
                  const SizedBox(height: 4),
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Not now'),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    ),
  );
}

class _PermRow extends StatelessWidget {
  const _PermRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.granted,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool granted;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = granted ? Colors.green : theme.colorScheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          CircleAvatar(
            backgroundColor: color.withValues(alpha: 0.14),
            foregroundColor: color,
            child: Icon(icon, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (granted)
            const Icon(Icons.check_circle, color: Colors.green, size: 22)
          else if (onAction != null)
            TextButton(onPressed: onAction, child: const Text('Allow')),
        ],
      ),
    );
  }
}
