import 'dart:io';

import 'package:geolocator/geolocator.dart';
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
    double? currentLat,
    double? currentLng,
    String? routePolyline,
    bool routeStartsAtCurrentLocation = false,
  }) async {
    final originLat = currentLat ?? pickupLat;
    final originLng = currentLng ?? pickupLng;
    final nearPickup = Geolocator.distanceBetween(
          originLat,
          originLng,
          pickupLat,
          pickupLng,
        ) <=
        300;
    if (Platform.isAndroid) {
      final params = <String, String>{
        'api': '1',
        'origin': '$originLat,$originLng',
        'destination': '$dropLat,$dropLng',
        'travelmode': 'driving',
        'dir_action': 'navigate',
      };
      // Only preserve the booked route's waypoints while still at pickup.
      // After the driver has moved, stale early waypoints can send navigation
      // back along the route and make its remaining distance incorrect.
      if (routeStartsAtCurrentLocation || nearPickup) {
        final waypoints = _routeWaypoints(routePolyline);
        if (waypoints.isNotEmpty) params['waypoints'] = waypoints.join('|');
      }
      final uri = Uri.https('www.google.com', '/maps/dir/', params);
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        throw Exception('Could not open Google Maps for this ride');
      }
      return;
    }

    if (Platform.isIOS) {
      final uri = Uri.https('maps.apple.com', '/', {
        'saddr': '$originLat,$originLng',
        'daddr': '$dropLat,$dropLng',
        'dirflg': 'd',
      });
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  static List<String> _routeWaypoints(String? encoded) {
    if (encoded == null || encoded.isEmpty) return const [];
    final points = <({double lat, double lng})>[];
    var index = 0;
    var lat = 0;
    var lng = 0;
    try {
      while (index < encoded.length) {
        var shift = 0;
        var result = 0;
        int byte;
        do {
          byte = encoded.codeUnitAt(index++) - 63;
          result |= (byte & 0x1f) << shift;
          shift += 5;
        } while (byte >= 0x20 && index < encoded.length);
        lat += (result & 1) != 0 ? ~(result >> 1) : (result >> 1);

        shift = 0;
        result = 0;
        do {
          byte = encoded.codeUnitAt(index++) - 63;
          result |= (byte & 0x1f) << shift;
          shift += 5;
        } while (byte >= 0x20 && index < encoded.length);
        lng += (result & 1) != 0 ? ~(result >> 1) : (result >> 1);
        points.add((lat: lat / 1e5, lng: lng / 1e5));
      }
    } catch (_) {
      return const [];
    }
    if (points.length < 4) return const [];

    // Google Maps URLs support up to three intermediate points on mobile.
    final indexes = [
      points.length ~/ 4,
      points.length ~/ 2,
      (points.length * 3) ~/ 4,
    ];
    return indexes
        .map((i) => points[i.clamp(1, points.length - 2)])
        .map((p) => '${p.lat.toStringAsFixed(5)},${p.lng.toStringAsFixed(5)}')
        .toSet()
        .toList(growable: false);
  }
}
