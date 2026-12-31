// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
import 'package:prairie_core/prairie_core.dart';
import 'package:qr_flutter/qr_flutter.dart';

/// Shows [url] as a QR code to open on a phone, for links a TV can't open.
Future<void> showQrLinkDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String url,
}) {
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: PrairieColors.bgElevated,
      title: Text(title, style: const TextStyle(color: PrairieColors.ink)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message, style: const TextStyle(color: PrairieColors.muted)),
          const SizedBox(height: 16),
          // AlertDialog measures its content, which QrImageView's LayoutBuilder
          // can't answer without a fixed size around it.
          SizedBox.square(
            dimension: 180,
            child: QrImageView(data: url, size: 180, backgroundColor: Colors.white),
          ),
          const SizedBox(height: 12),
          SelectableText(url, style: const TextStyle(color: PrairieColors.muted, fontSize: 12)),
        ],
      ),
      actions: [
        TextButton.icon(
          autofocus: true,
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close),
          label: const Text('Close'),
        ),
      ],
    ),
  );
}
