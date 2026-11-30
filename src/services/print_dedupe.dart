import 'package:shared_preferences/shared_preferences.dart';

/// Cross-isolate dedupe for KOT auto-print triggers.
///
/// Auto-KOT can now fire from two independent places that never share Dart
/// memory: the dashboard's live socket (`AutoKotPrintManager`, main isolate)
/// and the FCM background/terminated handler (its own isolate, spun up fresh
/// by Android for every push). An in-memory `Set` only dedupes within a
/// single isolate, so without a persisted claim both paths could print the
/// same ticket twice whenever the app is in the foreground when a push
/// arrives. SharedPreferences is backed by disk and visible to both isolates.
class KotPrintDedupe {
  KotPrintDedupe._();

  static const String _prefix = 'kot_print_claim_';

  /// Attempts to claim [key] for printing. Returns true the first time a
  /// caller claims [key] within [window]; returns false if some caller
  /// (this isolate or another one) already claimed it more recently than
  /// [window] — meaning the ticket was already printed and this call should
  /// skip it.
  static Future<bool> claim(String key, Duration window) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final prefKey = '$_prefix$key';
      final lastMs = prefs.getInt(prefKey);
      final now = DateTime.now().millisecondsSinceEpoch;
      if (lastMs != null && (now - lastMs) < window.inMilliseconds) {
        return false;
      }
      await prefs.setInt(prefKey, now);
      _pruneOccasionally(prefs, window);
      return true;
    } catch (_) {
      // If prefs are unreachable for some reason, fail open — a missed
      // print is worse than an occasional duplicate.
      return true;
    }
  }

  /// Best-effort cleanup so the claim keys don't accumulate forever.
  static void _pruneOccasionally(SharedPreferences prefs, Duration window) {
    if (DateTime.now().millisecondsSinceEpoch % 37 != 0) return;
    final cutoff = DateTime.now().subtract(window * 4).millisecondsSinceEpoch;
    for (final k in prefs.getKeys()) {
      if (!k.startsWith(_prefix)) continue;
      final v = prefs.getInt(k);
      if (v != null && v < cutoff) prefs.remove(k);
    }
  }
}
