import 'dart:io';

import 'package:url_launcher/url_launcher.dart';

/// Opens navigation using the same pickup and drop-off pair used to quote the
/// booked route. Pickup navigation intentionally starts at the driver's live
/// location; trip navigation pins its origin to the ride pickup.
class RideNavigationService {
  static Future<void> toPickup({
    required double pickupLat,
    required double pickupLng,
  }) async {
    final uri = Uri.parse(
      'google.navigation:q=$pickupLat,$pickupLng&mode=d',
    );
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      final fallback = Uri.https('www.google.com', '/maps/dir/', {
        'api': '1',
        'destination': '$pickupLat,$pickupLng',
        'travelmode': 'driving',
      });
      await launchUrl(fallback, mode: LaunchMode.externalApplication);
    }
  }

  static Future<void> forBookedTrip({
    required double pickupLat,
    required double pickupLng,
    required double dropLat,
    required double dropLng,
  }) async {
    if (Platform.isAndroid) {
      // Keep Maps on the booked pickup → drop route. Without an explicit
      // origin, Google Navigation starts at the driver's live GPS position,
      // producing a different distance from the rider's trip estimate.
      final uri = Uri.https('www.google.com', '/maps/dir/', {
        'api': '1',
        'origin': '$pickupLat,$pickupLng',
        'destination': '$dropLat,$dropLng',
        'travelmode': 'driving',
      });
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        throw Exception('Could not open Google Maps for this ride');
      }
      return;
    }

    if (Platform.isIOS) {
      final uri = Uri.https('maps.apple.com', '/', {
        'saddr': '$pickupLat,$pickupLng',
        'daddr': '$dropLat,$dropLng',
        'dirflg': 'd',
      });
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }
}
