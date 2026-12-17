import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'onboarding_gate.dart';
import 'context/AuthContext.dart';
import 'context/OnboardingContext.dart';
import 'context/TrialContext.dart';
import '../services/auto_kot_print_service.dart';
import 'components/waiter_alert_host.dart';

import 'signup/page.dart';

import 'login/page.dart';
import 'dashboard/layout.dart';
import 'dashboard/orders/page.dart';
import 'dashboard/OwnerSetup/page.dart';
import 'dashboard/analytics/page.dart';
import 'dashboard/item-sales/page.dart';
import 'dashboard/profit/page.dart';
import 'dashboard/upsell/page.dart';
import 'dashboard/menu/page.dart';
import 'dashboard/inventory/page.dart';
import 'dashboard/pos/page.dart';
import 'dashboard/tablegenerator/page.dart';
import 'dashboard/createmanager/page.dart';
import 'dashboard/createbranch/page.dart';
import 'dashboard/IncreaseBranchLimit/page.dart';
import 'dashboard/payment_setup/page.dart';
import 'dashboard/settings/page.dart';
import 'dashboard/offers/page.dart';
import 'dashboard/superadmin/page.dart';
import 'dashboard/games/page.dart';
import 'dashboard/profile/page.dart';
import 'public/RestaurantMenuPage.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'components/page_permission_guard.dart';

// Dummy equivalents for other screens to make routing work
class DummyScreen extends StatelessWidget {
  final String title;
  const DummyScreen(this.title, {super.key});
  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: Text(title)), body: Center(child: Text(title)));
}

/// Shows auto-KOT print failures from anywhere in the app.
final GlobalKey<ScaffoldMessengerState> rootMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

class RootLayout extends ConsumerStatefulWidget {
  const RootLayout({super.key});

  @override
  ConsumerState<RootLayout> createState() => _RootLayoutState();
}

class _RootLayoutState extends ConsumerState<RootLayout> {
  late final AutoKotPrintManager _autoKot;

  // ─────────────────────────────────────────────────────────────────────────
  // GLOBAL AUTO-KOT
  // Lives at the app root — NOT in DashboardLayout — so live orders keep
  // printing while the Live Menu, settings or any other screen is open.
  // Tying it to a single screen's lifecycle would disconnect the socket the
  // moment that screen is popped.
  // ─────────────────────────────────────────────────────────────────────────
  @override
  void initState() {
    super.initState();
    _autoKot = ref.read(autoKotPrintManagerProvider);
    _autoKot.onPrintError = (message) {
      rootMessengerKey.currentState?.showSnackBar(
        SnackBar(content: Text(message), backgroundColor: Colors.red),
      );
    };
    ref.listenManual<AuthState>(authProvider, (_, next) {
      final restaurantId = AutoKotPrintManager.restaurantIdOf(next.user);
      if (restaurantId == null) {
        _autoKot.disconnect();
      } else {
        _autoKot.connect(restaurantId);
      }
    }, fireImmediately: true);
  }

  @override
  void dispose() {
    _autoKot.onPrintError = null;
    _autoKot.disconnect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // We implicitly initialize the providers by watching or reading them if needed,
    // but in Riverpod putting `ProviderScope` at the root naturally initializes them
    // when they are first read.
    ref.watch(authProvider);
    ref.watch(trialProvider);
    ref.watch(onboardingProvider);

    // Pick a design canvas that matches the device class AND orientation so
    // .w / .h / .sp scale roughly uniformly. Using the portrait phone canvas
    // on a rotated phone stretched widths ×2 and squashed heights ×0.5.
    //  • Tablet (shortest side ≥ 600): 768×1024 portrait / 1024×768 landscape
    //  • Phone: 402×885 portrait / 885×402 landscape
    return LayoutBuilder(
      builder: (context, constraints) {
        final isTablet = constraints.biggest.shortestSide >= 600;
        final isLandscape = constraints.maxWidth > constraints.maxHeight;
        return ScreenUtilInit(
          designSize: isTablet
              ? (isLandscape ? const Size(1024, 768) : const Size(768, 1024))
              : (isLandscape ? const Size(885, 402) : const Size(402, 885)),
          minTextAdapt: true,
          splitScreenMode: true,
          builder: (_, child) {
            return MaterialApp.router(
              title: 'ScanServe',
              debugShowCheckedModeBanner: false,
              scaffoldMessengerKey: rootMessengerKey,
              theme: ThemeData(
                scaffoldBackgroundColor: const Color(0xFFF8FAFC),
                fontFamily: 'SF Pro Display',
                colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFFF5C00)),
              ),
              routerConfig: _router,
              // CALL WAITER alerts float above every screen (website: top Toaster)
              builder: (context, child) =>
                  WaiterAlertHost(child: child ?? const SizedBox.shrink()),
            );
          },
        );
      },
    );
  }
}

