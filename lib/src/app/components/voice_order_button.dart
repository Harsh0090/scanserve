// Port of the website's components/Voiceorderbutton.jsx (Live Orders,
// food trucks): speak an order in Hindi/Hinglish → backend AI
// (/api/voice/voice-order) matches it to menu items → review cart →
// place a STAFF order. KOT is untouched: the order goes through the same
// backend placeOrder as "Create Order", so PrintNode + the app's socket
// Bluetooth copy (AutoKotPrintManager + dedupe) handle printing.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../../utils/apiClient.dart';
import 'menu_modal_route.dart';

const _orange = Color(0xFFFF5C00);
const _navy = Color(0xFF0F172A);

// ── Pure helpers (website logic, unit-tested) ────────────────────────────

num _jsNum(dynamic v) => v is num ? v : (num.tryParse('${v ?? ''}') ?? 0);

/// Website: `real.branchName || real.name`.
String voiceItemName(Map item) {
  final b = '${item['branchName'] ?? ''}';
  return b.isNotEmpty ? b : '${item['name'] ?? ''}';
}

/// Website: `real.branchPrice || real.basePrice || 0` (0 is falsy in JS).
num voiceItemPrice(Map item) {
  final b = _jsNum(item['branchPrice']);
  if (b != 0) return b;
  return _jsNum(item['basePrice']);
}

Map? _findMenu(List menu, dynamic id) {
  for (final m in menu) {
    if (m is Map && '${m['_id']}' == '$id') return m;
  }
  return null;
}

/// AI `items` → cart lines, dropping ids that are not on the menu.
List<Map<String, dynamic>> voiceOrderedFromAi(List? aiItems, List menu) {
  final out = <Map<String, dynamic>>[];
  for (final ai in aiItems ?? const []) {
    if (ai is! Map) continue;
    final real = _findMenu(menu, ai['itemId']);
    if (real == null) continue;
    final q = _jsNum(ai['quantity']).toInt();
    out.add({
      'itemId': '${real['_id']}',
      'name': voiceItemName(real),
      'quantity': q > 0 ? q : 1,
      'price': voiceItemPrice(real),
    });
  }
  return out;
}

/// AI `suggestions` → "similar items", skipping ones already ordered.
List<Map<String, dynamic>> voiceRelatedFromAi(
    List? suggestions, List menu, List<Map<String, dynamic>> ordered) {
  final out = <Map<String, dynamic>>[];
  for (final ai in suggestions ?? const []) {
    if (ai is! Map) continue;
    final real = _findMenu(menu, ai['itemId']);
    if (real == null) continue;
    if (ordered.any((o) => o['itemId'] == '${real['_id']}')) continue;
    final reason = '${ai['reason'] ?? ''}';
    out.add({
      'itemId': '${real['_id']}',
      'name': voiceItemName(real),
      'price': voiceItemPrice(real),
      'reason': reason.isNotEmpty ? reason : 'Similar item',
    });
  }
  return out;
}

/// Website handleMenuItemsAdded: merge MenuModal's cart into the voice cart.
List<Map<String, dynamic>> voiceMergeCart(
    List<Map<String, dynamic>> cart, List<dynamic> picked) {
  final merged = [for (final c in cart) Map<String, dynamic>.from(c)];
  for (final p in picked) {
    if (p is! Map) continue;
    final id = '${p['_id']}';
    final qty = _jsNum(p['quantity']).toInt();
    final existing = merged.where((m) => m['itemId'] == id);
    if (existing.isNotEmpty) {
      existing.first['quantity'] = (existing.first['quantity'] as int) + qty;
    } else {
      merged.add({
        'itemId': id,
        'name': voiceItemName(p),
        'quantity': qty,
        'price': voiceItemPrice(p),
      });
    }
  }
  return merged;
}

/// Website: blank name → `Guest ${Date.now().toString().slice(-4)}`.
String voiceFinalCustomerName(String typed, [DateTime? now]) {
  final t = typed.trim();
  if (t.isNotEmpty) return t;
  final ms = '${(now ?? DateTime.now()).millisecondsSinceEpoch}';
  return 'Guest ${ms.substring(ms.length - 4)}';
}

