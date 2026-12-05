import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:razorpay_flutter/razorpay_flutter.dart';
import '/config.dart' as app_config;
import '/flutter_flow/flutter_flow_util.dart';

class DriverPackagesWidget extends StatefulWidget {
  const DriverPackagesWidget({super.key});
  static const routeName = 'DriverPackages';
  static const routePath = '/driverPackages';
  @override
  State<DriverPackagesWidget> createState() => _DriverPackagesWidgetState();
}

class _DriverPackagesWidgetState extends State<DriverPackagesWidget> {
  final _razorpay = Razorpay();
  List<Map<String, dynamic>> _packages = [];
  Map<String, dynamic>? _active;
  double _balance = 0;
  String? _pendingOrderId;
  bool _loading = true;
  bool _busy = false;

  String get _activePackageDetails {
    final active = _active;
    if (active == null) return '';
    final expiresAt = active['expires_at']?.toString();
    final rawLimit = active['km_limit'];
    final details = <String>[];
    if (rawLimit == null) {
      details.add('Unlimited kilometres');
    } else {
      final limit = double.tryParse('$rawLimit') ?? 0;
      final used = double.tryParse('${active['km_used'] ?? 0}') ?? 0;
      final remaining = (limit - used).clamp(0.0, limit).toDouble();
      String formatKm(double value) => value == value.roundToDouble()
          ? value.toStringAsFixed(0)
          : value.toStringAsFixed(1);
      details.add('${formatKm(remaining)} of ${formatKm(limit)} km remaining');
    }
    if (expiresAt != null && expiresAt.isNotEmpty) {
      details.add('Valid until $expiresAt');
    }
    return details.join(' · ');
  }

  Uri _uri(String path) => Uri.parse('${app_config.Config.baseUrl}$path');
  Map<String, String> get _headers => {
        'Authorization': 'Bearer ${FFAppState().accessToken}',
        'Content-Type': 'application/json',
      };

