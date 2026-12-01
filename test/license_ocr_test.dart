import 'package:flutter_test/flutter_test.dart';
import 'package:ugo_driver/services/license_ocr.dart';

void main() {
  test('accepts a licence number even when OCR misses the heading', () {
    expect(
        LicenseOcr.frontProblem(
            'TS09 2020 0012345\nName Example', 'TS0920200012345'),
        isNull);
  });

  test('explains an unreadable image', () {
    expect(LicenseOcr.frontProblem('abc', null),
        contains('too little readable text'));
  });

  test('accepts a valid licence number even when OCR misses the heading', () {
    expect(
      LicenseOcr.frontProblem('DLFAP0924 2023 132007', 'DLFAP09242023132007'),
      isNull,
    );
  });

  test('reports unreadable number specifically on a card-like image', () {
    expect(
      LicenseOcr.frontProblem('INDIA PRADESH\nDRIVING LICENCE', null),
      contains('could not read a licence number'),
    );
  });

  test('reads labelled expiry without confusing issue date', () {
    expect(
        LicenseOcr.expiryDate('Issue date 01/02/2024\nValid Till 31/12/2030'),
        '2030-12-31');
  });

  test('selects validity date when sideways OCR separates the labels', () {
    expect(
      LicenseOcr.expiryDate(
        'Validity\n18/10/2024\nDate of Issue\n19/07/2007',
      ),
      '2024-10-18',
    );
  });

  test('reads a validity date when OCR splits spaces around its digits', () {
    expect(
      LicenseOcr.expiryDate(
        'Validity 18 / 10 / 20 24\nDate of 1st Issue\n19/07/2007',
      ),
      '2024-10-18',
    );
  });

  test('selects the card validity date when OCR misses its heading', () {
    expect(
      LicenseOcr.expiryDate(
        'Class of Vehicle\n18/10/2024\nDate of Issue\n19/07/2007',
      ),
      '2024-10-18',
    );
  });

  test('does not select a misread issue date near the validity date', () {
    expect(
      LicenseOcr.expiryDate(
        'Validity\n18/10/2024\nDate of Issue\n18/07/2027',
      ),
      '2024-10-18',
    );
  });

  test('ignores DOB and first-issue dates printed on the back', () {
    expect(
      LicenseOcr.expiryDate(
        'Class of Vehicle Validity\n18/10/2024\nDOB\n14/01/1989\n'
        'Date of 1st Issue\n19/07/2007',
      ),
      '2024-10-18',
    );
  });

  test('reads common licence validity date formats', () {
    expect(LicenseOcr.expiryDate('DOB 01/01/1990\nValid Up To: 30-06-2031'),
        '2031-06-30');
    expect(LicenseOcr.expiryDate('NT Validity\n2032-04-15'), '2032-04-15');
    expect(LicenseOcr.expiryDate('Expiry: 07 SEP 2030'), '2030-09-07');
    expect(LicenseOcr.expiryDate('DOB 01/01/1990\nIssue 02/02/2022'), isNull);
  });

  test('accepts address details on the back of a validated card', () {
    expect(
        LicenseOcr.backProblem(
            'Address: Example Street\nDate of Birth 01/01/1990'),
        isNull);
  });
}
