import 'package:flutter_test/flutter_test.dart';
import 'package:ScanServe/src/utils/apiClient.dart';
import 'package:ScanServe/src/utils/order_edit_auth.dart';
import 'package:ScanServe/src/app/components/edit_log_box.dart';

void main() {
  group('canEditOrderQty / canDeleteOrders (website orderEditAuth.js)', () {
    test('owner and superadmin allowed', () {
      expect(canEditOrderQty({'role': 'owner'}), isTrue);
      expect(canEditOrderQty({'role': 'superadmin'}), isTrue);
      expect(canDeleteOrders({'role': 'owner'}), isTrue);
    });
    test('FULL manager allowed, LIMITED / STANDARD manager not', () {
      expect(canEditOrderQty({'role': 'manager', 'permissionLevel': 'FULL'}), isTrue);
      expect(canEditOrderQty({'role': 'manager', 'permissionLevel': 'LIMITED'}), isFalse);
      expect(canDeleteOrders({'role': 'manager', 'permissionLevel': 'STANDARD'}), isFalse);
    });
    test('no user / staff not allowed', () {
      expect(canEditOrderQty(null), isFalse);
      expect(canEditOrderQty({'role': 'staff'}), isFalse);
    });
  });

  group('View Only Orders (owner toggle in Staff Manager)', () {
    test('manager with viewOnlyOrders is view-only, even with FULL access', () {
      final m = {'role': 'manager', 'permissionLevel': 'FULL', 'viewOnlyOrders': true};
      expect(isViewOnlyOrders(m), isTrue);
      expect(canEditOrderQty(m), isFalse);
    });
    test('view-only does not take away delete (FULL) — order workflow stays', () {
      expect(canDeleteOrders({'role': 'manager', 'permissionLevel': 'FULL', 'viewOnlyOrders': true}), isTrue);
      expect(canDeleteOrders({'role': 'manager', 'permissionLevel': 'LIMITED', 'viewOnlyOrders': true}), isFalse);
    });
    test('owner / superadmin are never view-only', () {
      expect(isViewOnlyOrders({'role': 'owner', 'viewOnlyOrders': true}), isFalse);
      expect(isViewOnlyOrders({'role': 'superadmin', 'viewOnlyOrders': true}), isFalse);
      expect(canEditOrderQty({'role': 'owner', 'viewOnlyOrders': true}), isTrue);
    });
    test('off / missing / null user', () {
      expect(isViewOnlyOrders({'role': 'manager', 'viewOnlyOrders': false}), isFalse);
      expect(isViewOnlyOrders({'role': 'manager'}), isFalse);
      expect(isViewOnlyOrders(null), isFalse);
      expect(canEditOrderQty({'role': 'manager', 'permissionLevel': 'FULL', 'viewOnlyOrders': false}), isTrue);
    });
    test('reads a /api/auth/me map nested under data', () {
      expect(isViewOnlyOrders({'success': true, 'data': {'role': 'manager', 'viewOnlyOrders': true}}), isTrue);
    });
    test('server 403 code is recognised', () {
      expect(isViewOnlyOrdersError(ApiException('x', code: 'VIEW_ONLY_ORDERS', status: 403)), isTrue);
      expect(isViewOnlyOrdersError(ApiException('x', code: 'EDIT_PASSWORD_WRONG')), isFalse);
    });
  });

  group('isEditPasswordError', () {
    test('matches server codes', () {
      expect(isEditPasswordError(ApiException('x', code: 'EDIT_PASSWORD_WRONG')), isTrue);
      expect(isEditPasswordError(ApiException('x', code: 'EDIT_PASSWORD_REQUIRED')), isTrue);
    });
    test('matches server messages like the website regex', () {
      expect(isEditPasswordError(Exception('Wrong password.')), isTrue);
      expect(isEditPasswordError(Exception('Enter your password to edit the order.')), isTrue);
      expect(isEditPasswordError(ApiException('Order not found', code: 'X')), isFalse);
    });
    test('ApiException keeps the old "Exception: msg" text', () {
      expect('${ApiException('Wrong password.', status: 403)}', 'Exception: Wrong password.');
    });
  });

  group('editLogLine (website "who edited" text)', () {
    test('quantity change with money', () {
      final line = editLogLine({
        'byEmail': 'ravi@cafe.in',
        'byRole': 'Manager',
        'action': 'QTY_CHANGE',
        'itemName': 'Cheese Burger',
        'oldQty': 2,
        'newQty': 3,
        'amountChange': 120,
      });
      expect(line, startsWith('✏️ ravi (Manager) · '));
      expect(line, endsWith(' · Cheese Burger qty 2→3 (+₹120)'));
    });
    test('reduced quantity uses the minus sign', () {
      expect(
        editLogLine({'byRole': 'Owner', 'itemName': 'Tea', 'oldQty': 3, 'newQty': 1, 'amountChange': -40}),
        endsWith('Tea qty 3→1 (−₹40)'),
      );
    });
    test('payment mode change', () {
      expect(
        editLogLine({'byRole': 'Owner', 'action': 'PAYMENT_MODE_CHANGE', 'oldMethod': 'CASH', 'newMethod': 'UPI'}),
        endsWith('payment CASH→UPI'),
      );
    });
    test('amount change: give back / collect', () {
      expect(
        editLogLine({'action': 'AMOUNT_CHANGE', 'oldAmount': 500, 'newAmount': 420, 'amountChange': -80}),
        endsWith('bill ₹500→₹420 (give back ₹80)'),
      );
      expect(
        editLogLine({'action': 'AMOUNT_CHANGE', 'oldAmount': 500, 'newAmount': 550.5, 'amountChange': 50.5}),
        endsWith('bill ₹500→₹550.5 (collect ₹50.5)'),
      );
    });
    test('falls back to "Someone" without email or role', () {
      expect(editLogLine({'itemName': 'Tea', 'oldQty': 1, 'newQty': 2}), startsWith('✏️ Someone () · '));
    });
  });
}
