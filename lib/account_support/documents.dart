import 'dart:convert';

import '/backend/api_requests/api_calls.dart';
import '/config.dart' as app_config;
import '/flutter_flow/flutter_flow_util.dart';
import '/index.dart';
import '/services/driver_signup_submit_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'; // ✅ Required for HapticFeedback
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

class DocumentsScreen extends StatefulWidget {
  const DocumentsScreen({super.key});

  static String routeName = 'documents_screen';
  static String routePath = '/documentsScreen';

  @override
  State<DocumentsScreen> createState() => _DocumentsScreenState();
}

class _DocumentsScreenState extends State<DocumentsScreen> {
  final scaffoldKey = GlobalKey<ScaffoldState>();
  bool _isLoading = false;
  bool _isFetchingDocuments = true;

  /// Parsed from `data.kyc_doc_status` when present (same keys as API `documents` map).
  Map<String, bool>? _kycDocuments;
  bool _useKycDocStatus = false;
  bool _allUploadedFromApi = false;

  // Track which documents are already uploaded on server
  final Map<String, bool> _serverDocuments = {
    'profilePhoto': false,
    'imageLicense': false,
    'aadharImage': false,
    'panImage': false,
    'vehicleImage': false,
    'registrationImage': false,
    'insuranceImage': false,
    'fitnessImage': false,
  };

  @override
  void initState() {
    super.initState();
    _fetchExistingDocuments();
  }

  @override
  void dispose() {
    super.dispose();
  }

