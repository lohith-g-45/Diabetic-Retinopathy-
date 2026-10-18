import 'package:flutter/material.dart';

import '../config/online_config.dart';
import '../services/online_grading_service.dart';

/// App settings. Currently one section: online detailed grading.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.settings});

  /// Defaults to [OnlineGradingService.instance]; injectable for tests.
  final OnlineGradingSettings? settings;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final OnlineGradingSettings _settings = widget.settings ?? OnlineGradingService.instance;

  bool _loading = true;
  bool _enabled = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    bool enabled;
    try {
      enabled = await _settings.isEnabled();
    } catch (_) {
      enabled = false;
    }
    if (!mounted) return;
    setState(() {
      _enabled = enabled;
      _loading = false;
    });
  }

  Future<void> _onToggle(bool wantOn) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (!wantOn) {
        await _settings.setEnabled(false);
        if (!mounted) return;
        setState(() => _enabled = false);
        return;
      }

      // Turning ON: the very first time, the user must read the notice.
      if (!await _settings.isNoticeAcknowledged()) {
        if (!mounted) return;
        final agreed = await _showNotice();
        if (agreed != true) return; // Cancel: stays off
        await _settings.acknowledgeNotice();
      }
      await _settings.setEnabled(true);
      if (!mounted) return;
      setState(() => _enabled = true);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save the setting. Please try again.')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool?> _showNotice() {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('online-notice'),
        icon: const Icon(Icons.cloud_upload_outlined, size: 36),
        title: const Text('Photos will be sent to a server'),
        content: const Text(
          'With this on, a reduced copy of each new retina photo is sent over the '
          'internet to a server to get a detailed grade.\n\n'
          'Photos are only sent for patients whose consent has been recorded. '
          'Use test images only until the consent wording has been approved by your ethics committee.',
        ),
        actions: [
          TextButton(
            key: const Key('online-notice-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('online-notice-accept'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('I understand, turn on'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final configured = _settings.isConfigured;

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: [
                SwitchListTile(
                  key: const Key('online-grading-switch'),
                  secondary: const Icon(Icons.cloud_outlined),
                  title: const Text('Online detailed grading'),
                  subtitle: const Text(
                    'Sends a reduced copy of each new photo to a server for a five-grade '
                    'result, shown in the visit below the on-device result. Off by default.',
                  ),
                  value: _enabled,
                  onChanged: _busy ? null : _onToggle,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(72, 0, 16, 8),
                  child: Text(
                    configured
                        ? 'Server key: set in this build'
                        : 'Server key: not set in this build, so online grading will not run.',
                    key: const Key('online-key-status'),
                    style: muted,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(72, 0, 16, 8),
                  child: Text('Server: ${OnlineConfig.baseUrl}', style: muted),
                ),
              ],
            ),
    );
  }
}
