import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../utils/apiClient.dart';
import '../../../utils/apiConfig.dart';
import '../../context/AuthContext.dart';
import '../../../utils/expense_groups.dart';
import '../../../utils/responsive.dart';
import 'package:fl_chart/fl_chart.dart';

class ProfitDashboardPage extends ConsumerStatefulWidget {
  const ProfitDashboardPage({super.key});
  @override
  ConsumerState<ProfitDashboardPage> createState() => _ProfitDashboardPageState();
}

class _ProfitDashboardPageState extends ConsumerState<ProfitDashboardPage> {
  Map<String, dynamic>? _data;
  List<dynamic> _expenses = [];
  Map<String, dynamic>? _gstData;
  List<dynamic> _branches = [];
  String _selectedBranch = '';
  bool _isLoading = false;
  int _touchedIndex = -1;
  // Phones get tighter card padding and compact rows (desktop/tablet unchanged).
  bool get _phone => MediaQuery.sizeOf(context).width < 600;

  bool _isGstEnabled = false;
  num _selectedGstRate = 5;

  late DateTime _startDate;
  late DateTime _endDate;

  final _formTitleController = TextEditingController();
  final _formAmountController = TextEditingController();
  String _formCategory = 'RENT';
  late DateTime _formDate;

  final List<String> _categories = [
    "RENT", "SALARY", "RAW_MATERIAL", "MILK", "CIGARETTES", "DISPOSABLE",
    "ELECTRICITY", "WATER", "GAS",
    "INTERNET", "STAFF_BENEFITS", "MAINTENANCE", "REPAIRS", "EQUIPMENT",
    "MARKETING", "ADVERTISING", "DISCOUNTS_GIVEN", "PAYMENT_FEES",
    "DELIVERY", "PACKAGING", "TAXES", "LICENSES", "OTHER"
  ];