  @override
  void initState() {
    super.initState();
    _razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, _onPaymentSuccess);
    _razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, _onPaymentError);
    _load();
  }

  @override
  void dispose() {
    _razorpay.clear();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final response =
          await http.get(_uri('/api/drivers/packages'), headers: _headers);
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      final data = (body['data'] as Map?)?.cast<String, dynamic>() ?? {};
      if (response.statusCode < 300 && mounted) {
        setState(() {
          _packages = (data['packages'] as List? ?? [])
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          _balance = double.tryParse('${data['wallet_balance'] ?? 0}') ?? 0;
          final active = data['active_package'];
          _active = active is Map ? Map<String, dynamic>.from(active) : null;
        });
      }
    } catch (_) {
      _message('Could not load packages. Check your connection and retry.');
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _buyFromWallet(Map<String, dynamic> package) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final id = package['id'];
      final response = await http.post(_uri('/api/drivers/packages/$id/wallet'),
          headers: _headers);
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode == 402) {
        if (mounted) setState(() => _busy = false);
        await _startGateway(package);
        return;
      }
      if (response.statusCode < 300 && body['success'] == true) {
        _message('Package activated using your wallet.');
        await _load();
      } else {
        _message('${body['message'] ?? 'Wallet purchase failed.'}');
      }
    } catch (_) {
      _message('Could not complete the wallet purchase.');
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _startGateway(Map<String, dynamic> package) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final response = await http.post(
          _uri('/api/drivers/packages/${package['id']}/order'),
          headers: _headers);
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      final data = (body['data'] as Map?)?.cast<String, dynamic>() ?? {};
      if (response.statusCode >= 300 || body['success'] != true) {
        _message('${body['message'] ?? 'Could not start payment.'}');
        return;
      }
      _pendingOrderId = data['order_id']?.toString();
      _razorpay.open({
        'key': data['key_id'],
        'amount': data['amount'],
        'currency': data['currency'] ?? 'INR',
        'order_id': _pendingOrderId,
        'name': 'UGO Driver Package',
        'description': package['name']?.toString() ?? 'Driver access package',
        'prefill': {},
      });
    } catch (_) {
      _pendingOrderId = null;
      _message('Could not open payment gateway.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _onPaymentSuccess(PaymentSuccessResponse response) async {
    final orderId = response.orderId ?? _pendingOrderId;
    _pendingOrderId = null;
    setState(() => _busy = true);
    try {
      final result =
          await http.post(_uri('/api/drivers/packages/verify-payment'),
              headers: _headers,
              body: jsonEncode({
                'razorpay_order_id': orderId,
                'razorpay_payment_id': response.paymentId,
                'razorpay_signature': response.signature
              }));
      final body = jsonDecode(result.body) as Map<String, dynamic>;
      if (result.statusCode < 300 && body['success'] == true) {
        _message('Payment verified. Your package is active.');
        await _load();
      } else {
        _message(
            '${body['message'] ?? 'Payment verification failed. Contact support if you were charged.'}');
      }
    } catch (_) {
      _message(
          'Payment received, but verification could not finish. Reopen this page to retry.');
    }
    if (mounted) setState(() => _busy = false);
  }

  void _onPaymentError(PaymentFailureResponse response) {
    if (mounted) setState(() => _pendingOrderId = null);
    _message(response.message ?? 'Payment was not completed.');
  }

  void _message(String value) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(value)));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            title: const Text('Driver packages'),
            backgroundColor: const Color(0xFFF8790A),
            foregroundColor: Colors.white),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Card(
                        child: ListTile(
                            leading: const Icon(
                                Icons.account_balance_wallet_outlined),
                            title: const Text('Wallet balance'),
                            trailing: Text('₹${_balance.toStringAsFixed(2)}',
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold)))),
                    if (_active != null)
                      Card(
                          color: const Color(0xFFE9F8EE),
                          child: ListTile(
                              leading: const Icon(Icons.verified,
                                  color: Colors.green),
                              title: Text(
                                  _active!['package_name']?.toString() ??
                                      (_active!['package'] as Map?)?['name']
                                          ?.toString() ??
                                      'Package active'),
                              subtitle: Text(_activePackageDetails))),
                    const SizedBox(height: 8),
                    if (_packages.isEmpty)
                      const Padding(
                          padding: EdgeInsets.all(24),
                          child: Text('No packages are available right now.')),
                    ..._packages.map((package) {
                      final price =
                          double.tryParse('${package['price_inr']}') ?? 0;
                      final hasFunds = _balance >= price;
                      final unit = '${package['duration_unit'] ?? 'day'}';
                      final duration =
                          '${package['duration_value'] ?? 1} $unit${package['duration_value'] == 1 ? '' : 's'}';
                      final km = package['km_limit'] == null
                          ? 'Unlimited kilometres'
                          : '${package['km_limit']} km included';
                      return Card(
                          margin: const EdgeInsets.symmetric(vertical: 8),
                          child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(children: [
                                      Expanded(
                                          child: Text(
                                              '${package['name'] ?? 'Driver package'}',
                                              style: GoogleFonts.inter(
                                                  fontSize: 18,
                                                  fontWeight:
                                                      FontWeight.w700))),
                                      Text('₹${price.toStringAsFixed(2)}',
                                          style: const TextStyle(
                                              fontSize: 18,
                                              fontWeight: FontWeight.bold,
                                              color: Color(0xFFF8790A)))
                                    ]),
                                    const SizedBox(height: 8),
                                    Text('$duration • $km'),
                                    const SizedBox(height: 14),
                                    if (_active != null)
                                      const SizedBox(
                                          width: double.infinity,
                                          child: ElevatedButton(
                                              onPressed: null,
                                              child: Text(
                                                  'Active package in use')))
                                    else ...[
                                      SizedBox(
                                        width: double.infinity,
                                        child: ElevatedButton.icon(
                                          onPressed: _busy ||
                                                  _pendingOrderId != null
                                              ? null
                                              : () => _buyFromWallet(package),
                                          icon: const Icon(Icons
                                              .account_balance_wallet_outlined),
                                          label: Text(_pendingOrderId != null
                                              ? 'Payment in progress'
                                              : hasFunds
                                                  ? 'Pay with wallet'
                                                  : 'Choose wallet · ₹${_balance.toStringAsFixed(2)} available'),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      SizedBox(
                                        width: double.infinity,
                                        child: OutlinedButton.icon(
                                          onPressed: _busy ||
                                                  _pendingOrderId != null
                                              ? null
                                              : () => _startGateway(package),
                                          icon: const Icon(Icons.payment),
                                          label: const Text(
                                              'Pay with payment gateway'),
                                        ),
                                      ),
                                      if (!hasFunds)
                                        Padding(
                                          padding:
                                              const EdgeInsets.only(top: 6),
                                          child: Text(
                                            'If you choose wallet, payment will continue through the gateway because the wallet balance is below the package price.',
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodySmall,
                                          ),
                                        ),
                                    ],
                                  ])));
                    }),
                  ],
                )),
      );
}