final GoRouter _router = GoRouter(
  initialLocation: '/',
  routes: [
    GoRoute(
      path: '/',
      builder: (context, state) => const OnboardingGate(),
    ),
    GoRoute(
      path: '/signup',
      builder: (context, state) => const SignupPage(),
    ),
    GoRoute(
      path: '/login',
      builder: (context, state) => const LoginPage(),
    ),
    ShellRoute(
      builder: (context, state, child) => DashboardLayout(
        // website PagePermissionGuard: managers cannot open pages outside their menu
        child: PagePermissionGuard(path: state.uri.path, child: child),
      ),
      routes: [
        GoRoute(
          path: '/dashboard/orders',
          builder: (context, state) => const OrdersPage(),
        ),
        GoRoute(
          path: '/dashboard/OwnerSetup',
          builder: (context, state) => const OwnerSetupPage(),
        ),
        GoRoute(
          path: '/dashboard/analytics',
          builder: (context, state) => const AnalyticsPage(),
        ),
        GoRoute(
          path: '/dashboard/item-sales',
          builder: (context, state) => const ItemSalesPage(),
        ),
        GoRoute(
          path: '/dashboard/profit',
          builder: (context, state) => const ProfitDashboardPage(),
        ),
        GoRoute(
          path: '/dashboard/upsell',
          builder: (context, state) => const UpsellPage(),
        ),
        GoRoute(
          path: '/dashboard/menu',
          builder: (context, state) => const MenuPage(),
        ),
        GoRoute(
          path: '/dashboard/offers',
          builder: (context, state) => const OffersPage(),
        ),
        GoRoute(
          path: '/dashboard/superadmin',
          builder: (context, state) => const SuperAdminPage(),
        ),
        GoRoute(
          path: '/dashboard/games',
          builder: (context, state) => const GamesPage(),
        ),
        GoRoute(
          path: '/dashboard/inventory',
          builder: (context, state) => const InventoryPage(),
        ),
        GoRoute(
          path: '/dashboard/pos',
          builder: (context, state) => const PosPage(),
        ),
        GoRoute(
          path: '/dashboard/tablegenerator',
          builder: (context, state) => const TableGeneratorPage(),
        ),
        GoRoute(
          path: '/dashboard/createmanager',
          builder: (context, state) => const ManagerCreatePage(),
        ),
        GoRoute(
          path: '/dashboard/createbranch',
          builder: (context, state) => const CreateBranchPage(),
        ),
        GoRoute(
          path: '/dashboard/IncreaseBranchLimit',
          builder: (context, state) => const ManagePlanPage(),
        ),
        GoRoute(
          path: '/dashboard/payment-setup',
          builder: (context, state) => const PaymentSetupPage(),
        ),
        GoRoute(
          path: '/dashboard/settings',
          builder: (context, state) => const SettingsPage(),
        ),
        GoRoute(
          path: '/dashboard/profile',
          builder: (context, state) => const ProfilePage(),
        ),
      ],
    ),
    // Dynamic Route mimicking Next.js /[id]
    GoRoute(
      path: '/:id',
      builder: (context, state) {
        final id = state.pathParameters['id']!;
        final tableNumber = state.uri.queryParameters['table'];
        return RestaurantMenuPage(restaurantId: id, tableNumber: tableNumber);
      },
    ),
  ],
);
