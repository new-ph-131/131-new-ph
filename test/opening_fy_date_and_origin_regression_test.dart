import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharoah_erp/app_date_logic.dart';
import 'package:pharoah_erp/fy_transfer_engine.dart';
import 'package:pharoah_erp/logic/app_accounts_calculator.dart';
import 'package:pharoah_erp/models.dart';
import 'package:pharoah_erp/web_live_sync/sub_views/web_accounts/services/web_accounts_calculator.dart';
import 'package:pharoah_erp/web_live_sync/web_app_date_logic.dart';

void main() {
  group('Opening Stock & Ledger FY Date + Last FY Origin Regression', () {
    test('AppDateLogic & WebAppDateLogic resolve 01/04/YYYY and previous FY instead of 2000-01-01', () {
      final ctxMulti = AppDateLogic.resolveOpeningContext(
        activeFY: '2027-28',
        availableFys: ['2025-26', '2026-27', '2027-28'],
      );
      expect(ctxMulti.openingDate, equals(DateTime(2027, 4, 1)));
      expect(ctxMulti.sourceFY, equals('2026-27'));
      expect(ctxMulti.isCarriedForward, isTrue);

      final ctxSingle = WebAppDateLogic.resolveOpeningContext(
        activeFY: '2026-27',
        availableFys: ['2026-27'],
      );
      expect(ctxSingle.openingDate, equals(DateTime(2026, 4, 1)));
      expect(ctxSingle.sourceFY, isEmpty);
      expect(ctxSingle.isCarriedForward, isFalse);

      final ctxExplicit = AppDateLogic.resolveOpeningContext(
        activeFY: '2027-28',
        availableFys: ['2027-28'],
        explicitSourceFY: '2026-27',
        explicitOpeningDate: DateTime(2027, 4, 1),
      );
      expect(ctxExplicit.openingDate, equals(DateTime(2027, 4, 1)));
      expect(ctxExplicit.sourceFY, equals('2026-27'));
      expect(ctxExplicit.isCarriedForward, isTrue);
    });

    test('BatchInfo preserves openingSourceFY and openingDate across serialization', () {
      final b = BatchInfo(
        batch: 'ahg_129',
        exp: '12/28',
        packing: '1*15',
        mrp: 100.0,
        rate: 52.0,
        purRate: 52.0,
        qty: 12.0,
        openingQty: 12.0,
        openingSourceFY: '2026-27',
        openingDate: DateTime(2027, 4, 1).toIso8601String(),
      );
      final roundTrip = BatchInfo.fromMap(b.toMap());
      expect(roundTrip.openingSourceFY, equals('2026-27'));
      expect(roundTrip.parsedOpeningDate, equals(DateTime(2027, 4, 1)));

      final legacy = BatchInfo.fromMap({
        'batch': 'OLD',
        'exp': '12/27',
        'packing': '1*10',
        'mrp': 50.0,
        'rate': 30.0,
        'qty': 5.0,
        'openingQty': 5.0,
      });
      expect(legacy.openingSourceFY, isEmpty);
      expect(legacy.parsedOpeningDate, isNull);
    });

    test('FYTransferEngine stamps openingSourceFY and 01/04/targetFY during carry-forward & cascade', () {
      final med = Medicine(
        id: 'PH-5',
        systemId: 'PH-5',
        name: 'VINTEL 40',
        packing: '1*15',
        mrp: 100.0,
        purRate: 52.0,
        rateA: 80.0,
        stock: 12.0,
      );
      final batch = BatchInfo(
        batch: 'ahg_129',
        exp: '12/28',
        packing: '1*15',
        mrp: 100.0,
        rate: 52.0,
        purRate: 52.0,
        qty: 12.0,
        openingQty: 12.0,
      );
      final sourceFiles = <String, String>{
        'meds.json': jsonEncode([med.toMap()]),
        'parts.json': jsonEncode([]),
        'banks.json': jsonEncode([]),
        'bats.json': jsonEncode({
          med.identityKey: [batch.toMap()],
        }),
        'sales.json': jsonEncode([]),
        'purc.json': jsonEncode([]),
        'vouc.json': jsonEncode([]),
        's_return.json': jsonEncode([]),
        'p_return.json': jsonEncode([]),
        's_challan.json': jsonEncode([]),
        'p_challan.json': jsonEncode([]),
        'routs.json': jsonEncode([]),
        'comps.json': jsonEncode([]),
        'salts.json': jsonEncode([]),
        'dtypes.json': jsonEncode([]),
        'series.json': jsonEncode([]),
        'config.json': jsonEncode({}),
      };

      final carriedFiles = FYTransferEngine.computeCarryForwardFromFiles(
        sourceFiles: sourceFiles,
        sourceFY: '2026-27',
        targetFY: '2027-28',
      );
      final carriedBats = jsonDecode(carriedFiles['bats.json']!) as Map<String, dynamic>;
      final carriedBatch = BatchInfo.fromMap(carriedBats[med.identityKey][0]);
      expect(carriedBatch.openingQty, equals(12.0));
      expect(carriedBatch.openingSourceFY, equals('2026-27'));
      expect(carriedBatch.parsedOpeningDate, equals(DateTime(2027, 4, 1)));

      final cascaded = FYTransferEngine.cascadeSingleYearStep(
        prevFiles: sourceFiles,
        targetFiles: carriedFiles,
        prevFY: '2026-27',
        targetFY: '2027-28',
      );
      final cascadedBats = jsonDecode(cascaded.healedTargetFiles['bats.json']!) as Map<String, dynamic>;
      final cascadedBatch = BatchInfo.fromMap(cascadedBats[med.identityKey][0]);
      expect(cascadedBatch.openingSourceFY, equals('2026-27'));
      expect(cascadedBatch.parsedOpeningDate, equals(DateTime(2027, 4, 1)));
    });

    test('Party & Cash statement Opening rows preserve sourceFY label when provided', () {
      final party = Party(
        id: 'P1',
        name: 'ABC PHARMA DISTRIBUTORS',
        group: 'Sundry Creditors',
        opBal: -5000.0,
      );
      final appStmt = AppAccountsCalculator.getPartyStatementData(
        party: party,
        fromDate: DateTime(2027, 4, 1),
        toDate: DateTime(2028, 3, 31),
        sales: [],
        purchases: [],
        saleReturns: [],
        purchaseReturns: [],
        vouchers: [],
        sourceFY: '2026-27',
      );
      final webStmt = WebAccountsCalculator.getPartyStatementData(
        party: party,
        fromDate: DateTime(2027, 4, 1),
        toDate: DateTime(2028, 3, 31),
        sales: [],
        purchases: [],
        saleReturns: [],
        purchaseReturns: [],
        vouchers: [],
        sourceFY: '2026-27',
      );
      expect(appStmt.first['date'], equals(DateTime(2027, 4, 1)));
      expect(appStmt.first['particulars'], equals('Opening Balance B/F (FY 2026-27)'));
      expect(appStmt.first['sourceFY'], equals('2026-27'));
      expect(webStmt.first['date'], equals(DateTime(2027, 4, 1)));
      expect(webStmt.first['particulars'], equals('Opening Balance B/F (FY 2026-27)'));

      final cashStmt = AppAccountsCalculator.getCashBookStatement(
        fromDate: DateTime(2027, 4, 1),
        toDate: DateTime(2028, 3, 31),
        sales: [],
        purchases: [],
        vouchers: [],
        openingCash: 1500.0,
        sourceFY: '2026-27',
      );
      expect(cashStmt.first['date'], equals(DateTime(2027, 4, 1)));
      expect(cashStmt.first['particulars'], equals('Opening Cash Balance B/F (FY 2026-27)'));
    });
  });
}
