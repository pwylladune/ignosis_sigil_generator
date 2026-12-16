import 'dart:typed_data';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:flutter/services.dart' show rootBundle;
import 'package:printing/printing.dart';

/// Generates physical archival print sheets ready for manual practitioner combustion
class SigilPrintService {
  /// Prints or exports the ritual sheet on whatever paper the user picks in
  /// the print dialog (A4, US Letter, …). The raw intent is never printed:
  /// only the seal and the reduced kernel.
  static Future<void> printPhysicalBurnSheet({
    Uint8List? pngBytes,
    String? sealSvg,
    required String reducedKernel,
    required String systemTitle,
  }) async {
    assert(pngBytes != null || sealSvg != null, 'the sheet needs a seal');
    // Vector when there is SVG, so the seal prints sharp at any size.
    final image = sealSvg == null ? pw.MemoryImage(pngBytes!) : null;
    // The seal's lettering (Kamea numbers and Σ, Hebrew petals) needs a face
    // with Greek and Hebrew; the PDF's built-in Helvetica is Latin only.
    final letters = sealSvg == null ? null : await sealLetteringFont();

    // The document is laid out for the format the print dialog reports.
    Future<Uint8List> build(PdfPageFormat format) async {
      final doc = pw.Document();
      doc.addPage(
        pw.Page(
          pageFormat: format,
          margin: const pw.EdgeInsets.all(36),
          build: (pw.Context context) {
            return pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                // Top Minimalist Archival Header
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(
                      'IGNOSIS RITUAL ARTIFACT',
                      style: const pw.TextStyle(
                        fontSize: 10,
                        fontWeight: pw.FontWeight.bold,
                        letterSpacing: 2.0,
                      ),
                    ),
                    pw.Text(
                      'ARCHIVAL BURN SHEET',
                      style: const pw.TextStyle(
                        fontSize: 8,
                        color: PdfColors.grey700,
                        letterSpacing: 1.0,
                      ),
                    ),
                  ],
                ),
                pw.SizedBox(height: 8),
                pw.Divider(thickness: 0.5, color: PdfColors.grey400),
                pw.SizedBox(height: 24),

                // Intent & Reduction Telemetry
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  decoration: pw.BoxDecoration(
                    border: pw.Border.all(color: PdfColors.grey300, width: 0.5),
                    color: PdfColors.grey100,
                  ),
                  child: pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text(
                            'MATHEMATICAL METHOD:',
                            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
                          ),
                          pw.Text(
                            systemTitle.toUpperCase(),
                            style: const pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
                          ),
                        ],
                      ),
                      pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.end,
                        children: [
                          pw.Text(
                            'SPARE REDUCED KERNEL:',
                            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
                          ),
                          pw.Text(
                            reducedKernel.split('').join(' · '),
                            style: const pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),

                pw.SizedBox(height: 36),

                // The Consecrated Sigil Emblem
                pw.Container(
                  width: 320,
                  height: 320,
                  decoration: pw.BoxDecoration(
                    shape: pw.BoxShape.circle,
                    border: pw.Border.all(color: PdfColors.grey400, width: 0.8),
                  ),
                  child: pw.Center(
                    child: (sealSvg != null
                        ? pw.SvgImage(
                            svg: sealSvg, width: 280, height: 280, customFontLookup: (_, __, ___) => letters)
                        : pw.Image(image!, width: 280, height: 280)),
                  ),
                ),

                pw.SizedBox(height: 48),

                // Perforated Cut Guide Line for Fire Ritual
                pw.Row(
                  children: [
                    pw.Text('✂ CUT HERE PRIOR TO RITUAL FIRE',
                        style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600, letterSpacing: 1.5)),
                    pw.Expanded(
                      child: pw.Container(
                        margin: const pw.EdgeInsets.only(left: 8),
                        height: 1,
                        color: PdfColors.grey400,
                      ),
                    ),
                  ],
                ),

                pw.SizedBox(height: 24),

                // Practitioner Instructions for Safe Physical Combustion
                pw.Container(
                  padding: const pw.EdgeInsets.all(12),
                  decoration: pw.BoxDecoration(
                    border: pw.Border.all(color: PdfColors.grey300, width: 0.5),
                  ),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        'RITUAL CHARGING & COMBUSTION INSTRUCTIONS:',
                        style: const pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, letterSpacing: 1.0),
                      ),
                      pw.SizedBox(height: 6),
                      pw.Text(
                        '1. Cut out the circular seal above.\n'
                        '2. Gather your attention with slow, steady breathing.\n'
                        '3. Gaze at the seal until its image stays with you when you close your eyes.\n'
                        '4. Let the wish go: "Does not matter—need not be" (Spare). Destroying the seal is optional: Carroll says it '
                        '"may be burnt, buried, or cast into an ocean". If you burn it, use a fireproof dish in a safe place.\n'
                        '5. Turn away and do something mundane, or banish with laughter. Then strive to forget it.',
                        style: const pw.TextStyle(fontSize: 8.5, height: 1.4, color: PdfColors.grey800),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      );

      return doc.save();
    }

    // Invoke system native print spooler
    await Printing.layoutPdf(
      format: PdfPageFormat.a4,
      onLayout: build,
      name: 'IGNOSIS_Sigil_Print_Sheet',
    );
  }

  /// The face for lettering inside the vector seal, loaded once.
  static Future<pw.Font> sealLetteringFont() async =>
      _letters ??= pw.Font.ttf(await rootBundle.load('assets/fonts/DejaVuSans.ttf'));
  static pw.Font? _letters;
}
