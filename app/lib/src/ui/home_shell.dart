import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:ooma_client/ooma_client.dart';

import '../state/android_audio_io.dart';
import '../state/app_controller.dart';
import 'call_logs_view.dart';
import 'contacts_view.dart';
import 'dashboard_view.dart';
import 'dialer_view.dart';
import 'permissions_sheet.dart';
import 'settings_view.dart';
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

  @override
  void initState() {
    super.initState();
    if (!kIsWeb && Platform.isAndroid) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _checkPermissions());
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
    return switch (tab) {
      AppTab.dashboard => DashboardView(controller: controller),
      AppTab.dialer => DialerView(controller: controller),
      AppTab.calls => CallLogsView(controller: controller),
      AppTab.voicemail => VoicemailView(controller: controller),
      AppTab.contacts => ContactsView(controller: controller),
      AppTab.settings => SettingsView(controller: controller),
    };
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
                    CircleAvatar(
                      radius: 20,
                      backgroundColor: Colors.green.withValues(alpha: 0.18),
                      child: const Icon(Icons.ring_volume, color: Colors.green, size: 20),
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
            Icon(Icons.ring_volume, color: theme.colorScheme.onPrimaryContainer),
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

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final selectedIndex =
            _destinations.indexWhere((d) => d.$1 == controller.tab);
        final wide = MediaQuery.sizeOf(context).width >= 760;
        final isIncoming = controller.callState == CallState.incomingRinging;

        if (wide) {
          return Scaffold(
            body: Row(
              children: [
                NavigationRail(
                  selectedIndex: selectedIndex,
                  extended: MediaQuery.sizeOf(context).width >= 1080,
                  onDestinationSelected: (i) =>
                      controller.selectTab(_destinations[i].$1),
                  leading: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Icon(
                      Icons.phone_in_talk_rounded,
                      color: Theme.of(context).colorScheme.primary,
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
                const VerticalDivider(width: 1),
                Expanded(
                  child: Column(
                    children: [
                      if (isIncoming) _buildIncomingBanner(context, compact: false),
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
        final (sipTooltip, sipColor, sipIcon) = switch (controller.callState) {
          CallState.ready => ('Ready to call', Colors.green, Icons.phone_enabled),
          CallState.registering => ('Connecting…', Colors.amber, Icons.sync),
          CallState.idle => ('Offline — tap to reconnect', Theme.of(context).colorScheme.error, Icons.phone_disabled),
          CallState.dialing => ('Dialing…', Theme.of(context).colorScheme.primary, Icons.phone_in_talk),
          CallState.ringing => ('Ringing…', Theme.of(context).colorScheme.primary, Icons.ring_volume),
          CallState.incomingRinging => ('Incoming call', Colors.green, Icons.ring_volume),
          CallState.active => ('In call', Colors.green, Icons.phone_in_talk),
          CallState.ended => ('Call ended', Theme.of(context).colorScheme.outline, Icons.phone_enabled),
        };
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
              IconButton(
                tooltip: sipTooltip,
                onPressed: (controller.callState == CallState.idle ||
                        controller.callState == CallState.ended ||
                        controller.callState == CallState.ready)
                    ? controller.connectSip
                    : null,
                icon: controller.callState == CallState.registering
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: sipColor,
                        ),
                      )
                    : Icon(sipIcon, color: sipColor),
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
              if (isIncoming) _buildIncomingBanner(context, compact: true),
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
