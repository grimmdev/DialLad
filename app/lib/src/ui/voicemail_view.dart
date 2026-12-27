import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../state/app_controller.dart';
import 'animated_widgets.dart';

class VoicemailView extends StatefulWidget {
  const VoicemailView({super.key, required this.controller});

  final AppController controller;

  @override
  State<VoicemailView> createState() => _VoicemailViewState();
}

class _VoicemailViewState extends State<VoicemailView> {
  String? _loadingId;

  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  static String _formatDuration(Duration d) {
    final total = d.inSeconds < 0 ? 0 : d.inSeconds;
    final m = total ~/ 60;
    final s = (total % 60).toString().padLeft(2, '0');
    return '$m:$s';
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
                    ? (widget.controller.busy
                        ? ListView(
                            padding: EdgeInsets.all(pad),
                            children: const [
                              ShimmerPlaceholder(height: 82),
                              SizedBox(height: 10),
                              ShimmerPlaceholder(height: 82),
                              SizedBox(height: 10),
                              ShimmerPlaceholder(height: 82),
                            ],
                          )
                        : ListView(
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
                      ))
                    : ListView.builder(
                        padding: EdgeInsets.all(pad),
                        itemCount: items.length,
                        itemBuilder: (context, i) {
                          final vm = items[i];
                          final isPlaying =
                              widget.controller.playingVoicemailId == vm.id;
                          final isLoading = _loadingId == vm.id;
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
                                        tooltip: isPlaying ? 'Stop' : 'Play',
                                        icon: isLoading
                                            ? const SizedBox(
                                                width: 18,
                                                height: 18,
                                                child: CircularProgressIndicator(
                                                  strokeWidth: 2,
                                                ),
                                              )
                                            : Icon(
                                                isPlaying
                                                    ? Icons.stop
                                                    : Icons.play_arrow,
                                              ),
                                        onPressed: isLoading
                                            ? null
                                            : () async {
                                                setState(
                                                  () => _loadingId = vm.id,
                                                );
                                                final err = await widget
                                                    .controller
                                                    .togglePlayVoicemail(vm);
                                                if (!mounted) return;
                                                setState(
                                                  () => _loadingId = null,
                                                );
                                                if (err != null && context.mounted) {
                                                  ScaffoldMessenger.of(context)
                                                      .showSnackBar(
                                                    SnackBar(
                                                      duration: const Duration(
                                                        seconds: 12,
                                                      ),
                                                      content: SelectableText(
                                                        err,
                                                        maxLines: 4,
                                                      ),
                                                      action: SnackBarAction(
                                                        label: 'Copy',
                                                        onPressed: () {
                                                          Clipboard.setData(
                                                            ClipboardData(
                                                              text: err,
                                                            ),
                                                          );
                                                        },
                                                      ),
                                                    ),
                                                  );
                                                }
                                              },
                                      ),
                                      const SizedBox(width: 4),
                                      IconButton(
                                        tooltip: 'Delete',
                                        icon: const Icon(Icons.delete_outline),
                                        onPressed: () async {
                                          try {
                                            await widget.controller
                                                .deleteVoicemail(
                                              vm.id,
                                              folder: vm.folder,
                                            );
                                          } catch (e) {
                                            if (!context.mounted) return;
                                            ScaffoldMessenger.of(context)
                                                .showSnackBar(
                                              SnackBar(
                                                content: Text(
                                                  'Could not delete voicemail: $e',
                                                ),
                                              ),
                                            );
                                          }
                                        },
                                      ),
                                    ],
                                  ),
                                  if (isPlaying) ...[
                                    const SizedBox(height: 8),
                                    Row(
                                      children: [
                                        Text(
                                          _formatDuration(
                                            widget.controller.voicemailPosition,
                                          ),
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                            color: theme
                                                .colorScheme.onSurfaceVariant,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                        Expanded(
                                          child: SliderTheme(
                                            data: SliderTheme.of(context)
                                                .copyWith(
                                              trackHeight: 3,
                                              thumbShape:
                                                  const RoundSliderThumbShape(
                                                enabledThumbRadius: 6,
                                              ),
                                              overlayShape:
                                                  const RoundSliderOverlayShape(
                                                overlayRadius: 12,
                                              ),
                                            ),
                                            child: Slider(
                                              min: 0,
                                              max: (widget
                                                          .controller
                                                          .voicemailDuration
                                                          .inMilliseconds >
                                                      0
                                                  ? widget
                                                      .controller
                                                      .voicemailDuration
                                                      .inMilliseconds
                                                  : 1000)
                                                  .toDouble(),
                                              value: widget
                                                  .controller
                                                  .voicemailPosition
                                                  .inMilliseconds
                                                  .clamp(
                                                    0,
                                                    widget
                                                                .controller
                                                                .voicemailDuration
                                                                .inMilliseconds >
                                                            0
                                                        ? widget
                                                            .controller
                                                            .voicemailDuration
                                                            .inMilliseconds
                                                        : 1000,
                                                  )
                                                  .toDouble(),
                                              onChanged: (ms) => widget
                                                  .controller
                                                  .seekVoicemail(
                                                Duration(
                                                  milliseconds: ms.round(),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                        Text(
                                          _formatDuration(
                                            widget.controller.voicemailDuration,
                                          ),
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                            color: theme
                                                .colorScheme.onSurfaceVariant,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                  Builder(
                                    builder: (context) {
                                      final transcript = widget.controller
                                          .voicemailTranscript(vm);
                                      final txLoading = widget.controller
                                          .isTranscribingVoicemail(vm.id);
                                      final txError = widget.controller
                                          .voicemailTranscriptError(vm.id);
                                      if (!isPlaying &&
                                          transcript == null &&
                                          !txLoading &&
                                          txError == null) {
                                        return const SizedBox.shrink();
                                      }
                                      return Padding(
                                        padding: const EdgeInsets.only(top: 10),
                                        child: Container(
                                          width: double.infinity,
                                          padding: const EdgeInsets.all(10),
                                          decoration: BoxDecoration(
                                            color: theme.colorScheme
                                                .surfaceContainerHighest
                                                .withValues(alpha: 0.6),
                                            borderRadius:
                                                BorderRadius.circular(10),
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                children: [
                                                  Icon(
                                                    Icons.subtitles_outlined,
                                                    size: 14,
                                                    color: theme.colorScheme
                                                        .onSurfaceVariant,
                                                  ),
                                                  const SizedBox(width: 6),
                                                  Text(
                                                    'Transcript',
                                                    style: theme
                                                        .textTheme.labelSmall
                                                        ?.copyWith(
                                                      color: theme.colorScheme
                                                          .onSurfaceVariant,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                                  ),
                                                  const Spacer(),
                                                  if (txLoading)
                                                    const SizedBox(
                                                      width: 12,
                                                      height: 12,
                                                      child:
                                                          CircularProgressIndicator(
                                                        strokeWidth: 1.8,
                                                      ),
                                                    )
                                                  else if (transcript == null)
                                                    TextButton(
                                                      style:
                                                          TextButton.styleFrom(
                                                        visualDensity:
                                                            VisualDensity
                                                                .compact,
                                                        padding:
                                                            const EdgeInsets
                                                                .symmetric(
                                                          horizontal: 8,
                                                        ),
                                                      ),
                                                      onPressed: () => widget
                                                          .controller
                                                          .transcribeVoicemail(
                                                        vm,
                                                      ),
                                                      child: const Text(
                                                        'Transcribe',
                                                      ),
                                                    ),
                                                ],
                                              ),
                                              const SizedBox(height: 4),
                                              if (transcript != null)
                                                SelectableText(
                                                  transcript,
                                                  style: theme
                                                      .textTheme.bodySmall,
                                                )
                                              else if (txLoading)
                                                Text(
                                                  'Transcribing audio on device...',
                                                  style: theme
                                                      .textTheme.bodySmall
                                                      ?.copyWith(
                                                    color: theme.colorScheme
                                                        .onSurfaceVariant,
                                                    fontStyle: FontStyle.italic,
                                                  ),
                                                )
                                              else if (txError != null)
                                                SelectableText(
                                                  txError,
                                                  style: theme
                                                      .textTheme.bodySmall
                                                      ?.copyWith(
                                                    color: theme
                                                        .colorScheme.error,
                                                  ),
                                                )
                                              else
                                                Text(
                                                  'Transcript will appear here once transcribed.',
                                                  style: theme
                                                      .textTheme.bodySmall
                                                      ?.copyWith(
                                                    color: theme.colorScheme
                                                        .onSurfaceVariant,
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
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
