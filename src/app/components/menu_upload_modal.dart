// Port of the website's components/MenuUploadModal.jsx:
// Upload PDF → AI extracts (POST /api/menu/upload-pdf) → review / remove
// items → save every category and item through the normal menu endpoints.
import 'package:dio/dio.dart' show DioMediaType, FormData, MultipartFile;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../utils/apiClient.dart';

const _orange = Color(0xFFFF4D00);
const _navy = Color(0xFF0F172A);

/// Backend multer limit (routes/menuUpload.route.js).
const int menuPdfMaxBytes = 10 * 1024 * 1024;

/// Number of categories and items in an extracted menu.
({int categories, int items}) menuUploadCounts(Map<String, dynamic>? menu) {
  final cats = (menu?['categories'] as List?) ?? const [];
  var items = 0;
  for (final c in cats) {
    if (c is Map) items += ((c['items'] as List?) ?? const []).length;
  }
  return (categories: cats.length, items: items);
}

/// Body for POST /api/{type}/item, exactly as the website builds it:
/// global-menu takes a `categories` array, branch-menu a single `category`.
Map<String, dynamic> menuUploadItemBody(
    String type, Map item, String? catId) {
  final price = num.tryParse('${item['price'] ?? ''}') ?? 0;
  return {
    'name': item['name'],
    'basePrice': price,
    if (type == 'global-menu')
      'categories': catId != null ? [catId] : []
    else
      'category': catId,
    'description': item['description'] ?? '',
  };
}

Future<void> showMenuUploadModal(
  BuildContext context, {
  required String baseType,
  required VoidCallback onSuccess,
}) {
  return showDialog(
    context: context,
    barrierDismissible: false,
    barrierColor: Colors.black54,
    builder: (_) => MenuUploadModal(baseType: baseType, onSuccess: onSuccess),
  );
}

class MenuUploadModal extends StatefulWidget {
  /// 'global-menu' (owner) or 'branch-menu' (manager).
  final String baseType;
  final VoidCallback onSuccess;

  const MenuUploadModal(
      {super.key, required this.baseType, required this.onSuccess});

  @override
  State<MenuUploadModal> createState() => _MenuUploadModalState();
}

enum _Step { upload, extracting, review, saving }

class _MenuUploadModalState extends State<MenuUploadModal> {
  _Step _step = _Step.upload;
  PlatformFile? _pdf;
  int? _pdfSize;
  Map<String, dynamic>? _menu;
  double _progress = 0;
  String _status = '';
  String _error = '';

