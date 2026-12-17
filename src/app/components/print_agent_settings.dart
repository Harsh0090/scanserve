// PRINT AGENT + KITCHEN / COUNTER PRINTER + BILL LOGO — port of the website's
// settings page (agentprint patch). The backend no longer uses PrintNode's
// `printNodePrinterId`: printers come from the ScanServe Print Agent on the
// cafe PC (`/api/print-agents`), the choice is saved as `kotPrinterId` /
// `billPrinterId` (+ paper width) via `/api/auth/update-printer-settings`.
//
// Pairing the agent needs the cafe PC itself (the website talks to the agent
// on 127.0.0.1), so the app shows the status and points there.
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart' show FormData, MultipartFile;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:image_picker/image_picker.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../utils/apiClient.dart';
import '../context/AuthContext.dart';

const _virtualPrinters = {
  'OneNote',
  'OneNote for Windows 10',
  'Microsoft XPS Document Writer',
  'Microsoft Print to PDF',
  'Fax',
};

String? printerIdOf(Map p) {
  final v = p['printerId'] ?? p['id'] ?? p['name'];
  final s = v?.toString();
  return (s == null || s.isEmpty) ? null : s;
}

/// Website `cleanPrinters`: drop virtual printers and duplicates, Bluetooth
/// printers first, then by name.
List<Map> cleanPrinters(List printers) {
  final unique = <String, Map>{};
  for (final p in printers.whereType<Map>()) {
    final name = '${p['name'] ?? ''}'.trim();
    if (_virtualPrinters.contains(name)) continue;
    final id = printerIdOf(p);
    if (id != null) unique[id] = p;
  }
  final list = unique.values.toList();
  list.sort((a, b) {
    final ab = a['connectionType'] == 'BLUETOOTH';
    final bb = b['connectionType'] == 'BLUETOOTH';
    if (ab && !bb) return -1;
    if (!ab && bb) return 1;
    return '${a['name'] ?? ''}'.compareTo('${b['name'] ?? ''}');
  });
  return list;
}

int _width(dynamic v) => '$v' == '80' ? 80 : 58;

class PrintAgentSettingsSection extends ConsumerStatefulWidget {
  const PrintAgentSettingsSection({super.key});

  @override
  ConsumerState<PrintAgentSettingsSection> createState() =>
      _PrintAgentSettingsSectionState();
}

