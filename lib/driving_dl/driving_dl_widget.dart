import '/services/document_review_status.dart';
import '/services/document_image_preview.dart';
import '/backend/api_requests/api_calls.dart';
import '/services/driver_signup_submit_service.dart';
import '/services/license_ocr.dart';
import '/constants/app_colors.dart';
import '/flutter_flow/flutter_flow_icon_button.dart';
import '/flutter_flow/flutter_flow_util.dart';
import '/flutter_flow/flutter_flow_widgets.dart';
import '/flutter_flow/upload_data.dart';
import '/utils/input_validators.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'dart:math';
import 'dart:ui' as ui;
import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:image/image.dart' as img;
import 'driving_dl_model.dart';
export 'driving_dl_model.dart';

class DrivingDlWidget extends StatefulWidget {
  const DrivingDlWidget({super.key});

  static String routeName = 'Driving_dl';
  static String routePath = '/drivingDl';

  @override
  State<DrivingDlWidget> createState() => _DrivingDlWidgetState();
}

class _DrivingDlWidgetState extends State<DrivingDlWidget>
    with SingleTickerProviderStateMixin {
  late DrivingDlModel _model;
  final scaffoldKey = GlobalKey<ScaffoldState>();
  final _licenseNumberController = TextEditingController();
  final _licenseExpiryController = TextEditingController();
  final _formKey = GlobalKey<FormState>();

  // License images
  FFUploadedFile? _frontImage;
  String? _frontImageUrl;
  bool _isFrontValid = false;

  FFUploadedFile? _backImage;
  String? _backImageUrl;
  bool _isBackValid = false;

  bool _isLicenseNumberValid = false;
  bool _isProcessingOCR = false;
  bool _isProcessingBackOCR = false;
  bool _isSubmitting = false;
  late Future<bool> _licenceApproved;

  late AnimationController _animationController;
  late Animation<double> _fadeAnimation;

  @override
  void initState() {
    super.initState();
    _licenceApproved = DocumentReviewStatus.isApproved('licence');
    _model = createModel(context, () => DrivingDlModel());

    _animationController = AnimationController(
      duration: const Duration(milliseconds: 800),
      vsync: this,
    );
    _fadeAnimation = CurvedAnimation(
      parent: _animationController,
      curve: Curves.easeIn,
    );
    // Defer loading data and animations until after initState and first frame
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _animationController.forward();
      _loadSavedData();
      _debugPrintState();
    });

    _licenseNumberController.addListener(() {
      FFAppState().licenseNumber = InputValidators.normalizeDrivingLicense(
          _licenseNumberController.text);
    });
    _licenseExpiryController.addListener(() {
      FFAppState().licenseExpiryDate = _licenseExpiryController.text.trim();
    });
  }

  void _debugPrintState() {
    debugPrint('\n═══════════════════════════════════════');
    debugPrint('📊 License FFAppState Debug Info:');
    debugPrint('═══════════════════════════════════════');
    debugPrint(
        'Front Image (bytes): ${FFAppState().imageLicense?.bytes?.length ?? 0}');
    debugPrint('Front Image URL: ${FFAppState().licenseFrontImageUrl}');
    debugPrint('Front Base64: ${FFAppState().licenseFrontBase64.length} chars');
    debugPrint(
        'Back Image (bytes): ${FFAppState().licenseBackImage?.bytes?.length ?? 0}');
    debugPrint('Back Image URL: ${FFAppState().licenseBackImageUrl}');
    debugPrint('Back Base64: ${FFAppState().licenseBackBase64.length} chars');
    debugPrint('License Number: ${FFAppState().licenseNumber}');
    debugPrint('═══════════════════════════════════════\n');
  }

  void _loadSavedData() {
    debugPrint('🔄 Loading saved license data...');

    // Load front image
    if (FFAppState().licenseFrontBase64.isNotEmpty) {
      try {
        Uint8List bytes = base64Decode(FFAppState().licenseFrontBase64);
        setState(() {
          _frontImage = FFUploadedFile(bytes: bytes, name: 'license_front.jpg');
          _model.uploadedLocalFile_uploadDataQhu = _frontImage!;
          _isFrontValid = true;
        });
        debugPrint('✅ Front image loaded from Base64 (${bytes.length} bytes)');
      } catch (e) {
        debugPrint('❌ Error decoding front Base64: $e');
      }
    } else if (FFAppState().licenseFrontImageUrl.isNotEmpty) {
      setState(() {
        _frontImageUrl = FFAppState().licenseFrontImageUrl;
        _isFrontValid = true;
      });
    } else if (FFAppState().imageLicense?.bytes != null &&
        FFAppState().imageLicense!.bytes!.isNotEmpty) {
      setState(() {
        _frontImage = FFAppState().imageLicense;
        _model.uploadedLocalFile_uploadDataQhu = _frontImage!;
        _isFrontValid = true;
      });
    }

    // Load back image
    if (FFAppState().licenseBackBase64.isNotEmpty) {
      try {
        Uint8List bytes = base64Decode(FFAppState().licenseBackBase64);
        setState(() {
          _backImage = FFUploadedFile(bytes: bytes, name: 'license_back.jpg');
          _isBackValid = true;
        });
      } catch (e) {
        debugPrint('❌ Error decoding back Base64: $e');
      }
    } else if (FFAppState().licenseBackImageUrl.isNotEmpty) {
      setState(() {
        _backImageUrl = FFAppState().licenseBackImageUrl;
        _isBackValid = true;
      });
    } else if (FFAppState().licenseBackImage?.bytes != null &&
        FFAppState().licenseBackImage!.bytes!.isNotEmpty) {
      setState(() {
        _backImage = FFAppState().licenseBackImage;
        _isBackValid = true;
      });
    }

    // Load license number
    if (FFAppState().licenseNumber.isNotEmpty) {
      final contiguous =
          InputValidators.normalizeDrivingLicense(FFAppState().licenseNumber);
      setState(() {
        _licenseNumberController.text = contiguous;
        _isLicenseNumberValid =
            _validateLicenseNumber(_licenseNumberController.text) == null;
      });
      if (FFAppState().licenseNumber != contiguous) {
        FFAppState().licenseNumber = contiguous;
        FFAppState().update(() {});
      }
    }
    // Recompute expiry from the saved back photo; never restore a stale date
    // that may have come from the front-side issue date.
    _licenseExpiryController.clear();
    FFAppState().licenseExpiryDate = '';
    FFAppState().update(() {});
    _refreshSavedBackExpiry();
  }

  Future<void> _refreshSavedBackExpiry() async {
    final bytes = _backImage?.bytes;
    if (bytes == null || bytes.isEmpty) return;
    try {
      final expiry = await LicenseOcr.expiryDateFromImage(bytes);
      if (expiry == null || !mounted) return;
      _licenseExpiryController.text = expiry;
      FFAppState().licenseExpiryDate = expiry;
      FFAppState().update(() {});
    } catch (error) {
      debugPrint(
          'Could not refresh saved licence expiry from back image: $error');
    }
  }

  @override
  void dispose() {
    _model.dispose();
    _licenseNumberController.dispose();
    _licenseExpiryController.dispose();
    _animationController.dispose();
    super.dispose();
  }

  // 🔥 OCR - Extract DL Number from Image
  Future<void> _extractDLNumberFromImage(FFUploadedFile image) async {
    if (image.bytes == null || image.bytes!.isEmpty) {
      debugPrint('❌ No image bytes to process');
      return;
    }

    setState(() => _isProcessingOCR = true);

    TextRecognizer? textRecognizer;
    String? lastOcrError;
    try {
      textRecognizer = TextRecognizer(script: TextRecognitionScript.latin);
      final uprightBytes = await compute(_decodeDlPhoto, image.bytes!);
      final source =
          uprightBytes == null ? null : img.decodeImage(uprightBytes);
      if (source == null) throw StateError('Could not decode licence photo');
      final upright = source;
      String recognizedText = '';
      String? dlNumber;
      for (final angle in [0, 90, 270, 180]) {
        final oriented = angle == 0
            ? upright
            : img.copyRotate(upright, angle: angle.toDouble());
        // OCR the full image and an enlarged centre band separately. The DL
        // number on AP smart cards is a small single line and gets missed when
        // recognized together with the portrait, address and hologram.
        // Upscale only the upper number band. Enlarging full camera images
        // repeatedly can exhaust memory on mid-range Android devices.
        final cropX = (oriented.width * 0.08).round();
        final cropY = (oriented.height * 0.12).round();
        final numberBand = img.copyCrop(
          oriented,
          x: cropX,
          y: cropY,
          width: (oriented.width * 0.84)
              .round()
              .clamp(1, oriented.width - cropX)
              .toInt(),
          height: (oriented.height * 0.52)
              .round()
              .clamp(1, oriented.height - cropY)
              .toInt(),
        );
        final variants = <img.Image>[
          oriented,
          img.copyResize(numberBand,
              width: numberBand.width * 2,
              interpolation: img.Interpolation.cubic),
        ];
        for (var variantIndex = 0;
            variantIndex < variants.length;
            variantIndex++) {
          final inputBytes = img.encodeJpg(variants[variantIndex], quality: 96);
          final tempDir = await getTemporaryDirectory();
          final file = File('${tempDir.path}/dl_${angle}_$variantIndex.jpg');
          try {
            await file.writeAsBytes(inputBytes, flush: true);
            final result =
                await textRecognizer.processImage(InputImage.fromFile(file));
            recognizedText = '$recognizedText\n${result.text}';
            dlNumber = _extractDLNumber(recognizedText);
          } catch (error) {
            lastOcrError = error.toString();
            debugPrint('DL OCR pass $angle/$variantIndex failed: $error');
          } finally {
            if (await file.exists()) await file.delete();
          }
          if (dlNumber != null) break;
        }
        if (dlNumber != null) break;
      }
      final frontProblem = LicenseOcr.frontProblem(recognizedText, dlNumber);
      if (frontProblem != null) {
        _showSnackBar(frontProblem, isError: true);
        setState(() {
          _frontImage = null;
          _isFrontValid = false;
        });
        FFAppState().imageLicense = null;
        FFAppState().licenseFrontBase64 = '';
        return;
      }
      setState(() {
        _licenceApproved = Future.value(false);
      });
      if (mounted && dlNumber != null) {
        final recognizedNumber = dlNumber;
        setState(() {
          _licenseNumberController.text = recognizedNumber;
          _isLicenseNumberValid =
              _validateLicenseNumber(recognizedNumber) == null;
        });

        // Save to FFAppState
        FFAppState().licenseNumber = recognizedNumber;
        FFAppState().update(() {});

        _showSnackBar(FFLocalizations.of(context)
            .getText('dl0023')
            .replaceAll('%1', recognizedNumber));
        debugPrint('✅ DL Number extracted');
      } else {
        _showSnackBar(
            'Photo saved, but the licence number was not clear enough to detect. Retake the front photo in bright, even light, with the full card flat and in focus. Avoid glare and shadows.',
            isError: true);
      }
    } catch (e) {
      debugPrint('❌ OCR Error: $e');
      _showSnackBar(
          'Photo saved, but text recognition could not process it. Try choosing the licence image again in brighter, sharper quality.',
          isError: true);
    } finally {
      try {
        await textRecognizer?.close();
      } catch (_) {}
      if (lastOcrError != null && mounted) {
        debugPrint(
            'DL OCR encountered recognition errors; the uploaded photo was kept.');
      }
      setState(() => _isProcessingOCR = false);
    }
  }

  // Extract DL number from OCR text (Parivahan-style + TS-style segments)
  String? _extractDLNumber(String text) {
    final cleanedText = text.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

    final patterns = <RegExp>[
      RegExp(r'[A-Z]{3,5}[-\s]?[0-9]{10,12}', caseSensitive: false),
      RegExp(
        r'[A-Z]{2}[-\s]?[0-9]{2}[-\s]?[0-9]{4}[-\s]?[0-9]{5,8}',
        caseSensitive: false,
      ),
      RegExp(
        r'[A-Z]{2}[-\s]?[0-9]{2}[-\s]?[0-9]{11,14}',
        caseSensitive: false,
      ),
      RegExp(r'[A-Z]{2}[0-9]{11,16}', caseSensitive: false),
    ];

    for (final pattern in patterns) {
      final match = pattern.firstMatch(cleanedText);
      if (match != null) {
        final normalized =
            InputValidators.normalizeDrivingLicense(match.group(0)!);
        if (InputValidators.isValidLicense(normalized)) {
          return InputValidators.formatDrivingLicenseForDisplay(normalized);
        }
      }
    }

    // ML Kit commonly reads O/0, I/1, S/5 and B/8 interchangeably on
    // reflective licence cards. Try those substitutions only in their
    // expected letter or digit positions, then keep the normal DL validator.
    final candidates = RegExp(r'[A-Z0-9]{13,18}')
        .allMatches(text.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), ''));
    for (final match in candidates) {
      final token = match.group(0)!;
      for (var prefixLength = 2; prefixLength <= 5; prefixLength++) {
        if (token.length - prefixLength < 10) continue;
        final letters = token
            .substring(0, prefixLength)
            .replaceAll('0', 'O')
            .replaceAll('1', 'I')
            .replaceAll('5', 'S')
            .replaceAll('8', 'B');
        final digits = token
            .substring(prefixLength)
            .replaceAll(RegExp(r'[OQD]'), '0')
            .replaceAll(RegExp(r'[IL]'), '1')
            .replaceAll('S', '5')
            .replaceAll('B', '8')
            .replaceAll('Z', '2');
        final repaired = '$letters$digits';
        if (InputValidators.isValidLicense(repaired)) return repaired;
      }
    }

    for (var i = 0; i <= cleanedText.length - 13; i++) {
      for (var len = 18; len >= 13; len--) {
        if (i + len > cleanedText.length) continue;
        final slice = cleanedText.substring(i, i + len);
        final normalized = InputValidators.normalizeDrivingLicense(slice);
        if (InputValidators.isValidLicense(normalized)) {
          return InputValidators.formatDrivingLicenseForDisplay(normalized);
        }
      }
    }

    return null;
  }

  String? _validateLicenseNumber(String? value) {
    final v = value?.trim() ?? '';
    if (v.isEmpty) {
      return FFLocalizations.of(context).getText('dl0027');
    }
    if (!InputValidators.isValidLicense(v)) {
      return FFLocalizations.of(context).getText('dl0028');
    }
    return null;
  }

  void _showSnackBar(String message, {bool isError = false}) {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(
              isError ? Icons.error_outline : Icons.check_circle_outline,
              color: Colors.white,
            ),
            const SizedBox(width: 12),
            Expanded(
                child: Text(message, style: const TextStyle(fontSize: 14))),
          ],
        ),
        backgroundColor: isError ? Colors.red[700] : Colors.green[700],
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        margin: const EdgeInsets.all(16),
        duration: Duration(seconds: isError ? 7 : 3),
      ),
    );
  }

  Widget _buildImageCard({
    required String title,
    required String subtitle,
    required IconData icon,
    FFUploadedFile? image,
    String? imageUrl,
    required bool isValid,
    required bool isFront,
    required Function() onTap,
    required Function()? onRemove,
  }) {
    bool hasImage = (image?.bytes != null && image!.bytes!.isNotEmpty) ||
        (imageUrl != null && imageUrl.isNotEmpty);

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: AppColors.registrationOrange, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                    Text(subtitle,
                        style:
                            TextStyle(fontSize: 12, color: Colors.grey[600])),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          GestureDetector(
            onTap: hasImage
                ? () => DocumentImagePreview.show(context,
                    bytes: image?.bytes, url: imageUrl)
                : onTap,
            child: Container(
              width: double.infinity,
              height: 180.0,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [
                    AppColors.backgroundLight,
                    AppColors.backgroundMuted
                  ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(16.0),
                border: Border.all(
                  color: isValid
                      ? Colors.green
                      : (hasImage
                          ? AppColors.registrationOrange
                          : Colors.grey[300]!),
                  width: 2,
                ),
              ),
              child: Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14.0),
                    child: image?.bytes != null && image!.bytes!.isNotEmpty
                        ? Image.memory(
                            image.bytes!,
                            width: double.infinity,
                            height: double.infinity,
                            fit: BoxFit.contain,
                          )
                        : (imageUrl != null && imageUrl.isNotEmpty)
                            ? Image.network(
                                imageUrl,
                                width: double.infinity,
                                height: double.infinity,
                                fit: BoxFit.contain,
                                loadingBuilder:
                                    (context, child, loadingProgress) {
                                  if (loadingProgress == null) return child;
                                  return Center(
                                    child: CircularProgressIndicator(
                                      value:
                                          loadingProgress.expectedTotalBytes !=
                                                  null
                                              ? loadingProgress
                                                      .cumulativeBytesLoaded /
                                                  loadingProgress
                                                      .expectedTotalBytes!
                                              : null,
                                      color: AppColors.registrationOrange,
                                    ),
                                  );
                                },
                              )
                            : Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(16),
                                    decoration: BoxDecoration(
                                      color: AppColors.registrationOrange
                                          .withValues(alpha: 0.1),
                                      shape: BoxShape.circle,
                                    ),
                                    child: const Icon(Icons.add_a_photo,
                                        size: 40,
                                        color: AppColors.registrationOrange),
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    FFLocalizations.of(context)
                                        .getText('doc0009')
                                        .replaceAll('%1', title),
                                    style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                      FFLocalizations.of(context)
                                          .getText('upload0004'),
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: Colors.grey[600])),
                                ],
                              ),
                  ),

                  // OCR Processing Overlay
                  if (_isProcessingOCR && isFront)
                    Container(
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(14.0),
                      ),
                      child: Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const CircularProgressIndicator(
                                color: AppColors.registrationOrange),
                            const SizedBox(height: 16),
                            Text(
                              FFLocalizations.of(context).getText('dl0026'),
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                    ),

                  if (_isProcessingBackOCR && !isFront)
                    Container(
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(14.0),
                      ),
                      child: const Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            CircularProgressIndicator(
                                color: AppColors.registrationOrange),
                            SizedBox(height: 16),
                            Text(
                              'Reading licence expiry date...',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                    ),

                  if (hasImage)
                    FutureBuilder<bool>(
                      future: _licenceApproved,
                      builder: (context, snapshot) => snapshot.data == true
                          ? Center(
                              child: CustomPaint(
                                size: const Size(120, 120),
                                painter: VerifiedStampPainter(),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  if (hasImage)
                    Positioned(
                      bottom: 8,
                      right: 8,
                      child: TextButton.icon(
                        onPressed: onTap,
                        icon: const Icon(Icons.edit, size: 16),
                        label: const Text('Replace'),
                        style: TextButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: Colors.black,
                        ),
                      ),
                    ),
                  if (hasImage)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: GestureDetector(
                        onTap: onRemove,
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.red,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.2),
                                blurRadius: 4,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: const Icon(Icons.close,
                              color: Colors.white, size: 18),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (hasImage)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Row(
                children: [
                  Icon(
                    isValid ? Icons.check_circle : Icons.info_outline,
                    size: 14,
                    color: isValid ? Colors.green : Colors.orange,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isValid
                          ? FFLocalizations.of(context).getText('doc0007')
                          : FFLocalizations.of(context).getText('doc0008'),
                      style: TextStyle(
                        fontSize: 12,
                        color: isValid ? Colors.green : Colors.orange,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => FocusScope.of(context).unfocus(),
      child: Scaffold(
        key: scaffoldKey,
        backgroundColor: AppColors.backgroundAlt,
        appBar: AppBar(
          flexibleSpace: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [AppColors.registrationOrange, AppColors.accentCoral],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
          ),
          automaticallyImplyLeading: false,
          leading: FlutterFlowIconButton(
            borderRadius: 20.0,
            buttonSize: 40.0,
            icon: const Icon(Icons.arrow_back_rounded,
                color: Colors.white, size: 24.0),
            onPressed: () => context.pop(),
          ),
          title: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.local_taxi, color: Colors.white, size: 24),
              SizedBox(width: 8),
              Text(
                'UGO TAXI',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.5,
                ),
              ),
            ],
          ),
          centerTitle: true,
          elevation: 0.0,
        ),
        body: SafeArea(
          top: true,
          child: FadeTransition(
            opacity: _fadeAnimation,
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(20.0),
                child: Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Header
                      Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              AppColors.registrationOrange
                                  .withValues(alpha: 0.1),
                              AppColors.accentCoral.withValues(alpha: 0.05)
                            ],
                          ),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                              color: AppColors.registrationOrange
                                  .withValues(alpha: 0.3)),
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: AppColors.registrationOrange
                                    .withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Icon(Icons.card_membership,
                                  color: AppColors.registrationOrange,
                                  size: 32),
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    FFLocalizations.of(context)
                                        .getText('dl0001'),
                                    style: const TextStyle(
                                        fontSize: 20,
                                        fontWeight: FontWeight.bold),
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      const Icon(Icons.auto_fix_high,
                                          size: 14, color: Colors.blue),
                                      const SizedBox(width: 4),
                                      Text(
                                        FFLocalizations.of(context)
                                            .getText('dl0002'),
                                        style: const TextStyle(
                                            fontSize: 12,
                                            color: Colors.blue,
                                            fontWeight: FontWeight.w600),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 24),

                      // OCR Info Banner
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.blue[50],
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.blue[200]!),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.auto_awesome,
                                color: Colors.blue[700], size: 20),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                FFLocalizations.of(context).getText('dl0003'),
                                style: TextStyle(
                                    fontSize: 13, color: Colors.blue[900]),
                              ),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 20),

                      // Front Side
                      _buildImageCard(
                        title: FFLocalizations.of(context).getText('doc0001'),
                        subtitle: FFLocalizations.of(context).getText('dl0004'),
                        icon: Icons.badge,
                        image: _frontImage,
                        imageUrl: _frontImageUrl,
                        isValid: _isFrontValid,
                        isFront: true,
                        onTap: () async {
                          final selectedMedia =
                              await selectMediaWithSourceBottomSheet(
                            context: context,
                            allowPhoto: true,
                            maxWidth: 1920,
                            maxHeight: 1920,
                            imageQuality: 82,
                          );
                          if (selectedMedia != null &&
                              selectedMedia.every((m) =>
                                  validateFileFormat(m.storagePath, context)) &&
                              selectedMedia.every(
                                  (m) => validateImageSize(m.bytes, context))) {
                            var selectedUploadedFiles = <FFUploadedFile>[];
                            try {
                              selectedUploadedFiles = selectedMedia
                                  .map((m) => FFUploadedFile(
                                        name: m.storagePath.split('/').last,
                                        bytes: m.bytes,
                                        height: m.dimensions?.height,
                                        width: m.dimensions?.width,
                                        blurHash: m.blurHash,
                                        originalFilename: m.originalFilename,
                                      ))
                                  .toList();
                            } catch (e) {
                              debugPrint('❌ Error: $e');
                            }
                            if (selectedUploadedFiles.isNotEmpty) {
                              setState(() {
                                _frontImage = selectedUploadedFiles.first;
                                _licenseNumberController.clear();
                                _isLicenseNumberValid = false;
                                _licenseExpiryController.clear();
                                _model.uploadedLocalFile_uploadDataQhu =
                                    _frontImage!;
                                _frontImageUrl = null;
                                _isFrontValid = true;
                              });

                              FFAppState().imageLicense = _frontImage;
                              if (_frontImage?.bytes != null) {
                                FFAppState().licenseFrontBase64 =
                                    base64Encode(_frontImage!.bytes!);
                              }
                              FFAppState().update(() {});
                              // 🔥 AUTO-EXTRACT DL NUMBER
                              await _extractDLNumberFromImage(_frontImage!);
                            }
                          }
                        },
                        onRemove: () {
                          setState(() {
                            _frontImage = null;
                            _licenseNumberController.clear();
                            _isLicenseNumberValid = false;
                            _frontImageUrl = null;
                            _isFrontValid = false;
                          });
                          FFAppState().imageLicense = null;
                          FFAppState().licenseFrontImageUrl = '';
                          FFAppState().licenseFrontBase64 = '';
                          FFAppState().update(() {});
                          _showSnackBar(
                              FFLocalizations.of(context).getText('doc0005'),
                              isError: true);
                        },
                      ),

                      const SizedBox(height: 20),

                      // Back Side
                      _buildImageCard(
                        title: FFLocalizations.of(context).getText('doc0002'),
                        subtitle: FFLocalizations.of(context).getText('dl0005'),
                        icon: Icons.contact_mail,
                        image: _backImage,
                        imageUrl: _backImageUrl,
                        isValid: _isBackValid,
                        isFront: false,
                        onTap: () async {
                          final selectedMedia =
                              await selectMediaWithSourceBottomSheet(
                            context: context,
                            allowPhoto: true,
                            maxWidth: 1920,
                            maxHeight: 1920,
                            imageQuality: 82,
                          );
                          if (selectedMedia != null &&
                              selectedMedia.every((m) =>
                                  validateFileFormat(m.storagePath, context)) &&
                              selectedMedia.every(
                                  (m) => validateImageSize(m.bytes, context))) {
                            var selectedUploadedFiles = <FFUploadedFile>[];
                            try {
                              selectedUploadedFiles = selectedMedia
                                  .map((m) => FFUploadedFile(
                                        name: m.storagePath.split('/').last,
                                        bytes: m.bytes,
                                        height: m.dimensions?.height,
                                        width: m.dimensions?.width,
                                        blurHash: m.blurHash,
                                        originalFilename: m.originalFilename,
                                      ))
                                  .toList();
                            } catch (e) {
                              debugPrint('❌ Error: $e');
                            }
                            if (selectedUploadedFiles.isNotEmpty) {
                              final backImage = selectedUploadedFiles.first;
                              setState(() {
                                _licenceApproved = Future.value(false);
                                _backImage = backImage;
                                _backImageUrl = null;
                                _isBackValid = true;
                                _isProcessingBackOCR = true;
                              });
                              FFAppState().licenseBackImage = backImage;
                              FFAppState().licenseBackImageUrl = '';
                              FFAppState().licenseBackBase64 =
                                  base64Encode(backImage.bytes!);
                              // Re-read expiry from the newly selected back;
                              // don't leave a stale issue date from front OCR.
                              _licenseExpiryController.clear();
                              FFAppState().licenseExpiryDate = '';
                              FFAppState().update(() {});

                              try {
                                final backText =
                                    await LicenseOcr.readText(backImage.bytes!);
                                final backProblem =
                                    LicenseOcr.backProblem(backText);
                                final backExpiry =
                                    LicenseOcr.expiryDate(backText);
                                if (backExpiry != null) {
                                  setState(() {
                                    _licenseExpiryController.text = backExpiry;
                                  });
                                  FFAppState().licenseExpiryDate = backExpiry;
                                  FFAppState().update(() {});
                                }
                                if (backProblem != null) {
                                  _showSnackBar(
                                      'Back photo saved. $backProblem',
                                      isError: true);
                                } else if (backExpiry == null) {
                                  _showSnackBar(
                                      'Back photo saved. The expiry date could not be read; make sure the validity text is clear and in focus.',
                                      isError: true);
                                } else {
                                  _showSnackBar(FFLocalizations.of(context)
                                      .getText('doc0004'));
                                }
                              } catch (error) {
                                debugPrint(
                                    'DL back-side expiry OCR failed: $error');
                                _showSnackBar(
                                    'Back photo saved, but the expiry date could not be read. Please try a clearer photo.',
                                    isError: true);
                              } finally {
                                if (mounted) {
                                  setState(() => _isProcessingBackOCR = false);
                                }
                              }
                            }
                          }
                        },
                        onRemove: () {
                          setState(() {
                            _backImage = null;
                            _backImageUrl = null;
                            _isBackValid = false;
                          });
                          FFAppState().licenseBackImage = null;
                          FFAppState().licenseBackImageUrl = '';
                          FFAppState().licenseBackBase64 = '';
                          FFAppState().update(() {});
                          _showSnackBar(
                              FFLocalizations.of(context).getText('doc0006'),
                              isError: true);
                        },
                      ),

                      const SizedBox(height: 24),

                      // License Number Input
                      Container(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(16),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.05),
                              blurRadius: 10,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Icon(Icons.badge,
                                    color: AppColors.registrationOrange,
                                    size: 20),
                                const SizedBox(width: 8),
                                Text(
                                    FFLocalizations.of(context)
                                        .getText('dl0006'),
                                    style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600)),
                                if (_licenseNumberController.text.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(left: 8),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 4),
                                      decoration: BoxDecoration(
                                        color:
                                            Colors.green.withValues(alpha: 0.1),
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                            color: Colors.green, width: 1),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.check_circle,
                                              size: 12, color: Colors.green),
                                          const SizedBox(width: 4),
                                          Text(
                                              FFLocalizations.of(context)
                                                  .getText('dl0007'),
                                              style: const TextStyle(
                                                  fontSize: 11,
                                                  color: Colors.green,
                                                  fontWeight: FontWeight.w600)),
                                        ],
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            TextFormField(
                              controller: _licenseNumberController,
                              readOnly: true,
                              showCursor: false,
                              decoration: InputDecoration(
                                hintText: FFLocalizations.of(context)
                                    .getText('dl0008'),
                                hintStyle: TextStyle(color: Colors.grey[400]),
                                prefixIcon: const Icon(Icons.card_membership,
                                    color: AppColors.registrationOrange),
                                suffixIcon: _isLicenseNumberValid
                                    ? const Icon(Icons.check_circle,
                                        color: Colors.green)
                                    : null,
                                filled: true,
                                fillColor: AppColors.backgroundLight,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide:
                                      BorderSide(color: Colors.grey[300]!),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide:
                                      BorderSide(color: Colors.grey[300]!),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: const BorderSide(
                                      color: AppColors.registrationOrange,
                                      width: 2),
                                ),
                                errorBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide:
                                      const BorderSide(color: Colors.red),
                                ),
                              ),
                              validator: _validateLicenseNumber,
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Icon(Icons.info_outline,
                                    size: 14, color: Colors.grey[600]),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(
                                    _licenseNumberController.text.isEmpty
                                        ? FFLocalizations.of(context)
                                            .getText('dl0009')
                                        : FFLocalizations.of(context)
                                            .getText('dl0010'),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color:
                                          _licenseNumberController.text.isEmpty
                                              ? Colors.grey[600]
                                              : Colors.green,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 20),
                            Text(
                              FFLocalizations.of(context).getText('dl0011'),
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: Colors.grey[700],
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextFormField(
                              controller: _licenseExpiryController,
                              readOnly: true,
                              decoration: InputDecoration(
                                hintText: 'Detected from driving license image',
                                hintStyle: TextStyle(color: Colors.grey[400]),
                                prefixIcon: const Icon(Icons.calendar_today,
                                    color: AppColors.registrationOrange),
                                suffixIcon: const Icon(Icons.calendar_month,
                                    color: Colors.grey),
                                filled: true,
                                fillColor: AppColors.backgroundLight,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide:
                                      BorderSide(color: Colors.grey[300]!),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide:
                                      BorderSide(color: Colors.grey[300]!),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: const BorderSide(
                                      color: AppColors.registrationOrange,
                                      width: 2),
                                ),
                                errorBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide:
                                      const BorderSide(color: Colors.red),
                                ),
                              ),
                              validator: (v) => v != null && v.isNotEmpty
                                  ? InputValidators.licenseExpiryError(v)
                                  : null,
                              onChanged: (value) {
                                if (value.trim().isNotEmpty) {
                                  FFAppState().licenseExpiryDate = value.trim();
                                  FFAppState().update(() {});
                                }
                              },
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 24),

                      // Guidelines
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: AppColors.sectionOrangeLight,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                              color: AppColors.registrationOrange
                                  .withValues(alpha: 0.3)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Icon(Icons.lightbulb_outline,
                                    color: AppColors.registrationOrange,
                                    size: 20),
                                const SizedBox(width: 8),
                                Text(
                                    FFLocalizations.of(context)
                                        .getText('guide0001'),
                                    style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600)),
                              ],
                            ),
                            const SizedBox(height: 12),
                            _buildGuideline(
                                FFLocalizations.of(context).getText('dl0013')),
                            _buildGuideline(FFLocalizations.of(context)
                                .getText('guide0002')),
                            _buildGuideline(
                                FFLocalizations.of(context).getText('dl0014')),
                            _buildGuideline(FFLocalizations.of(context)
                                .getText('guide0005')),
                            _buildGuideline(FFLocalizations.of(context)
                                .getText('guide0006')),
                            _buildGuideline(FFLocalizations.of(context)
                                .getText('guide0003')),
                            _buildGuideline(
                                FFLocalizations.of(context).getText('dl0015')),
                            _buildGuideline(FFLocalizations.of(context)
                                .getText('guide0004')),
                          ],
                        ),
                      ),

                      const SizedBox(height: 32),

                      // Submit Button
                      FFButtonWidget(
                        onPressed: _isSubmitting
                            ? null
                            : () async {
                                if (!_formKey.currentState!.validate()) return;

                                // 1. Verify driving license is uploaded (front + back + number)
                                final hasFront = (_frontImage?.bytes != null &&
                                        _frontImage!.bytes!.isNotEmpty) ||
                                    (_frontImageUrl != null &&
                                        _frontImageUrl!.isNotEmpty);
                                final hasBack = (_backImage?.bytes != null &&
                                        _backImage!.bytes!.isNotEmpty) ||
                                    (_backImageUrl != null &&
                                        _backImageUrl!.isNotEmpty);

                                if (!hasFront) {
                                  _showSnackBar(
                                      FFLocalizations.of(context)
                                          .getText('dl0016'),
                                      isError: true);
                                  return;
                                }
                                if (!hasBack) {
                                  _showSnackBar(
                                      FFLocalizations.of(context)
                                          .getText('dl0017'),
                                      isError: true);
                                  return;
                                }

                                // Validate license number and expiry
                                final licenseNorm =
                                    InputValidators.normalizeDrivingLicense(
                                        _licenseNumberController.text.trim());
                                final licenseErr =
                                    InputValidators.licenseError(licenseNorm);
                                if (licenseErr != null) {
                                  _showSnackBar(licenseErr, isError: true);
                                  return;
                                }
                                final expiryErr = _licenseExpiryController.text
                                        .trim()
                                        .isEmpty
                                    ? 'Could not detect expiry date. Upload a clear driving license image.'
                                    : InputValidators.licenseExpiryError(
                                        _licenseExpiryController.text.trim());
                                if (expiryErr != null) {
                                  _showSnackBar(expiryErr, isError: true);
                                  return;
                                }

                                setState(() => _isSubmitting = true);

                                // 2. Save to FFAppState
                                FFAppState().imageLicense = _frontImage;
                                FFAppState().licenseFrontImage = _frontImage;
                                FFAppState().licenseBackImage = _backImage;
                                FFAppState().licenseNumber = licenseNorm;
                                FFAppState().licenseExpiryDate =
                                    _licenseExpiryController.text.trim();
                                if (_frontImage?.bytes != null) {
                                  FFAppState().licenseFrontBase64 =
                                      base64Encode(_frontImage!.bytes!);
                                }
                                if (_backImage?.bytes != null) {
                                  FFAppState().licenseBackBase64 =
                                      base64Encode(_backImage!.bytes!);
                                }
                                FFAppState().update(() {});

                                // 3. Send to backend if user is logged in
                                final driverId = FFAppState().driverid;
                                final token = FFAppState().accessToken;
                                if (driverId > 0 && token.isNotEmpty) {
                                  try {
                                    final res = await UpdateDriverCall.call(
                                      id: driverId,
                                      token: token,
                                      licenseimage: _frontImage,
                                      licenseFrontImage: _frontImage,
                                      licenseBackImage: _backImage,
                                      licenseNumber: licenseNorm,
                                      licenseExpiryDate:
                                          _licenseExpiryController.text
                                                  .trim()
                                                  .isNotEmpty
                                              ? DriverSignupSubmitService
                                                  .formatDateForApi(
                                                      _licenseExpiryController
                                                          .text
                                                          .trim())
                                              : null,
                                    );
                                    if (!mounted) return;
                                    if (res.succeeded) {
                                      _showSnackBar(FFLocalizations.of(context)
                                          .getText('dl0018'));
                                      await Future.delayed(
                                          const Duration(milliseconds: 500));
                                      context.pop();
                                    } else {
                                      _showSnackBar(
                                          FFLocalizations.of(context)
                                              .getText('dl0019'),
                                          isError: true);
                                    }
                                  } catch (e) {
                                    if (mounted) {
                                      _showSnackBar(
                                          FFLocalizations.of(context)
                                              .getText('dl0020'),
                                          isError: true);
                                    }
                                  } finally {
                                    if (mounted) {
                                      setState(() => _isSubmitting = false);
                                    }
                                  }
                                } else {
                                  setState(() => _isSubmitting = false);
                                  _showSnackBar(FFLocalizations.of(context)
                                      .getText('dl0021'));
                                  await Future.delayed(
                                      const Duration(milliseconds: 500));
                                  if (mounted) context.pop();
                                }
                              },
                        text: _isSubmitting
                            ? FFLocalizations.of(context).getText('dl0022')
                            : FFLocalizations.of(context).getText('drv_submit'),
                        icon: const Icon(Icons.arrow_forward, size: 20),
                        options: FFButtonOptions(
                          width: double.infinity,
                          height: 56.0,
                          color: AppColors.registrationOrange,
                          textStyle: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                          elevation: 4.0,
                          borderRadius: BorderRadius.circular(12.0),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGuideline(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.arrow_right,
              size: 18, color: AppColors.registrationOrange),
          const SizedBox(width: 4),
          Expanded(
              child: Text(text,
                  style: const TextStyle(
                      fontSize: 13, color: AppColors.greyMedium))),
        ],
      ),
    );
  }
}