// ── Trigger button ───────────────────────────────────────────────────────

class VoiceOrderButton extends StatelessWidget {
  final String? restaurantId;
  final VoidCallback? onOrderPlaced;

  /// Icon-only square for narrow headers.
  final bool compact;

  const VoiceOrderButton({
    super.key,
    required this.restaurantId,
    this.onOrderPlaced,
    this.compact = false,
  });

  void _open(BuildContext context) {
    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: _navy.withValues(alpha: 0.6),
      builder: (_) => VoiceOrderDialog(
        restaurantId: restaurantId,
        onOrderPlaced: onOrderPlaced,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final style = ElevatedButton.styleFrom(
      backgroundColor: _orange,
      foregroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.r)),
      padding: compact
          ? EdgeInsets.all(12.r)
          : EdgeInsets.symmetric(horizontal: 16.w, vertical: 14.h),
      minimumSize: Size.zero,
    );
    if (compact) {
      return Tooltip(
        message: 'Voice Order',
        child: ElevatedButton(
          onPressed: () => _open(context),
          style: style,
          child: Icon(LucideIcons.mic, size: 18.sp),
        ),
      );
    }
    return ElevatedButton.icon(
      onPressed: () => _open(context),
      style: style,
      icon: Icon(LucideIcons.mic, size: 16.sp),
      label: Text('VOICE ORDER',
          style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w900)),
    );
  }
}

// ── Dialog ───────────────────────────────────────────────────────────────

class VoiceOrderDialog extends StatefulWidget {
  final String? restaurantId;
  final VoidCallback? onOrderPlaced;

  const VoiceOrderDialog({super.key, this.restaurantId, this.onOrderPlaced});

  @override
  State<VoiceOrderDialog> createState() => _VoiceOrderDialogState();
}

class _VoiceOrderDialogState extends State<VoiceOrderDialog> {
  final SpeechToText _speech = SpeechToText();
  final _nameCtrl = TextEditingController();

  List<dynamic> _menu = [];
  bool _menuLoaded = false;
  bool _listening = false;
  bool _loading = false;
  bool _placing = false;
  String _transcript = '';
  String _error = '';
  List<Map<String, dynamic>> _cart = [];
  List<Map<String, dynamic>> _related = [];

  @override
  void initState() {
    super.initState();
    _nameCtrl.addListener(() => setState(() {}));
    _loadMenu();
  }

  @override
  void dispose() {
    _speech.cancel();
    _nameCtrl.dispose();
    super.dispose();
  }

  /// Website: GET /api/public/menu/:restaurantId → data.items, else the
  /// items inside data.categories.
  Future<void> _loadMenu() async {
    final rid = widget.restaurantId;
    if (rid == null || rid.isEmpty) {
      setState(() => _menuLoaded = true);
      return;
    }
    try {
      final data = await apiFetch('/api/public/menu/$rid');
      var items = (data is Map ? data['items'] as List? : null) ?? [];
      if (items.isEmpty && data is Map) {
        items = [
          for (final c in (data['categories'] as List?) ?? const [])
            if (c is Map) ...((c['items'] as List?) ?? const []),
        ];
      }
      if (mounted) setState(() => _menu = items);
    } catch (e) {
      debugPrint('Voice order: menu fetch failed: $e');
    } finally {
      if (mounted) setState(() => _menuLoaded = true);
    }
  }

