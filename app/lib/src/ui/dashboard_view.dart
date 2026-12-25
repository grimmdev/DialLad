import 'package:flutter/material.dart';

import '../state/app_controller.dart';

class DashboardView extends StatelessWidget {
  const DashboardView({super.key, required this.controller});

  final AppController controller;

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
    final status = controller.teloStatus;
    final session = controller.session;
    final theme = Theme.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final isMobile = width < 760;
    final pad = isMobile ? 16.0 : 24.0;
    final crossAxisCount = width >= 960 ? 4 : 2;
    final displayName = (session?.displayName.isNotEmpty == true)
        ? session!.displayName
        : 'Ooma Account';
    final initial = displayName.isNotEmpty ? displayName[0].toUpperCase() : '?';
    final online = status?.online == true;

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1020),
        child: RefreshIndicator(
          onRefresh: controller.refreshAll,
          child: ListView(
            padding: EdgeInsets.all(pad),
            children: [
              if (!isMobile) ...[
                Text(
                  'Dashboard',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 16),
              ],
              Card(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      CircleAvatar(
                        radius: 24,
                        backgroundColor: theme.colorScheme.primaryContainer,
                        foregroundColor: theme.colorScheme.primary,
                        child: Text(
                          initial,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              displayName,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              session?.phoneNumber.isNotEmpty == true
                                  ? _formatPhone(session!.phoneNumber)
                                  : 'Connected account',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: (online ? Colors.green : theme.colorScheme.outline)
                              .withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          online ? 'Online' : 'Syncing',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: online
                                ? Colors.green
                                : theme.colorScheme.outline,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: 'Refresh',
                        onPressed: controller.refreshAll,
                        icon: const Icon(Icons.refresh, size: 20),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              if (status == null)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 48),
                  child: Center(child: CircularProgressIndicator()),
                )
              else
                GridView.count(
                  crossAxisCount: crossAxisCount,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: isMobile ? 1.25 : 1.45,
                  children: [
                    _StatCard(
                      icon: Icons.router_outlined,
                      label: 'Telo Status',
                      value: status.online ? 'Online' : 'Offline',
                      subtitle: status.firmwareVersion,
                      compact: isMobile,
                    ),
                    _StatCard(
                      icon: Icons.voicemail,
                      label: 'Unread Voicemail',
                      value: '${status.unreadVoicemails}',
                      subtitle: 'Inbox',
                      compact: isMobile,
                    ),
                    _StatCard(
                      icon: Icons.phone_missed,
                      label: 'Missed Calls',
                      value: '${status.missedCalls}',
                      subtitle: 'Recent',
                      compact: isMobile,
                    ),
                    _StatCard(
                      icon: Icons.account_balance_wallet_outlined,
                      label: 'Account Tier',
                      value: status.online ? 'Active' : '—',
                      subtitle: status.firmwareVersion,
                      compact: isMobile,
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.icon,
    required this.label,
    required this.value,
    required this.subtitle,
    required this.compact,
  });

  final IconData icon;
  final String label;
  final String value;
  final String subtitle;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(compact ? 14 : 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Icon(icon, color: theme.colorScheme.primary, size: compact ? 22 : 26),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: (compact
                          ? theme.textTheme.titleLarge
                          : theme.textTheme.headlineSmall)
                      ?.copyWith(fontWeight: FontWeight.bold),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
