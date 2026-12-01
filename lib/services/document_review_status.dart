import 'dart:convert';

import 'package:http/http.dart' as http;

import '/app_state.dart';
import '/config.dart';

class DocumentReviewStatus {
  static Future<bool> isApproved(String type) async {
    final token = FFAppState().accessToken;
    if (token.isEmpty) return false;
    try {
      final response = await http.get(
        Uri.parse('${Config.baseUrl}/api/drivers/documents/status'),
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return false;
      final body = jsonDecode(response.body);
      final data = body is Map ? body['data'] : null;
      final documents = data is Map ? data['documents'] : null;
      if (documents is! List) return false;
      for (final document in documents) {
        if (document is Map && document['type'] == type) {
          return document['review_status'] == 'approved' &&
              document['status'] != 'EXPIRED' &&
              document['status'] != 'EXPIRED_RENEWAL_PENDING';
        }
      }
    } catch (_) {
      // No badge unless the server confirms approval.
    }
    return false;
  }
}