  void _toast(String msg, {bool error = false}) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? Colors.red : null,
    ));
  }

  // ── Recording ──────────────────────────────────────────────────────────

  Future<void> _startRecording() async {
    final ok = await _speech.initialize(
      // No Bluetooth-headset routing: avoids a "nearby devices" prompt
      // just for voice orders (the KOT printer owns that permission).
      options: [SpeechToText.androidNoBluetooth],
      onError: (SpeechRecognitionError e) {
        if (!mounted) return;
        setState(() => _listening = false);
        _toast('Mic error: ${e.errorMsg}', error: true);
      },
      onStatus: (s) {
        if (!mounted) return;
        if (s == SpeechToText.doneStatus ||
            s == SpeechToText.notListeningStatus) {
          setState(() => _listening = false);
        }
      },
    );
    if (!mounted) return;
    if (!ok) {
      _toast('Voice recognition is not available on this device',
          error: true);
      return;
    }
    setState(() {
      _listening = true;
      _error = '';
    });
    await _speech.listen(
      onResult: _onResult,
      listenOptions: SpeechListenOptions(
        localeId: 'hi_IN',
        partialResults: false,
        cancelOnError: true,
        listenMode: ListenMode.confirmation,
      ),
    );
  }

  void _onResult(SpeechRecognitionResult r) {
    if (!r.finalResult || !mounted) return;
    final text = r.recognizedWords;
    setState(() {
      _transcript = text;
      _listening = false;
    });
    if (text.trim().isNotEmpty) _parseWithAI(text);
  }

  Future<void> _stopRecording() async {
    try {
      await _speech.stop();
    } catch (_) {}
    if (mounted) setState(() => _listening = false);
  }

  // ── AI parse ───────────────────────────────────────────────────────────

  Future<void> _parseWithAI(String text) async {
    setState(() {
      _loading = true;
      _error = '';
      _cart = [];
      _related = [];
    });
    try {
      final result = await apiFetch('/api/voice/voice-order',
          method: 'POST',
          data: {
            'transcript': text,
            'menuItems': [
              for (final m in _menu)
                if (m is Map) {'_id': m['_id'], 'name': voiceItemName(m)},
            ],
          }).timeout(const Duration(seconds: 12));
      if (!mounted) return;
      if (result is! Map || result['success'] != true) {
        setState(() => _error = result is Map
            ? '${result['message'] ?? 'AI parsing failed'}'
            : 'AI parsing failed');
        return;
      }
      final parsed = (result['data'] as Map?) ?? const {};
      final name = '${parsed['customerName'] ?? ''}';
      if (name.isNotEmpty) _nameCtrl.text = name;
      final ordered = voiceOrderedFromAi(parsed['items'] as List?, _menu);
      final related =
          voiceRelatedFromAi(parsed['suggestions'] as List?, _menu, ordered);
      setState(() {
        _cart = ordered;
        _related = related;
        if (ordered.isEmpty) _error = 'Koi item nahi mila. Dobara bolo.';
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      debugPrint('Voice order parse failed: $e');
      if (mounted) setState(() => _error = 'Something went wrong');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  // ── Cart ───────────────────────────────────────────────────────────────

  void _updateQty(String id, int delta) => setState(() {
        for (final i in _cart) {
          if (i['itemId'] == id) {
            final q = (i['quantity'] as int) + delta;
            i['quantity'] = q < 1 ? 1 : q;
          }
        }
      });

  void _removeItem(String id) =>
      setState(() => _cart.removeWhere((i) => i['itemId'] == id));

  void _addRelated(Map<String, dynamic> item) => setState(() {
        _cart.add({
          'itemId': item['itemId'],
          'name': item['name'],
          'price': item['price'],
          'quantity': 1,
        });
        _related.removeWhere((i) => i['itemId'] == item['itemId']);
      });

  void _addManually() {
    showMenuModalFullScreen(
      context,
      onCartConfirmed: (picked) {
        if (!mounted) return;
        setState(() => _cart = voiceMergeCart(_cart, picked));
        _toast('Items added to cart!');
      },
    );
  }

  Future<void> _placeOrder() async {
    if (_cart.isEmpty) {
      _toast('Koi item nahi.', error: true);
      return;
    }
    final name = voiceFinalCustomerName(_nameCtrl.text);
    setState(() => _placing = true);
    try {
      await apiFetch('/api/orders', method: 'POST', data: {
        'customerName': name,
        'items': [
          for (final i in _cart)
            {'itemId': i['itemId'], 'quantity': i['quantity'], 'isUpsell': false},
        ],
        'placedBy': 'STAFF',
        'paymentMode': 'POSTPAID',
      });
      if (!mounted) return;
      _toast('✅ $name ka order placed!');
      widget.onOrderPlaced?.call();
      await _stopRecording();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        _toast(e is ApiException ? e.message : 'Error', error: true);
      }
    } finally {
      if (mounted) setState(() => _placing = false);
    }
  }

  num get _total =>
      _cart.fold<num>(0, (s, i) => s + (i['price'] as num) * (i['quantity'] as int));

  String _money(num v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);

  // ── UI ─────────────────────────────────────────────────────────────────

  TextStyle _label([Color? c]) => TextStyle(
        fontSize: 10.sp,
        fontWeight: FontWeight.w900,
        color: c ?? Colors.grey.shade500,
        letterSpacing: 1.5,
      );

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.white,
      insetPadding: EdgeInsets.all(16.r),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(40.r)),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 512,
          maxHeight: MediaQuery.of(context).size.height * 0.88,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(28.w, 28.h, 16.w, 12.h),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('🎤 VOICE ORDER',
                            style: TextStyle(
                                fontSize: 18.sp,
                                fontWeight: FontWeight.w900,
                                color: _navy)),
                        SizedBox(height: 2.h),
                        Text(
                          !_menuLoaded
                              ? 'LOADING MENU...'
                              : _menu.isNotEmpty
                                  ? '✅ ${_menu.length} ITEMS READY'
                                  : '❌ MENU LOAD NAHI HUA',
                          style: _label(),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () async {
                      await _stopRecording();
                      if (context.mounted) Navigator.of(context).pop();
                    },
                    icon: Icon(LucideIcons.x,
                        size: 20.sp, color: Colors.grey.shade400),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(28.w, 0, 28.w, 28.h),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _body(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _body() {
    final gap = SizedBox(height: 16.h);
    return [
      if (_transcript.isEmpty && !_loading) ...[
        Container(
          padding: EdgeInsets.all(16.r),
          decoration: BoxDecoration(
            color: const Color(0xFFFFF7ED),
            borderRadius: BorderRadius.circular(16.r),
            border: Border.all(color: const Color(0xFFFFEDD5)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('AISE BOLO 👇', style: _label(Colors.orange.shade400)),
              SizedBox(height: 8.h),
              for (final s in const [
                '"गौरव के लिए एक हका नूडल"',
                '"Mayank ko 2 chilli momos aur 1 cold coffee"',
                '"Rahul ke liye classic connect"',
              ])
                Padding(
                  padding: EdgeInsets.only(top: 4.h),
                  child: Text(s,
                      style: TextStyle(
                          fontSize: 13.sp,
                          fontWeight: FontWeight.w700,
                          color: Colors.grey.shade700)),
                ),
            ],
          ),
        ),
        gap,
      ],
      _micButton(),
      if (_transcript.isNotEmpty) ...[
        gap,
        Container(
          padding: EdgeInsets.all(16.r),
          decoration: BoxDecoration(
            color: const Color(0xFFF8FAFC),
            borderRadius: BorderRadius.circular(16.r),
            border: Border.all(color: Colors.grey.shade100),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('SUNA:', style: _label()),
              SizedBox(height: 4.h),
              Text('"$_transcript"',
                  style: TextStyle(
                      fontSize: 14.sp,
                      fontWeight: FontWeight.w700,
                      color: _navy)),
            ],
          ),
        ),
      ],
      if (_error.isNotEmpty) ...[
        gap,
        Container(
          padding: EdgeInsets.all(16.r),
          decoration: BoxDecoration(
            color: const Color(0xFFFEF2F2),
            borderRadius: BorderRadius.circular(16.r),
            border: Border.all(color: const Color(0xFFFEE2E2)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(LucideIcons.circleAlert, size: 16.sp, color: Colors.red),
              SizedBox(width: 8.w),
              Expanded(
                child: Text(_error,
                    style: TextStyle(
                        fontSize: 13.sp,
                        fontWeight: FontWeight.w700,
                        color: Colors.red.shade600)),
              ),
            ],
          ),
        ),
      ],
      if (_cart.isNotEmpty || _nameCtrl.text.isNotEmpty) ...[
        gap,
        Text.rich(TextSpan(children: [
          TextSpan(text: 'CUSTOMER NAME ', style: _label()),
          TextSpan(
              text: '(optional)',
              style: TextStyle(fontSize: 10.sp, color: Colors.grey.shade400)),
        ])),
        SizedBox(height: 8.h),
        TextField(
          controller: _nameCtrl,
          style: TextStyle(
              fontSize: 14.sp, fontWeight: FontWeight.w900, color: _navy),
          decoration: InputDecoration(
            hintText: 'Customer ka naam...',
            filled: true,
            fillColor: const Color(0xFFF8FAFC),
            contentPadding:
                EdgeInsets.symmetric(horizontal: 18.w, vertical: 14.h),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16.r),
              borderSide: BorderSide(color: Colors.grey.shade100, width: 2),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16.r),
              borderSide:
                  BorderSide(color: Colors.orange.shade400, width: 2),
            ),
          ),
        ),
      ],
      if (_cart.isNotEmpty) ...[
        gap,
        Text('ORDER ITEMS', style: _label()),
        SizedBox(height: 8.h),
        for (final item in _cart) _cartRow(item),
        _dashedButton('ADD MORE ITEMS MANUALLY', orange: true),
      ],
      if (_cart.isEmpty && _transcript.isNotEmpty && !_loading) ...[
        gap,
        _dashedButton('ADD ITEMS MANUALLY', orange: false),
      ],
      if (_related.isNotEmpty) ...[
        gap,
        Text('🔥 SIMILAR ITEMS — ADD KAREN?',
            style: _label(Colors.orange.shade400)),
        SizedBox(height: 8.h),
        for (final item in _related) _relatedRow(item),
      ],
      if (_cart.isNotEmpty) ...[
        gap,
        Row(
          children: [
            Text('TOTAL', style: _label()),
            const Spacer(),
            Text('₹${_money(_total)}',
                style: TextStyle(
                    fontSize: 24.sp,
                    fontWeight: FontWeight.w900,
                    color: _navy)),
          ],
        ),
        SizedBox(height: 8.h),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed:
                    (_listening || _loading) ? null : _startRecording,
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.grey.shade500,
                  side: BorderSide(color: Colors.grey.shade300, width: 2),
                  padding: EdgeInsets.symmetric(vertical: 14.h),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16.r)),
                ),
                child: Text('RECORD AGAIN',
                    style: TextStyle(
                        fontSize: 11.sp, fontWeight: FontWeight.w900)),
              ),
            ),
            SizedBox(width: 12.w),
            Expanded(
              flex: 2,
              child: ElevatedButton.icon(
                onPressed:
                    (_placing || _cart.isEmpty) ? null : _placeOrder,
                style: ElevatedButton.styleFrom(
                  backgroundColor: _orange,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: _orange.withValues(alpha: 0.5),
                  disabledForegroundColor: Colors.white,
                  padding: EdgeInsets.symmetric(vertical: 14.h),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16.r)),
                ),
                icon: _placing
                    ? SizedBox(
                        width: 15.r,
                        height: 15.r,
                        child: const CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : Icon(LucideIcons.shoppingBag, size: 15.sp),
                label: Text(_placing ? 'PLACE HO RAHA...' : 'ORDER LAGAO',
                    style: TextStyle(
                        fontSize: 11.sp,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1)),
              ),
            ),
          ],
        ),
      ],
    ];
  }

  Widget _micButton() {
    final Widget content;
    if (_loading) {
      content = Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            width: 20.r,
            height: 20.r,
            child: const CircularProgressIndicator(
                strokeWidth: 2, color: Colors.white),
          ),
          SizedBox(width: 12.w),
          const Text('AI PROCESSING...'),
        ],
      );
    } else if (_listening) {
      content = Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(LucideIcons.micOff, size: 20.sp),
          SizedBox(width: 12.w),
          const Text('STOP RECORDING'),
        ],
      );
    } else {
      content = Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(LucideIcons.mic, size: 20.sp),
          SizedBox(width: 12.w),
          Text(_transcript.isNotEmpty ? 'RECORD AGAIN' : 'START RECORDING'),
        ],
      );
    }
    return ElevatedButton(
      onPressed: _loading
          ? null
          : (_listening ? _stopRecording : _startRecording),
      style: ElevatedButton.styleFrom(
        backgroundColor: _listening ? Colors.red : _navy,
        foregroundColor: Colors.white,
        disabledBackgroundColor: _navy.withValues(alpha: 0.5),
        disabledForegroundColor: Colors.white,
        padding: EdgeInsets.symmetric(vertical: 20.h),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(24.r)),
        textStyle: TextStyle(
            fontSize: 13.sp, fontWeight: FontWeight.w900, letterSpacing: 2),
      ),
      child: content,
    );
  }

  Widget _qtyBtn(IconData icon, VoidCallback onTap) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12.r),
        child: Container(
          width: 30.r,
          height: 30.r,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12.r),
            border: Border.all(color: Colors.grey.shade300),
          ),
          child: Icon(icon, size: 12.sp, color: _navy),
        ),
      );

  Widget _cartRow(Map<String, dynamic> item) {
    final id = item['itemId'] as String;
    return Container(
      margin: EdgeInsets.only(bottom: 8.h),
      padding: EdgeInsets.all(12.r),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(16.r),
        border: Border.all(color: Colors.grey.shade100),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${item['name']}'.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12.sp,
                        fontWeight: FontWeight.w900,
                        color: _navy)),
                Text('₹${_money(item['price'] as num)} each',
                    style: TextStyle(
                        fontSize: 11.sp,
                        fontWeight: FontWeight.w700,
                        color: Colors.grey.shade500)),
              ],
            ),
          ),
          _qtyBtn(LucideIcons.minus, () => _updateQty(id, -1)),
          SizedBox(
            width: 28.w,
            child: Text('${item['quantity']}',
                textAlign: TextAlign.center,
                style:
                    TextStyle(fontSize: 13.sp, fontWeight: FontWeight.w900)),
          ),
          _qtyBtn(LucideIcons.plus, () => _updateQty(id, 1)),
          SizedBox(width: 6.w),
          _qtyBtn(LucideIcons.trash2, () => _removeItem(id)),
        ],
      ),
    );
  }

  Widget _relatedRow(Map<String, dynamic> item) {
    return Container(
      margin: EdgeInsets.only(bottom: 8.h),
      padding: EdgeInsets.all(12.r),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(16.r),
        border: Border.all(color: const Color(0xFFFFEDD5)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${item['name']}'.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12.sp,
                        fontWeight: FontWeight.w900,
                        color: _navy)),
                Text('${item['reason']} • ₹${_money(item['price'] as num)}',
                    style: TextStyle(
                        fontSize: 11.sp,
                        fontWeight: FontWeight.w700,
                        color: Colors.orange.shade400)),
              ],
            ),
          ),
          ElevatedButton.icon(
            onPressed: () => _addRelated(item),
            style: ElevatedButton.styleFrom(
              backgroundColor: _orange,
              foregroundColor: Colors.white,
              padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 8.h),
              minimumSize: Size.zero,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12.r)),
            ),
            icon: Icon(LucideIcons.plus, size: 12.sp),
            label: Text('ADD',
                style:
                    TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w900)),
          ),
        ],
      ),
    );
  }

  Widget _dashedButton(String label, {required bool orange}) {
    final color = orange ? Colors.orange.shade400 : Colors.grey.shade400;
    return InkWell(
      onTap: _addManually,
      borderRadius: BorderRadius.circular(16.r),
      child: Container(
        margin: EdgeInsets.only(top: 4.h),
        padding: EdgeInsets.symmetric(vertical: 14.h),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16.r),
          border: Border.all(
              color: orange ? const Color(0xFFFED7AA) : Colors.grey.shade300,
              width: 2),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(LucideIcons.utensilsCrossed, size: 13.sp, color: color),
            SizedBox(width: 8.w),
            Text(label,
                style: TextStyle(
                    fontSize: 11.sp,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.5,
                    color: color)),
          ],
        ),
      ),
    );
  }
}
