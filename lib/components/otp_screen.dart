import 'package:flutter/material.dart';
import 'package:ugo_driver/constants/app_colors.dart';
import 'package:ugo_driver/constants/responsive.dart';
import 'package:flutter/services.dart';
import 'package:ugo_driver/flutter_flow/flutter_flow_util.dart';

// --- The OTP Card Widget ---
class OtpVerificationSheet extends StatefulWidget {
  final List<TextEditingController> otpControllers;
  final VoidCallback onVerify;
  final VoidCallback onDismiss;
  final VoidCallback onShareLogs;
  final VoidCallback onRecenter;
  final bool isVerifying;

  /// Dynamic OTP from ride (shown to driver if passenger shares it - Rapido style)
  final String? displayOtp;

  const OtpVerificationSheet({
    super.key,
    required this.otpControllers,
    required this.onVerify,
    required this.onDismiss,
    required this.onShareLogs,
    required this.onRecenter,
    this.isVerifying = false,
    this.displayOtp,
  });

  @override
  State<OtpVerificationSheet> createState() => _OtpVerificationSheetState();
}

class _OtpVerificationSheetState extends State<OtpVerificationSheet> {
  // Colors from screenshot
  static const Color ugoGreen = AppColors.success;

  // Focus nodes for Rapido-style navigation
  late List<FocusNode> _focusNodes;

  @override
  void initState() {
    super.initState();
    // Initialize 4 focus nodes
    _focusNodes = List.generate(4, (index) => FocusNode());
  }

