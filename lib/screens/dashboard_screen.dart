import 'package:flutter/material.dart';

import '../db/database_helper.dart';
import '../models/patient.dart';
import '../services/auth_service.dart';
import '../utils/app_log.dart';
import '../widgets/error_retry_view.dart';
import 'add_patient_screen.dart';
import 'login_screen.dart';
import 'patient_detail_screen.dart';
import 'settings_screen.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, this.currentEmail, this.signOut});

  /// The signed-in doctor's e-mail for the tooltip. Defaults to the Firebase user; injectable for tests.
  final String? Function()? currentEmail;

  /// Signs out. Defaults to Firebase sign-out; injectable for tests.
  final Future<void> Function()? signOut;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  List<Patient> _patients = [];
  bool _isLoading = true;
  bool _loadFailed = false;
  String _query = '';
  int _loadSerial = 0; // only the newest request may change the screen (typing fast must not show old results)

  @override
  void initState() {
    super.initState();
    _loadPatients();
  }

  Future<void> _loadPatients() async {
    final serial = ++_loadSerial;
    setState(() {
      _isLoading = true;
      _loadFailed = false;
    });
    final List<Patient> patients;
    try {
      patients = await DatabaseHelper.instance.searchPatients(_query);
    } catch (e, st) {
      AppLog.w('load patient list', error: e, stack: st);
      if (!mounted || serial != _loadSerial) return;
      setState(() {
        _isLoading = false;
        _loadFailed = true;
      });
      return;
    }
    if (!mounted || serial != _loadSerial) return;
    setState(() {
      _patients = patients;
      _isLoading = false;
    });
  }

  void _onSearchChanged(String value) {
    _query = value;
    _loadPatients();
  }

  String _initialsFor(String name) {
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return (parts.first[0] + parts.last[0]).toUpperCase();
  }

  Future<void> _openAddPatient() async {
    final added = await Navigator.of(context).push<Patient>(
      MaterialPageRoute(builder: (_) => const AddPatientScreen()),
    );
    if (added != null) {
      _loadPatients();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Patient added successfully')),
      );
    }
  }

  Future<void> _openPatientDetail(Patient patient) async {
    final result = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => PatientDetailScreen(patient: patient)),
    );
    // Refresh regardless of how the screen was left — an edit made there
    // (name/age/gender) should be reflected in this list too.
    _loadPatients();
    if (result == 'deleted') {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Patient deleted')),
      );
    }
  }

  Future<void> _signOut() async {
    try {
      await (widget.signOut ?? AuthService.instance.signOut)();
    } catch (e, st) {
      AppLog.w('sign out', error: e, stack: st);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not sign out. Please try again.')));
      return;
    }
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final email = (widget.currentEmail != null ? widget.currentEmail!() : AuthService.instance.getCurrentUser()?.email) ?? 'doctor';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Patients'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: 'Settings',
            onPressed: () async {
              final result = await Navigator.of(context).push<String>(
                MaterialPageRoute<String>(builder: (_) => const SettingsScreen()),
              );
              if (result == 'wiped') _loadPatients(); // everything was deleted in Settings
            },
          ),
          IconButton(
            icon: const Icon(Icons.logout),
            tooltip: 'Sign out ($email)',
            onPressed: _signOut,
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: TextField(
              decoration: InputDecoration(
                hintText: 'Search by name or phone number',
                prefixIcon: const Icon(Icons.search),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(30),
                  borderSide: BorderSide.none,
                ),
              ),
              onChanged: _onSearchChanged,
            ),
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _loadFailed
                    ? ErrorRetryView(message: 'Could not load the patient list. Please try again.', onRetry: _loadPatients)
                    : _patients.isEmpty
                    ? Center(
                        child: Text(
                          _query.trim().isEmpty ? 'No patients yet. Tap + to add one.' : 'No patients match your search.',
                          key: const Key('empty-patients'),
                          textAlign: TextAlign.center,
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.only(top: 8, bottom: 80),
                        itemCount: _patients.length,
                        itemBuilder: (context, index) {
                          final patient = _patients[index];
                          final colorScheme = Theme.of(context).colorScheme;
                          return Card(
                            child: ListTile(
                              leading: CircleAvatar(
                                backgroundColor: colorScheme.primaryContainer,
                                child: Text(
                                  _initialsFor(patient.name),
                                  style: TextStyle(
                                    color: colorScheme.onPrimaryContainer,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              title: Text(
                                patient.name,
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: Align(
                                alignment: Alignment.centerLeft,
                                child: Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Chip(
                                    label: Text('${patient.age} yrs • ${patient.gender}'),
                                    visualDensity: VisualDensity.compact,
                                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  ),
                                ),
                              ),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () => _openPatientDetail(patient),
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _openAddPatient,
        tooltip: 'Add Patient',
        child: const Icon(Icons.add),
      ),
    );
  }
}
