import 'package:flutter_test/flutter_test.dart';
import 'package:ScanServe/src/services/bluetooth_printer_service.dart';

void main() {
  group('kotNoteText (backend kotPrintService kotnote rules)', () {
    test('plain English note', () {
      expect(kotNoteText('Add extra cheese'), '>> Add extra cheese');
    });
    test('accents dropped, spaces collapsed', () {
      expect(kotNoteText('  Café   crème  '), '>> Cafe creme');
    });
    test('emoji removed, English kept', () {
      expect(kotNoteText('less spicy 🌶️ please'), '>> less spicy please');
    });
    test('Hindi-only note falls back to "see screen"', () {
      expect(kotNoteText('कम तीखा'), '>> (note - see screen)');
    });
  });
}