// Verified Stamp Painter (same as before)
class VerifiedStampPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;

    final outerPaint = Paint()
      ..color = AppColors.successDark.withValues(alpha: 0.9)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;

    final path = Path();
    const numTeeth = 24;
    for (int i = 0; i < numTeeth; i++) {
      final angle = (i * 2 * pi / numTeeth);
      final outerRadius = radius;
      final innerRadius = radius - 6;
      final outerX = center.dx + outerRadius * cos(angle);
      final outerY = center.dy + outerRadius * sin(angle);
      final innerX = center.dx + innerRadius * cos(angle + pi / numTeeth);
      final innerY = center.dy + innerRadius * sin(angle + pi / numTeeth);
      if (i == 0) {
        path.moveTo(outerX, outerY);
      } else {
        path.lineTo(outerX, outerY);
      }
      path.lineTo(innerX, innerY);
    }
    path.close();

    final fillPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.95)
      ..style = PaintingStyle.fill;
    canvas.drawPath(path, fillPaint);
    canvas.drawPath(path, outerPaint);

    final innerCirclePaint = Paint()
      ..color = AppColors.successDark
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawCircle(center, radius - 12, innerCirclePaint);

    final bannerY = center.dy;
    const bannerHeight = 28.0;
    final bannerWidth = size.width * 0.85;
    final bannerLeft = center.dx - bannerWidth / 2;

    final ribbonPaint = Paint()
      ..color = AppColors.info
      ..style = PaintingStyle.fill;
    canvas.drawRect(
      Rect.fromLTWH(
          bannerLeft, bannerY - bannerHeight / 2, bannerWidth, bannerHeight),
      ribbonPaint,
    );

    final textPainter = TextPainter(
      text: const TextSpan(
        text: 'VERIFIED',
        style: TextStyle(
            color: Colors.white,
            fontSize: 18,
            fontWeight: FontWeight.w900,
            letterSpacing: 2.5),
      ),
      textDirection: ui.TextDirection.ltr,
    );
    textPainter.layout();
    textPainter.paint(
        canvas,
        Offset(center.dx - textPainter.width / 2,
            bannerY - textPainter.height / 2));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

Uint8List? _decodeDlPhoto(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;
  var upright = img.bakeOrientation(decoded);
  const maxDimension = 2000;
  if (upright.width > maxDimension || upright.height > maxDimension) {
    upright = img.copyResize(
      upright,
      width: upright.width >= upright.height ? maxDimension : null,
      height: upright.height > upright.width ? maxDimension : null,
      interpolation: img.Interpolation.linear,
    );
  }
  return img.encodeJpg(upright, quality: 92);
}