  /// 1. Fetch existing documents from server using DriverIdfetchCall
  Future<void> _fetchExistingDocuments(
      {bool showLoadingIndicator = true}) async {
    if (showLoadingIndicator) {
      setState(() => _isFetchingDocuments = true);
    }

    try {
      final driverId = FFAppState().driverid;
      final token = FFAppState().accessToken;

      if (driverId == 0 || token.isEmpty) {
        if (showLoadingIndicator && mounted) {
          setState(() => _isFetchingDocuments = false);
        }
        return;
      }

      // ✅ API CALL: Get Driver Details
      final response = await DriverIdfetchCall.call(
        id: driverId,
        token: token,
      );

      if (response.succeeded) {
        final data = getJsonField(response.jsonBody, r'''$.data''');

        if (data != null) {
          bool hasDoc(dynamic path) =>
              path != null &&
              path.toString().isNotEmpty &&
              path.toString() != 'null';
          String imageUrl(Iterable<dynamic> candidates) {
            for (final candidate in candidates) {
              if (hasDoc(candidate)) {
                return app_config.Config.fullImageUrl(candidate.toString()) ??
                    '';
              }
            }
            return '';
          }

          List<dynamic> imageCandidates(dynamic value) {
            if (value is List) return value;
            if (value is String && value.trim().startsWith('[')) {
              try {
                final decoded = jsonDecode(value);
                if (decoded is List) return decoded;
              } catch (_) {}
            }
            return const [];
          }

          Map<String, bool>? kycDocs;
          var useKyc = false;
          var allUp = false;
          final kycRaw = data['kyc_doc_status'];
          if (kycRaw is Map) {
            final inner = kycRaw['documents'];
            if (inner is Map) {
              useKyc = true;
              kycDocs = <String, bool>{};
              inner.forEach((k, v) {
                kycDocs![k.toString()] = v == true;
              });
              final vehicle = data['vehicle'];
              if (vehicle is Map) {
                kycDocs['insurance'] = hasDoc(vehicle['insurance_image']);
              }
              const requiredDocumentKeys = [
                'profile_image',
                'license_front',
                'license_back',
                'license_number',
                'aadhaar_front',
                'pan_image',
                'vehicle_image',
                'rc_front',
                'rc_back',
              ];
              final requiredKeysPresent =
                  requiredDocumentKeys.every(kycDocs.containsKey);
              final allRequiredPresent = requiredKeysPresent &&
                  requiredDocumentKeys.every((key) => kycDocs![key] == true);
              allUp = kycRaw['all_uploaded'] == true || allRequiredPresent;
            }
          }

          final serverProfileImage = data['profile_image']?.toString();
          final serverHasProfileImage = serverProfileImage != null &&
              serverProfileImage.trim().isNotEmpty &&
              serverProfileImage != 'null';

          // The details API returns saved document paths separately from the
          // KYC status map. Hydrate them so the document forms can preview the
          // server copies after a restart or when opened from Manage Documents.
          final vehicleData = data['vehicle'];
          final vehicleMap = vehicleData is Map ? vehicleData : const {};
          final licenseFrontUrl = imageUrl([
            data['license_front_image_url'],
            data['license_front_image'],
            data['license_image_url'],
            data['license_image'],
          ]);
          final licenseBackUrl = imageUrl([
            data['license_back_image_url'],
            data['license_back_image'],
          ]);
          final aadhaarUrl = imageUrl([
            data['aadhaar_front_image_url'],
            data['aadhaar_front_image'],
            data['aadhaar_image_url'],
            data['aadhaar_image'],
          ]);
          final panUrl = imageUrl([data['pan_image_url'], data['pan_image']]);
          final vehicleImages = imageCandidates(vehicleMap['vehicle_images']);
          final vehicleUrl = imageUrl([
            data['vehicle_image_url'],
            data['vehicle_image'],
            vehicleMap['vehicle_image_url'],
            vehicleMap['vehicle_image'],
            ...imageCandidates(data['vehicle_images']),
            ...vehicleImages,
          ]);
          final rcFrontUrl = imageUrl([
            data['rc_front_image_url'],
            data['rc_front_image'],
            data['rc_image_url'],
            data['rc_image'],
            data['registration_image_url'],
            data['registration_image'],
            vehicleMap['rc_front_image_url'],
            vehicleMap['rc_front_image'],
            vehicleMap['registration_image_url'],
            vehicleMap['registration_image'],
          ]);
          final rcBackUrl = imageUrl([
            data['rc_back_image_url'],
            data['rc_back_image'],
            vehicleMap['rc_back_image_url'],
            vehicleMap['rc_back_image'],
          ]);

          void restoreServerDocument({
            required String key,
            required bool hasServerDocument,
            required List<String> urls,
            required void Function(String) setUrl,
            required void Function() clearLocal,
          }) {
            if (!hasServerDocument) return;
            // The authenticated driver-details response is authoritative. A
            // locally persisted draft can outlive an earlier successful upload
            // or app update, so it must not keep a server document in "Saved".
            FFAppState().setDocumentPendingUpload(key, false);
            final hasSeparateSides =
                key == 'imageLicense' || key == 'registrationImage';
            for (final url in urls) {
              if (url.isNotEmpty) {
                setUrl(url);
                if (!hasSeparateSides) break;
              }
            }
            clearLocal();
          }

          restoreServerDocument(
            key: 'imageLicense',
            hasServerDocument: licenseFrontUrl.isNotEmpty ||
                licenseBackUrl.isNotEmpty ||
                hasDoc(data['license_front_image']) ||
                hasDoc(data['license_image']) ||
                (kycRaw is Map &&
                    kycRaw['documents'] is Map &&
                    (kycRaw['documents']['license_front'] == true ||
                        kycRaw['documents']['license_back'] == true)),
            urls: [licenseFrontUrl, licenseBackUrl],
            setUrl: (url) {
              if (url == licenseFrontUrl) {
                FFAppState().licenseFrontImageUrl = url;
              } else {
                FFAppState().licenseBackImageUrl = url;
              }
            },
            clearLocal: () {
              FFAppState().imageLicense = null;
              FFAppState().licenseFrontImage = null;
              FFAppState().licenseBackImage = null;
              FFAppState().licenseFrontBase64 = '';
              FFAppState().licenseBackBase64 = '';
            },
          );
          if (!FFAppState().isDocumentPendingUpload('imageLicense')) {
            final serverLicenseNumber =
                data['license_number']?.toString().trim() ?? '';
            final serverLicenseExpiry =
                data['license_expiry_date']?.toString().trim() ?? '';
            if (serverLicenseNumber.isNotEmpty &&
                serverLicenseNumber != 'null') {
              FFAppState().licenseNumber = serverLicenseNumber;
            }
            if (serverLicenseExpiry.isNotEmpty &&
                serverLicenseExpiry != 'null') {
              FFAppState().licenseExpiryDate = serverLicenseExpiry;
            }
          }
          restoreServerDocument(
            key: 'aadharImage',
            hasServerDocument: aadhaarUrl.isNotEmpty ||
                hasDoc(data['aadhaar_front_image']) ||
                hasDoc(data['aadhaar_image']) ||
                (kycRaw is Map &&
                    kycRaw['documents'] is Map &&
                    kycRaw['documents']['aadhaar_front'] == true),
            urls: [aadhaarUrl],
            setUrl: (url) => FFAppState().aadharFrontImageUrl = url,
            clearLocal: () {
              FFAppState().aadharImage = null;
              FFAppState().aadhaarFrontImage = null;
              FFAppState().aadharFrontBase64 = '';
            },
          );
          restoreServerDocument(
            key: 'panImage',
            hasServerDocument: panUrl.isNotEmpty ||
                hasDoc(data['pan_image']) ||
                (kycRaw is Map &&
                    kycRaw['documents'] is Map &&
                    kycRaw['documents']['pan_image'] == true),
            urls: [panUrl],
            setUrl: (url) => FFAppState().panImageUrl = url,
            clearLocal: () {
              FFAppState().panImage = null;
              FFAppState().panBase64 = '';
            },
          );
          restoreServerDocument(
            key: 'vehicleImage',
            hasServerDocument: vehicleUrl.isNotEmpty ||
                hasDoc(data['vehicle_image']) ||
                (kycRaw is Map &&
                    kycRaw['documents'] is Map &&
                    kycRaw['documents']['vehicle_image'] == true),
            urls: [vehicleUrl],
            setUrl: (url) => FFAppState().vehicleImageUrl = url,
            clearLocal: () {
              FFAppState().vehicleImage = null;
              FFAppState().vehicleBase64 = '';
            },
          );
          restoreServerDocument(
            key: 'registrationImage',
            hasServerDocument: rcFrontUrl.isNotEmpty ||
                rcBackUrl.isNotEmpty ||
                hasDoc(data['rc_front_image']) ||
                hasDoc(data['rc_back_image']) ||
                hasDoc(data['rc_image']) ||
                (kycRaw is Map &&
                    kycRaw['documents'] is Map &&
                    (kycRaw['documents']['rc_front'] == true ||
                        kycRaw['documents']['rc_back'] == true)),
            urls: [rcFrontUrl, rcBackUrl],
            setUrl: (url) {
              if (url == rcFrontUrl) {
                FFAppState().rcFrontImageUrl = url;
              } else {
                FFAppState().rcBackImageUrl = url;
              }
            },
            clearLocal: () {
              FFAppState().registrationImage = null;
              FFAppState().rcFrontImage = null;
              FFAppState().rcBackImage = null;
              FFAppState().rcFrontBase64 = '';
              FFAppState().rcBackBase64 = '';
            },
          );

          // The server record is authoritative. Clear old cached photo bytes
          // after an admin-side update unless the driver picked a replacement
          // that is still waiting to be submitted.
          if (serverHasProfileImage &&
              !FFAppState().profilePhotoPendingUpload) {
            FFAppState().profilePhoto = null;
            FFAppState().profilePhotoBase64 = '';
            FFAppState().profilePhotoUrl =
                app_config.Config.fullImageUrl(serverProfileImage) ?? '';
          }

          setState(() {
            _useKycDocStatus = useKyc;
            _kycDocuments = kycDocs;
            _allUploadedFromApi = allUp;

            if (useKyc && kycDocs != null) {
              final d = kycDocs;
              _serverDocuments['profilePhoto'] =
                  d['profile_image'] == true || serverHasProfileImage;
              _serverDocuments['imageLicense'] = d['license_front'] == true &&
                      d['license_back'] == true &&
                      d['license_number'] == true ||
                  licenseFrontUrl.isNotEmpty ||
                  licenseBackUrl.isNotEmpty;
              _serverDocuments['aadharImage'] =
                  d['aadhaar_front'] == true || aadhaarUrl.isNotEmpty;
              _serverDocuments['panImage'] =
                  d['pan_image'] == true || panUrl.isNotEmpty;
              _serverDocuments['vehicleImage'] =
                  d['vehicle_image'] == true || vehicleUrl.isNotEmpty;
              _serverDocuments['registrationImage'] =
                  (d['rc_front'] == true && d['rc_back'] == true) ||
                      rcFrontUrl.isNotEmpty ||
                      rcBackUrl.isNotEmpty;
              _serverDocuments['insuranceImage'] = d['insurance'] == true;
              _serverDocuments['fitnessImage'] = d['fitness'] == true;
            } else {
              _serverDocuments['profilePhoto'] = hasDoc(data['profile_image']);
              _serverDocuments['imageLicense'] =
                  licenseFrontUrl.isNotEmpty || licenseBackUrl.isNotEmpty;
              _serverDocuments['aadharImage'] = aadhaarUrl.isNotEmpty;
              _serverDocuments['panImage'] = panUrl.isNotEmpty;
              _serverDocuments['vehicleImage'] = vehicleUrl.isNotEmpty;
              _serverDocuments['registrationImage'] =
                  rcFrontUrl.isNotEmpty || rcBackUrl.isNotEmpty;
              final vehicle = data['vehicle'];
              _serverDocuments['insuranceImage'] =
                  hasDoc(data['insurance_image']) ||
                      (vehicle is Map && hasDoc(vehicle['insurance_image']));
              _serverDocuments['fitnessImage'] =
                  hasDoc(data['fitness_certificate_image']) ||
                      (vehicle is Map &&
                          hasDoc(vehicle['fitness_certificate_image']));
            }
          });
        }
      } else {}
    } finally {
      if (mounted && showLoadingIndicator) {
        setState(() => _isFetchingDocuments = false);
      }
    }
  }

