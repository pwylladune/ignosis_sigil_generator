import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:share_plus/share_plus.dart';
import 'png_download/png_download.dart';

/// Platform-safe exporter supporting Web, iOS, and Android
class UniversalExportService {
  /// Encodes an image as PNG bytes.
  static Future<Uint8List?> encodePng(ui.Image image) async {
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      return byteData?.buffer.asUint8List();
    } catch (_) {
      return null;
    } finally {
      image.dispose();
    }
  }

  /// The seal's file name: the prefix and the time, so saves never collide.
  static String pngFilename(String prefix, [DateTime? at]) =>
      '${prefix}_${(at ?? DateTime.now()).millisecondsSinceEpoch}.png';

  /// Whether the seal can be saved straight to disk (in a browser). The apps
  /// save through the share sheet instead. Tests set it to show the entry.
  static bool canDownload = canDownloadPng;

  /// Saves the PNG to the browser's downloads; false where that is not possible.
  static Future<bool> downloadSigilPng(Uint8List pngBytes, String filenamePrefix) =>
      downloadPng(pngBytes, pngFilename(filenamePrefix));

  /// The seal's SVG file name.
  static String svgFilename(String prefix, [DateTime? at]) =>
      '${prefix}_${(at ?? DateTime.now()).millisecondsSinceEpoch}.svg';

  /// Saves the SVG to the browser's downloads; false where that is not possible.
  static Future<bool> downloadSigilSvg(String svg, String filenamePrefix) =>
      downloadPng(Uint8List.fromList(utf8.encode(svg)), svgFilename(filenamePrefix), mimeType: 'image/svg+xml');

  /// Shares the SVG through the system share sheet.
  static Future<bool> shareSigilSvg(String svg, String filenamePrefix) async {
    try {
      final xFile = XFile.fromData(
        Uint8List.fromList(utf8.encode(svg)),
        mimeType: 'image/svg+xml',
        name: svgFilename(filenamePrefix),
      );
      final result = await SharePlus.instance.share(ShareParams(files: [xFile], subject: 'My Consecrated Sigil'));
      return result.status == ShareResultStatus.success || result.status == ShareResultStatus.dismissed;
    } catch (_) {
      return false;
    }
  }

  /// Exports and shares PNG across iOS, Android, and Web
  static Future<bool> shareSigilPng(Uint8List pngBytes, String filenamePrefix) async {
    try {
      final filename = pngFilename(filenamePrefix);

      final xFile = XFile.fromData(
        pngBytes,
        mimeType: 'image/png',
        name: filename,
      );

      final result = await SharePlus.instance.share(
        ShareParams(
          files: [xFile],
          text: 'Consecrated via IGNOSIS: Chaos Magic Sigil Studio',
          subject: 'My Consecrated Sigil',
        ),
      );

      return result.status == ShareResultStatus.success || result.status == ShareResultStatus.dismissed;
    } catch (_) {
      return false;
    }
  }
}
