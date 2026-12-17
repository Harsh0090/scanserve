import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../../utils/apiClient.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../context/AuthContext.dart';

class SignupPage extends ConsumerStatefulWidget {
  const SignupPage({super.key});

  @override
  ConsumerState<SignupPage> createState() => _SignupPageState();
}

class _SignupPageState extends ConsumerState<SignupPage> {
  bool _isLoading = false;
  int _activeSlide = 0;
  Timer? _timer;

  final Map<String, dynamic> _form = {
    'organizationName': '',
    'businessType': '',
    'mode': '',
    'email': '',
    'password': '',
    'phone': '',
    'gstEnabled': false,
    'gstRate': 5,
    'hasGames': false, // Games Billing (website signup)
    'hasAttendance': false, // Attendance & salary module (optional)
  };

  // Website signup option rows ("Enable Games Billing", "Staff Attendance & Salary").
  Widget _buildOptionRow(String key, String label, String hint) {
    return Container(
      margin: EdgeInsets.only(top: 8.h),
      padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 6.h),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(16.r),
      ),
      child: Row(
        children: [
          Checkbox(
            value: _form[key] == true,
            activeColor: const Color(0xFFFF5C00),
            onChanged: (val) => setState(() => _form[key] = val == true),
          ),
          Expanded(
            child: GestureDetector(
              onTap: () => setState(() => _form[key] = _form[key] != true),
              child: Text(label,
                  style: TextStyle(
                      fontSize: 14.sp, fontWeight: FontWeight.bold, color: const Color(0xFF0F172A))),
            ),
          ),
          Text(hint.toUpperCase(),
              style: TextStyle(
                  fontSize: 10.sp,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.5,
                  color: const Color(0xFF94A3B8))),
          SizedBox(width: 8.w),
        ],
      ),
    );
  }

  final List<Map<String, String>> _onboardingData = [
    {
      "image": "https://images.unsplash.com/photo-1595079676339-1534801ad6cf?auto=format&fit=crop&q=80&w=1200",
      "title": "Simple QR Access",
      "description": "Customers scan a unique QR code at their table to instantly access your digital storefront."
    },
    {
      "image": "https://images.unsplash.com/photo-1556742044-3c52d6e88c62?auto=format&fit=crop&q=80&w=1200",
      "title": "Browse the Menu",
      "description": "A beautiful, interactive menu on their own device. No more waiting for physical menus."
    },
    {
      "image": "https://images.unsplash.com/photo-1516321318423-f06f85e504b3?auto=format&fit=crop&q=80&w=1200",
      "title": "Instant Ordering",
      "description": "Orders go directly from the customer's phone to your kitchen. Speed up service and reduce errors."
    },
    {
      "image": "https://images.unsplash.com/photo-1460925895917-afdab827c52f?auto=format&fit=crop&q=80&w=1200",
      "title": "Manage with Ease",
      "description": "Watch orders arrive in real-time on your dashboard. Track sales and manage inventory effortlessly."
    }
  ];

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 5), (timer) {
      if (mounted) {
        setState(() {
          _activeSlide = (_activeSlide + 1) % _onboardingData.length;
        });
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  bool get _isFormValid {
    return _form['businessType'] != '' &&
           _form['mode'] != '' &&
           _form['organizationName'].toString().isNotEmpty &&
           _form['email'].toString().contains('@') &&
           _form['phone'].toString().length >= 10 &&
           _form['password'].toString().length >= 6;
  }

  Future<void> _submit() async {
    if (!_isFormValid || _isLoading) return;
    
    setState(() => _isLoading = true);

    try {
      final res = await apiFetch('/api/auth/signup', method: 'POST', data: _form);
      
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Account created successfully!'), backgroundColor: Colors.green),
        );
        
        final userData = res['data'] ?? res;
        ref.read(authProvider.notifier).setUserData(userData is Map<String, dynamic> ? userData : res);

        final type = userData['businessType'] ?? '';
        if (type == "RESTAURANT") {
          context.go('/dashboard/pos');
        } else {
          context.go('/dashboard/orders');
        }
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(err.toString()), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: Row(
        children: [
          // Carousel Section (Hidden on small screens)
          if (MediaQuery.of(context).size.width >= 900)
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  AnimatedSwitcher(
                    duration: const Duration(seconds: 1),
                    child: Image.network(
                      _onboardingData[_activeSlide]['image']!,
                      key: ValueKey<int>(_activeSlide),
                      fit: BoxFit.cover,
                      width: double.infinity,
                      height: double.infinity,
                    ),
                  ),
                  Container(color: Colors.black.withAlpha(100)), // Overlay
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: Padding(
                      padding: EdgeInsets.all(36.r),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _onboardingData[_activeSlide]['title']!,
                            style: TextStyle(
                              fontSize: 26.sp,
                              fontWeight: FontWeight.w900,
                              color: Colors.white,
                              height: 1.2,
                            ),
                          ),
                          SizedBox(height: 10.h),
                          Text(
                            _onboardingData[_activeSlide]['description']!,
                            style: TextStyle(
                              fontSize: 13.5.sp,
                              color: Colors.white70,
                              fontWeight: FontWeight.w500,
                              height: 1.4,
                            ),
                          ),
                          SizedBox(height: 20.h),
                          Row(
                            children: List.generate(_onboardingData.length, (index) {
                              return AnimatedContainer(
                                duration: const Duration(milliseconds: 300),
                                margin: EdgeInsets.only(right: 8.w),
                                height: 6.h,
                                width: _activeSlide == index ? 32.w : 8.w,
                                decoration: BoxDecoration(
                                  color: _activeSlide == index ? const Color(0xFFFF5C00) : Colors.white38,
                                  borderRadius: BorderRadius.circular(4.r),
                                ),
                              );
                            }),
                          )
                        ],
                      ),
                    ),
                  )
                ],
              ),
            ),

          // Form Section
          Expanded(
            child: SingleChildScrollView(
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 28.w,
                  vertical: 24.h,
                ),
                child: Center(
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 32.r,
                              height: 32.r,
                              decoration: BoxDecoration(
                                color: const Color(0xFFFF5C00),
                                borderRadius: BorderRadius.circular(8.r),
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                'Q',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 16.sp,
                                ),
                              ),
                            ),
                            SizedBox(width: 8.w),
                            Text(
                              'QRserve',
                              style: TextStyle(
                                fontSize: 20.sp,
                                fontWeight: FontWeight.w900,
                                color: const Color(0xFF0F172A),
                                letterSpacing: -0.5,
                              ),
                            ),
                          ],
                        ),
                        SizedBox(height: 20.h),
                        Text(
                          'Create Partner Account',
                          style: TextStyle(
                            fontSize: 22.sp,
                            fontWeight: FontWeight.w900,
                            color: const Color(0xFF0F172A),
                            letterSpacing: -0.5,
                          ),
                        ),
                        SizedBox(height: 6.h),
                        const Text(
                          'Join the network of modern food businesses.',
                          style: TextStyle(color: Color(0xFF64748B), fontWeight: FontWeight.w500),
                        ),
                        SizedBox(height: 24.h),

                        // Form Fields
                        _buildLabel('Business Nature'),
                        Container(
                          margin: EdgeInsets.only(bottom: 14.h),
                          padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 2.h),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF8FAFC),
                            borderRadius: BorderRadius.circular(10.r),
                            border: Border.all(color: Colors.grey.shade300),
                          ),
                          child: Row(
                            children: [
                              Icon(LucideIcons.building2, color: Colors.grey.shade500, size: 18.sp),
                              SizedBox(width: 10.w),
                              Expanded(
                                child: DropdownButtonHideUnderline(
                                  child: DropdownButton<String>(
                                    value: _form['businessType'] == '' ? null : _form['businessType'],
                                    hint: Text('Select Business Type', style: TextStyle(color: Colors.grey.shade500, fontSize: 13.5.sp, fontWeight: FontWeight.w500)),
                                    isExpanded: true,
                                    icon: const Icon(LucideIcons.chevronDown, color: Colors.grey),
                                    items: [
                                      DropdownMenuItem(
                                        value: 'RESTAURANT',
                                        child: Text(
                                          'Cafe / Restaurant',
                                          style: TextStyle(fontSize: 13.5.sp, fontWeight: FontWeight.w600, color: const Color(0xFF334155)),
                                        ),
                                      ),
                                      DropdownMenuItem(
                                        value: 'FOOD_TRUCK',
                                        child: Text(
                                          'Food Truck',
                                          style: TextStyle(fontSize: 13.5.sp, fontWeight: FontWeight.w600, color: const Color(0xFF334155)),
                                        ),
                                      ),
                                    ],
                                    onChanged: (val) => setState(() {
                                      _form['businessType'] = val!;
                                      _form['mode'] = ''; // Reset mode on business type change
                                    }),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),

                        if (_form['businessType'] != '') ...[
                          _buildLabel('How will you use this?'),
                          Column(
                            children: [
                              _buildModeCard(
                                value: "quick",
                                title: "Orders only",
                                sub: "Fast mode — café, food truck, stall",
                                bullets: ["1-tap order creation", "Auto token numbers", "Jumps straight to Preparing"],
                              ),
                              SizedBox(height: 12.h),
                              _buildModeCard(
                                value: "full",
                                title: "Full setup",
                                sub: "Restaurant, tables, kitchen display",
                                bullets: ["Table management & QR menus", "Full lifecycle: Accept → Served", "GST billing"],
                              ),
                            ],
                          ),
                          SizedBox(height: 24.h),
                        ],

                        _buildLabel('Brand Name'),
                        _buildTextField(LucideIcons.edit2, 'e.g. Scan Serve', (val) => _form['organizationName'] = val, false), // edit2 used securely
                        
                        _buildLabel('Email'),
                        _buildTextField(LucideIcons.mail, 'admin@example.com', (val) => _form['email'] = val, false),

                        _buildLabel('Phone'),
                        _buildTextField(LucideIcons.phone, '9876543210', (val) => _form['phone'] = val, false),

                        _buildLabel('Password'),
                        _buildTextField(LucideIcons.lock, '••••••••', (val) => _form['password'] = val, true),

                        SizedBox(height: 8.h),
                        _buildLabel('GST Settings'),
                        Row(
                          children: [
                            Checkbox(
                              value: _form['gstEnabled'],
                              activeColor: const Color(0xFFFF5C00),
                              onChanged: (val) => setState(() => _form['gstEnabled'] = val!),
                            ),
                            const Text('Enable GST', style: TextStyle(fontWeight: FontWeight.w600, color: Color(0xFF334155))),
                          ],
                        ),
                        if (_form['gstEnabled'])
                          Container(
                            margin: EdgeInsets.only(top: 6.h, bottom: 14.h),
                            padding: EdgeInsets.symmetric(horizontal: 14.w),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF8FAFC),
                              borderRadius: BorderRadius.circular(10.r),
                              border: Border.all(color: Colors.grey.shade200),
                            ),
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<int>(
                                value: _form['gstRate'],
                                isExpanded: true,
                                items: [
                                  DropdownMenuItem(
                                    value: 5,
                                    child: Text('5% GST', style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w600, color: const Color(0xFF334155))),
                                  ),
                                  DropdownMenuItem(
                                    value: 18,
                                    child: Text('18% GST', style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w600, color: const Color(0xFF334155))),
                                  ),
                                ],
                                onChanged: (val) => setState(() => _form['gstRate'] = val!),
                              ),
                            ),
                          ),

                        _buildOptionRow('hasGames', 'Enable Games Billing', 'Snooker · UNO · etc'),
                        _buildOptionRow('hasAttendance', 'Staff Attendance & Salary', 'Late · Leave · Payroll'),
                        
                        SizedBox(height: 12.h),
                        SizedBox(
                          width: double.infinity,
                          height: 48.h,
                          child: ElevatedButton(
                            onPressed: _isFormValid && !_isLoading ? _submit : null,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFFFF5C00),
                              disabledBackgroundColor: Colors.grey.shade200,
                              elevation: 0,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10.r)),
                            ),
                            child: _isLoading
                                ? SizedBox(
                                    width: 20.r,
                                    height: 20.r,
                                    child: const CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                                  )
                                : Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Text(
                                        'GET STARTED',
                                        style: TextStyle(
                                          fontSize: 12.sp,
                                          fontWeight: FontWeight.w900,
                                          color: _isFormValid ? Colors.white : Colors.grey.shade400,
                                          letterSpacing: 1,
                                        ),
                                      ),
                                      SizedBox(width: 8.w),
                                      Icon(
                                        LucideIcons.arrowRight,
                                        size: 16.sp,
                                        color: _isFormValid ? Colors.white : Colors.grey.shade400,
                                      ),
                                    ],
                                  ),
                          ),
                        ),

                        // Missing fields checklist — only shown when form is incomplete
                        if (!_isFormValid) ...[
                          SizedBox(height: 12.h),
                          Container(
                            padding: EdgeInsets.all(12.r),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFFF7ED),
                              borderRadius: BorderRadius.circular(12.r),
                              border: Border.all(color: const Color(0xFFFF5C00).withAlpha(60)),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Complete these to continue:',
                                  style: TextStyle(
                                    fontSize: 11.sp,
                                    fontWeight: FontWeight.w700,
                                    color: const Color(0xFF92400E),
                                  ),
                                ),
                                SizedBox(height: 8.h),
                                ...[
                                  if (_form['businessType'] == '')
                                    '• Select a Business Type',
                                  if (_form['businessType'] != '' && _form['mode'] == '')
                                    '• Choose how you will use the app (Orders only / Full setup)',
                                  if (_form['organizationName'].toString().isEmpty)
                                    '• Enter your Brand Name',
                                  if (!_form['email'].toString().contains('@'))
                                    '• Enter a valid Email address',
                                  if (_form['phone'].toString().length < 10)
                                    '• Phone number must be at least 10 digits',
                                  if (_form['password'].toString().length < 6)
                                    '• Password must be at least 6 characters',
                                ].map((msg) => Padding(
                                  padding: EdgeInsets.only(bottom: 4.h),
                                  child: Text(
                                    msg,
                                    style: TextStyle(
                                      fontSize: 11.sp,
                                      fontWeight: FontWeight.w600,
                                      color: const Color(0xFFB45309),
                                    ),
                                  ),
                                )),
                              ],
                            ),
                          ),
                        ],

                        SizedBox(height: 24.h),
                        Center(
                          child: Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                'Already have an account? ',
                                style: TextStyle(fontSize: 13.sp, color: Colors.grey.shade600, fontWeight: FontWeight.w500),
                              ),
                              InkWell(
                                onTap: () => context.go('/login'),
                                child: Text(
                                  'Log In',
                                  style: TextStyle(fontSize: 13.sp, color: const Color(0xFFFF5C00), fontWeight: FontWeight.w800),
                                ),
                              )
                            ],
                          ),
                        )
                      ],
                    ),
                  ),
                ),
              ),
            ),
          )
        ],
      ),
    );
  }

  Widget _buildLabel(String text) {
    return Padding(
      padding: EdgeInsets.only(left: 2.w, bottom: 6.h),
      child: Text(
        text.toUpperCase(),
        style: TextStyle(
          fontSize: 11.sp,
          fontWeight: FontWeight.w800,
          color: Colors.grey.shade600,
          letterSpacing: 1.2,
        ),
      ),
    );
  }

  Widget _buildTextField(IconData icon, String hint, Function(String) onChanged, bool isPassword) {
    return Container(
      margin: EdgeInsets.only(bottom: 14.h),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10.r),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: TextField(
        obscureText: isPassword,
        onChanged: onChanged,
        style: TextStyle(fontSize: 13.5.sp, fontWeight: FontWeight.w600, color: const Color(0xFF334155)),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(color: Colors.grey.shade400, fontSize: 13.5.sp),
          prefixIcon: Icon(icon, color: Colors.grey.shade500, size: 18.sp),
          border: InputBorder.none,
          isDense: true,
          contentPadding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 12.h),
        ),
      ),
    );
  }
  Widget _buildModeCard({
    required String value,
    required String title,
    required String sub,
    required List<String> bullets,
  }) {
    bool isSelected = _form['mode'] == value;
    return InkWell(
      onTap: () => setState(() => _form['mode'] = value),
      borderRadius: BorderRadius.circular(16.r),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        width: double.infinity,
        padding: EdgeInsets.all(16.r),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFFFFF7ED) : const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(16.r),
          border: Border.all(
            color: isSelected ? const Color(0xFFFF5C00) : Colors.grey.shade200,
            width: 2.r,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 14.sp,
                fontWeight: FontWeight.w900,
                color: const Color(0xFF0F172A),
              ),
            ),
            SizedBox(height: 4.h),
            Text(
              sub,
              style: TextStyle(
                fontSize: 11.sp,
                fontWeight: FontWeight.w600,
                color: Colors.grey.shade600,
              ),
            ),
            SizedBox(height: 12.h),
            ...bullets.map((b) => Padding(
                  padding: EdgeInsets.only(bottom: 4.h),
                  child: Row(
                    children: [
                      Container(
                        width: 4.r,
                        height: 4.r,
                        decoration: const BoxDecoration(color: Colors.grey, shape: BoxShape.circle),
                      ),
                      SizedBox(width: 8.w),
                      Text(
                        b,
                        style: TextStyle(
                          fontSize: 11.sp,
                          color: Colors.grey.shade500,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                )),
          ],
        ),
      ),
    );
  }
}