  bool _showProfileCard() {
    return true;
  }

  bool _showLicenseCard() {
    return true;
  }

  bool _showAadhaarCard() {
    return true;
  }

  bool _showPanCard() {
    return true;
  }

  bool _showVehicleCard() {
    return true;
  }

  bool _showRegistrationCard() {
    return true;
  }

  bool _showPersonalDocSection() {
    return _showProfileCard() ||
        _showLicenseCard() ||
        _showAadhaarCard() ||
        _showPanCard();
  }

  bool _showVehicleDocSection() {
    return _showVehicleCard() || _showRegistrationCard();
  }

  /// Helper to get local state doc (Newly picked files)
  dynamic _getLocalDoc(String key) {
    switch (key) {
      case 'profilePhoto':
        return FFAppState().profilePhoto;
      case 'imageLicense':
        return FFAppState().imageLicense;
      case 'aadharImage':
        return FFAppState().aadharImage;
      case 'panImage':
        return FFAppState().panImage;
      case 'vehicleImage':
        return FFAppState().vehicleImage;
      case 'registrationImage':
        // RC images are stored separately for front and back. Use either
        // saved side to show the document as ready to submit in Manage
        // Documents (including after restoring the images from local storage).
        return FFAppState().rcFrontImage ??
            FFAppState().rcBackImage ??
            FFAppState().registrationImage;
      case 'insuranceImage':
        return FFAppState().insurancePdf ?? FFAppState().insuranceImage;
      case 'fitnessImage':
        return FFAppState().fitnessCertificateImage;
      default:
        return null;
    }
  }