  @override
  void dispose() {
    // Dispose focus nodes to prevent memory leaks
    for (var node in _focusNodes) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // This Padding adjusts the view when the keyboard is open, pushing the sheet up.
    final viewInsets = MediaQuery.viewInsetsOf(context);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) widget.onDismiss();
      },
      child: Padding(
        padding: EdgeInsets.only(bottom: viewInsets.bottom),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Material(
                child: Container(
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.only(
                      topLeft: Radius.circular(20),
                      topRight: Radius.circular(20),
                    ),
                    boxShadow: [
                      BoxShadow(
                          color: Colors.black12,
                          blurRadius: 10,
                          offset: Offset(0, -5))
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Green Header Bar
                      Container(
                        width: double.infinity,
                        padding: EdgeInsets.symmetric(
                          vertical: MediaQuery.sizeOf(context).height * 0.018,
                        ),
                        decoration: const BoxDecoration(
                          color: ugoGreen,
                          borderRadius: BorderRadius.only(
                            topLeft: Radius.circular(20),
                            topRight: Radius.circular(20),
                          ),
                        ),
                        child: Row(
                          children: [
                            IconButton(
                              tooltip: 'Close OTP entry',
                              onPressed: widget.onDismiss,
                              icon:
                                  const Icon(Icons.close, color: Colors.white),
                            ),
                            Expanded(
                              child: Text(
                                FFLocalizations.of(context)
                                    .getText('drv_otp_title'),
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 15,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Share diagnostic logs',
                              onPressed: widget.onShareLogs,
                              icon: const Icon(Icons.ios_share,
                                  color: Colors.white),
                            ),
                          ],
                        ),
                      ),

                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          MediaQuery.sizeOf(context).width * 0.06,
                          MediaQuery.sizeOf(context).height * 0.03,
                          MediaQuery.sizeOf(context).width * 0.06,
                          MediaQuery.sizeOf(context).height * 0.04,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // "Enter OTP" Title
                            Text(
                              FFLocalizations.of(context)
                                  .getText('drv_enter_otp'),
                              textScaler: MediaQuery.textScalerOf(context),
                              style: TextStyle(
                                fontSize: Responsive.fontSize(context, 18),
                                fontWeight: FontWeight.bold,
                                color: Colors.black,
                              ),
                            ),

                            Align(
                              alignment: Alignment.centerRight,
                              child: TextButton.icon(
                                onPressed: widget.onRecenter,
                                icon: const Icon(Icons.my_location_rounded),
                                label: const Text('Current location'),
                              ),
                            ),

                            // Dynamic OTP display (Rapido-style - show if backend provides it)
                            if (widget.displayOtp != null &&
                                widget.displayOtp!.isNotEmpty) ...[
                              SizedBox(
                                  height: MediaQuery.sizeOf(context).height *
                                      0.015),
                              Container(
                                padding: EdgeInsets.symmetric(
                                  horizontal:
                                      MediaQuery.sizeOf(context).width * 0.04,
                                  vertical:
                                      MediaQuery.sizeOf(context).height * 0.015,
                                ),
                                decoration: BoxDecoration(
                                  color: ugoGreen.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: ugoGreen, width: 1),
                                ),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    const Icon(Icons.pin,
                                        color: ugoGreen, size: 20),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        "${FFLocalizations.of(context).getText('drv_ride_otp')}: ${widget.displayOtp}",
                                        textAlign: TextAlign.center,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.black,
                                          letterSpacing: 2,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],

                            SizedBox(
                                height:
                                    MediaQuery.sizeOf(context).height * 0.03),

                            // 4 OTP Boxes with Enhanced Logic
                            LayoutBuilder(
                              builder: (context, constraints) {
                                const spacing = 12.0;
                                final boxSize =
                                    ((constraints.maxWidth - (spacing * 3)) / 4)
                                        .clamp(40.0, 56.0);
                                return Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: List.generate(4, (index) {
                                    return _buildOtpBox(index, boxSize);
                                  }),
                                );
                              },
                            ),

                            SizedBox(
                                height:
                                    MediaQuery.sizeOf(context).height * 0.04),

                            // Verify Button
                            SizedBox(
                              width: double.infinity,
                              height: MediaQuery.sizeOf(context).height * 0.068,
                              child: ElevatedButton(
                                onPressed:
                                    widget.isVerifying ? null : widget.onVerify,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: ugoGreen,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(30),
                                  ),
                                  padding: EdgeInsets.zero,
                                  elevation: 0,
                                ),
                                child: Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    Center(
                                      child: Text(
                                        widget.isVerifying
                                            ? 'Verifying…'
                                            : FFLocalizations.of(context)
                                                .getText('drv_verify'),
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 16,
                                          letterSpacing: 1.0,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Built with Rapido-like Focus Logic
  Widget _buildOtpBox(int index, double size) {
    return KeyboardListener(
      focusNode: FocusNode(), // Consumes hardware events
      onKeyEvent: (event) {
        // Detect Backspace on Empty Field -> Move Previous
        if (event is KeyDownEvent) {
          // Updated from RawKeyDownEvent
          if (event.logicalKey == LogicalKeyboardKey.backspace) {
            if (widget.otpControllers[index].text.isEmpty && index > 0) {
              _focusNodes[index - 1].requestFocus();
            }
          }
        }
      },
      child: SizedBox(
        width: size,
        height: size,
        child: TextField(
          controller: widget.otpControllers[index],
          focusNode: _focusNodes[index],
          autofocus: index == 0,
          textAlign: TextAlign.center,
          keyboardType: TextInputType.number,
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
          ],
          style: const TextStyle(
              fontSize: 22, fontWeight: FontWeight.bold, color: Colors.black),
          decoration: InputDecoration(
            counterText: '',
            contentPadding: EdgeInsets.zero,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: const BorderSide(color: ugoGreen, width: 1.0),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: const BorderSide(color: ugoGreen, width: 1.0),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: const BorderSide(color: ugoGreen, width: 1.5),
            ),
          ),
          onChanged: (value) {
            if (value.length == 1) {
              // Standard Typing: Move Next
              if (index < 3) {
                _focusNodes[index + 1].requestFocus();
              } else {
                // Last digit entered: Unfocus
                _focusNodes[index].unfocus();
                // widget.onVerify();
              }
            } else if (value.length > 1) {
              // Paste Logic
              if (value.length == 4 && index == 0) {
                for (int i = 0; i < 4; i++) {
                  widget.otpControllers[i].text = value[i];
                }
                _focusNodes[3].unfocus();
                widget.onVerify();
              } else {
                widget.otpControllers[index].text =
                    value.substring(value.length - 1);
                if (index < 3) _focusNodes[index + 1].requestFocus();
              }
            } else if (value.isEmpty && index > 0) {
              // Backspace cleared the field: Move Previous
              _focusNodes[index - 1].requestFocus();
            }
          },
        ),
      ),
    );
  }
}
