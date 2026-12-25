import 'package:flutter/material.dart';

import '../state/app_controller.dart';

class VoicemailView extends StatefulWidget {
  const VoicemailView({super.key, required this.controller});

  final AppController controller;

  @override
  State<VoicemailView> createState() => _VoicemailViewState();
}

class _VoicemailViewState extends State<VoicemailView> {
  String? _playingId;

  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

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
    final items = widget.controller.voicemails;

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!isMobile)
              Padding(
                padding: EdgeInsets.fromLTRB(pad, pad, pad, 12),
                child: Row(
                  children: [
                    Text(
                      'Voicemail',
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
            Expanded(
              child: RefreshIndicator(
                onRefresh: widget.controller.refreshAll,
                child: items.isEmpty
                    ? ListView(
                        children: [
                          const SizedBox(height: 80),
                          Icon(
                            Icons.voicemail_outlined,
                            size: 52,
                            color: theme.colorScheme.outline,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'Your inbox is empty',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Pull down to refresh for new messages.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.outline,
                            ),
                          ),
                        ],
                      )
                    : ListView.builder(
                        padding: EdgeInsets.all(pad),
                        itemCount: items.length,
                        itemBuilder: (context, i) {
                          final vm = items[i];
                          final isPlaying = _playingId == vm.id;
                          return Card(
                            margin: const EdgeInsets.only(bottom: 10),
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      CircleAvatar(
                                        backgroundColor: vm.isRead
                                            ? theme.colorScheme
                                                .surfaceContainerHighest
                                            : theme.colorScheme.primaryContainer,
                                        foregroundColor: vm.isRead
                                            ? theme.colorScheme.onSurfaceVariant
                                            : theme.colorScheme.primary,
                                        child: Icon(
                                          vm.isRead
                                              ? Icons.voicemail_outlined
                                              : Icons.mark_email_unread_outlined,
                                          size: 20,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              vm.fromName ?? vm.fromNumber,
                                              style: theme.textTheme.titleSmall
                                                  ?.copyWith(
                                                fontWeight: vm.isRead
                                                    ? FontWeight.w500
                                                    : FontWeight.bold,
                                              ),
                                            ),
                                            Text(
                                              '${vm.duration.inSeconds}s • ${_formatTimestamp(vm.timestamp)}',
                                              style: theme.textTheme.bodySmall
                                                  ?.copyWith(
                                                color: theme.colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      IconButton.filledTonal(
                                        tooltip: isPlaying ? 'Pause' : 'Play',
                                        icon: Icon(
                                          isPlaying
                                              ? Icons.pause
                                              : Icons.play_arrow,
                                        ),
                                        onPressed: () {
                                          setState(() {
                                            _playingId =
                                                isPlaying ? null : vm.id;
                                          });
                                          if (!vm.isRead) {
                                            widget.controller
                                                .markVoicemailRead(vm.id, true);
                                          }
                                        },
                                      ),
                                      const SizedBox(width: 4),
                                      IconButton(
                                        tooltip: 'Delete',
                                        icon: const Icon(Icons.delete_outline),
                                        onPressed: () => widget.controller
                                            .deleteVoicemail(vm.id),
                                      ),
                                    ],
                                  ),
                                  if (vm.transcript != null &&
                                      vm.transcript!.isNotEmpty) ...[
                                    const SizedBox(height: 10),
                                    Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(10),
                                      decoration: BoxDecoration(
                                        color: theme
                                            .colorScheme.surfaceContainerHighest
                                            .withValues(alpha: 0.6),
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Text(
                                        vm.transcript!,
                                        style: theme.textTheme.bodySmall,
                                      ),
                                    ),
                                  ],
                                ],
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