  bool _hasPendingLocalDoc(String key) {
    final local = _getLocalDoc(key);
    if (local == null) return false;
    if (_serverDocuments[key] ?? false) return false;
    return (key == 'profilePhoto' && FFAppState().profilePhotoPendingUpload) ||
        FFAppState().isDocumentPendingUpload(key) ||
        !(_serverDocuments[key] ?? false);
  }

  bool _hasNewDocuments() {
    if (!_useKycDocStatus || _kycDocuments == null) {
      return _serverDocuments.keys.any(_hasPendingLocalDoc);
    }
    if (_showProfileCard() && _hasPendingLocalDoc('profilePhoto')) {
      return true;
    }
    if (_showLicenseCard() && _hasPendingLocalDoc('imageLicense')) {
      return true;
    }
    if (_showAadhaarCard() && _hasPendingLocalDoc('aadharImage')) {
      return true;
    }
    if (_showPanCard() && _hasPendingLocalDoc('panImage')) return true;
    if (_showVehicleCard() && _hasPendingLocalDoc('vehicleImage')) {
      return true;
    }
    if (_showRegistrationCard() && _hasPendingLocalDoc('registrationImage')) {
      return true;
    }
    if (_hasPendingLocalDoc('insuranceImage') ||
        _hasPendingLocalDoc('fitnessImage')) {
      return true;
    }
    return false;
  }

