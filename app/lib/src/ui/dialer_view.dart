import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ooma_client/ooma_client.dart';

import '../state/app_controller.dart';
import 'animated_widgets.dart';

class DialerView extends StatefulWidget {
  const DialerView({super.key, required this.controller});

  final AppController controller;

  @override
  State<DialerView> createState() => _DialerViewState();
}

class _DialerViewState extends State<DialerView> {
  bool _showLog = false;

  static const _keys = <List<(String, String)>>[
    [('1', ''), ('2', 'ABC'), ('3', 'DEF')],
    [('4', 'GHI'), ('5', 'JKL'), ('6', 'MNO')],
    [('7', 'PQRS'), ('8', 'TUV'), ('9', 'WXYZ')],
    [('*', ''), ('0', '+'), ('#', '')],
  ];

  static String _formatDuration(Duration d) {
    final hours = d.inHours;
    final mins = (d.inMinutes % 60).toString().padLeft(2, '0');
    final secs = (d.inSeconds % 60).toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$mins:$secs' : '$mins:$secs';
  }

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

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final theme = Theme.of(context);
    final inCall = controller.callState == CallState.dialing ||
        controller.callState == CallState.ringing ||
        controller.callState == CallState.active;
    final isActive = controller.callState == CallState.active;
    final sipLogs = controller.sipLogs;
    final callerName = controller.activeCallerName;
    final displayNum = (inCall && controller.activeCallNumber != null)
        ? _formatPhone(controller.activeCallNumber!)
        : (controller.dialBuffer.isEmpty
            ? ''
            : _formatPhone(controller.dialBuffer));

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // Modern borderless number & Caller ID display.
              SizedBox(
                height: 82,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (callerName != null && callerName.isNotEmpty)
                      Text(
                        callerName,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    Text(
                      displayNum.isEmpty ? ' ' : displayNum,
                      style: theme.textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.5,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (isActive)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (controller.isRecording) ...[
                            const PulsingDot(color: Colors.red, size: 9),
                            const SizedBox(width: 5),
                            const Text(
                              'REC',
                              style: TextStyle(
                                color: Colors.red,
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Text(
                            _formatDuration(controller.callElapsed),
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              // Circular modern keypad with T9 sub-letters.
              for (final row in _keys)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      for (final (digit, letters) in row)
                        SizedBox(
                          width: 74,
                          height: 74,
                          child: Material(
                            color: theme.colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.7),
                            shape: const CircleBorder(),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: () => controller.appendDigit(digit),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
                                    digit,
                                    style:
                                        theme.textTheme.headlineSmall?.copyWith(
                                      fontWeight: FontWeight.w500,
                                      height: 1.0,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    letters,
                                    style:
                                        theme.textTheme.labelSmall?.copyWith(
                                      color:
                                          theme.colorScheme.onSurfaceVariant,
                                      fontSize: 9.5,
                                      letterSpacing: 1.0,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              const SizedBox(height: 20),
              // Bottom action row: Mute / Call or Hang Up / Backspace or Record.
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  SizedBox(
                    width: 60,
                    height: 60,
                    child: inCall
                        ? IconButton.filledTonal(
                            tooltip: controller.muted ? 'Unmute' : 'Mute',
                            onPressed: controller.toggleMute,
                            icon: Icon(
                              controller.muted ? Icons.mic_off : Icons.mic,
                            ),
                          )
                        : IconButton(
                            tooltip: _showLog ? 'Hide Log' : 'Show Log',
                            onPressed: () =>
                                setState(() => _showLog = !_showLog),
                            icon: Icon(
                              _showLog
                                  ? Icons.visibility_off_outlined
                                  : Icons.terminal_outlined,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                  ),
                  SizedBox(
                    width: 74,
                    height: 74,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      transitionBuilder: (child, anim) => ScaleTransition(
                        scale: anim,
                        child: FadeTransition(opacity: anim, child: child),
                      ),
                      child: inCall
                          ? IconButton.filled(
                              key: const ValueKey('hangup'),
                              style: IconButton.styleFrom(
                                backgroundColor: theme.colorScheme.error,
                                foregroundColor: theme.colorScheme.onError,
                              ),
                              tooltip: 'Hang Up',
                              iconSize: 32,
                              onPressed: controller.hangUp,
                              icon: const Icon(Icons.call_end),
                            )
                          : IconButton.filled(
                              key: const ValueKey('call'),
                              style: IconButton.styleFrom(
                                backgroundColor: Colors.green.shade600,
                                foregroundColor: Colors.white,
                                disabledBackgroundColor:
                                    theme.colorScheme.surfaceContainerHighest,
                              ),
                              tooltip: 'Call',
                              iconSize: 32,
                              onPressed: controller.dialBuffer.trim().isEmpty
                                  ? null
                                  : () => controller
                                      .callNumber(controller.dialBuffer),
                              icon: const Icon(Icons.call),
                            ),
                    ),
                  ),
                  SizedBox(
                    width: 60,
                    height: 60,
                    child: inCall
                        ? (isActive
                            ? IconButton.filledTonal(
                                tooltip: controller.isRecording
                                    ? 'Stop recording'
                                    : 'Record call',
                                onPressed: controller.toggleRecording,
                                icon: Icon(
                                  controller.isRecording
                                      ? Icons.stop_circle_outlined
                                      : Icons.fiber_manual_record,
                                  color:
                                      controller.isRecording ? Colors.red : null,
                                ),
                              )
                            : const SizedBox.shrink())
                        : (controller.dialBuffer.isNotEmpty
                            ? IconButton(
                                tooltip: 'Backspace',
                                onPressed: controller.backspaceDigit,
                                icon: const Icon(Icons.backspace_outlined),
                              )
                            : const SizedBox.shrink()),
                  ),
                ],
              ),
              if (inCall && !kIsWeb && Platform.isAndroid) ...[
                const SizedBox(height: 14),
                FilledButton.tonalIcon(
                  style: controller.speakerphone
                      ? FilledButton.styleFrom(
                          backgroundColor: theme.colorScheme.primary,
                          foregroundColor: theme.colorScheme.onPrimary,
                        )
                      : null,
                  onPressed: controller.toggleSpeakerphone,
                  icon: Icon(
                    controller.speakerphone
                        ? Icons.volume_up
                        : Icons.volume_down_outlined,
                  ),
                  label: Text(
                    controller.speakerphone ? 'Speaker On' : 'Speaker',
                  ),
                ),
              ],
              if (isActive &&
                  controller.liveCaptionsEnabled &&
                  controller.liveCaptionText.isNotEmpty) ...[
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.closed_caption_outlined,
                            size: 14,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'Live Captions',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        controller.liveCaptionText,
                        style: theme.textTheme.bodySmall,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
              if (controller.lastRecordingPath != null) ...[
                const SizedBox(height: 12),
                Text(
                  'Saved: ${controller.lastRecordingPath}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
              if (_showLog && sipLogs.isNotEmpty) ...[
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  height: 160,
                  padding: const EdgeInsets.fromLTRB(10, 6, 6, 10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Text(
                            'SIP Log',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            tooltip: 'Copy log',
                            visualDensity: VisualDensity.compact,
                            iconSize: 16,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 28,
                              minHeight: 28,
                            ),
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(text: sipLogs.join('\n')),
                              );
                              if (!context.mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('SIP log copied'),
                                  duration: Duration(seconds: 2),
                                ),
                              );
                            },
                            icon: const Icon(Icons.copy_outlined),
                          ),
                        ],
                      ),
                      Expanded(
                        child: ListView.builder(
                          itemCount: sipLogs.length,
                          itemBuilder: (context, i) => SelectableText(
                            sipLogs[i],
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontFamily: 'monospace',
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
