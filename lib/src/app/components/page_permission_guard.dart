// Blocks dashboard pages a manager is not allowed to see, even when the route
// is opened directly — port of the website's PagePermissionGuard.jsx.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../utils/page_permissions.dart';
import '../context/AuthContext.dart';

class PagePermissionGuard extends ConsumerWidget {
  final String path;
  final Widget child;
  const PagePermissionGuard({super.key, required this.path, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authProvider).user;
    if (canOpenDashboardPage(user, path)) return child;

    final pageName = dashboardPageName(path);
    final accountType = dashboardAccountType(user);
    const strong = TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF334155));

    return Material(
      color: const Color(0xFFF8FAFC),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 448),
            padding: const EdgeInsets.all(32),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(LucideIcons.shieldOff, size: 40, color: Color(0xFFEF4444)),
                const SizedBox(height: 12),
                Text('No access to $pageName',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 20, fontWeight: FontWeight.w900, color: Color(0xFF0F172A))),
                const SizedBox(height: 8),
                Text.rich(
                  TextSpan(children: [
                    const TextSpan(text: "You can't open "),
                    TextSpan(text: pageName, style: strong),
                    const TextSpan(text: ' because you are logged in as a '),
                    TextSpan(text: accountType, style: strong),
                    const TextSpan(text: '. Ask the owner if you need access.'),
                  ]),
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 14, color: Color(0xFF64748B)),
                ),
                const SizedBox(height: 24),
                ElevatedButton(
                  onPressed: () => context.go('/dashboard/orders'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFEA580C),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text('Go to Live Orders',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
