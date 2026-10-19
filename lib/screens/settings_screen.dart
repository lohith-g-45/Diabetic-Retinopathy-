import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/online_config.dart';
import '../db/encryption_service.dart';
import '../services/data_wipe_service.dart';
import '../services/online_grading_service.dart';
import '../services/sync_service.dart';
import '../utils/app_log.dart';
import 'about_screen.dart';

/// App settings. Currently one section: online detailed grading.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.settings, this.dataWipe, this.sync, this.encryption});

  /// Defaults to [OnlineGradingService.instance]; injectable for tests.
  final OnlineGradingSettings? settings;

  /// Defaults to [DataWipeService.instance]; injectable for tests.
  final DataWipeService? dataWipe;

  /// Defaults to [SyncService.instance]; injectable for tests.
  final SyncService? sync;

  /// Defaults to [EncryptionService.instance]; injectable for tests.
  final EncryptionService? encryption;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final OnlineGradingSettings _settings = widget.settings ?? OnlineGradingService.instance;

  bool _loading = true;
  bool _enabled = false;
  bool _busy = false;
  bool _wiping = false;

  SyncService get _sync => widget.sync ?? SyncService.instance;
  SyncStatus? _syncStatus;
  bool _syncBusy = false;

  EncryptionService get _encryption => widget.encryption ?? EncryptionService.instance;
  bool _oldCopyAvailable = false;
  bool _deletingOldCopy = false;

  @override
  void initState() {
    super.initState();
    _load();
    _loadSync();
    _loadEncryption();
  }

  Future<void> _loadEncryption() async {
    try {
      final available = await _encryption.oldCopyAvailable();
      if (mounted) setState(() => _oldCopyAvailable = available);
    } catch (e) {
      AppLog.w('read encryption state', error: e);
    }
  }

  Future<void> _deleteOldCopy() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('old-copy-dialog'),
        icon: Icon(Icons.delete_outline, color: Theme.of(dialogContext).colorScheme.error, size: 36),
        title: const Text('Delete the old unencrypted copy?'),
        content: const Text(
          'This permanently deletes the copy of the patient database that was kept from before encryption was '
          'switched on. The encrypted database stays and is the one the app uses.\n\n'
          'Do this only after you have checked that your patients and visits are all still there. '
          'It cannot be undone.',
        ),
        actions: [
          TextButton(
            key: const Key('old-copy-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('old-copy-delete'),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete the old copy'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _deletingOldCopy = true);
    String message;
    try {
      final left = await _encryption.deleteOldCopy();
      message = left == null
          ? 'Nothing was deleted: the encrypted database is not in use.'
          : (left == 0 ? 'The old unencrypted copy was deleted.' : 'Could not delete $left file(s) of the old copy.');
    } catch (e, st) {
      AppLog.w('delete old unencrypted copy', error: e, stack: st);
      message = 'Could not delete the old copy. Please try again.';
    }
    await _loadEncryption();
    if (!mounted) return;
    setState(() => _deletingOldCopy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _loadSync() async {
    try {
      final status = await _sync.status();
      if (mounted) setState(() => _syncStatus = status);
    } catch (e) {
      AppLog.w('read sync status', error: e);
    }
  }

  static String describeSyncStatus(SyncStatus s) {
    final last = s.lastSuccessAt == null
        ? 'never'
        : (DateTime.tryParse(s.lastSuccessAt!) == null
            ? s.lastSuccessAt!
            : DateFormat('d MMM yyyy, HH:mm').format(DateTime.parse(s.lastSuccessAt!)));
    return 'Last sync: $last. Waiting to be sent: ${s.pending}. Failed: ${s.failed}.';
  }

  Future<void> _onSyncToggle(bool wantOn) async {
    if (_syncBusy) return;
    try {
      if (wantOn) {
        // the notice comes first: nothing is "busy" while the user reads it
        final agreed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            key: const Key('sync-notice'),
            icon: const Icon(Icons.share_outlined, size: 36),
            title: const Text('Share de-identified results?'),
            content: const Text(
              'For each patient whose consent covers it (consent text v2 or later), a copy of each new result is '
              'sent to a study server.\n\n'
              'Sent: a random code instead of the name, the age as a 5-year range, sex, the month of the visit, '
              'which eye, the on-device result and the online result.\n\n'
              'Never sent: name, phone number, photograph, exact dates, notes.\n\n'
              'Results already sent cannot be recalled. You can switch this off at any time.',
            ),
            actions: [
              TextButton(
                key: const Key('sync-notice-cancel'),
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                key: const Key('sync-notice-accept'),
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('I understand, turn on'),
              ),
            ],
          ),
        );
        if (agreed != true) return;
      }
      setState(() => _syncBusy = true);
      await _sync.setEnabled(wantOn);
      await _loadSync();
    } catch (e, st) {
      AppLog.w('change sharing switch', error: e, stack: st);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save the setting. Please try again.')),
      );
    } finally {
      if (mounted) setState(() => _syncBusy = false);
    }
  }

  Future<void> _syncNow() async {
    if (_syncBusy) return;
    setState(() => _syncBusy = true);
    String message;
    try {
      final result = await _sync.run(manual: true);
      switch (result.outcome) {
        case SyncOutcome.sent:
          message = 'Sent ${result.sent} record(s).';
        case SyncOutcome.nothingToSend:
          message = 'Nothing to send.';
        case SyncOutcome.willRetry:
          message = 'Could not reach the server. It will try again later.';
        case SyncOutcome.unauthorized:
          message = "The server did not accept this app's key.";
        case SyncOutcome.notConfigured:
          message = 'Sharing is not available in this build (no server key).';
        case SyncOutcome.disabled:
          message = 'Sharing is switched off.';
      }
    } catch (e, st) {
      AppLog.w('sync now', error: e, stack: st);
      message = 'Could not sync. Please try again.';
    }
    await _loadSync();
    if (!mounted) return;
    setState(() => _syncBusy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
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

  /// Two steps: a warning, then the user must type [kWipeConfirmationWord].
  Future<void> _deleteAllData() async {
    final understood = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('wipe-warning'),
        icon: Icon(Icons.delete_forever_outlined, color: Theme.of(dialogContext).colorScheme.error, size: 36),
        title: const Text('Delete all data on this phone?'),
        content: const Text(
          'This permanently deletes every patient, visit, photograph and result stored by this app on '
          'this phone, and all settings. It cannot be undone and the data cannot be recovered. '
          'You stay signed in.',
        ),
        actions: [
          TextButton(
            key: const Key('wipe-warning-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('wipe-warning-continue'),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (understood != true || !mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => const _TypeToConfirmDialog(),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _wiping = true);
    String message;
    var wiped = false;
    try {
      final result = await (widget.dataWipe ?? DataWipeService.instance).wipeAll();
      wiped = true;
      message = result.complete
          ? 'All data on this phone was deleted.'
          : 'The records were deleted, but ${result.photoFilesFailed} file(s) could not be removed.';
    } catch (e, st) {
      AppLog.w('delete all data', error: e, stack: st);
      message = 'Could not delete the data. Nothing was changed. Please try again.';
    }
    if (!mounted) return;
    setState(() => _wiping = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    if (wiped) Navigator.of(context).pop('wiped'); // the patient list reloads
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final configured = _settings.isConfigured;
    final syncConfigured = _sync.isConfigured;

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
                const Divider(height: 32),
                SwitchListTile(
                  key: const Key('sync-switch'),
                  secondary: const Icon(Icons.share_outlined),
                  title: const Text('Share de-identified results with the study server'),
                  subtitle: const Text(
                    'Off by default. Sends a copy of each new result, without name, phone number or photograph '
                    '(age as a 5-year range, month of the visit only), for patients whose consent covers it. '
                    'Needs internet; screening never waits for it.',
                  ),
                  value: _syncStatus?.enabled ?? false,
                  onChanged: _syncBusy || !syncConfigured ? null : _onSyncToggle,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(72, 0, 16, 8),
                  child: Text(
                    !syncConfigured
                        ? 'Sharing needs the server key, which is not set in this build.'
                        : (_syncStatus == null ? 'Sync status: reading...' : describeSyncStatus(_syncStatus!)),
                    key: const Key('sync-status'),
                    style: muted,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(72, 0, 16, 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      key: const Key('sync-now'),
                      onPressed: _syncBusy || !syncConfigured || !(_syncStatus?.enabled ?? false) ? null : _syncNow,
                      icon: _syncBusy
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.sync),
                      label: const Text('Sync now'),
                    ),
                  ),
                ),
                const Divider(height: 32),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text(
                    EncryptionService.describe(_encryption.plan),
                    key: const Key('encryption-status'),
                    style: muted,
                  ),
                ),
                if (_oldCopyAvailable)
                  ListTile(
                    key: const Key('old-copy-tile'),
                    leading: Icon(Icons.delete_outline, color: theme.colorScheme.error),
                    title: const Text('Delete old unencrypted copy'),
                    subtitle: const Text(
                      'A copy of the database from before encryption was kept as a safety net. It is NOT encrypted. '
                      'Delete it once you have checked your data.',
                    ),
                    trailing: _deletingOldCopy ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : null,
                    enabled: !_deletingOldCopy,
                    onTap: _deleteOldCopy,
                  ),
                const Divider(height: 32),
                ListTile(
                  key: const Key('about-tile'),
                  leading: const Icon(Icons.info_outline),
                  title: const Text('About and disclaimer'),
                  subtitle: const Text('What this app is and is not, models, what has been measured'),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AboutScreen())),
                ),
                ListTile(
                  key: const Key('wipe-tile'),
                  leading: Icon(Icons.delete_forever_outlined, color: theme.colorScheme.error),
                  title: Text('Delete all data on this phone', style: TextStyle(color: theme.colorScheme.error)),
                  subtitle: const Text('Patients, visits, photographs, results and settings. Cannot be undone.'),
                  trailing: _wiping ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : null,
                  enabled: !_wiping,
                  onTap: _deleteAllData,
                ),
              ],
            ),
    );
  }
}

/// Second confirmation: the button only works once the exact word has been typed.
class _TypeToConfirmDialog extends StatefulWidget {
  const _TypeToConfirmDialog();

  @override
  State<_TypeToConfirmDialog> createState() => _TypeToConfirmDialogState();
}

class _TypeToConfirmDialogState extends State<_TypeToConfirmDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool get _matches => _controller.text.trim() == kWipeConfirmationWord;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('wipe-confirm'),
      title: const Text('Type $kWipeConfirmationWord to confirm'),
      content: TextField(
        key: const Key('wipe-confirm-field'),
        controller: _controller,
        autofocus: true,
        autocorrect: false,
        enableSuggestions: false,
        textCapitalization: TextCapitalization.characters,
        decoration: const InputDecoration(labelText: 'Type the word $kWipeConfirmationWord'),
        onChanged: (_) => setState(() {}),
      ),
      actions: [
        TextButton(
          key: const Key('wipe-confirm-cancel'),
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('wipe-confirm-delete'),
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
            foregroundColor: Theme.of(context).colorScheme.onError,
          ),
          onPressed: _matches ? () => Navigator.of(context).pop(true) : null,
          child: const Text('Delete everything'),
        ),
      ],
    );
  }
}
