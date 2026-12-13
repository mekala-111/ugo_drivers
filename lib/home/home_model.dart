import 'dart:async';

import '/backend/api_requests/api_calls.dart';
import '/flutter_flow/flutter_flow_google_map.dart';
import '/flutter_flow/flutter_flow_util.dart';
import '/index.dart';
import 'home_widget.dart' show HomeWidget;
import 'package:flutter/material.dart';

// ✅ IMPORT THE SEPARATE, ROBUST MODEL

class HomeModel extends FlutterFlowModel<HomeWidget> {
  ///  State fields for stateful widgets in this page.

  // Stores action output result for [Backend Call - API (driverIdfetch)] action in home widget.
  ApiCallResponse? userDetails;
  // Stores action output result for [Backend Call - API (postQRcode)] action in home widget.
  ApiCallResponse? postQR;
  // State field(s) for Switch widget.
  bool? switchValue;
  // Stores action output result for [Backend Call - API (updateDriver)] action in Switch widget.
  ApiCallResponse? updatedriver;
  // Stores action output result for [Backend Call - API (updateDriver)] action in Switch widget.
  ApiCallResponse? apiResultrv8;
  // State field(s) for GoogleMap widget.
  LatLng? googleMapsCenter;
  Completer<GoogleMapController> googleMapsController =
      Completer<GoogleMapController>();

  void resetGoogleMapsController() {
    final previous = googleMapsController;
    googleMapsController = Completer<GoogleMapController>();
    if (previous.isCompleted) {
      unawaited(previous.future.then((controller) => controller.dispose()));
    }
  }

  @override
  void initState(BuildContext context) {}

  @override
  void dispose() {}
}
