import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:ooma_client/ooma_client.dart';

import '../state/android_audio_io.dart';
import '../state/app_controller.dart';
import '../state/update_checker.dart';
import 'animated_widgets.dart';
import 'call_logs_view.dart';
import 'contacts_view.dart';
import 'dashboard_view.dart';
import 'dialer_view.dart';
import 'permissions_sheet.dart';
import 'settings_view.dart';
import 'update_dialog.dart';
import 'voicemail_view.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.controller});

  final AppController controller;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  AppController get controller => widget.controller;
  bool _checkedPerms = false;
  bool _checkedUpdate = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!kIsWeb && Platform.isAndroid) {
        _checkPermissions();
      }
      _checkForUpdates();
    });
  }

  Future<void> _checkForUpdates() async {
    if (_checkedUpdate || !mounted) return;
    _checkedUpdate = true;
    final info = await UpdateChecker.checkForUpdate();
    if (info != null && mounted) {
      await showUpdateDialog(context, info);
    }
  }

  Future<void> _checkPermissions() async {
    if (_checkedPerms || !mounted) return;
    _checkedPerms = true;
    try {
      final status = await AndroidPermissions.getStatus();
      if (!status.allCoreGranted && mounted) {
        await showPermissionsSheet(context);
      }
    } catch (_) {}
  }

  static const _destinations = <(AppTab, String, IconData)>[
    (AppTab.dashboard, 'Dashboard', Icons.dashboard_outlined),
    (AppTab.dialer, 'Dialer', Icons.dialpad),
    (AppTab.calls, 'Calls', Icons.history),
    (AppTab.voicemail, 'Voicemail', Icons.voicemail),
    (AppTab.contacts, 'Contacts', Icons.contacts_outlined),
    (AppTab.settings, 'Settings', Icons.settings_outlined),
  ];

  Widget _buildBody(AppTab tab) {
    final child = switch (tab) {
      AppTab.dashboard => DashboardView(controller: controller),
      AppTab.dialer => DialerView(controller: controller),
      AppTab.calls => CallLogsView(controller: controller),
      AppTab.voicemail => VoicemailView(controller: controller),
      AppTab.contacts => ContactsView(controller: controller),
      AppTab.settings => SettingsView(controller: controller),
    };
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (widget, anim) => FadeTransition(
        opacity: anim,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.025),
            end: Offset.zero,
          ).animate(anim),
          child: widget,
        ),
      ),
      child: KeyedSubtree(key: ValueKey(tab), child: child),
    );
  }

  Widget _buildIncomingBanner(BuildContext context, {required bool compact}) {
    final theme = Theme.of(context);
    final caller = controller.activeCallerName ??
        controller.activeCallNumber ??
        'Unknown';
    final sub = controller.activeCallerName != null
        ? (controller.activeCallNumber ?? '')
        : '';

    if (compact) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: Material(
          color: theme.colorScheme.primaryContainer,
          borderRadius: BorderRadius.circular(20),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    PulseRing(
                      color: Colors.green,
                      size: 46,
                      child: CircleAvatar(
                        radius: 19,
                        backgroundColor: Colors.green.withValues(alpha: 0.2),
                        child: const Icon(
                          Icons.ring_volume,
                          color: Colors.green,
                          size: 20,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Incoming call',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onPrimaryContainer
                                  .withValues(alpha: 0.8),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            caller,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: theme.colorScheme.onPrimaryContainer,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (sub.isNotEmpty)
                            Text(
                              sub,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onPrimaryContainer
                                    .withValues(alpha: 0.85),
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: theme.colorScheme.error,
                          foregroundColor: theme.colorScheme.onError,
                        ),
                        onPressed: controller.declineCall,
                        icon: const Icon(Icons.call_end, size: 18),
                        label: const Text('Decline'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.green,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: controller.answerCall,
                        icon: const Icon(Icons.call, size: 18),
                        label: const Text('Answer'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Material(
      color: theme.colorScheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            PulseRing(
              color: Colors.green,
              size: 40,
              child: Icon(
                Icons.ring_volume,
                color: theme.colorScheme.onPrimaryContainer,
                size: 20,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                sub.isNotEmpty
                    ? 'Incoming call: $caller ($sub)'
                    : 'Incoming call: $caller',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: theme.colorScheme.onPrimaryContainer,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.green,
                foregroundColor: Colors.white,
              ),
              onPressed: controller.answerCall,
              icon: const Icon(Icons.call),
              label: const Text('Answer'),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: theme.colorScheme.error,
                foregroundColor: theme.colorScheme.onError,
              ),
              onPressed: controller.declineCall,
              icon: const Icon(Icons.call_end),
              label: const Text('Decline'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRailSipStatus(
    BuildContext context, {
    required bool extended,
    required String label,
    required String tooltip,
    required Color color,
    required IconData icon,
    required bool connecting,
  }) {
    final theme = Theme.of(context);

    if (!extended) {
      return Tooltip(
        message: tooltip,
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.14),
            shape: BoxShape.circle,
          ),
          child: connecting
              ? SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: color,
                  ),
                )
              : Icon(icon, color: color, size: 18),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Tooltip(
        message: tooltip,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: color.withValues(alpha: 0.28)),
          ),
          child: Row(
            children: [
              if (connecting)
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: color,
                  ),
                )
              else
                Icon(icon, color: color, size: 16),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final selectedIndex =
            _destinations.indexWhere((d) => d.$1 == controller.tab);
        final size = MediaQuery.sizeOf(context);
        final isPhone = !kIsWeb &&
            (Platform.isAndroid || Platform.isIOS) &&
            size.shortestSide < 600;
        final wide = !isPhone && size.width >= 760;
        final extended = size.width >= 1080;
        final isIncoming = controller.callState == CallState.incomingRinging;
        final connecting = controller.callState == CallState.registering;
        final (sipLabel, sipTooltip, sipColor, sipIcon) =
            switch (controller.callState) {
          CallState.ready => (
              'Ready',
              'Connected and ready for calls',
              Colors.green,
              Icons.phone_enabled,
            ),
          CallState.registering => (
              'Connecting…',
              'Connecting to phone service…',
              Colors.amber,
              Icons.sync,
            ),
          CallState.idle => (
              'Reconnecting…',
              'Offline — reconnecting automatically',
              Theme.of(context).colorScheme.error,
              Icons.phone_disabled,
            ),
          CallState.dialing => (
              'Dialing…',
              'Dialing…',
              Theme.of(context).colorScheme.primary,
              Icons.phone_in_talk,
            ),
          CallState.ringing => (
              'Ringing…',
              'Ringing…',
              Theme.of(context).colorScheme.primary,
              Icons.ring_volume,
            ),
          CallState.incomingRinging => (
              'Incoming',
              'Incoming call',
              Colors.green,
              Icons.ring_volume,
            ),
          CallState.active => (
              'In call',
              'In call',
              Colors.green,
              Icons.phone_in_talk,
            ),
          CallState.ended => (
              'Call ended',
              'Call ended',
              Theme.of(context).colorScheme.outline,
              Icons.phone_enabled,
            ),
        };

        if (wide) {
          return Scaffold(
            body: Row(
              children: [
                SizedBox(
                  width: extended ? 210 : 80,
                  child: Material(
                    color: Theme.of(context).colorScheme.surface,
                    child: Column(
                      children: [
                        Expanded(
                          child: NavigationRail(
                            selectedIndex: selectedIndex,
                            extended: extended,
                            minExtendedWidth: 210,
                            onDestinationSelected: (i) =>
                                controller.selectTab(_destinations[i].$1),
                            leading: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              child: extended
                                  ? Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.phone_in_talk_rounded,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .primary,
                                          size: 24,
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          'DialLad',
                                          style: Theme.of(context)
                                              .textTheme
                                              .titleMedium
                                              ?.copyWith(
                                                fontWeight: FontWeight.w700,
                                              ),
                                        ),
                                      ],
                                    )
                                  : Icon(
                                      Icons.phone_in_talk_rounded,
                                      color:
                                          Theme.of(context).colorScheme.primary,
                                      size: 28,
                                    ),
                            ),
                            destinations: [
                              for (final d in _destinations)
                                NavigationRailDestination(
                                  icon: Icon(d.$3),
                                  label: Text(d.$2),
                                ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 8, bottom: 16),
                          child: _buildRailSipStatus(
                            context,
                            extended: extended,
                            label: sipLabel,
                            tooltip: sipTooltip,
                            color: sipColor,
                            icon: sipIcon,
                            connecting: connecting,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const VerticalDivider(width: 1),
                Expanded(
                  child: Column(
                    children: [
                      AnimatedSize(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        child: isIncoming
                            ? _buildIncomingBanner(context, compact: false)
                            : const SizedBox.shrink(),
                      ),
                      Expanded(child: _buildBody(controller.tab)),
                    ],
                  ),
                ),
              ],
            ),
          );
        }

        // Compact mobile navigation shows the top 5 primary destinations.
        final mobileItems = _destinations.take(5).toList();
        final mobileIdx =
            mobileItems.indexWhere((d) => d.$1 == controller.tab);
        return Scaffold(
          appBar: AppBar(
            title: Text(_destinations[selectedIndex].$2),
            actions: [
              if (controller.tab == AppTab.contacts)
                IconButton(
                  tooltip: 'Add Contact',
                  icon: const Icon(Icons.person_add_outlined),
                  onPressed: () async {
                    final msg = await showAddContactDialog(context, controller);
                    if (msg != null && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(msg)),
                      );
                    }
                  },
                ),
              Tooltip(
                message: sipTooltip,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: connecting
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: sipColor,
                          ),
                        )
                      : Icon(sipIcon, color: sipColor, size: 22),
                ),
              ),
              IconButton(
                tooltip: 'Settings',
                icon: const Icon(Icons.settings_outlined),
                onPressed: () => controller.selectTab(AppTab.settings),
              ),
            ],
          ),
          body: Column(
            children: [
              AnimatedSize(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                child: isIncoming
                    ? _buildIncomingBanner(context, compact: true)
                    : const SizedBox.shrink(),
              ),
              Expanded(child: _buildBody(controller.tab)),
            ],
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: mobileIdx < 0 ? 0 : mobileIdx,
            onDestinationSelected: (i) =>
                controller.selectTab(mobileItems[i].$1),
            destinations: [
              for (final d in mobileItems)
                NavigationDestination(icon: Icon(d.$3), label: d.$2),
            ],
          ),
        );
      },
    );
  }
}
