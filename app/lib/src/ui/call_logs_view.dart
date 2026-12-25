import 'package:flutter/material.dart';
import 'package:ooma_client/ooma_client.dart';

import '../state/app_controller.dart';

class CallLogsView extends StatefulWidget {
  const CallLogsView({super.key, required this.controller});

  final AppController controller;

  @override
  State<CallLogsView> createState() => _CallLogsViewState();
}

class _CallLogsViewState extends State<CallLogsView> {
  OomaCallDirection? _filter;

  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  static String _formatPhone(String raw) {
    final digits = raw.replaceAll(RegExp(r'\D'), '');
    if (digits.length == 10) {
      return '(${digits.substring(0, 3)}) ${digits.substring(3, 6)}-${digits.substring(6)}';
    }
    if (digits.length == 11 && digits.startsWith('1')) {
      return '(${digits.substring(1, 4)}) ${digits.substring(4, 7)}-${digits.substring(7)}';
    }
    return raw;
  }

  static String _formatTimestamp(DateTime dt) {
    final local = dt.toLocal();
    final month = _months[local.month - 1];
    final hour12 = local.hour % 12 == 0 ? 12 : local.hour % 12;
    final minute = local.minute.toString().padLeft(2, '0');
    final amPm = local.hour < 12 ? 'AM' : 'PM';
    return '$month ${local.day}, $hour12:$minute $amPm';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isMobile = MediaQuery.sizeOf(context).width < 760;
    final pad = isMobile ? 16.0 : 24.0;
    final logs = _filter == null
        ? widget.controller.callLogs
        : widget.controller.callLogs
            .where((c) => c.direction == _filter)
            .toList();

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!isMobile)
              Padding(
                padding: EdgeInsets.fromLTRB(pad, pad, pad, 8),
                child: Row(
                  children: [
                    Text(
                      'Call Logs',
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: 'Refresh',
                      onPressed: widget.controller.refreshAll,
                      icon: const Icon(Icons.refresh),
                    ),
                  ],
                ),
              ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.fromLTRB(pad, isMobile ? 12 : 4, pad, 12),
              child: Row(
                children: [
                  FilterChip(
                    label: const Text('All'),
                    selected: _filter == null,
                    onSelected: (_) => setState(() => _filter = null),
                  ),
                  const SizedBox(width: 8),
                  for (final dir in OomaCallDirection.values) ...[
                    FilterChip(
                      label: Text(
                        dir.name[0].toUpperCase() + dir.name.substring(1),
                      ),
                      selected: _filter == dir,
                      onSelected: (_) => setState(() => _filter = dir),
                    ),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: widget.controller.refreshAll,
                child: logs.isEmpty
                    ? ListView(
                        children: [
                          const SizedBox(height: 80),
                          Icon(
                            Icons.history_toggle_off,
                            size: 48,
                            color: theme.colorScheme.outline,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'No calls found',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      )
                    : ListView.builder(
                        padding: EdgeInsets.fromLTRB(pad, 0, pad, pad),
                        itemCount: logs.length,
                        itemBuilder: (context, i) {
                          final log = logs[i];
                          final (icon, color) = switch (log.direction) {
                            OomaCallDirection.incoming => (
                                Icons.call_received,
                                Colors.green,
                              ),
                            OomaCallDirection.outgoing => (
                                Icons.call_made,
                                theme.colorScheme.primary,
                              ),
                            OomaCallDirection.missed => (
                                Icons.call_missed,
                                theme.colorScheme.error,
                              ),
                          };
                          final mins = log.duration.inMinutes;
                          final secs = (log.duration.inSeconds % 60)
                              .toString()
                              .padLeft(2, '0');
                          final formatted = _formatPhone(log.phoneNumber);
                          return Card(
                            margin: const EdgeInsets.only(bottom: 8),
                            child: ListTile(
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 4,
                              ),
                              leading: CircleAvatar(
                                backgroundColor: color.withValues(alpha: 0.14),
                                foregroundColor: color,
                                child: Icon(icon, size: 20),
                              ),
                              title: Text(
                                log.contactName ?? formatted,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                '${log.line} • ${mins}m ${secs}s • ${_formatTimestamp(log.timestamp)}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              trailing: IconButton.filledTonal(
                                tooltip: 'Call back',
                                icon: const Icon(Icons.call_outlined, size: 18),
                                onPressed: () => widget.controller
                                    .callNumber(log.phoneNumber),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