  /// 2. Handle Update (Upload new files)
  Future<void> _handleUpdateDocuments() async {
    HapticFeedback.mediumImpact(); // ✅ Vibrate on tap

    if (_isLoading) return;

    if (!_hasNewDocuments()) {
      _showSnack(FFLocalizations.of(context).getText('docm0001'),
          isError: true);
      return;
    }

    setState(() => _isLoading = true);

    try {
      final driverId = FFAppState().driverid;
      final token = FFAppState().accessToken;

      final apiResult = await UpdateDriverCall.call(
        id: driverId,
        token: token,
        profileimage: FFAppState().profilePhoto,
        licenseimage: FFAppState().imageLicense,
        licenseFrontImage: FFAppState().licenseFrontImage,
        licenseBackImage: FFAppState().licenseBackImage,
        licenseNumber: FFAppState().licenseNumber.isNotEmpty
            ? FFAppState().licenseNumber
            : null,
        licenseExpiryDate: FFAppState().licenseExpiryDate.isNotEmpty
            ? DriverSignupSubmitService.formatDateForApi(
                FFAppState().licenseExpiryDate)
            : null,
        aadhaarimage: FFAppState().aadharImage,
        aadhaarFrontImage: FFAppState().aadhaarFrontImage,
        aadhaarBackImage: null,
        aadhaarNumber: FFAppState().aadharNumber.isNotEmpty
            ? FFAppState().aadharNumber
            : null,
        panimage: FFAppState().panImage,
        panNumber:
            FFAppState().panNumber.isNotEmpty ? FFAppState().panNumber : null,
        vehicleImage: FFAppState().vehicleImage,
        registrationImage: FFAppState().registrationImage,
        rcFrontImage: FFAppState().rcFrontImage,
        rcBackImage: FFAppState().rcBackImage,
        pollutionImage: FFAppState().pollutioncertificateImage,
        insuranceImage:
            FFAppState().insurancePdf ?? FFAppState().insuranceImage,
        insuranceNumber: FFAppState().insuranceNumber.isNotEmpty
            ? FFAppState().insuranceNumber
            : null,
        insuranceExpiryDate: FFAppState().insuranceExpiryDate.isNotEmpty
            ? DriverSignupSubmitService.formatDateForApi(
                FFAppState().insuranceExpiryDate)
            : null,
        fitnessCertificateImage: FFAppState().fitnessCertificateImage,
        fitnessExpiryDate: FFAppState().fitnessExpiryDate.isNotEmpty
            ? DriverSignupSubmitService.formatDateForApi(
                FFAppState().fitnessExpiryDate)
            : null,
        vehicleName: FFAppState().vehicleMake,
        vehicleModel: FFAppState().vehicleModel,
        vehicleColor: FFAppState().vehicleColor.isNotEmpty
            ? FFAppState().vehicleColor
            : null,
        licensePlate: FFAppState().licensePlate.isNotEmpty
            ? FFAppState().licensePlate
            : null,
        registrationNumber: FFAppState().registrationNumber.isNotEmpty
            ? FFAppState().registrationNumber
            : null,
        registrationDate: FFAppState().registrationDate.isNotEmpty
            ? FFAppState().registrationDate
            : null,
        pollutionExpiryDate: FFAppState().pollutionExpiryDate.isNotEmpty
            ? FFAppState().pollutionExpiryDate
            : null,
        vehicleTypeId: FFAppState().adminVehicleId > 0
            ? FFAppState().adminVehicleId
            : null,
      );

      if ((apiResult.succeeded) || apiResult.statusCode == 200) {
        setState(() {
          for (final key in _serverDocuments.keys) {
            if (_getLocalDoc(key) != null) _serverDocuments[key] = true;
          }
        });

        FFAppState().update(() {
          FFAppState().profilePhoto = null;
          FFAppState().profilePhotoBase64 = '';
          FFAppState().profilePhotoPendingUpload = false;
          FFAppState().imageLicense = null;
          FFAppState().licenseFrontImage = null;
          FFAppState().licenseBackImage = null;
          FFAppState().aadharImage = null;
          FFAppState().aadharBackImage = null;
          FFAppState().aadhaarFrontImage = null;
          FFAppState().aadhaarBackImage = null;
          FFAppState().panImage = null;
          FFAppState().vehicleImage = null;
          FFAppState().registrationImage = null;
          FFAppState().rcFrontImage = null;
          FFAppState().rcBackImage = null;
          FFAppState().insuranceImage = null;
          FFAppState().insurancePdf = null;
          FFAppState().fitnessCertificateImage = null;
        });
        FFAppState().clearPendingDocumentUploads();
        FFAppState().licenseFrontBase64 = '';
        FFAppState().licenseBackBase64 = '';
        FFAppState().aadharFrontBase64 = '';
        FFAppState().aadharBackBase64 = '';
        FFAppState().panBase64 = '';
        FFAppState().vehicleBase64 = '';
        FFAppState().rcFrontBase64 = '';
        FFAppState().rcBackBase64 = '';

        if (!context.mounted) return;
        FFAppState().requestDriverProfileRefresh();
        await _fetchExistingDocuments(showLoadingIndicator: false);
        if (!context.mounted) return;
        _showSnack(FFLocalizations.of(context).getText('docm0002'),
            isError: false);
        await Future.delayed(const Duration(milliseconds: 800));
        if (!mounted) return;
        final done = !_useKycDocStatus || _allUploadedFromApi;
        if (done) {
          context.pushReplacementNamed(HomeWidget.routeName);
        }
      } else {
        // Error Logic
        if (!context.mounted) return;
        String msg =
            getJsonField(apiResult.jsonBody, r'''$.message''')?.toString() ??
                FFLocalizations.of(context).getText('docm0003');
        _showSnack(msg, isError: true);
      }
    } catch (e) {
      if (!context.mounted) return;
      _showSnack(FFLocalizations.of(context).getText('docm0004'),
          isError: true);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showSnack(String msg, {bool isError = false}) {
    HapticFeedback.lightImpact();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: const TextStyle(color: Colors.white)),
        backgroundColor: isError ? Colors.red : Colors.green,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    context.watch<FFAppState>();

    // 🎨 APP COLORS
    const Color brandPrimary = AppColors.primary;
    const Color brandGradientStart = AppColors.primaryGradientStart;
    const Color bgOffWhite = AppColors.backgroundAlt;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final headerHeight = (screenHeight * 0.26).clamp(190.0, 260.0);
    final contentTop = headerHeight - 60.0;

    return GestureDetector(
      onTap: () => FocusScope.of(context).unfocus(),
      child: Scaffold(
        key: scaffoldKey,
        backgroundColor: bgOffWhite,
        body: Stack(
          children: [
            // 1️⃣ Header Background
            Column(
              children: [
                Container(
                  height: headerHeight,
                  width: double.infinity,
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      colors: [brandGradientStart, brandPrimary],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.only(
                      bottomLeft: Radius.circular(30),
                      bottomRight: Radius.circular(30),
                    ),
                  ),
                  child: SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 16),

                          // Back Button Row
                          Row(
                            children: [
                              InkWell(
                                onTap: () {
                                  HapticFeedback.lightImpact();
                                  context.pop();
                                },
                                child: Container(
                                  padding: const EdgeInsets.all(8),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.2),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: const Icon(Icons.arrow_back,
                                      color: Colors.white),
                                ),
                              ),
                              const SizedBox(width: 16),
                              Text(
                                FFLocalizations.of(context).getText('docm0005'),
                                style: const TextStyle(
                                  fontSize: 20,
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),

                          const SizedBox(height: 40),
                          Center(
                            child: Text(
                              FFLocalizations.of(context).getText('docm0006'),
                              style: const TextStyle(
                                fontSize: 28,
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                height: 1.1,
                              ),
                            ),
                          ),
                          const Spacer(),
                        ],
                      ),
                    ),
                  ),
                ),
                Expanded(child: Container()),
              ],
            ),

            // 2️⃣ Floating List
            Positioned.fill(
              top: contentTop,
              child: _isFetchingDocuments
                  ? const Center(
                      child: CircularProgressIndicator(color: brandPrimary))
                  : SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                      child: Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(24),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.05),
                              blurRadius: 15,
                              offset: const Offset(0, 5),
                            )
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (_useKycDocStatus && _allUploadedFromApi) ...[
                              Padding(
                                padding: const EdgeInsets.only(bottom: 20),
                                child: Row(
                                  children: [
                                    const Icon(Icons.check_circle_rounded,
                                        color: AppColors.accentEmerald,
                                        size: 24),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        FFLocalizations.of(context)
                                            .getText('docm0021'),
                                        style: GoogleFonts.inter(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.black87,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                            if (_showPersonalDocSection()) ...[
                              _buildSectionHeader(FFLocalizations.of(context)
                                  .getText('docm0007')),
                              const SizedBox(height: 16),
                              ..._spacedStepCards([
                                if (_showProfileCard())
                                  _buildStepItem(
                                    FFLocalizations.of(context)
                                        .getText('docm0008'),
                                    'profilePhoto',
                                    () => context.pushNamed(
                                        FaceVerifyUpdateWidget.routeName),
                                  ),
                                if (_showLicenseCard())
                                  _buildStepItem(
                                    FFLocalizations.of(context)
                                        .getText('docm0009'),
                                    'imageLicense',
                                    () => context.pushNamed(
                                        DrivingDlUpdateWidget.routeName),
                                  ),
                                if (_showAadhaarCard())
                                  _buildStepItem(
                                    FFLocalizations.of(context)
                                        .getText('docm0010'),
                                    'aadharImage',
                                    () => context.pushNamed(
                                        AdharUploadUpdateWidget.routeName),
                                  ),
                                if (_showPanCard())
                                  _buildStepItem(
                                    FFLocalizations.of(context)
                                        .getText('docm0011'),
                                    'panImage',
                                    () => context.pushNamed(
                                        PanuploadScreenUpdateWidget.routeName),
                                  ),
                              ]),
                            ],
                            if (_showPersonalDocSection() &&
                                _showVehicleDocSection()) ...[
                              const SizedBox(height: 24),
                              Divider(
                                  color: Colors.grey.shade100, thickness: 2),
                              const SizedBox(height: 24),
                            ],
                            if (_showVehicleDocSection()) ...[
                              _buildSectionHeader(FFLocalizations.of(context)
                                  .getText('docm0012')),
                              const SizedBox(height: 16),
                              ..._spacedStepCards([
                                if (_showVehicleCard())
                                  _buildStepItem(
                                    FFLocalizations.of(context)
                                        .getText('docm0013'),
                                    'vehicleImage',
                                    () => context.pushNamed(
                                        VehicleImageUpdateWidget.routeName),
                                  ),
                                if (_showRegistrationCard())
                                  _buildStepItem(
                                    FFLocalizations.of(context)
                                        .getText('docm0014'),
                                    'registrationImage',
                                    () => context.pushNamed(
                                        RegistrationUpdateWidget.routeName),
                                  ),
                              ]),
                            ],
                            const SizedBox(height: 32),
                            SizedBox(
                              width: double.infinity,
                              height: 56,
                              child: ElevatedButton(
                                onPressed:
                                    _isLoading ? null : _handleUpdateDocuments,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: brandPrimary,
                                  foregroundColor: Colors.white,
                                  elevation: 4,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                  disabledBackgroundColor:
                                      brandPrimary.withValues(alpha: 0.6),
                                ),
                                child: _isLoading
                                    ? const SizedBox(
                                        height: 24,
                                        width: 24,
                                        child: CircularProgressIndicator(
                                            color: Colors.white,
                                            strokeWidth: 2.5),
                                      )
                                    : Text(
                                        FFLocalizations.of(context)
                                            .getText('docm0015'),
                                        style: const TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.bold,
                                          letterSpacing: 0.5,
                                        ),
                                      ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _spacedStepCards(List<Widget> cards) {
    final out = <Widget>[];
    for (var i = 0; i < cards.length; i++) {
      if (i > 0) out.add(const SizedBox(height: 12));
      out.add(cards[i]);
    }
    return out;
  }

  Widget _buildSectionHeader(String title) {
    return Text(
      title,
      style: GoogleFonts.inter(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: Colors.grey[500],
        letterSpacing: 1.0,
      ),
    );
  }

  Widget _buildStepItem(String title, String key, VoidCallback onTap) {
    // 1. Is New Local File?
    bool isLocal = _hasPendingLocalDoc(key) &&
        (key != 'profilePhoto' ||
            FFAppState().profilePhotoPendingUpload ||
            !(_serverDocuments[key] ?? false));
    // 2. Is On Server?
    bool isServer = _serverDocuments[key] ?? false;

    // Define Visuals
    Color bgColor = AppColors.backgroundCard;
    Color borderColor = AppColors.divider;
    Color iconColor = Colors.grey.shade400;
    IconData icon = Icons.upload_file_rounded;
    String statusText = FFLocalizations.of(context).getText('upload0002');
    Color textColor = Colors.grey.shade500;

    if (isLocal) {
      bgColor = AppColors.sectionOrangeTint;
      borderColor = AppColors.primary.withValues(alpha: 0.5);
      iconColor = AppColors.primary;
      icon = Icons.cloud_upload_rounded;
      statusText = FFLocalizations.of(context).getText('docm0016');
      textColor = AppColors.primary;
    } else if (isServer) {
      bgColor = AppColors.sectionGreenTint;
      borderColor = AppColors.accentEmerald.withValues(alpha: 0.5);
      iconColor = AppColors.accentEmerald;
      icon = Icons.check_circle_rounded;
      statusText = FFLocalizations.of(context).getText('upload0005');
      textColor = AppColors.accentEmerald;
    }

    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick(); // ✅ Vibrate on item tap
        onTap();
      },
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: borderColor),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, color: iconColor, size: 24),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    statusText,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: textColor,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, color: Colors.grey.shade400),
          ],
        ),
      ),
    );
  }
}