class _PrintAgentSettingsSectionState
    extends ConsumerState<PrintAgentSettingsSection> {
  Map? _agent;
  bool _agentLoaded = false;
  List<Map> _printers = [];
  String? _kotPrinterId;
  String? _billPrinterId;
  int _kotPaperWidth = 58;
  int _billPaperWidth = 58;
  bool _detectingKot = false;
  bool _detectingBill = false;
  bool _saving = false;

  Uint8List? _logo;
  bool _logoEnabled = false;
  bool _logoUploading = false;

  @override
  void initState() {
    super.initState();
    _fromUser(ref.read(authProvider).user);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _fetchPrintAgent();
      _loadLogo();
    });
  }

  void _fromUser(Map? user) {
    if (user == null) return;
    final data = user['data'] is Map ? user['data'] as Map : user;
    String? id(dynamic v) => (v == null || '$v'.isEmpty) ? null : '$v';
    _kotPrinterId = id(data['kotPrinterId'] ?? user['kotPrinterId']);
    _billPrinterId = id(data['billPrinterId'] ?? user['billPrinterId']);
    _kotPaperWidth = _width(data['kotPaperWidth'] ?? user['kotPaperWidth']);
    _billPaperWidth = _width(data['billPaperWidth'] ?? user['billPaperWidth']);
  }

  void _toast(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? Colors.red.shade700 : const Color(0xFF0F172A),
      duration: const Duration(seconds: 2),
    ));
  }

  String _err(Object e) =>
      e is ApiException ? e.message : '$e'.replaceFirst('Exception: ', '');

  List _agentsOf(dynamic r) {
    if (r is! Map) return const [];
    final a = r['agents'] ?? r['data'];
    return a is List ? a : const [];
  }

  List<Map> _printersOf(List agents) => cleanPrinters([
        for (final a in agents.whereType<Map>())
          ...((a['printers'] as List?) ?? const []),
      ]);

  Future<void> _fetchPrintAgent() async {
    try {
      final agents =
          _agentsOf(await apiFetch('/api/print-agents')).whereType<Map>().toList();
      if (!mounted) return;
      setState(() {
        _agentLoaded = true;
        if (agents.isEmpty) {
          _agent = null;
          _printers = [];
          return;
        }
        // use the first connected agent, else the first one
        _agent = agents.firstWhere((a) => a['status'] == 'ONLINE',
            orElse: () => agents.first);
        _printers = _printersOf(agents);
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _agentLoaded = true;
          _agent = null;
          _printers = [];
        });
      }
    }
  }

  Future<void> _detect(void Function(bool) setBusy) async {
    setState(() => setBusy(true));
    try {
      final printers = _printersOf(_agentsOf(await apiFetch('/api/print-agents')));
      if (!mounted) return;
      setState(() => _printers = printers);
      if (printers.isEmpty) {
        _toast('No physical printers found. Make sure your printer is connected.',
            error: true);
      } else {
        _toast('${printers.length} printer(s) found');
      }
    } catch (e) {
      final m = _err(e);
      _toast(m.isEmpty ? 'Failed to load printers' : m, error: true);
    } finally {
      if (mounted) setState(() => setBusy(false));
    }
  }

  Future<void> _saveSettings(Map<String, dynamic> fields) async {
    setState(() => _saving = true);
    try {
      final r = await apiFetch('/api/auth/update-printer-settings',
          method: 'PATCH', data: fields);
      final d = r is Map && r['data'] is Map ? r['data'] as Map : const {};
      if (mounted) {
        setState(() {
          if (d['kotPaperWidth'] != null) _kotPaperWidth = _width(d['kotPaperWidth']);
          if (d['billPaperWidth'] != null) _billPaperWidth = _width(d['billPaperWidth']);
        });
      }
      _toast('Settings saved');
      ref.read(authProvider.notifier).loadSession();
    } catch (e) {
      final m = _err(e);
      _toast(m.isEmpty ? 'Failed to save settings' : m, error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _testKot() async {
    if (_kotPrinterId == null) {
      _toast('Please select a kitchen printer first', error: true);
      return;
    }
    _toast('Sending Test KOT...');
    try {
      await apiFetch('/api/print/test-kot', method: 'POST');
      _toast('Test KOT sent to printer successfully');
    } catch (e) {
      final m = _err(e);
      _toast(m.isEmpty ? 'Failed to print Test KOT' : m, error: true);
    }
  }

  // ── Bill logo ──
  Uint8List? _decodePreview(dynamic preview) {
    final s = preview?.toString() ?? '';
    final comma = s.indexOf(',');
    if (!s.startsWith('data:') || comma < 0) return null;
    try {
      return base64Decode(s.substring(comma + 1));
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadLogo() async {
    try {
      final r = await apiFetch('/api/print/logo');
      if (!mounted || r is! Map) return;
      setState(() {
        _logo = _decodePreview(r['preview']);
        _logoEnabled = r['enabled'] == true;
      });
    } catch (_) {}
  }

  Future<void> _uploadLogo() async {
    final file = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (file == null) return;
    if (await file.length() > 2 * 1024 * 1024) {
      _toast('Max 2MB image', error: true);
      return;
    }
    setState(() => _logoUploading = true);
    try {
      final r = await apiFetch('/api/print/logo',
          method: 'POST',
          data: FormData.fromMap({
            'logo': await MultipartFile.fromFile(file.path, filename: file.name),
          }));
      final bl = r is Map && r['billLogo'] is Map ? r['billLogo'] as Map : const {};
      if (mounted) {
        setState(() {
          _logo = _decodePreview(bl['preview']) ?? _logo;
          _logoEnabled = true;
        });
      }
      _toast('Logo saved');
    } catch (e) {
      final m = _err(e);
      _toast(m.isEmpty ? 'Upload failed' : m, error: true);
    } finally {
      if (mounted) setState(() => _logoUploading = false);
    }
  }

  Future<void> _toggleLogo() async {
    final next = !_logoEnabled;
    setState(() => _logoEnabled = next);
    try {
      await apiFetch('/api/print/logo/toggle', method: 'PATCH', data: {'enabled': next});
    } catch (e) {
      if (mounted) setState(() => _logoEnabled = !next);
      _toast(_err(e), error: true);
    }
  }

  Future<void> _deleteLogo() async {
    try {
      await apiFetch('/api/print/logo', method: 'DELETE');
      if (mounted) {
        setState(() {
          _logo = null;
          _logoEnabled = false;
        });
      }
      _toast('Logo removed');
    } catch (e) {
      _toast(_err(e), error: true);
    }
  }

  // ── UI ──
  @override
  Widget build(BuildContext context) {
    ref.listen<AuthState>(authProvider, (_, next) {
      if (next.user != null) setState(() => _fromUser(next.user));
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _agentCard(),
        SizedBox(height: 24.h),
        _printerCard(
          icon: LucideIcons.utensilsCrossed,
          title: 'Kitchen Printer',
          subtitle: 'USED FOR KOT TICKETS',
          detecting: _detectingKot,
          onDetect: () => _detect((v) => _detectingKot = v),
          selectedId: _kotPrinterId,
          onSelect: (id) {
            setState(() => _kotPrinterId = id);
            _saveSettings({'kotPrinterId': id});
          },
          configuredLabel: 'Kitchen printer configured:',
          emptyLabel: 'No kitchen printer selected yet. Click Detect and choose one.',
          paperWidth: _kotPaperWidth,
          onPaperWidth: (w) {
            setState(() => _kotPaperWidth = w);
            _saveSettings({'kotPaperWidth': w});
          },
          extraAction: ElevatedButton.icon(
            onPressed: (_kotPrinterId == null || _detectingKot) ? null : _testKot,
            icon: Icon(LucideIcons.printer, size: 14.sp),
            label: Text('TEST KOT',
                style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold)),
            style: _btn(const Color(0xFFF97316)),
          ),
        ),
        SizedBox(height: 24.h),
        _printerCard(
          icon: LucideIcons.creditCard,
          title: 'Counter Printer',
          subtitle: 'USED FOR CUSTOMER BILLS',
          detecting: _detectingBill,
          onDetect: () => _detect((v) => _detectingBill = v),
          selectedId: _billPrinterId,
          onSelect: (id) {
            setState(() => _billPrinterId = id);
            _saveSettings({'billPrinterId': id});
          },
          configuredLabel: 'Counter printer configured:',
          emptyLabel: 'No counter printer selected yet. Click Detect and choose one.',
          paperWidth: _billPaperWidth,
          onPaperWidth: (w) {
            setState(() => _billPaperWidth = w);
            _saveSettings({'billPaperWidth': w});
          },
        ),
        SizedBox(height: 24.h),
        _logoCard(),
      ],
    );
  }

  ButtonStyle _btn(Color bg, {Color fg = Colors.white}) => ElevatedButton.styleFrom(
        backgroundColor: bg,
        foregroundColor: fg,
        elevation: 0,
        disabledBackgroundColor: bg.withValues(alpha: 0.5),
        disabledForegroundColor: fg,
        padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 14.h),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.r)),
      );

  Widget _card({required Widget child}) => Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(24.r),
          border: Border.all(color: const Color(0xFFE2E8F0)),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withAlpha(5),
                blurRadius: 16.r,
                offset: Offset(0, 4.h)),
          ],
        ),
        child: child,
      );

  TextStyle get _hint =>
      TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w500, color: const Color(0xFF94A3B8));

  Widget _header(IconData icon, String title, String subtitle) => Padding(
        padding: EdgeInsets.fromLTRB(20.w, 20.h, 20.w, 16.h),
        child: Row(
          children: [
            Container(
              width: 44.r,
              height: 44.r,
              decoration: BoxDecoration(
                color: const Color(0xFFFFF7ED),
                borderRadius: BorderRadius.circular(16.r),
              ),
              child: Icon(icon, size: 20.sp, color: const Color(0xFFFF5C00)),
            ),
            SizedBox(width: 12.w),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          fontSize: 16.sp,
                          fontWeight: FontWeight.w900,
                          color: const Color(0xFF0F172A))),
                  Text(subtitle,
                      style: TextStyle(
                          fontSize: 10.sp,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.5,
                          color: const Color(0xFF94A3B8))),
                ],
              ),
            ),
          ],
        ),
      );

  Widget _divider() =>
      Divider(height: 1, indent: 20.w, endIndent: 20.w, color: const Color(0xFFF1F5F9));

  Widget _agentCard() {
    final online = _agent?['status'] == 'ONLINE';
    final paired = _agent != null;
    final fg = online
        ? const Color(0xFF047857)
        : paired
            ? const Color(0xFFB45309)
            : const Color(0xFF64748B);
    final bg = online
        ? const Color(0xFFD1FAE5)
        : paired
            ? const Color(0xFFFEF3C7)
            : const Color(0xFFE2E8F0);
    final status = !_agentLoaded
        ? 'Checking...'
        : online
            ? 'Connected and ready for printing.'
            : paired
                ? 'Print Agent is paired but offline. Keep the cafe PC and Print Agent on.'
                : 'No Print Agent connected yet.';
    final badge = online
        ? 'CONNECTED'
        : paired
            ? 'OFFLINE'
            : 'NOT CONNECTED';

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(LucideIcons.printer, 'Print Agent', 'LOCAL PRINTING CONNECTION'),
          _divider(),
          Padding(
            padding: EdgeInsets.all(20.r),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: EdgeInsets.all(16.r),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(16.r),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('CONNECTION STATUS',
                                style: TextStyle(
                                    fontSize: 12.sp,
                                    fontWeight: FontWeight.w900,
                                    color: const Color(0xFF1E293B))),
                            SizedBox(height: 4.h),
                            Text(status, style: _hint),
                          ],
                        ),
                      ),
                      SizedBox(width: 8.w),
                      Container(
                        padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 8.h),
                        decoration:
                            BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12.r)),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Container(
                            width: 8.r,
                            height: 8.r,
                            decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
                          ),
                          SizedBox(width: 6.w),
                          Text(badge,
                              style: TextStyle(
                                  fontSize: 10.sp, fontWeight: FontWeight.w900, color: fg)),
                        ]),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: 12.h),
                ElevatedButton.icon(
                  onPressed: _fetchPrintAgent,
                  icon: Icon(LucideIcons.refreshCw, size: 14.sp),
                  label: Text('REFRESH CONNECTION',
                      style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold)),
                  style: _btn(const Color(0xFFF1F5F9), fg: const Color(0xFF334155)),
                ),
                SizedBox(height: 12.h),
                Text(
                  'To connect a PC printer, run the ScanServe Print Agent on the cafe PC and '
                  'press "Connect Print Agent" in Settings on the ScanServe website there. '
                  'No Restaurant ID, Agent ID, or Agent Token is required manually.',
                  style: _hint,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _printerCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool detecting,
    required VoidCallback onDetect,
    required String? selectedId,
    required ValueChanged<String> onSelect,
    required String configuredLabel,
    required String emptyLabel,
    required int paperWidth,
    required ValueChanged<int> onPaperWidth,
    Widget? extraAction,
  }) {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(icon, title, subtitle),
          _divider(),
          Padding(
            padding: EdgeInsets.all(20.r),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 12.w,
                  runSpacing: 8.h,
                  children: [
                    ElevatedButton.icon(
                      onPressed: detecting ? null : onDetect,
                      icon: detecting
                          ? SizedBox(
                              width: 14.r,
                              height: 14.r,
                              child: const CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white))
                          : Icon(LucideIcons.refreshCw, size: 14.sp),
                      label: Text(detecting ? 'SCANNING...' : 'DETECT PRINTERS',
                          style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold)),
                      style: _btn(const Color(0xFF0F172A)),
                    ),
                    if (extraAction != null) extraAction,
                  ],
                ),
                if (_printers.isNotEmpty) ...[
                  SizedBox(height: 16.h),
                  Container(
                    padding: EdgeInsets.all(8.r),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8FAFC),
                      border: Border.all(color: const Color(0xFFF1F5F9)),
                      borderRadius: BorderRadius.circular(16.r),
                    ),
                    child: Column(
                      children: [
                        for (final p in _printers)
                          _printerItem(p, printerIdOf(p) == selectedId, onSelect),
                      ],
                    ),
                  ),
                ],
                SizedBox(height: 12.h),
                Text.rich(
                  selectedId != null
                      ? TextSpan(children: [
                          TextSpan(text: '$configuredLabel '),
                          TextSpan(
                              text: selectedId,
                              style: const TextStyle(
                                  fontWeight: FontWeight.bold, color: Color(0xFF475569))),
                        ])
                      : TextSpan(text: emptyLabel),
                  style: _hint,
                ),
                _paperWidthSelector(
                  value: paperWidth,
                  onChange: onPaperWidth,
                  disabled: selectedId == null,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _printerItem(Map p, bool selected, ValueChanged<String> onSelect) {
    final id = printerIdOf(p);
    final conn =
        p['connectionType'] == 'BLUETOOTH' ? 'Bluetooth' : '${p['portName'] ?? 'Connected'}';
    final driver = p['driverName'] != null ? ' • ${p['driverName']}' : '';
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 2.h),
      child: Material(
        color: selected ? const Color(0xFF10B981) : Colors.white,
        borderRadius: BorderRadius.circular(12.r),
        child: InkWell(
          borderRadius: BorderRadius.circular(12.r),
          onTap: (_saving || id == null) ? null : () => onSelect(id),
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 12.h),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12.r),
              border: selected ? null : Border.all(color: const Color(0xFFF1F5F9)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${p['name'] ?? id ?? 'Unknown Printer'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12.sp,
                              fontWeight: FontWeight.bold,
                              color: selected ? Colors.white : const Color(0xFF475569))),
                      Text('$conn$driver',
                          style: TextStyle(
                              fontSize: 9.sp,
                              fontWeight: FontWeight.w500,
                              color: selected
                                  ? Colors.white.withValues(alpha: 0.8)
                                  : const Color(0xFF94A3B8))),
                    ],
                  ),
                ),
                if (selected) Icon(LucideIcons.circleCheck, size: 15.sp, color: Colors.white),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _paperWidthSelector({
    required int value,
    required ValueChanged<int> onChange,
    bool disabled = false,
  }) {
    final off = disabled || _saving;
    return Padding(
      padding: EdgeInsets.only(top: 16.h),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('PAPER WIDTH',
                        style: TextStyle(
                            fontSize: 10.sp,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1,
                            color: const Color(0xFF334155))),
                    Text('Select the thermal paper size',
                        style: _hint.copyWith(fontSize: 9.sp)),
                  ],
                ),
              ),
              Text('${value}MM',
                  style: TextStyle(
                      fontSize: 9.sp,
                      fontWeight: FontWeight.w900,
                      color: const Color(0xFF94A3B8))),
            ],
          ),
          SizedBox(height: 8.h),
          Row(
            children: [
              for (final w in const [58, 80]) ...[
                if (w == 80) SizedBox(width: 8.w),
                Expanded(
                  child: Opacity(
                    opacity: off ? 0.6 : 1,
                    child: InkWell(
                      onTap: off ? null : () => onChange(w),
                      borderRadius: BorderRadius.circular(12.r),
                      child: Container(
                        padding: EdgeInsets.symmetric(vertical: 12.h),
                        decoration: BoxDecoration(
                          color: value == w ? const Color(0xFF10B981) : Colors.white,
                          border: Border.all(
                              color: value == w
                                  ? const Color(0xFF10B981)
                                  : const Color(0xFFE2E8F0)),
                          borderRadius: BorderRadius.circular(12.r),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (value == w) ...[
                              Icon(LucideIcons.circleCheck, size: 14.sp, color: Colors.white),
                              SizedBox(width: 6.w),
                            ],
                            Text('${w}mm',
                                style: TextStyle(
                                    fontSize: 12.sp,
                                    fontWeight: FontWeight.w900,
                                    color:
                                        value == w ? Colors.white : const Color(0xFF475569))),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _logoCard() {
    return _card(
      child: Padding(
        padding: EdgeInsets.all(20.r),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Bill Logo',
                style: TextStyle(
                    fontSize: 16.sp,
                    fontWeight: FontWeight.w900,
                    color: const Color(0xFF0F172A))),
            SizedBox(height: 4.h),
            Text('PRINTED AT THE TOP OF EVERY BILL',
                style: TextStyle(
                    fontSize: 10.sp,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.5,
                    color: const Color(0xFF94A3B8))),
            SizedBox(height: 16.h),
            if (_logo != null) ...[
              Container(
                padding: EdgeInsets.all(16.r),
                decoration: BoxDecoration(
                  border: Border.all(color: const Color(0xFFF1F5F9)),
                  borderRadius: BorderRadius.circular(16.r),
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: 96.h),
                    child: Image.memory(_logo!, fit: BoxFit.contain),
                  ),
                ),
              ),
              SizedBox(height: 16.h),
            ],
            Wrap(
              spacing: 12.w,
              runSpacing: 8.h,
              children: [
                ElevatedButton(
                  onPressed: _logoUploading ? null : _uploadLogo,
                  style: _btn(const Color(0xFF0F172A)),
                  child: Text(
                      _logoUploading
                          ? 'UPLOADING...'
                          : _logo != null
                              ? 'CHANGE LOGO'
                              : 'UPLOAD LOGO',
                      style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold)),
                ),
                if (_logo != null) ...[
                  ElevatedButton(
                    onPressed: _toggleLogo,
                    style: _logoEnabled
                        ? _btn(const Color(0xFF10B981))
                        : _btn(const Color(0xFFE2E8F0), fg: const Color(0xFF475569)),
                    child: Text(_logoEnabled ? 'PRINT: ON' : 'PRINT: OFF',
                        style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold)),
                  ),
                  ElevatedButton(
                    onPressed: _deleteLogo,
                    style: _btn(const Color(0xFFFEF2F2), fg: const Color(0xFFEF4444)),
                    child: Text('REMOVE',
                        style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold)),
                  ),
                ],
              ],
            ),
            SizedBox(height: 12.h),
            Text(
              'Tip: black logo on white background best chhapta hai. Colors black-white ban jayenge.',
              style: _hint,
            ),
          ],
        ),
      ),
    );
  }
}
