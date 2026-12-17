// Offers & Banners — port of the website's dashboard/offers/page.js.
// The active banner is what customers see first when they scan the menu QR.
import 'package:dio/dio.dart' show FormData, MultipartFile;
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:image_picker/image_picker.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../utils/apiClient.dart';

class OffersPage extends StatefulWidget {
  const OffersPage({super.key});

  @override
  State<OffersPage> createState() => _OffersPageState();
}

class _OffersPageState extends State<OffersPage> {
  List<Map> _offers = [];
  bool _loading = true;
  bool _uploading = false;

  @override
  void initState() {
    super.initState();
    _fetchOffers();
  }

  void _toast(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? Colors.red.shade700 : Colors.green.shade700,
    ));
  }

  Future<void> _fetchOffers() async {
    setState(() => _loading = true);
    try {
      final data = await apiFetch('/api/offers');
      final list = data is Map ? data['offers'] : null;
      if (mounted) setState(() => _offers = (list is List ? list : const []).whereType<Map>().toList());
    } catch (_) {
      _toast('Failed to load offers', error: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _upload() async {
    if (_uploading) return;
    final file = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (file == null) return;
    setState(() => _uploading = true);
    try {
      await apiFetch('/api/offers/upload',
          method: 'POST',
          data: FormData.fromMap({
            'image': await MultipartFile.fromFile(file.path, filename: file.name),
          }));
      _toast('Offer banner uploaded!');
      _fetchOffers();
    } catch (e) {
      final m = e is ApiException ? e.message : '';
      _toast(m.isNotEmpty ? m : 'Upload failed', error: true);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _toggle(String id) async {
    try {
      await apiFetch('/api/offers/$id/toggle', method: 'PATCH');
      _fetchOffers();
    } catch (_) {
      _toast('Failed to toggle offer', error: true);
    }
  }

  Future<void> _delete(String id) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        content: const Text('Delete this offer banner?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete', style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await apiFetch('/api/offers/$id', method: 'DELETE');
      _toast('Offer deleted');
      _fetchOffers();
    } catch (_) {
      _toast('Failed to delete offer', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFFF8FAFB),
      child: RefreshIndicator(
        onRefresh: _fetchOffers,
        child: ListView(
          padding: EdgeInsets.all(20.r),
          children: [
            Text('Offers & Banners',
                style: TextStyle(
                    fontSize: 26.sp, fontWeight: FontWeight.w900, color: const Color(0xFF0F172A))),
            SizedBox(height: 4.h),
            Text('Upload a banner customers see first when they scan your menu QR.',
                style: TextStyle(
                    fontSize: 14.sp, fontWeight: FontWeight.w500, color: const Color(0xFF64748B))),
            SizedBox(height: 24.h),
            _uploadBox(),
            SizedBox(height: 32.h),
            if (_loading)
              _grid([for (var i = 0; i < 4; i++) _skeleton()])
            else if (_offers.isEmpty)
              Padding(
                padding: EdgeInsets.symmetric(vertical: 48.h),
                child: Column(
                  children: [
                    Icon(LucideIcons.image, size: 48.sp, color: const Color(0x66CBD5E1)),
                    SizedBox(height: 12.h),
                    Text('No offer banners yet',
                        style: TextStyle(fontWeight: FontWeight.bold, color: const Color(0xFF94A3B8))),
                  ],
                ),
              )
            else
              _grid([for (final o in _offers) _offerCard(o)]),
          ],
        ),
      ),
    );
  }

  Widget _uploadBox() {
    return InkWell(
      onTap: _uploading ? null : _upload,
      borderRadius: BorderRadius.circular(32.r),
      child: Opacity(
        opacity: _uploading ? 0.6 : 1,
        child: Container(
          padding: EdgeInsets.all(36.r),
          decoration: BoxDecoration(
            color: _uploading ? const Color(0xFFF8FAFC) : Colors.white,
            borderRadius: BorderRadius.circular(32.r),
            border: Border.all(
              color: _uploading ? const Color(0xFFE2E8F0) : const Color(0xFFFED7AA),
              width: 2,
            ),
          ),
          child: Column(
            children: [
              Icon(LucideIcons.upload, size: 32.sp, color: const Color(0xFFFB923C)),
              SizedBox(height: 12.h),
              Text(_uploading ? 'UPLOADING...' : 'TAP TO UPLOAD A NEW BANNER',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 14.sp,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.5,
                      color: const Color(0xFF334155))),
              SizedBox(height: 4.h),
              Text('Recommended: 1080x1350px (portrait) · JPG or PNG',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.sp, color: const Color(0xFF94A3B8))),
            ],
          ),
        ),
      ),
    );
  }

  Widget _grid(List<Widget> children) => LayoutBuilder(builder: (ctx, c) {
        final cols = c.maxWidth >= 700 ? 4 : 2;
        return GridView.count(
          crossAxisCount: cols,
          crossAxisSpacing: 16.r,
          mainAxisSpacing: 16.r,
          childAspectRatio: 4 / 5,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          children: children,
        );
      });

  Widget _skeleton() => Container(
        decoration: BoxDecoration(
          color: const Color(0xFFF1F5F9),
          borderRadius: BorderRadius.circular(16.r),
        ),
      );

  Widget _offerCard(Map offer) {
    final active = offer['isActive'] == true;
    final id = '${offer['_id']}';
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16.r),
        border: Border.all(
          color: active ? const Color(0xFF34D399) : const Color(0xFFF1F5F9),
          width: 2,
        ),
        boxShadow: active
            ? [const BoxShadow(color: Color(0xFFECFDF5), spreadRadius: 4)]
            : null,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14.r),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.network(
              '${offer['imageUrl'] ?? ''}',
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Container(
                color: const Color(0xFFF1F5F9),
                child: Icon(LucideIcons.imageOff, color: const Color(0xFFCBD5E1), size: 32.sp),
              ),
            ),
            if (active)
              Positioned(
                top: 8,
                left: 8,
                child: Container(
                  padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 4.h),
                  decoration: BoxDecoration(
                    color: const Color(0xFF10B981),
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Text('LIVE',
                      style: TextStyle(
                          fontSize: 9.sp, fontWeight: FontWeight.w900, color: Colors.white)),
                ),
              ),
            // Website shows these on hover; on a phone they are always visible.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                color: Colors.black.withValues(alpha: 0.6),
                padding: EdgeInsets.all(8.r),
                child: Row(
                  children: [
                    Expanded(
                      child: TextButton.icon(
                        onPressed: () => _toggle(id),
                        style: TextButton.styleFrom(
                          backgroundColor: Colors.white.withValues(alpha: 0.2),
                          foregroundColor: Colors.white,
                          padding: EdgeInsets.symmetric(vertical: 8.h),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.r)),
                        ),
                        icon: Icon(active ? LucideIcons.eyeOff : LucideIcons.eye, size: 12.sp),
                        label: Text(active ? 'HIDE' : 'SHOW',
                            style: TextStyle(fontSize: 9.sp, fontWeight: FontWeight.w900)),
                      ),
                    ),
                    SizedBox(width: 8.w),
                    IconButton(
                      onPressed: () => _delete(id),
                      style: IconButton.styleFrom(
                        backgroundColor: const Color(0xCCEF4444),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.r)),
                      ),
                      icon: Icon(LucideIcons.trash2, size: 12.sp, color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
