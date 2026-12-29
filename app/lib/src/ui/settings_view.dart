import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ooma_client/ooma_client.dart';

import '../state/app_controller.dart';
import '../state/update_checker.dart';
import 'permissions_sheet.dart';
import 'update_dialog.dart';

class SettingsView extends StatefulWidget {
  const SettingsView({super.key, required this.controller});

  final AppController controller;

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  static const _swatches = <(String, Color)>[
    ('Teal', Color(0xFF0F766E)),
    ('Blue', Color(0xFF2563EB)),
    ('Indigo', Color(0xFF4F46E5)),
    ('Purple', Color(0xFF7C3AED)),
    ('Orange', Color(0xFFEA580C)),
    ('Rose', Color(0xFFE11D48)),
  ];

  bool _saving = false;
  String? _statusMessage;
  late final TextEditingController _recordingDirCtrl;

  @override
  void initState() {
    super.initState();
    _recordingDirCtrl =
        TextEditingController(text: widget.controller.recordingDir);
  }

  @override
  void dispose() {
    _recordingDirCtrl.dispose();
    super.dispose();
  }

  Future<void> _runSave(String successMsg, Future<void> Function() action) async {
    setState(() {
      _saving = true;
      _statusMessage = null;
    });
    try {
      await action();
      if (mounted) setState(() => _statusMessage = successMsg);
    } catch (e) {
      if (mounted) setState(() => _statusMessage = 'Save failed: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _updateForwardingField(
    Map<String, dynamic> fullPayload,
    int index,
    Map<String, dynamic> patch,
  ) {
    final list = (fullPayload['call_forwarding'] as List<dynamic>? ?? [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    if (index >= list.length) return Future.value();
    list[index] = {
      ...list[index],
      ...patch,
      'isPrimary': list[index]['isPrimary'] ?? true,
    };
    final updated = {
      'call_forwarding': list,
      'hub_device': fullPayload['hub_device'] ?? false,
    };
    return _runSave(
      'Call forwarding saved.',
      () => widget.controller.saveCallForwarding(updated),
    );
  }

  Future<void> _updateMobileField(
    Map<String, dynamic> current,
    Map<String, dynamic> patch,
  ) {
    final updated = {
      'outbound_tc_accepted': null,
      'inbound_tc_accepted': null,
      'enabled': current['enabled'] ?? true,
      'outbound_enabled': current['outbound_enabled'] ?? true,
      'inbound_enabled': current['inbound_enabled'] ?? true,
      ...patch,
    };
    return _runSave(
      'Mobile calling saved.',
      () => widget.controller.saveMobilePreferences(updated),
    );
  }

  Future<void> _updatePrivacyField(
    Map<String, dynamic> current,
    Map<String, dynamic> patch,
  ) {
    final updated = Map<String, dynamic>.from(current)..addAll(patch);
    return _runSave(
      'Privacy saved.',
      () => widget.controller.savePrivacyPreferences(updated),
    );
  }

  Future<void> _updateBlacklistToggle(
    Map<String, dynamic> currentSettings,
    String key,
    bool enabled,
  ) {
    final updated = Map<String, dynamic>.from(currentSettings);
    final entry = Map<String, dynamic>.from(
      (updated[key] as Map?) ?? const {'treatment': 'voicemail'},
    );
    entry['enabled'] = enabled;
    updated[key] = entry;
    return _runSave(
      'Call blocking saved.',
      () => widget.controller.saveBlacklistSettings(updated),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final session = c.session;
    final theme = Theme.of(context);
    final cfPayload = c.callForwarding;
    final cfList = (cfPayload?['call_forwarding'] as List<dynamic>? ?? const []);
    final primaryCf = cfList.isNotEmpty
        ? Map<String, dynamic>.from(cfList.first as Map)
        : null;
    final mobilePrefs = c.mobilePrefs;
    final privacy = c.privacyPrefs;
    final anonBlock =
        privacy?['anonymous_call_block'] as Map<String, dynamic>?;
    final blSettings = c.blacklist?['settings'] as Map<String, dynamic>?;
    final vmPrefs = c.voicemailPrefs;
    final availHours = c.availableHours;
    final phoneNumbersPayload = c.phoneNumbers;
    final phoneList =
        (phoneNumbersPayload?['phone_numbers'] as List<dynamic>? ?? const []);

    final isMobile = MediaQuery.sizeOf(context).width < 760;
    final pad = isMobile ? 16.0 : 24.0;

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: EdgeInsets.all(pad),
          children: [
            if (!isMobile)
              Row(
                children: [
                  Text(
                    'Settings',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const Spacer(),
                  if (_saving)
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              )
            else if (_saving)
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: LinearProgressIndicator(),
              ),
        if (_statusMessage != null) ...[
          const SizedBox(height: 8),
          Text(
            _statusMessage!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
        ],
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Appearance', style: theme.textTheme.titleMedium),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<ThemeMode>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(
                        value: ThemeMode.system,
                        label: Text('Auto'),
                        icon: Icon(Icons.brightness_auto_outlined, size: 18),
                      ),
                      ButtonSegment(
                        value: ThemeMode.light,
                        label: Text('Light'),
                        icon: Icon(Icons.light_mode_outlined, size: 18),
                      ),
                      ButtonSegment(
                        value: ThemeMode.dark,
                        label: Text('Dark'),
                        icon: Icon(Icons.dark_mode_outlined, size: 18),
                      ),
                    ],
                    selected: {c.themeMode},
                    onSelectionChanged: (s) => c.setThemeMode(s.first),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (final (name, color) in _swatches)
                      Tooltip(
                        message: name,
                        child: InkWell(
                          onTap: () => c.setSeedColor(color),
                          customBorder: const CircleBorder(),
                          child: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: color,
                              shape: BoxShape.circle,
                              border: c.seedColor.toARGB32() == color.toARGB32()
                                  ? Border.all(
                                      color: theme.colorScheme.onSurface,
                                      width: 2.5,
                                    )
                                  : null,
                            ),
                            child: c.seedColor.toARGB32() == color.toARGB32()
                                ? const Icon(
                                    Icons.check,
                                    color: Colors.white,
                                    size: 18,
                                  )
                                : null,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text('Sounds & Tones', style: theme.textTheme.titleMedium),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: c.toneProfile == ToneProfile.silent
                          ? null
                          : () => c.previewTone(),
                      icon: const Icon(Icons.volume_up_outlined, size: 18),
                      label: const Text('Preview'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final profile in ToneProfile.values) ...[
                        ChoiceChip(
                          label: Text(profile.label),
                          selected: c.toneProfile == profile,
                          onSelected: (_) {
                            c.setToneProfile(profile);
                            c.previewTone(profile);
                          },
                        ),
                        const SizedBox(width: 8),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (!kIsWeb && !Platform.isAndroid && !Platform.isIOS) ...[
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Audio Levels', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 12),
                  _VolumeSliderRow(
                    icon: Icons.notifications_active_outlined,
                    label: 'Ring Volume',
                    value: c.ringVolume,
                    onChanged: c.setRingVolume,
                  ),
                  _VolumeSliderRow(
                    icon: Icons.volume_up_outlined,
                    label: 'In-Call Volume',
                    value: c.callVolume,
                    onChanged: c.setCallVolume,
                  ),
                  _VolumeSliderRow(
                    icon: Icons.mic_outlined,
                    label: 'Microphone Volume',
                    value: c.micVolume,
                    onChanged: c.setMicVolume,
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Call Recording', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                if (!kIsWeb && Platform.isAndroid)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        c.recordingDir.isEmpty
                            ? 'No folder selected'
                            : c.recordingDir,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      FilledButton.tonalIcon(
                        onPressed: () async {
                          final picked = await c.pickRecordingFolder();
                          if (picked != null && mounted) {
                            _recordingDirCtrl.text = picked;
                            setState(
                              () => _statusMessage = 'Recording folder updated.',
                            );
                          }
                        },
                        icon: const Icon(Icons.folder_open_outlined),
                        label: const Text('Select Recording Folder'),
                      ),
                    ],
                  )
                else if (isMobile)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _recordingDirCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Recording folder (.wav)',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 8),
                      FilledButton.tonal(
                        onPressed: () {
                          c.setRecordingDir(_recordingDirCtrl.text);
                          setState(
                            () => _statusMessage = 'Recording folder updated.',
                          );
                        },
                        child: const Text('Save Folder'),
                      ),
                    ],
                  )
                else
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _recordingDirCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Recording folder (.wav)',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonal(
                        onPressed: () {
                          c.setRecordingDir(_recordingDirCtrl.text);
                          setState(
                            () => _statusMessage = 'Recording folder updated.',
                          );
                        },
                        child: const Text('Save'),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
        if (primaryCf != null && cfPayload != null) ...[
          const SizedBox(height: 16),
          Card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child:
                      Text('Call Forwarding', style: theme.textTheme.titleMedium),
                ),
                SwitchListTile(
                  title: const Text('Ring Mobile App'),
                  value: primaryCf['ring_app'] as bool? ?? false,
                  onChanged: _saving
                      ? null
                      : (v) => _updateForwardingField(
                            cfPayload,
                            0,
                            {'ring_app': v},
                          ),
                ),
                SwitchListTile(
                  title: const Text('Ring Home Telo'),
                  value: primaryCf['ring_local'] as bool? ?? false,
                  onChanged: _saving
                      ? null
                      : (v) => _updateForwardingField(
                            cfPayload,
                            0,
                            {'ring_local': v},
                          ),
                ),
                SwitchListTile(
                  title: const Text('Ring External Number'),
                  subtitle: Text(
                    (primaryCf['external_number'] as String?)?.isNotEmpty == true
                        ? primaryCf['external_number'] as String
                        : 'Not set',
                  ),
                  value: primaryCf['ring_external'] as bool? ?? false,
                  onChanged: _saving
                      ? null
                      : (v) => _updateForwardingField(
                            cfPayload,
                            0,
                            {'ring_external': v},
                          ),
                ),
              ],
            ),
          ),
        ],
        if (mobilePrefs != null) ...[
          const SizedBox(height: 16),
          Card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child:
                      Text('Mobile Calling', style: theme.textTheme.titleMedium),
                ),
                SwitchListTile(
                  title: const Text('Mobile Calling Enabled'),
                  value: mobilePrefs['enabled'] as bool? ?? false,
                  onChanged: _saving
                      ? null
                      : (v) => _updateMobileField(mobilePrefs, {'enabled': v}),
                ),
                SwitchListTile(
                  title: const Text('Inbound Calls'),
                  value: mobilePrefs['inbound_enabled'] as bool? ?? false,
                  onChanged: _saving
                      ? null
                      : (v) => _updateMobileField(
                            mobilePrefs,
                            {'inbound_enabled': v},
                          ),
                ),
                SwitchListTile(
                  title: const Text('Outbound Calls'),
                  value: mobilePrefs['outbound_enabled'] as bool? ?? false,
                  onChanged: _saving
                      ? null
                      : (v) => _updateMobileField(
                            mobilePrefs,
                            {'outbound_enabled': v},
                          ),
                ),
              ],
            ),
          ),
        ],
        if (privacy != null) ...[
          const SizedBox(height: 16),
          Card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child: Text('Privacy', style: theme.textTheme.titleMedium),
                ),
                SwitchListTile(
                  title: const Text('Block Anonymous Calls'),
                  subtitle: Text(
                    'Treatment: ${anonBlock?['treatment'] ?? 'voicemail'}',
                  ),
                  value: anonBlock?['enabled'] as bool? ?? false,
                  onChanged: _saving
                      ? null
                      : (v) => _updatePrivacyField(privacy, {
                            'anonymous_call_block': {
                              'enabled': v,
                              'treatment': anonBlock?['treatment'] ?? 'voicemail',
                            },
                          }),
                ),
                SwitchListTile(
                  title: const Text('Block Outgoing Caller ID'),
                  value: privacy['block_outgoing_caller_id'] as bool? ?? false,
                  onChanged: _saving
                      ? null
                      : (v) => _updatePrivacyField(
                            privacy,
                            {'block_outgoing_caller_id': v},
                          ),
                ),
                ListTile(
                  title: const Text('Default Outgoing Number'),
                  trailing: Text(
                    (privacy['default_outgoing_number'] ?? '').toString(),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (blSettings != null) ...[
          const SizedBox(height: 16),
          Card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child:
                      Text('Call Blocking', style: theme.textTheme.titleMedium),
                ),
                for (final (key, label) in const [
                  ('community_blacklist', 'Community Blocklist'),
                  ('personal_blacklist', 'Personal Blocklist'),
                  ('nomorobo_blacklist', 'Nomorobo'),
                  ('whitelist', 'Whitelist Only'),
                ])
                  if (blSettings[key] is Map)
                    SwitchListTile(
                      title: Text(label),
                      subtitle: Text(
                        'Treatment: ${(blSettings[key] as Map)['treatment'] ?? 'voicemail'}',
                      ),
                      value: (blSettings[key] as Map)['enabled'] as bool? ?? false,
                      onChanged: _saving
                          ? null
                          : (v) => _updateBlacklistToggle(blSettings, key, v),
                    ),
              ],
            ),
          ),
        ],
        if (vmPrefs != null) ...[
          const SizedBox(height: 16),
          Card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child: Text(
                    'Voicemail Settings',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                SwitchListTile(
                  title: const Text('Voicemail Monitoring'),
                  value: vmPrefs['monitoring'] as bool? ?? false,
                  onChanged: _saving
                      ? null
                      : (v) => _runSave(
                            'Voicemail settings saved.',
                            () => widget.controller.saveVoicemailPreferences(
                              monitoring: v,
                              pickupTime:
                                  (vmPrefs['pickup_time'] as num?)?.toInt() ?? 20,
                              minimumDuration:
                                  (vmPrefs['minimum_duration'] as num?)?.toInt() ?? 3,
                            ),
                          ),
                ),
                ListTile(
                  title: const Text('Pickup Time'),
                  trailing: Text('${vmPrefs['pickup_time'] ?? 0}s'),
                ),
                ListTile(
                  title: const Text('Minimum Message Duration'),
                  trailing: Text('${vmPrefs['minimum_duration'] ?? 0}s'),
                ),
                ListTile(
                  title: const Text('Transcription Available'),
                  trailing: Text(
                    (vmPrefs['transcription_available'] as bool? ?? false)
                        ? 'Yes'
                        : 'No',
                  ),
                ),
              ],
            ),
          ),
        ],
        if (availHours != null) ...[
          const SizedBox(height: 16),
          Card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child: Text(
                    'Available / Quiet Hours',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                ListTile(
                  title: const Text('Inbound Blocked'),
                  trailing: Text(
                    (availHours['inbound_blocked'] as bool? ?? false)
                        ? 'Yes'
                        : 'No',
                  ),
                ),
                ListTile(
                  title: const Text('Outbound Blocked'),
                  trailing: Text(
                    (availHours['outbound_blocked'] as bool? ?? false)
                        ? 'Yes'
                        : 'No',
                  ),
                ),
              ],
            ),
          ),
        ],
        if (phoneList.isNotEmpty) ...[
          const SizedBox(height: 16),
          Card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child: Text(
                    'Phone Numbers',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                for (final raw in phoneList)
                  if (raw is Map)
                    ListTile(
                      leading: const Icon(Icons.phone_outlined),
                      title: Text((raw['phone_number'] ?? '').toString()),
                      subtitle: Text(
                        'Caller ID: ${raw['caller_id_name'] ?? '—'} • Ring pattern: ${raw['ring_pattern'] ?? '—'}',
                      ),
                      trailing: Text((raw['starcode'] ?? '').toString()),
                    ),
              ],
            ),
          ),
        ],
        if (!kIsWeb && Platform.isAndroid) ...[
          const SizedBox(height: 16),
          Card(
            child: ListTile(
              leading: const Icon(Icons.verified_user_outlined),
              title: const Text('Permissions'),
              subtitle: const Text(
                'Microphone, notifications, and background battery',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showPermissionsSheet(context),
            ),
          ),
        ],
        if (c.mcpSupported) ...[
          const SizedBox(height: 16),
          Card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child: Row(
                    children: [
                      Text(
                        'Local MCP Server (AI Tools)',
                        style: theme.textTheme.titleMedium,
                      ),
                      const Spacer(),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: (c.mcpRunning ? Colors.green : theme.colorScheme.outline)
                              .withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          c.mcpRunning ? 'Running' : 'Stopped',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: c.mcpRunning
                                ? Colors.green
                                : theme.colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                SwitchListTile(
                  title: const Text('Enable Local MCP Server'),
                  subtitle: Text(
                    c.mcpLastError != null
                        ? 'Error: ${c.mcpLastError}'
                        : 'Localhost only: ${c.mcpEndpointUrl}',
                  ),
                  value: c.mcpEnabled,
                  onChanged: (v) => c.setMcpEnabled(v),
                ),
                ListTile(
                  title: const Text('Port'),
                  subtitle: const Text('1024 - 65535 (127.0.0.1)'),
                  trailing: SizedBox(
                    width: 96,
                    child: TextFormField(
                      key: ValueKey('mcp-port-${c.mcpPort}'),
                      initialValue: '${c.mcpPort}',
                      keyboardType: TextInputType.number,
                      textAlign: TextAlign.end,
                      decoration: const InputDecoration(
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      onFieldSubmitted: (raw) {
                        final parsed = int.tryParse(raw.trim());
                        if (parsed != null && parsed >= 1024 && parsed <= 65535) {
                          c.setMcpPort(parsed);
                        }
                      },
                    ),
                  ),
                ),
                ListTile(
                  title: const Text('API Key'),
                  subtitle: Text(
                    c.mcpApiKey.isEmpty
                        ? 'Generated when enabled'
                        : '${c.mcpApiKey.substring(0, 8)}...${c.mcpApiKey.substring(c.mcpApiKey.length - 6)}',
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Copy API key',
                        icon: const Icon(Icons.copy_outlined),
                        onPressed: c.mcpApiKey.isEmpty
                            ? null
                            : () async {
                                await Clipboard.setData(
                                  ClipboardData(text: c.mcpApiKey),
                                );
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('MCP API key copied'),
                                  ),
                                );
                              },
                      ),
                      IconButton(
                        tooltip: 'Regenerate API key',
                        icon: const Icon(Icons.refresh),
                        onPressed: c.regenerateMcpApiKey,
                      ),
                    ],
                  ),
                ),
                SwitchListTile(
                  title: const Text('Allow Call Tools'),
                  subtitle: const Text(
                    'Lets AI place, answer, decline, hang up, and send DTMF',
                  ),
                  value: c.mcpAllowCalls,
                  onChanged: c.setMcpAllowCalls,
                ),
                SwitchListTile(
                  title: const Text('Allow Preference Changes'),
                  subtitle: const Text(
                    'Lets AI modify forwarding, privacy, blocking, and voicemail settings',
                  ),
                  value: c.mcpAllowPrefsWrite,
                  onChanged: c.setMcpAllowPrefsWrite,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.data_object, size: 18),
                      label: const Text('Copy MCP Config JSON'),
                      onPressed: c.mcpApiKey.isEmpty
                          ? null
                          : () async {
                              final snippet =
                                  '{\n'
                                  '  "mcpServers": {\n'
                                  '    "diallad": {\n'
                                  '      "url": "${c.mcpEndpointUrl}",\n'
                                  '      "headers": {\n'
                                  '        "X-API-Key": "${c.mcpApiKey}"\n'
                                  '      }\n'
                                  '    }\n'
                                  '  }\n'
                                  '}';
                              await Clipboard.setData(
                                ClipboardData(text: snippet),
                              );
                              if (!context.mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('MCP config JSON copied'),
                                ),
                              );
                            },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (c.whisperSupported) ...[
          const SizedBox(height: 16),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: Icon(
                    c.whisperReady
                        ? Icons.graphic_eq
                        : Icons.cloud_download_outlined,
                    color: c.whisperReady
                        ? Colors.green
                        : theme.colorScheme.primary,
                  ),
                  title: const Text('On-Device Speech'),
                  subtitle: c.whisperDownloading
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(height: 4),
                            LinearProgressIndicator(
                              value: c.whisperProgress > 0
                                  ? c.whisperProgress
                                  : null,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Downloading... (${(c.whisperProgress * 100).round()}%)',
                            ),
                          ],
                        )
                      : Text(
                          c.whisperReady
                              ? 'Ready'
                              : (c.whisperError != null
                                  ? 'Download failed: ${c.whisperError}'
                                  : 'Not downloaded yet'),
                        ),
                  trailing: (!c.whisperReady && !c.whisperDownloading)
                      ? TextButton(
                          onPressed: c.ensureWhisperModel,
                          child: const Text('Download'),
                        )
                      : null,
                ),
                SwitchListTile(
                  title: const Text('Live Call Captions'),
                  subtitle: const Text(
                    'Transcribe incoming caller speech during active calls',
                  ),
                  value: c.liveCaptionsEnabled,
                  onChanged: c.setLiveCaptionsEnabled,
                ),
              ],
            ),
          ),
        ],
        if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isAndroid)) ...[
          const SizedBox(height: 16),
          Card(
            child: ListTile(
              leading: const Icon(Icons.system_update_outlined),
              title: const Text('Check for Updates'),
              subtitle: const Text('Installed: v$currentAppVersion'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                final info = await UpdateChecker.checkForUpdate();
                if (!context.mounted) return;
                if (info != null) {
                  await showUpdateDialog(context, info);
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'You are up to date (v$currentAppVersion).',
                      ),
                    ),
                  );
                }
              },
            ),
          ),
        ],
        const SizedBox(height: 16),
        Card(
          child: isMobile
              ? Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.account_circle_outlined, size: 32),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  session?.displayName ?? 'Not signed in',
                                  style: theme.textTheme.titleMedium,
                                ),
                                if (session?.phoneNumber.isNotEmpty == true)
                                  Text(
                                    session!.phoneNumber,
                                    style: theme.textTheme.bodySmall,
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: c.logout,
                        icon: const Icon(Icons.logout),
                        label: const Text('Sign Out'),
                      ),
                    ],
                  ),
                )
              : ListTile(
                  leading: const Icon(Icons.account_circle_outlined),
                  title: Text(session?.displayName ?? 'Not signed in'),
                  subtitle: Text(session?.phoneNumber ?? ''),
                  trailing: OutlinedButton.icon(
                    onPressed: c.logout,
                    icon: const Icon(Icons.logout),
                    label: const Text('Sign Out'),
                  ),
                ),
        ),
      ],
    ),
    ),
    );
  }
}

class _VolumeSliderRow extends StatelessWidget {
  const _VolumeSliderRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String label;
  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final pct = (value * 100).round();
    return Row(
      children: [
        Icon(icon, size: 20, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 10),
        SizedBox(width: 132, child: Text(label)),
        Expanded(
          child: Slider(
            value: value,
            min: 0.0,
            max: 1.0,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 44,
          child: Text(
            '$pct%',
            textAlign: TextAlign.right,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
          ),
        ),
      ],
    );
  }
}
