// Port of the website's src/utils/orderEditAuth.js (owner request 2026-12-05).
//
// Changing an item's quantity in an order needs the owner / "Full financial
// access" manager to type THEIR OWN login password. The server
// (middleware/orderEditAuth.js) checks it and saves "edited by" on the order.
// The typed password is kept only in memory for 2 minutes, so several changes
// in one go ask once.
import 'package:flutter/material.dart';

import 'apiClient.dart';

const Duration _keepFor = Duration(minutes: 2);
String? _cachedPwd;
DateTime? _cachedAt;

String _role(Map<String, dynamic>? user) => '${user?['role'] ?? ''}';
String _level(Map<String, dynamic>? user) => '${user?['permissionLevel'] ?? ''}';

/// "View Only Orders (Cannot Edit/Remove Items)" — the owner turns it on for a
/// manager in Staff Manager. Such a user can still accept / decline, move the
/// status and take payment, but cannot create orders or add / change / remove
/// items. Owner and superadmin are never view-only. The server enforces it too
/// (403 with code VIEW_ONLY_ORDERS).
bool isViewOnlyOrders(Map<String, dynamic>? user) {
  // the session map is sometimes the raw /api/auth/me answer ({data: {...}})
  final inner = user?['data'];
  final u = (user?['role'] == null && inner is Map<String, dynamic>) ? inner : user;
  final role = _role(u);
  if (role == 'owner' || role == 'superadmin') return false;
  final v = u?['viewOnlyOrders'];
  return v == true || v == 'true';
}

const String viewOnlyOrdersMessage =
    'Your account is view-only for orders. Ask the owner to make changes.';

/// The server refused because this account is view-only for orders.
bool isViewOnlyOrdersError(Object err) =>
    err is ApiException && err.code == 'VIEW_ONLY_ORDERS';

/// Shows the view-only message; returns true when [user] is view-only (so the
/// caller stops).
bool blockIfViewOnly(BuildContext context, Map<String, dynamic>? user) {
  if (!isViewOnlyOrders(user)) return false;
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    const SnackBar(content: Text(viewOnlyOrdersMessage)),
  );
  return true;
}

/// Owner, superadmin or a "Full financial access" manager (never a view-only one).
bool canEditOrderQty(Map<String, dynamic>? user) {
  if (isViewOnlyOrders(user)) return false;
  return _canFull(user);
}

bool _canFull(Map<String, dynamic>? user) {
  final role = _role(user);
  return role == 'owner' ||
      role == 'superadmin' ||
      (role == 'manager' && _level(user) == 'FULL');
}

/// Same rule as the website's `canDeleteOrders` (orders page, 2026-12-05) and
/// the backend's `noLimitedDelete` on PATCH /api/admin/orders/:id/cancel.
bool canDeleteOrders(Map<String, dynamic>? user) => _canFull(user);

void forgetEditPassword() {
  _cachedPwd = null;
  _cachedAt = null;
}

/// Server said the password is wrong / missing → forget it so the next try asks again.
bool isEditPasswordError(Object err) {
  if (err is ApiException) {
    const codes = {'EDIT_PASSWORD_WRONG', 'EDIT_PASSWORD_REQUIRED'};
    if (codes.contains(err.code)) return true;
  }
  return RegExp(r'wrong password|enter your password', caseSensitive: false)
      .hasMatch('$err');
}

/// Returns the password to send (asks only if not typed in the last 2
/// minutes). `null` = cancelled.
Future<String?> getEditPassword(
  BuildContext context, {
  bool forceAsk = false,
  String? message,
}) async {
  if (!forceAsk &&
      _cachedPwd != null &&
      _cachedAt != null &&
      DateTime.now().difference(_cachedAt!) < _keepFor) {
    return _cachedPwd;
  }
  final pwd = await showDialog<String>(
    context: context,
    barrierDismissible: true,
    barrierColor: const Color(0x8C0F172A),
    builder: (_) => _EditPasswordDialog(message: message),
  );
  if (pwd == null || pwd.isEmpty) return null;
  _cachedPwd = pwd;
  _cachedAt = DateTime.now();
  return pwd;
}

class _EditPasswordDialog extends StatefulWidget {
  final String? message;
  const _EditPasswordDialog({this.message});

  @override
  State<_EditPasswordDialog> createState() => _EditPasswordDialogState();
}

class _EditPasswordDialogState extends State<_EditPasswordDialog> {
  final _ctrl = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final v = _ctrl.text;
    Navigator.of(context).pop(v.isEmpty ? null : v);
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.white,
      insetPadding: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '🔒 Confirm order edit',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 17,
                  color: Color(0xFF0F172A),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                widget.message ??
                    'Changing quantity needs your own login password. Your name is saved on the order.',
                style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _ctrl,
                autofocus: true,
                obscureText: _obscure,
                autofillHints: const [AutofillHints.password],
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  hintText: 'Your ScanServe login password',
                  isDense: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
                  ),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscure ? Icons.visibility_off : Icons.visibility,
                      size: 18,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF334155),
                      side: const BorderSide(color: Color(0xFFE2E8F0)),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: const Text(
                      'Cancel',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    onPressed: _submit,
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFFEA580C),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: const Text(
                      'Confirm',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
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
