import 'dart:typed_data';

import 'package:flutter/material.dart';

class DocumentImagePreview {
  static Future<void> show(BuildContext context,
      {Uint8List? bytes, String? url, VoidCallback? onRemove}) async {
    if ((bytes == null || bytes.isEmpty) && (url == null || url.isEmpty)) {
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (previewContext) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          title: const Text('Document preview'),
          actions: [
            if (onRemove != null)
              IconButton(
                tooltip: 'Remove and replace',
                icon: const Icon(Icons.delete_outline),
                onPressed: () {
                  Navigator.of(previewContext).pop();
                  onRemove();
                },
              ),
          ],
        ),
        body: Center(
          child: InteractiveViewer(
            minScale: 0.5,
            maxScale: 5,
            child: bytes != null && bytes.isNotEmpty
                ? Image.memory(bytes, fit: BoxFit.contain)
                : Image.network(url!, fit: BoxFit.contain),
          ),
        ),
      ),
    ));
  }
}