  @override
  void initState() {
    super.initState();
    final today = DateTime.now();
    _endDate = today;
    _startDate = DateTime(2026, 1, 1);
    _formDate = today;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initData();
    });
  }

  void _initData() {
    final user = ref.read(authProvider).user;
    if (user == null) return;

    if (user['role'] == 'owner') {
      final restaurants = user['restaurants'] ?? [];
      _branches = [ {'_id': 'ALL', 'name': 'All Branches'}, ...restaurants ];
      _selectedBranch = 'ALL';
    } else {
      _selectedBranch = user['restaurantId'] ?? '';
    }
    _isGstEnabled = user['gstEnabled'] == true;
    _selectedGstRate = user['gstRate'] ?? 5;

    _fetchAllData();
  }

  String _fmtDate(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  // Website: quick date filters (today | yesterday | week | month | lastmonth | custom)
  String _quickFilter = 'custom';
  // which expense groups are expanded
  final Map<String, bool> _openGroups = {};

  void _applyQuickFilter(String key) {
    final r = expenseQuickRange(key, DateTime.now());
    if (r == null) return;
    setState(() {
      _quickFilter = key;
      _startDate = r.from;
      _endDate = r.to;
    });
    _fetchAllData();
  }

  String _fmtCurrency(dynamic val) {
    if (val == null) return '0';
    final num n = num.tryParse(val.toString()) ?? 0;
    final int rounded = n.round();
    final String s = rounded.abs().toString();
    if (s.length <= 3) {
      return (rounded < 0 ? '-' : '') + s;
    }
    final String lastThree = s.substring(s.length - 3);
    final String rest = s.substring(0, s.length - 3);
    final StringBuffer buf = StringBuffer();
    for (int i = 0; i < rest.length; i++) {
      if (i > 0 && (rest.length - i) % 2 == 0) {
        buf.write(',');
      }
      buf.write(rest[i]);
    }
    buf.write(',');
    buf.write(lastThree);
    return (rounded < 0 ? '-' : '') + buf.toString();
  }

  Future<void> _fetchAllData() async {
    final user = ref.read(authProvider).user;
    if (user == null || _selectedBranch.isEmpty) return;

    final isLimited = user['role'] != 'owner' && user['permissionLevel'] == 'LIMITED';
    setState(() => _isLoading = true);
    
    try {
      await _fetchExpenses();
      if (!isLimited) {
        await _fetchProfit();
        await _fetchGSTReport();
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _fetchProfit() async {
    final user = ref.read(authProvider).user;
    if (user == null) return;
    final url = (user['role'] == 'owner' && _selectedBranch == 'ALL')
        ? '/api/expenses/org-profit?from=${_fmtDate(_startDate)}&to=${_fmtDate(_endDate)}'
        : '/api/expenses/profit?from=${_fmtDate(_startDate)}&to=${_fmtDate(_endDate)}&branchId=$_selectedBranch';
    try {
      final res = await apiFetch(url);
      if (mounted) {
        setState(() => _data = {
          'totalSales': res['totalSales'] ?? 0,
          'totalExpenses': res['totalExpenses'] ?? 0,
          'netProfit': res['profit'] ?? 0,
          'totalDiscountGiven': res['totalDiscountGiven'] ?? 0,
        });
      }
    } catch (e) {
      debugPrint("Profit err $e");
    }
  }

  Future<void> _fetchExpenses() async {
    final url = '/api/expenses/?branchId=$_selectedBranch&from=${_fmtDate(_startDate)}&to=${_fmtDate(_endDate)}';
    try {
      final res = await apiFetch(url);
      if (mounted && res is List) {
        setState(() => _expenses = res.reversed.toList());
      }
    } catch (e) {
      debugPrint("Expenses err $e");
    }
  }

  Future<void> _fetchGSTReport() async {
    final url = '/api/analytics/gst-report?from=${_fmtDate(_startDate)}&to=${_fmtDate(_endDate)}&restaurantId=$_selectedBranch';
    try {
      final res = await apiFetch(url);
      if (mounted) setState(() => _gstData = res);
    } catch (e) {
      debugPrint("GST err $e");
    }
  }

  Future<void> _handleAddExpense() async {
    if (_selectedBranch == 'ALL') {
      _showBranchSelectionPopup();
      return;
    }
    if (_formAmountController.text.trim().isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Enter amount'), backgroundColor: Colors.red),
        );
      }
      return;
    }

    if (_formCategory == 'OTHER' && _formTitleController.text.trim().isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Please enter a title for Other expense'), backgroundColor: Colors.red),
        );
      }
      return;
    }

    setState(() => _isLoading = true);
    try {
      await apiFetch('/api/expenses', method: 'POST', data: {
        'title': _formCategory == 'OTHER' ? _formTitleController.text : '',
        'category': _formCategory,
        'amount': num.parse(_formAmountController.text),
        'expenseDate': _fmtDate(_formDate),
        'restaurant': _selectedBranch
      });
      if (mounted) {
         ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Expense added'), backgroundColor: Colors.green));
         _formTitleController.clear();
         _formAmountController.clear();
      }
      _fetchAllData();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed: $e'), backgroundColor: Colors.red));
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handleDeleteExpense(String id) async {
    final act = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete Expense?', style: TextStyle(fontSize: 18.sp, fontWeight: FontWeight.bold)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('CANCEL', style: TextStyle(fontSize: 12.sp, color: Colors.grey))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text('DELETE', style: TextStyle(color: Colors.red, fontSize: 12.sp, fontWeight: FontWeight.bold))),
        ],
      )
    );
    if (act != true) return;
    
    setState(() => _isLoading = true);
    try {
      await apiFetch('/api/expenses/$id', method: 'DELETE');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Deleted'), backgroundColor: Colors.green));
      }
      _fetchAllData();
    } catch (e) {
      // show the server's real answer (e.g. not allowed) instead of a generic error
      final msg = e is ApiException
          ? (e.status == 403
              ? "You don't have permission to delete expenses. Ask the owner."
              : (e.message.isNotEmpty ? e.message : 'Delete failed'))
          : 'Delete failed';
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(msg), backgroundColor: Colors.red));
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _enableGST(num rate) async {
    try {
      final res = await apiFetch('/api/organization/gstTwo', method: 'PUT', data: {
        'gstEnabled': true,
        'gstRate': rate
      });
      setState(() {
         _isGstEnabled = res['gstEnabled'] == true;
         _selectedGstRate = res['gstRate'] ?? 5;
      });
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('GST enabled at $rate%'), backgroundColor: Colors.green));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed to enable GST: $e'), backgroundColor: Colors.red));
    }
  }

  Future<void> _downloadGST(String from, String to, String format) async {
    if (from.isEmpty || to.isEmpty) return;
    final baseUrl = '${ApiConfig.baseUrl}/api/analytics/gst';
    final urlStr = format == 'pdf'
        ? '$baseUrl/download-pdf?from=$from&to=$to&restaurantId=ALL'
        : '$baseUrl/download?from=$from&to=$to&restaurantId=ALL';

    final uri = Uri.tryParse(urlStr);
    if (uri != null) {
      try {
        if (await canLaunchUrl(uri)) {
          await launchUrl(uri, mode: LaunchMode.externalApplication);
        } else {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Could not open download URL'), backgroundColor: Colors.red),
            );
          }
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Download failed: $e'), backgroundColor: Colors.red),
          );
        }
      }
    }
  }

  void _showGstDownloadModal() {
    DateTime fromDate = _startDate;
    DateTime toDate = _endDate;

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return Dialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28.r)),
              child: Container(
                constraints: BoxConstraints(maxWidth: 420.w),
                padding: EdgeInsets.all(28.r),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: EdgeInsets.all(14.r),
                      decoration: BoxDecoration(
                        color: const Color(0xFFECFDF5),
                        borderRadius: BorderRadius.circular(20.r),
                      ),
                      child: Icon(LucideIcons.download, color: const Color(0xFF059669), size: 28.sp),
                    ),
                    SizedBox(height: 16.h),
                    Text(
                      'Export GST Data',
                      style: TextStyle(fontSize: 20.sp, fontWeight: FontWeight.w900, color: const Color(0xFF0F172A)),
                    ),
                    SizedBox(height: 4.h),
                    Text(
                      'Select your preferred date range',
                      style: TextStyle(fontSize: 12.sp, color: const Color(0xFF94A3B8), fontWeight: FontWeight.w500),
                    ),
                    SizedBox(height: 24.h),
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('FROM', style: TextStyle(fontSize: 9.sp, fontWeight: FontWeight.w900, color: const Color(0xFF94A3B8), letterSpacing: 1.w)),
                              SizedBox(height: 6.h),
                              InkWell(
                                onTap: () async {
                                  final d = await showDatePicker(context: context, initialDate: fromDate, firstDate: DateTime(2020), lastDate: DateTime.now());
                                  if (d != null) {
                                    setModalState(() => fromDate = d);
                                  }
                                },
                                borderRadius: BorderRadius.circular(14.r),
                                child: Container(
                                  padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 12.h),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFF8FAFC),
                                    borderRadius: BorderRadius.circular(14.r),
                                    border: Border.all(color: const Color(0xFFE2E8F0)),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(LucideIcons.calendar, size: 14.sp, color: const Color(0xFF94A3B8)),
                                      SizedBox(width: 6.w),
                                      Text(_fmtDate(fromDate), style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.bold, color: const Color(0xFF0F172A))),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        SizedBox(width: 12.w),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('TO', style: TextStyle(fontSize: 9.sp, fontWeight: FontWeight.w900, color: const Color(0xFF94A3B8), letterSpacing: 1.w)),
                              SizedBox(height: 6.h),
                              InkWell(
                                onTap: () async {
                                  final d = await showDatePicker(context: context, initialDate: toDate, firstDate: DateTime(2020), lastDate: DateTime.now());
                                  if (d != null) {
                                    setModalState(() => toDate = d);
                                  }
                                },
                                borderRadius: BorderRadius.circular(14.r),
                                child: Container(
                                  padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 12.h),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFF8FAFC),
                                    borderRadius: BorderRadius.circular(14.r),
                                    border: Border.all(color: const Color(0xFFE2E8F0)),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(LucideIcons.calendar, size: 14.sp, color: const Color(0xFF94A3B8)),
                                      SizedBox(width: 6.w),
                                      Text(_fmtDate(toDate), style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.bold, color: const Color(0xFF0F172A))),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: 24.h),
                    Text('CHOOSE FORMAT', style: TextStyle(fontSize: 9.sp, fontWeight: FontWeight.w900, color: const Color(0xFF94A3B8), letterSpacing: 1.w)),
                    SizedBox(height: 10.h),
                    Row(
                      children: [
                        Expanded(
                          child: ElevatedButton(
                            onPressed: () {
                              Navigator.pop(ctx);
                              _downloadGST(_fmtDate(fromDate), _fmtDate(toDate), 'csv');
                            },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF2563EB),
                              foregroundColor: Colors.white,
                              padding: EdgeInsets.symmetric(vertical: 14.h),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14.r)),
                              elevation: 0,
                            ),
                            child: Text('CSV', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12.sp, letterSpacing: 1.w)),
                          ),
                        ),
                        SizedBox(width: 10.w),
                        Expanded(
                          child: ElevatedButton(
                            onPressed: () {
                              Navigator.pop(ctx);
                              _downloadGST(_fmtDate(fromDate), _fmtDate(toDate), 'pdf');
                            },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF059669),
                              foregroundColor: Colors.white,
                              padding: EdgeInsets.symmetric(vertical: 14.h),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14.r)),
                              elevation: 0,
                            ),
                            child: Text('PDF', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12.sp, letterSpacing: 1.w)),
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: 12.h),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text('Cancel & Close', style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w900, color: const Color(0xFF94A3B8))),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showGstRateSelectionPopup() {
    showDialog(
      context: context,
      builder: (ctx) {
        return Dialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28.r)),
          child: Container(
            constraints: BoxConstraints(maxWidth: 380.w),
            padding: EdgeInsets.all(28.r),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: EdgeInsets.all(12.r),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF7ED),
                    borderRadius: BorderRadius.circular(16.r),
                  ),
                  child: Icon(LucideIcons.receiptText, color: const Color(0xFFEA580C), size: 28.sp),
                ),
                SizedBox(height: 16.h),
                Text('ENABLE GST', style: TextStyle(fontSize: 20.sp, fontWeight: FontWeight.w900, color: const Color(0xFF0F172A))),
                SizedBox(height: 4.h),
                Text('Please select the applicable GST rate for your business analytics.', style: TextStyle(fontSize: 11.sp, color: const Color(0xFF64748B), fontWeight: FontWeight.w500)),
                SizedBox(height: 24.h),
                Row(
                  children: [5, 18].map((rate) {
                    final isSelected = _isGstEnabled && _selectedGstRate == rate;
                    return Expanded(
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: 4.w),
                        child: InkWell(
                          onTap: () {
                            Navigator.pop(ctx);
                            _enableGST(rate);
                          },
                          borderRadius: BorderRadius.circular(20.r),
                          child: Container(
                            padding: EdgeInsets.symmetric(vertical: 20.h),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: isSelected ? const Color(0xFFFFF7ED) : const Color(0xFFF8FAFC),
                              borderRadius: BorderRadius.circular(20.r),
                              border: Border.all(
                                color: isSelected ? const Color(0xFFEA580C) : const Color(0xFFE2E8F0),
                                width: 2.r,
                              ),
                            ),
                            child: Text(
                              '$rate%',
                              style: TextStyle(
                                fontSize: 18.sp,
                                fontWeight: FontWeight.w900,
                                color: isSelected ? const Color(0xFFEA580C) : const Color(0xFF64748B),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                SizedBox(height: 16.h),
                Center(
                  child: TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: Text('Cancel and stay disabled', style: TextStyle(fontSize: 10.5.sp, fontWeight: FontWeight.w900, color: const Color(0xFF94A3B8))),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authProvider);
    final user = authState.user;

    // Reactive: If user just loaded, initialize data
    if (user != null && _selectedBranch.isEmpty && !_isLoading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _initData();
      });
    }

    final isLimited = user?['role'] != 'owner' && user?['permissionLevel'] == 'LIMITED';

    return Scaffold(
      backgroundColor: const Color(0xFFF9FAFB),
      body: _isLoading && _data == null && _expenses.isEmpty
        ? const Center(child: CircularProgressIndicator(color: Color(0xFFFF4D00)))
        : SingleChildScrollView(
            padding: EdgeInsets.all(24.r),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header
                Builder(builder: (context) {
                  // Phones: tighter card, smaller icon/title, filters in 2 rows instead of 3.
                  final bool phone = MediaQuery.sizeOf(context).width < 600;
                  Future<void> pickDates() async {
                    final picked = await showDateRangePicker(context: context, firstDate: DateTime(2020), lastDate: DateTime.now());
                    if (picked != null) {
                      setState(() { _quickFilter = 'custom'; _startDate = picked.start; _endDate = picked.end; });
                      _fetchAllData();
                    }
                  }
                  final branchDropdown = Container(
                    padding: EdgeInsets.symmetric(horizontal: 16.w),
                    decoration: BoxDecoration(color: Colors.grey.shade50, borderRadius: BorderRadius.circular(16.r), border: Border.all(color: Colors.grey.shade100)),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        isExpanded: phone,
                        value: _selectedBranch.isEmpty ? null : _selectedBranch,
                        items: _branches.map((b) => DropdownMenuItem<String>(value: b['_id'], child: Text(b['name'], style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold)))).toList(),
                        onChanged: (v) { if (v != null) { setState(() => _selectedBranch = v); _fetchAllData(); } },
                      ),
                    ),
                  );
                  // Date display (tap to pick, same as APPLY DATES)
                  final dateChip = InkWell(
                    onTap: pickDates,
                    borderRadius: BorderRadius.circular(16.r),
                    child: Container(
                      padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 12.h),
                      decoration: BoxDecoration(color: Colors.grey.shade50, borderRadius: BorderRadius.circular(16.r), border: Border.all(color: Colors.grey.shade100)),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(LucideIcons.calendar, size: 14.sp, color: Colors.orange),
                          SizedBox(width: 8.w),
                          Flexible(child: Text('${_fmtDate(_startDate)} / ${_fmtDate(_endDate)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w900))),
                        ],
                      ),
                    ),
                  );
                  final applyButton = ElevatedButton.icon(
                    onPressed: pickDates,
                    icon: Icon(LucideIcons.filter, size: 14.sp),
                    label: Text(phone ? 'APPLY' : 'APPLY DATES', style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w900)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF0F172A), foregroundColor: Colors.white,
                      padding: EdgeInsets.symmetric(horizontal: phone ? 16.w : 24.w, vertical: phone ? 12.h : 16.h),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16.r))
                    ),
                  );
                  return Container(
                  padding: EdgeInsets.all(phone ? 16.r : 24.r),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(phone ? 28.r : 40.r), border: Border.all(color: Colors.grey.shade100)),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                  LayoutBuilder(
                    builder: (ctx, constraints) {
                      final isMobile = constraints.maxWidth < 750;
                      return Flex(
                        direction: isMobile ? Axis.vertical : Axis.horizontal,
                        crossAxisAlignment: isMobile ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Flexible(
                            flex: isMobile ? 0 : 1,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  padding: EdgeInsets.all(phone ? 10.r : 16.r),
                                  decoration: BoxDecoration(color: const Color(0xFF0F172A), borderRadius: BorderRadius.circular(phone ? 16.r : 24.r), boxShadow: [BoxShadow(color: Colors.black.withAlpha(50), blurRadius: 20.r)]),
                                  child: Icon(LucideIcons.layoutDashboard, color: Colors.orange, size: phone ? 18.sp : 24.sp),
                                ),
                                SizedBox(width: phone ? 12.w : 20.w),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      FittedBox(
                                        fit: BoxFit.scaleDown,
                                        alignment: Alignment.centerLeft,
                                        child: Text(isLimited ? 'EXPENSE TRACKER' : 'FINANCE ANALYTICS', maxLines: 1, style: TextStyle(fontSize: phone ? 20.sp : 24.sp, fontWeight: FontWeight.w900, color: const Color(0xFF1E293B))),
                                      ),
                                      SizedBox(height: phone ? 4.h : 8.h),
                                      Wrap(
                                        crossAxisAlignment: WrapCrossAlignment.center,
                                        spacing: 8.w, runSpacing: 4.h,
                                        children: [
                                          Container(padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 2.h), decoration: BoxDecoration(color: Colors.orange, borderRadius: BorderRadius.circular(4.r)), child: Text((user?['role'] ?? '').toString().toUpperCase(), style: TextStyle(fontSize: 9.sp, fontWeight: FontWeight.w900, color: Colors.white))),
                                          Text('${_fmtDate(_startDate)} — ${_fmtDate(_endDate)}', style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.bold, color: Colors.grey)),
                                        ],
                                      )
                                    ],
                                  ),
                                )
                              ],
                            ),
                          ),
                          if (isMobile) SizedBox(height: phone ? 12.h : 16.h),
                          if (phone)
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (user?['role'] == 'owner') ...[branchDropdown, SizedBox(height: 10.h)],
                                Row(children: [Expanded(child: dateChip), SizedBox(width: 8.w), applyButton]),
                              ],
                            )
                          else
                          Wrap(
                        spacing: 12.w, runSpacing: 12.h, crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (user?['role'] == 'owner') branchDropdown,
                          dateChip,
                          applyButton,
                        ],
                      )
                    ],
                  );
                },
              ),
                  SizedBox(height: phone ? 14.h : 20.h),
                  _buildQuickFilters(),
                    ],
                  ),
            );
                }),
                SizedBox(height: Responsive.useDesktopLayout(context) ? 32.h : 20.h),

                // Main Content
                LayoutBuilder(
                  builder: (ctx, constraints) {
                    final isDesktop = constraints.maxWidth > 900;
                    return Flex(
                      direction: isDesktop ? Axis.horizontal : Axis.vertical,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: isDesktop ? 2 : 0,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (!isLimited && _data != null) ...[
                                // KPI Cards
                                LayoutBuilder(
                                  builder: (ctx, constraints) {
                                    final isMobile = constraints.maxWidth < 600;
                                    final cardWidth = isMobile
                                        ? (constraints.maxWidth - 12.w) / 2
                                        : (constraints.maxWidth - 36.w) / 4;
                                    return Wrap(
                                      spacing: 12.w,
                                      runSpacing: 12.h,
                                      children: [
                                        SizedBox(
                                          width: cardWidth,
                                          child: _buildKpiCard(
                                            'Gross Sales',
                                            '₹${_fmtCurrency(_data!['totalSales'])}',
                                            const Color(0xFF0F172A),
                                            icon: LucideIcons.indianRupee,
                                          ),
                                        ),
                                        SizedBox(
                                          width: cardWidth,
                                          child: _buildKpiCard(
                                            'Expenses',
                                            '₹${_fmtCurrency(_data!['totalExpenses'])}',
                                            const Color(0xFFEF4444),
                                          ),
                                        ),
                                        SizedBox(
                                          width: cardWidth,
                                          child: _buildKpiCard(
                                            'Net Profit',
                                            '₹${_fmtCurrency(_data!['netProfit'])}',
                                            (num.tryParse(_data!['netProfit']?.toString() ?? '0') ?? 0) >= 0
                                                ? const Color(0xFF059669)
                                                : const Color(0xFFDC2626),
                                          ),
                                        ),
                                        SizedBox(
                                          width: cardWidth,
                                          child: _buildKpiCard(
                                            'Discount',
                                            '₹${_fmtCurrency(_data!['totalDiscountGiven'] ?? 0)}',
                                            const Color(0xFFF97316),
                                          ),
                                        ),
                                      ],
                                    );
                                  },
                                ),
                                SizedBox(height: 24.h),

                                // GST Box
                                if (_isGstEnabled && _gstData != null)
                                  Container(
                                    padding: EdgeInsets.all(_phone ? 18.r : 32.r),
                                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(_phone ? 28.r : 40.r), border: Border.all(color: Colors.grey.shade100)),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Wrap(
                                          alignment: WrapAlignment.spaceBetween,
                                          spacing: 8.w,
                                          runSpacing: 12.h,
                                          crossAxisAlignment: WrapCrossAlignment.center,
                                          children: [
                                            Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Container(
                                                  padding: EdgeInsets.all(8.r),
                                                  decoration: BoxDecoration(color: const Color(0xFFECFDF5), borderRadius: BorderRadius.circular(8.r)),
                                                  child: Icon(LucideIcons.receiptText, color: const Color(0xFF059669), size: 20.sp),
                                                ),
                                                SizedBox(width: 12.w),
                                                Text('GST BREAKDOWN ($_selectedGstRate%)', style: TextStyle(fontSize: _phone ? 12.5.sp : 14.sp, fontWeight: FontWeight.w900, color: const Color(0xFF0F172A), letterSpacing: 0.5)),
                                              ],
                                            ),
                                            InkWell(
                                              onTap: _showGstDownloadModal,
                                              borderRadius: BorderRadius.circular(12.r),
                                              child: Container(
                                                padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 8.h),
                                                decoration: BoxDecoration(
                                                  color: const Color(0xFFF1F5F9),
                                                  borderRadius: BorderRadius.circular(12.r),
                                                ),
                                                child: Row(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: [
                                                    Icon(LucideIcons.download, size: 14.sp, color: const Color(0xFF334155)),
                                                    SizedBox(width: 6.w),
                                                    Text('DOWNLOAD', style: TextStyle(color: const Color(0xFF334155), fontSize: 10.sp, fontWeight: FontWeight.w900, letterSpacing: 0.5)),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        SizedBox(height: _phone ? 16.h : 24.h),
                                        LayoutBuilder(
                                          builder: (ctx, constraints) {
                                            final isMobile = constraints.maxWidth < 600;
                                            final gap = isMobile ? 10.w : 16.w;
                                            final itemWidth = isMobile ? (constraints.maxWidth - gap) / 2 - 0.5 : (constraints.maxWidth - 3 * gap) / 4 - 0.5;
                                            return Wrap(
                                              spacing: gap, runSpacing: isMobile ? 10.h : 16.h,
                                              children: [
                                                SizedBox(width: itemWidth, child: _buildGstItem('Taxable', '₹${_fmtCurrency(_gstData!['totalSales'])}', Colors.grey.shade50, const Color(0xFF0F172A))),
                                                SizedBox(width: itemWidth, child: _buildGstItem('CGST (${(_selectedGstRate / 2).toStringAsFixed(1)}%)', '₹${((num.tryParse(_gstData!['totalGST']?.toString() ?? '0') ?? 0) / 2).toStringAsFixed(2)}', Colors.grey.shade50, const Color(0xFF059669))),
                                                SizedBox(width: itemWidth, child: _buildGstItem('SGST (${(_selectedGstRate / 2).toStringAsFixed(1)}%)', '₹${((num.tryParse(_gstData!['totalGST']?.toString() ?? '0') ?? 0) / 2).toStringAsFixed(2)}', Colors.grey.shade50, const Color(0xFF059669))),
                                                SizedBox(width: itemWidth, child: _buildGstItem('Total GST', '₹${(num.tryParse(_gstData!['totalGST']?.toString() ?? '0') ?? 0).toStringAsFixed(2)}', const Color(0xFFEA580C), Colors.white, titleColor: const Color(0xFFFFEDD5))),
                                              ],
                                            );
                                          }
                                        )
                                      ],
                                    ),
                                  ),
                                SizedBox(height: 24.h),

                                // Margin Analysis
                                Container(
                                  padding: EdgeInsets.all(_phone ? 18.r : 32.r),
                                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(_phone ? 28.r : 40.r), border: Border.all(color: Colors.grey.shade100)),
                                  // Phones: text and a smaller donut side by side instead of stacked.
                                  child: _phone
                                      ? Row(
                                          children: [
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text('MARGIN ANALYSIS', style: TextStyle(fontSize: 16.sp, fontWeight: FontWeight.w900, color: const Color(0xFF0F172A))),
                                                  SizedBox(height: 6.h),
                                                  Text('Revenue vs. operational costs for the selected period.', style: TextStyle(fontSize: 10.sp, color: Colors.grey, fontWeight: FontWeight.bold)),
                                                  SizedBox(height: 12.h),
                                                  Wrap(
                                                    spacing: 14.w, runSpacing: 6.h,
                                                    children: [
                                                      for (final l in const [(Colors.green, 'PROFIT'), (Colors.red, 'EXPENSES')])
                                                        Row(mainAxisSize: MainAxisSize.min, children: [
                                                          Container(width: 10.r, height: 10.r, decoration: BoxDecoration(color: l.$1, shape: BoxShape.circle)),
                                                          SizedBox(width: 6.w),
                                                          Text(l.$2, style: TextStyle(fontSize: 9.sp, fontWeight: FontWeight.w900)),
                                                        ]),
                                                    ],
                                                  ),
                                                ],
                                              ),
                                            ),
                                            SizedBox(width: 12.w),
                                            SizedBox(width: 124, height: 124, child: _buildPieChart(centerRadius: 36)),
                                          ],
                                        )
                                      : Wrap(
                                    alignment: WrapAlignment.spaceBetween,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    runSpacing: 24.h, spacing: 24.w,
                                    children: [
                                       SizedBox(
                                         width: 300.w,
                                         child: Column(
                                           crossAxisAlignment: CrossAxisAlignment.start,
                                           children: [
                                             Text('MARGIN ANALYSIS', style: TextStyle(fontSize: 24.sp, fontWeight: FontWeight.w900, color: const Color(0xFF0F172A))),
                                             SizedBox(height: 8.h),
                                             Text('Visual comparison of revenue vs. operational costs for the selected period.', style: TextStyle(fontSize: 12.sp, color: Colors.grey, fontWeight: FontWeight.bold)),
                                             SizedBox(height: 16.h),
                                             Row(
                                               children: [
                                                 Container(width: 12.r, height: 12.r, decoration: const BoxDecoration(color: Colors.green, shape: BoxShape.circle)),
                                                 SizedBox(width: 8.w),
                                                 Text('PROFIT', style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w900)),
                                                 SizedBox(width: 24.w),
                                                 Container(width: 12.r, height: 12.r, decoration: const BoxDecoration(color: Colors.red, shape: BoxShape.circle)),
                                                 SizedBox(width: 8.w),
                                                 Text('EXPENSES', style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w900)),
                                               ],
                                             )
                                           ],
                                         )
                                       ),
                                       // Pie Chart
                                       SizedBox(
                                         width: 200.w, height: 200.w,
                                         child: _buildPieChart(),
                                       )
                                    ],
                                  ),
                                ),
                                SizedBox(height: 24.h),
                              ],

                              // Transactions Table
                              Container(
                                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(_phone ? 28.r : 40.r), border: Border.all(color: Colors.grey.shade100)),
                                clipBehavior: Clip.antiAlias,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Padding(
                                      padding: _phone ? EdgeInsets.fromLTRB(20.w, 18.h, 20.w, 18.h) : EdgeInsets.all(32.r),
                                      child: Row(
                                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                        children: [
                                          Flexible(child: Text('TRANSACTION HISTORY', style: TextStyle(fontSize: _phone ? 13.sp : 14.sp, fontWeight: FontWeight.w900, color: const Color(0xFF0F172A), letterSpacing: 1.w))),
                                          SizedBox(width: 8.w),
                                          Text('${_expenses.length} Records Found', style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.bold, color: Colors.grey)),
                                        ],
                                      ),
                                    ),
                                    Divider(height: 1, color: Colors.grey.shade100),
                                    _buildExpenseGroups(isLimited),
                                  ],
                                ),
                              )
                            ],
                          ),
                        ),
                        isDesktop ? SizedBox(width: 32.w) : SizedBox(height: 20.h),
                        // Sidebar
                        Expanded(
                          flex: isDesktop ? 1 : 0,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (!isLimited && !_isGstEnabled) ...[
                                Container(
                                  padding: EdgeInsets.all(24.r),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF0F172A),
                                    borderRadius: BorderRadius.circular(32.r),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Colors.black.withValues(alpha: 0.08),
                                        blurRadius: 16.r,
                                        offset: const Offset(0, 4),
                                      ),
                                    ],
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                        children: [
                                          Row(
                                            children: [
                                              Icon(LucideIcons.shieldCheck, color: const Color(0xFFF97316), size: 16.sp),
                                              SizedBox(width: 8.w),
                                              Text('GST STATUS', style: TextStyle(color: const Color(0xFFF97316), fontSize: 11.sp, fontWeight: FontWeight.w900, letterSpacing: 1.w)),
                                            ],
                                          ),
                                          GestureDetector(
                                            onTap: _showGstRateSelectionPopup,
                                            child: Container(
                                              width: 44.w,
                                              height: 24.h,
                                              padding: EdgeInsets.all(2.r),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFF334155),
                                                borderRadius: BorderRadius.circular(12.r),
                                              ),
                                              alignment: Alignment.centerLeft,
                                              child: Container(
                                                width: 20.h,
                                                height: 20.h,
                                                decoration: const BoxDecoration(
                                                  color: Colors.white,
                                                  shape: BoxShape.circle,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      SizedBox(height: 12.h),
                                      Text(
                                        'Toggle switch to activate GST reporting for your analytics.',
                                        style: TextStyle(color: const Color(0xFF94A3B8), fontSize: 10.sp, fontWeight: FontWeight.bold, height: 1.4),
                                      ),
                                      SizedBox(height: 16.h),
                                      Row(
                                        children: [
                                          Expanded(
                                            child: ElevatedButton(
                                              onPressed: () => _enableGST(5),
                                              style: ElevatedButton.styleFrom(
                                                backgroundColor: const Color(0xFFEA580C),
                                                foregroundColor: Colors.white,
                                                padding: EdgeInsets.symmetric(vertical: 12.h),
                                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14.r)),
                                              ),
                                              child: Text('Enable 5%', style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w900)),
                                            ),
                                          ),
                                          SizedBox(width: 8.w),
                                          Expanded(
                                            child: ElevatedButton(
                                              onPressed: () => _enableGST(18),
                                              style: ElevatedButton.styleFrom(
                                                backgroundColor: const Color(0xFFEA580C),
                                                foregroundColor: Colors.white,
                                                padding: EdgeInsets.symmetric(vertical: 12.h),
                                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14.r)),
                                              ),
                                              child: Text('Enable 18%', style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w900)),
                                            ),
                                          ),
                                        ],
                                      )
                                    ],
                                  ),
                                ),
                                SizedBox(height: 24.h),
                              ],

                              // Add Expense Form
                              Container(
                                padding: EdgeInsets.all(_phone ? 20.r : 32.r),
                                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(_phone ? 28.r : 40.r), border: Border.all(color: Colors.grey.shade100), boxShadow: [BoxShadow(color: Colors.black.withAlpha(5), blurRadius: 20.r)]),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Container(padding: EdgeInsets.all(8.r), decoration: BoxDecoration(color: Colors.orange, borderRadius: BorderRadius.circular(12.r)), child: Icon(LucideIcons.plusCircle, color: Colors.white, size: 20.sp)),
                                        SizedBox(width: 12.w),
                                        Text('ADD EXPENSE', style: TextStyle(fontSize: _phone ? 18.sp : 20.sp, fontWeight: FontWeight.w900, color: const Color(0xFF0F172A), letterSpacing: -0.5.w)),
                                      ],
                                    ),
                                    SizedBox(height: _phone ? 18.h : 24.h),
                                    Text('CATEGORY', style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w900, color: Colors.grey, letterSpacing: 1.w)),
                                    SizedBox(height: 8.h),
                                    Container(
                                      padding: EdgeInsets.symmetric(horizontal: 16.w),
                                      decoration: BoxDecoration(color: Colors.grey.shade50, borderRadius: BorderRadius.circular(20.r), border: Border.all(color: Colors.transparent)),
                                      child: DropdownButtonHideUnderline(
                                        child: DropdownButton<String>(
                                          isExpanded: true,
                                          value: _formCategory,
                                          items: _categories.map((c) => DropdownMenuItem(value: c, child: Text(c.replaceAll('_', ' '), style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold)))).toList(),
                                          onChanged: (v) { if (v != null) setState(() { _formCategory = v; _formTitleController.clear(); }); },
                                        )
                                      ),
                                    ),
                                    if (_formCategory == 'OTHER') ...[
                                      SizedBox(height: 16.h),
                                      TextField(
                                        controller: _formTitleController,
                                        decoration: InputDecoration(hintText: 'Specify Title', filled: true, fillColor: Colors.grey.shade50, border: OutlineInputBorder(borderRadius: BorderRadius.circular(20.r), borderSide: BorderSide.none)),
                                        style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold),
                                      )
                                    ],
                                    SizedBox(height: 16.h),
                                    Text('AMOUNT (₹)', style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w900, color: Colors.grey, letterSpacing: 1.w)),
                                    SizedBox(height: 8.h),
                                    TextField(
                                      controller: _formAmountController,
                                      keyboardType: TextInputType.number,
                                      decoration: InputDecoration(
                                        prefixIcon: Icon(LucideIcons.indianRupee, size: 18.sp),
                                        hintText: '0',
                                        filled: true, fillColor: Colors.grey.shade50,
                                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(20.r), borderSide: BorderSide.none)
                                      ),
                                      style: TextStyle(fontSize: 20.sp, fontWeight: FontWeight.w900),
                                    ),
                                    SizedBox(height: 16.h),
                                    Text('DATE', style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w900, color: Colors.grey, letterSpacing: 1.w)),
                                    SizedBox(height: 8.h),
                                    InkWell(
                                      onTap: () async {
                                        final d = await showDatePicker(context: context, initialDate: _formDate, firstDate: DateTime(2020), lastDate: DateTime.now());
                                        if (d != null) setState(() => _formDate = d);
                                      },
                                      child: Container(
                                        width: double.infinity, padding: EdgeInsets.all(16.r),
                                        decoration: BoxDecoration(color: Colors.grey.shade50, borderRadius: BorderRadius.circular(20.r)),
                                        child: Text(_fmtDate(_formDate), style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold)),
                                      ),
                                    ),
                                    SizedBox(height: 24.h),
                                    SizedBox(
                                      width: double.infinity,
                                      child: ElevatedButton(
                                        onPressed: _handleAddExpense,
                                        style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0F172A), foregroundColor: Colors.white, padding: EdgeInsets.symmetric(vertical: _phone ? 16.h : 20.h), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20.r))),
                                        child: Text(_isLoading ? 'SAVING...' : 'SAVE TRANSACTION', style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w900, letterSpacing: 1.w)),
                                      ),
                                    )
                                  ],
                                ),
                              )
                            ],
                          ),
                        )
                      ],
                    );
                  }
                )
              ],
            ),
          ),
    );
  }

  Widget _buildQuickFilters() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final f in expenseQuickFilters) ...[
            Padding(
              padding: EdgeInsets.only(right: 8.w),
              child: InkWell(
                onTap: () => _applyQuickFilter(f.key),
                borderRadius: BorderRadius.circular(12.r),
                child: Container(
                  padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 10.h),
                  decoration: BoxDecoration(
                    color: _quickFilter == f.key ? const Color(0xFF0F172A) : const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(12.r),
                    border: _quickFilter == f.key ? null : Border.all(color: const Color(0xFFF1F5F9)),
                  ),
                  child: Text(
                    f.value.toUpperCase(),
                    style: TextStyle(
                      fontSize: 10.sp,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.5,
                      color: _quickFilter == f.key ? Colors.white : const Color(0xFF94A3B8),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // Website: same-type expenses grouped (OTHER by title); a group with more
  // than one entry is one row with the total and opens to the date-wise rows.
  Widget _buildExpenseGroups(bool isLimited) {
    final groups = groupExpenses(_expenses);
    String money(num v) => v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(2);
    num amountOf(Map e) => e['amount'] is num ? e['amount'] : num.tryParse('${e['amount']}') ?? 0;

    Widget row({
      required Widget details,
      required String date,
      required String amount,
      required Widget action,
      bool nested = false,
      VoidCallback? onTap,
    }) {
      return InkWell(
        onTap: onTap,
        child: Container(
          color: nested ? const Color(0x99F8FAFC) : null,
          padding: _phone
              ? EdgeInsets.fromLTRB(nested ? 32.w : 20.w, nested ? 10.h : 12.h, 8.w, nested ? 10.h : 12.h)
              : EdgeInsets.fromLTRB(nested ? 48.w : 32.w, nested ? 16.h : 20.h, 16.w, nested ? 16.h : 20.h),
          child: Row(
            children: [
              Expanded(flex: 2, child: details),
              Expanded(
                child: Text(date,
                    style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.bold, color: const Color(0xFF64748B))),
              ),
              Expanded(
                child: Text(amount,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                        fontSize: 12.sp,
                        fontWeight: FontWeight.w900,
                        color: nested ? const Color(0xFFF87171) : const Color(0xFFEF4444))),
              ),
              SizedBox(width: _phone ? 40 : 48.w, child: Center(child: action)),
            ],
          ),
        ),
      );
    }

    Widget deleteBtn(Map exp, double size) => isLimited
        ? const SizedBox.shrink()
        : IconButton(
            onPressed: () => _handleDeleteExpense('${exp['_id']}'),
            // compact (40dp) on phones so the button doesn't make every row 48dp+ tall
            visualDensity: _phone ? VisualDensity.compact : null,
            icon: Icon(LucideIcons.trash2, color: const Color(0xFFCBD5E1), size: size),
            tooltip: 'Delete',
          );

    final children = <Widget>[];
    for (final g in groups) {
      if (children.isNotEmpty) children.add(Divider(height: 1, color: Colors.grey.shade50));
      // one entry only → plain row, nothing to expand
      if (g.items.length == 1) {
        final exp = g.items.first;
        final cat = '${exp['category'] ?? ''}';
        final title = '${exp['title'] ?? ''}';
        children.add(row(
          details: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text((title.isNotEmpty ? title : cat).toUpperCase(),
                  style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w900, color: const Color(0xFF1E293B))),
              Text(cat.replaceAll('_', ' '),
                  style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.bold, color: const Color(0xFF94A3B8))),
            ],
          ),
          date: expenseDateLabel(exp['expenseDate']),
          amount: '-₹${money(amountOf(exp))}',
          action: deleteBtn(exp, 16.sp),
        ));
        continue;
      }
      final open = _openGroups[g.key] == true;
      children.add(row(
        onTap: () => setState(() => _openGroups[g.key] = !open),
        details: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(g.niceName.toUpperCase(),
                style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w900, color: const Color(0xFF1E293B))),
            Text('${g.items.length} entries',
                style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.bold, color: const Color(0xFF94A3B8))),
          ],
        ),
        // phones: the narrow column can't fit "dd/mm/yyyy –", so stack the two dates (2 lines, not 3)
        date: '${expenseDateLabel(g.items.last['expenseDate'])}${_phone ? '\n' : ' – '}${expenseDateLabel(g.items.first['expenseDate'])}',
        amount: '-₹${money(g.total)}',
        action: AnimatedRotation(
          turns: open ? 0.5 : 0,
          duration: const Duration(milliseconds: 200),
          child: Icon(LucideIcons.chevronDown, size: 16.sp, color: const Color(0xFF94A3B8)),
        ),
      ));
      if (open) {
        for (final exp in g.items) {
          final title = '${exp['title'] ?? ''}';
          children.add(row(
            nested: true,
            details: Text(
              (title.isNotEmpty ? title : '${exp['category'] ?? ''}'.replaceAll('_', ' ')).toUpperCase(),
              style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.bold, color: const Color(0xFF64748B)),
            ),
            date: expenseDateLabel(exp['expenseDate']),
            amount: '-₹${money(amountOf(exp))}',
            action: deleteBtn(exp, 15.sp),
          ));
        }
      }
    }
    return Column(children: children);
  }

  Widget _buildKpiCard(String title, String value, Color valueColor, {IconData? icon}) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 18.w, vertical: 16.h),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(28.r),
        border: Border.all(color: const Color(0xFFF1F5F9)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 12.r,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title.toUpperCase(),
                  style: TextStyle(
                    fontSize: 8.5.sp,
                    fontWeight: FontWeight.w900,
                    color: const Color(0xFF94A3B8),
                    letterSpacing: 1.2,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                SizedBox(height: 6.h),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 20.sp,
                    fontWeight: FontWeight.w900,
                    color: valueColor,
                    letterSpacing: -0.5,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (icon != null)
            Container(
              margin: EdgeInsets.only(left: 6.w),
              padding: EdgeInsets.all(6.r),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(10.r),
              ),
              child: Icon(icon, color: const Color(0xFFCBD5E1), size: 14.sp),
            ),
        ],
      ),
    );
  }

  Widget _buildGstItem(String title, String amount, Color bgColor, Color textColor, {Color? titleColor}) {
    return Container(
      padding: _phone ? EdgeInsets.symmetric(horizontal: 14.w, vertical: 12.h) : EdgeInsets.symmetric(horizontal: 20.w, vertical: 16.h),
      decoration: BoxDecoration(color: bgColor, borderRadius: BorderRadius.circular(_phone ? 18.r : 24.r)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title.toUpperCase(), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 9.sp, fontWeight: FontWeight.w900, color: titleColor ?? const Color(0xFF94A3B8))),
          SizedBox(height: 6.h),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(amount, maxLines: 1, style: TextStyle(fontSize: _phone ? 16.sp : 18.sp, fontWeight: FontWeight.w900, color: textColor)),
          ),
        ],
      ),
    );
  }

  Widget _buildPieChart({double centerRadius = 60}) {
    final expensesVal = num.parse(_data!['totalExpenses']?.toString() ?? '0').toDouble();
    final profitVal = num.parse(_data!['netProfit']?.toString() ?? '0').toDouble();
    final validProfit = profitVal > 0 ? profitVal : 0.0;
    
    if (expensesVal == 0 && validProfit == 0) {
      return const Center(child: Text('No Data', style: TextStyle(color: Colors.grey, fontWeight: FontWeight.bold)));
    }

    return PieChart(
      PieChartData(
        pieTouchData: PieTouchData(
          touchCallback: (FlTouchEvent event, pieTouchResponse) {
            setState(() {
              if (!event.isInterestedForInteractions || pieTouchResponse == null || pieTouchResponse.touchedSection == null) {
                _touchedIndex = -1;
                return;
              }
              _touchedIndex = pieTouchResponse.touchedSection!.touchedSectionIndex;
            });
          },
        ),
        sectionsSpace: 4,
        centerSpaceRadius: centerRadius,
        sections: [
          PieChartSectionData(
            color: Colors.green, // emerald
            value: validProfit,
            title: '₹${validProfit.toInt()}',
            radius: _touchedIndex == 0 ? 30.r : 20.r,
            titleStyle: TextStyle(fontSize: _touchedIndex == 0 ? 12.sp : 9.sp, fontWeight: FontWeight.bold, color: _touchedIndex == 0 ? Colors.green.shade900 : Colors.transparent),
          ),
          PieChartSectionData(
            color: Colors.red,
            value: expensesVal,
            title: '₹${expensesVal.toInt()}',
            radius: _touchedIndex == 1 ? 30.r : 20.r,
            titleStyle: TextStyle(fontSize: _touchedIndex == 1 ? 12.sp : 9.sp, fontWeight: FontWeight.bold, color: _touchedIndex == 1 ? Colors.red.shade900 : Colors.transparent),
          ),
        ]
      ),
      duration: const Duration(milliseconds: 150),
    );
  }

  void _showBranchSelectionPopup() {
    showDialog(
      context: context,
      builder: (ctx) {
        return Dialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24.r)),
          child: Container(
            padding: EdgeInsets.all(24.r),
            constraints: BoxConstraints(maxWidth: 400.w),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: EdgeInsets.all(12.r),
                      decoration: BoxDecoration(color: Colors.orange.shade50, borderRadius: BorderRadius.circular(16.r)),
                      child: Icon(LucideIcons.store, color: Colors.orange, size: 24.sp),
                    ),
                    SizedBox(width: 16.w),
                    Text('Select Branch', style: TextStyle(fontSize: 20.sp, fontWeight: FontWeight.w900, color: const Color(0xFF0F172A))),
                  ],
                ),
                SizedBox(height: 8.h),
                Text('Please choose a specific branch to add the expense.', style: TextStyle(color: Colors.grey, fontWeight: FontWeight.bold, fontSize: 12.sp)),
                SizedBox(height: 24.h),
                ..._branches.where((b) => b['_id'] != 'ALL').map((b) => 
                  Padding(
                    padding: EdgeInsets.only(bottom: 8.0.h),
                    child: InkWell(
                      onTap: () {
                        Navigator.pop(ctx);
                        setState(() { _selectedBranch = b['_id']; });
                        _fetchAllData();
                        _handleAddExpense(); // Retry with updated branch
                      },
                      borderRadius: BorderRadius.circular(16.r),
                      child: Container(
                        padding: EdgeInsets.all(16.r),
                        decoration: BoxDecoration(color: Colors.grey.shade50, borderRadius: BorderRadius.circular(16.r), border: Border.all(color: Colors.grey.shade200)),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(b['name'], style: TextStyle(fontWeight: FontWeight.w900, color: const Color(0xFF1E293B), fontSize: 14.sp)),
                            Icon(LucideIcons.chevronRight, size: 16.sp, color: Colors.grey),
                          ],
                        ),
                      ),
                    ),
                  )
                ),
                SizedBox(height: 8.h),
                SizedBox(
                  width: double.infinity,
                  child: TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: Text('CANCEL', style: TextStyle(color: Colors.grey, fontWeight: FontWeight.w900, letterSpacing: 1.w, fontSize: 12.sp)),
                  ),
                )
              ],
            ),
          ),
        );
      }
    );
  }
}