  Future<void> _pickPdf() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['pdf'],
      );
      if (files.isEmpty || !mounted) return;
      final f = files.first;
      if ((f.extension ?? '').toLowerCase() != 'pdf') {
        setState(() => _error = 'Please select a PDF file.');
        return;
      }
      final size = f.lengthSync() ?? await f.length();
      if (size != null && size > menuPdfMaxBytes) {
        setState(() => _error = 'PDF is too large (max 10 MB).');
        return;
      }
      setState(() {
        _pdf = f;
        _pdfSize = size;
        _error = '';
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not open file: $e');
    }
  }

  Future<void> _extract() async {
    final pdf = _pdf;
    if (pdf == null) return;
    setState(() {
      _step = _Step.extracting;
      _progress = 0.2;
      _status = 'Uploading PDF...';
    });
    try {
      final bytes = await pdf.readAsBytes();
      final form = FormData.fromMap({
        'pdf': MultipartFile.fromBytes(
          bytes,
          filename: pdf.name,
          contentType: DioMediaType('application', 'pdf'),
        ),
      });
      if (mounted) {
        setState(() {
          _progress = 0.5;
          _status = 'AI is reading your menu...';
        });
      }
      final res =
          await apiFetch('/api/menu/upload-pdf', method: 'POST', data: form);
      final menu = res is Map ? res['menu'] : null;
      if (menu is! Map) throw ApiException('No menu returned');
      if (!mounted) return;
      setState(() {
        _menu = Map<String, dynamic>.from(menu);
        _progress = 1;
      });
      await Future.delayed(const Duration(milliseconds: 300));
      if (mounted) setState(() => _step = _Step.review);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _step = _Step.upload;
        _error = 'Extraction failed: ${e is ApiException ? e.message : e}';
      });
    }
  }

  void _removeItem(int ci, int ii) {
    final cats = List<dynamic>.from((_menu?['categories'] as List?) ?? []);
    final cat = Map<String, dynamic>.from(cats[ci] as Map);
    final items = List<dynamic>.from((cat['items'] as List?) ?? [])
      ..removeAt(ii);
    cat['items'] = items;
    cats[ci] = cat;
    setState(() => _menu = {...?_menu, 'categories': cats});
  }

  Future<void> _save() async {
    setState(() => _step = _Step.saving);
    final cats = (_menu?['categories'] as List?) ?? const [];
    final counts = menuUploadCounts(_menu);
    final total = counts.categories + counts.items;
    var done = 0;
    final type = widget.baseType;

    void tick(String msg) {
      if (!mounted) return;
      setState(() {
        _status = msg;
        _progress = total == 0 ? 0 : done / total;
      });
    }

    try {
      for (final c in cats) {
        final cat = c as Map;
        tick('Creating category: ${cat['name']}');
        final catRes = await apiFetch('/api/$type/category',
            method: 'POST', data: {'name': cat['name']});
        String? catId;
        if (catRes is Map) {
          final inner = catRes['category'];
          catId = (inner is Map ? inner['_id'] : null)?.toString() ??
              catRes['_id']?.toString();
        }
        done++;

        for (final it in (cat['items'] as List?) ?? const []) {
          final item = it as Map;
          tick('Adding: ${item['name']}');
          await apiFetch('/api/$type/item',
              method: 'POST', data: menuUploadItemBody(type, item, catId));
          done++;
        }
      }
      // Website: onSuccess reloads the menu and closes the modal.
      widget.onSuccess();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _step = _Step.review;
        _error = 'Save failed: ${e is ApiException ? e.message : e}';
      });
    }
  }

  // ── UI ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final busy = _step == _Step.extracting || _step == _Step.saving;
    return PopScope(
      canPop: !busy,
      child: Dialog(
        backgroundColor: Colors.white,
        insetPadding: EdgeInsets.all(16.r),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(32.r)),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 512,
            maxHeight: MediaQuery.of(context).size.height * 0.9,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _header(busy),
              Divider(height: 1, color: Colors.grey.shade100),
              Flexible(
                child: SingleChildScrollView(
                  padding: EdgeInsets.all(24.r),
                  child: switch (_step) {
                    _Step.upload => _uploadStep(),
                    _Step.extracting => _progressStep(
                        '🔍', 'Analyzing your menu...'),
                    _Step.review => _reviewStep(),
                    _Step.saving =>
                      _progressStep('💾', 'Saving your menu...'),
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(bool busy) {
    return Padding(
      padding: EdgeInsets.fromLTRB(24.r, 20.r, 16.r, 20.r),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(children: [
                    const TextSpan(text: 'MENU '),
                    TextSpan(
                        text: 'UPLOAD', style: TextStyle(color: _orange)),
                  ]),
                  style: TextStyle(
                    fontSize: 13.sp,
                    fontWeight: FontWeight.w900,
                    color: _navy,
                    letterSpacing: 2,
                  ),
                ),
                SizedBox(height: 2.h),
                Text(
                  'Upload PDF → AI extracts → Review → Save',
                  style: TextStyle(fontSize: 10.sp, color: Colors.grey),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Close',
            onPressed: busy ? null : () => Navigator.of(context).pop(),
            icon: Icon(LucideIcons.x, size: 18.sp, color: Colors.grey),
          ),
        ],
      ),
    );
  }

  Widget _errorText() => _error.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: EdgeInsets.only(top: 10.h),
          child: Text(_error,
              style: TextStyle(
                  fontSize: 11.sp,
                  color: Colors.red,
                  fontWeight: FontWeight.w700)),
        );

  Widget _uploadStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: _pickPdf,
          borderRadius: BorderRadius.circular(16.r),
          child: Container(
            padding: EdgeInsets.symmetric(vertical: 36.h, horizontal: 16.w),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16.r),
              border: Border.all(color: Colors.grey.shade300, width: 2),
            ),
            child: Column(
              children: [
                Text('📄', style: TextStyle(fontSize: 36.sp)),
                SizedBox(height: 10.h),
                Text('Select your menu PDF',
                    style: TextStyle(
                        fontSize: 13.sp,
                        fontWeight: FontWeight.w900,
                        color: _navy)),
                SizedBox(height: 4.h),
                Text('Tap to browse',
                    style: TextStyle(fontSize: 11.sp, color: Colors.grey)),
                SizedBox(height: 14.h),
                Container(
                  padding:
                      EdgeInsets.symmetric(horizontal: 20.w, vertical: 10.h),
                  decoration: BoxDecoration(
                    color: _orange,
                    borderRadius: BorderRadius.circular(12.r),
                  ),
                  child: Text('Choose PDF',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 11.sp,
                          fontWeight: FontWeight.w900)),
                ),
              ],
            ),
          ),
        ),
        if (_pdf != null)
          Padding(
            padding: EdgeInsets.only(top: 12.h),
            child: Row(
              children: [
                Text('✓ ',
                    style: TextStyle(color: Colors.green, fontSize: 12.sp)),
                Expanded(
                  child: Text(
                    '${_pdf!.name}'
                    '${_pdfSize != null ? ' (${(_pdfSize! / 1024).toStringAsFixed(0)} KB)' : ''}',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11.sp,
                        color: Colors.grey.shade600,
                        fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
        _errorText(),
        SizedBox(height: 20.h),
        _darkButton('EXTRACT MENU →', _pdf == null ? null : _extract),
      ],
    );
  }

  Widget _progressStep(String emoji, String title) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 24.h),
      child: Column(
        children: [
          Text(emoji, style: TextStyle(fontSize: 44.sp)),
          SizedBox(height: 14.h),
          Text(title,
              style: TextStyle(
                  fontSize: 13.sp, fontWeight: FontWeight.w900, color: _navy)),
          SizedBox(height: 16.h),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: _progress),
              duration: const Duration(milliseconds: 500),
              builder: (_, v, _) => LinearProgressIndicator(
                value: v,
                minHeight: 6,
                backgroundColor: Colors.grey.shade100,
                color: _orange,
              ),
            ),
          ),
          SizedBox(height: 14.h),
          Text(_status,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 11.sp,
                  color: Colors.grey,
                  fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  Widget _reviewStep() {
    final cats = (_menu?['categories'] as List?) ?? const [];
    final counts = menuUploadCounts(_menu);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text('Review extracted menu',
                  style: TextStyle(
                      fontSize: 13.sp,
                      fontWeight: FontWeight.w900,
                      color: _navy)),
            ),
            Container(
              padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 4.h),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF7ED),
                borderRadius: BorderRadius.circular(99),
              ),
              child: Text(
                '${counts.categories} cats · ${counts.items} items',
                style: TextStyle(
                    fontSize: 10.sp,
                    fontWeight: FontWeight.w900,
                    color: _orange),
              ),
            ),
          ],
        ),
        SizedBox(height: 14.h),
        for (var ci = 0; ci < cats.length; ci++) _reviewCategory(cats, ci),
        _errorText(),
        SizedBox(height: 18.h),
        Row(
          children: [
            Expanded(
              child: TextButton(
                onPressed: () => setState(() {
                  _step = _Step.upload;
                  _error = '';
                }),
                style: TextButton.styleFrom(
                  backgroundColor: Colors.grey.shade100,
                  foregroundColor: Colors.grey.shade700,
                  padding: EdgeInsets.symmetric(vertical: 14.h),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16.r)),
                ),
                child: Text('START OVER',
                    style: TextStyle(
                        fontSize: 11.sp,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1)),
              ),
            ),
            SizedBox(width: 12.w),
            Expanded(
              flex: 2,
              child: _darkButton(
                  'SAVE TO MENU →', counts.items + counts.categories == 0
                      ? null
                      : _save),
            ),
          ],
        ),
      ],
    );
  }

  Widget _reviewCategory(List cats, int ci) {
    final cat = cats[ci] as Map;
    final items = (cat['items'] as List?) ?? const [];
    return Container(
      margin: EdgeInsets.only(bottom: 12.h),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.grey.shade100),
        borderRadius: BorderRadius.circular(16.r),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: const Color(0xFFF8FAFC),
            padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 12.h),
            child: Row(
              children: [
                Expanded(
                  child: Text('${cat['name'] ?? ''}',
                      style: TextStyle(
                          fontSize: 12.sp,
                          fontWeight: FontWeight.w900,
                          color: _navy)),
                ),
                Text('${items.length} items',
                    style: TextStyle(
                        fontSize: 10.sp,
                        color: Colors.grey,
                        fontWeight: FontWeight.w700)),
              ],
            ),
          ),
          for (var ii = 0; ii < items.length; ii++)
            Container(
              decoration: BoxDecoration(
                border:
                    Border(top: BorderSide(color: Colors.grey.shade50)),
              ),
              padding: EdgeInsets.fromLTRB(16.w, 6.h, 4.w, 6.h),
              child: Row(
                children: [
                  Expanded(
                    child: Text.rich(
                      TextSpan(children: [
                        TextSpan(
                          text: '${(items[ii] as Map)['name'] ?? ''}',
                          style: TextStyle(
                              fontSize: 12.sp,
                              fontWeight: FontWeight.w700,
                              color: _navy),
                        ),
                        if ('${(items[ii] as Map)['description'] ?? ''}'
                            .isNotEmpty)
                          TextSpan(
                            text: '  ${(items[ii] as Map)['description']}',
                            style: TextStyle(
                                fontSize: 10.sp, color: Colors.grey),
                          ),
                      ]),
                    ),
                  ),
                  Text('₹${(items[ii] as Map)['price'] ?? 0}',
                      style: TextStyle(
                          fontSize: 12.sp,
                          fontWeight: FontWeight.w900,
                          color: _orange)),
                  IconButton(
                    tooltip: 'Remove',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _removeItem(ci, ii),
                    icon: Icon(LucideIcons.x,
                        size: 14.sp, color: Colors.grey.shade400),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _darkButton(String label, VoidCallback? onTap) {
    return ElevatedButton(
      onPressed: onTap,
      style: ElevatedButton.styleFrom(
        backgroundColor: _navy,
        foregroundColor: Colors.white,
        disabledBackgroundColor: _navy.withValues(alpha: 0.3),
        disabledForegroundColor: Colors.white,
        padding: EdgeInsets.symmetric(vertical: 16.h),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16.r)),
      ),
      child: Text(label,
          style: TextStyle(
              fontSize: 11.sp, fontWeight: FontWeight.w900, letterSpacing: 1)),
    );
  }
}
