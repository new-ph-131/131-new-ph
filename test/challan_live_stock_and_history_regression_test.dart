import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pharoah_erp/finance/stock_flow_engine.dart';
import 'package:pharoah_erp/fy_transfer_engine.dart';
import 'package:pharoah_erp/gateway/company_registry_model.dart';
import 'package:pharoah_erp/inventory_logic_center.dart';
import 'package:pharoah_erp/logic/challan_passbook_helper.dart';
import 'package:pharoah_erp/logic/pharoah_numbering_engine.dart';
import 'package:pharoah_erp/models.dart';
import 'package:pharoah_erp/pharoah_manager.dart';
import 'package:pharoah_erp/realtime_signaling/coordinators/app_realtime_coordinator.dart';
import 'package:pharoah_erp/sync_core/d1_sales_ledger_service.dart';
import 'package:pharoah_erp/sync_core/outbox/sync_queue_manager.dart';
import 'package:pharoah_erp/web_live_sync/pharoah_web_manager.dart';
import 'package:pharoah_erp/web_live_sync/web_pharoah_numbering_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory mockDocsDir;

  setUpAll(() async {
    mockDocsDir = await Directory.systemTemp.createTemp('pharoah_challan_live_stock_test_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall methodCall) async => mockDocsDir.path,
    );
  });

  tearDownAll(() async {
    AppRealtimeCoordinator.instance.stop();
    await Future<void>.delayed(const Duration(milliseconds: 250));
    try {
      if (await mockDocsDir.exists()) {
        await mockDocsDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    PharoahNumberingEngine.debugResetHwmCache();
    WebPharoahNumberingEngine.debugResetHwmCache();
    await D1SalesLedgerService.loadPersistedGravestones();
    D1SalesLedgerService.activeFinancialYear = '2026-27';
    SyncQueueManager.debugReset();
  });

  PharoahManager createAppManager({String fy = '2026-27'}) {
    final ph = PharoahManager();
    ph.currentFY = fy;
    ph.activeCompany = CompanyProfile(
      id: 'COMP_CH_LIVE',
      name: 'Challan Live Stock Test Co',
      businessType: 'WHOLESALE',
      createdAt: DateTime.utc(2026, 4, 1),
      password: 'secret',
      fYears: ['2026-27', '2027-28'],
    );
    return ph;
  }

  Medicine makeMed({double stock = 100.0}) => Medicine(
        id: 'MED-1',
        systemId: 'SYS-1',
        name: 'AZITHRO 500',
        packing: '10T',
        mrp: 100.0,
        purRate: 60.0,
        rateA: 80.0,
        stock: stock,
      );

  BatchInfo makeOpeningBatch({double openingQty = 100.0, String batch = 'B1'}) => BatchInfo(
        batch: batch,
        exp: '12/28',
        packing: '10T',
        mrp: 100.0,
        rate: 80.0,
        purRate: 60.0,
        qty: openingQty,
        openingQty: openingQty,
      );

  BillItem makeSaleItem({
    required String id,
    required Medicine med,
    String batch = 'B1',
    double qty = 10.0,
    String sourceChallanId = '',
    String sourceChallanNo = '',
  }) =>
      BillItem(
        id: id,
        srNo: 1,
        medicineID: med.id,
        name: med.name,
        packing: med.packing,
        batch: batch,
        exp: '12/28',
        hsn: '3004',
        mrp: 100.0,
        qty: qty,
        rate: 80.0,
        gstRate: 12.0,
        total: qty * 80.0,
        sourceChallanId: sourceChallanId,
        sourceChallanNo: sourceChallanNo,
      );

  PurchaseItem makePurItem({
    required String id,
    required Medicine med,
    String batch = 'B1',
    double qty = 20.0,
    String sourceChallanId = '',
    String sourceChallanNo = '',
  }) =>
      PurchaseItem(
        id: id,
        srNo: 1,
        medicineID: med.id,
        name: med.name,
        packing: med.packing,
        batch: batch,
        exp: '12/28',
        hsn: '3004',
        mrp: 100.0,
        qty: qty,
        purchaseRate: 60.0,
        gstRate: 12.0,
        total: qty * 60.0,
        sourceChallanId: sourceChallanId,
        sourceChallanNo: sourceChallanNo,
      );

  test('1. App PharoahManager updates live stock on Sale/Purchase Challan create, cancel & delete', () async {
    final ph = createAppManager();
    final med = makeMed(stock: 100.0);
    final party = Party(id: 'P1', name: 'Customer One');
    final sup = Party(id: 'S1', name: 'Supplier One', group: 'Sundry Creditors');

    ph.parties = [Party(id: 'cash', name: 'CASH', group: 'Cash in Hand'), party, sup];
    ph.medicines = [med];
    ph.batchHistory[med.identityKey] = [makeOpeningBatch(openingQty: 100.0)];

    // Create Pending Sale Challan (-15) -> Live stock drops immediately 100 -> 85
    final sc = await ph.finalizeSaleChallan(
      billNo: 'SC-1',
      date: DateTime(2026, 4, 15),
      party: party,
      partyId: party.id,
      items: [makeSaleItem(id: 'SCI-1', med: med, qty: 15.0)],
      total: 1200.0,
    );
    expect(sc, isNotNull);
    expect(ph.medicines.first.stock, equals(85.0));
    expect(ph.batchHistory[med.identityKey]!.first.qty, equals(85.0));

    // Create Pending Purchase Challan (+25) -> Live stock rises immediately 85 -> 110
    final pcOk = await ph.finalizePurchaseChallan(
      billNo: 'SUP-PC-1',
      internalNo: 'PC-1',
      date: DateTime(2026, 4, 16),
      party: sup,
      partyId: sup.id,
      items: [makePurItem(id: 'PCI-1', med: med, qty: 25.0)],
      total: 1500.0,
    );
    expect(pcOk, isTrue);
    expect(ph.medicines.first.stock, equals(110.0));
    expect(ph.batchHistory[med.identityKey]!.first.qty, equals(110.0));

    // Cancel Sale Challan -> reverts -15 -> 125
    await ph.cancelSaleChallan(sc!.id);
    expect(ph.medicines.first.stock, equals(125.0));

    // Delete Purchase Challan -> reverts +25 -> 100
    final pc = ph.purchaseChallans.first;
    expect(ph.deletePurchaseChallan(pc.id), isTrue);
    expect(ph.medicines.first.stock, equals(100.0));
  });

  test('2. Web PharoahWebManager updates live stock on Sale/Purchase Challan add, cancel & delete', () {
    final webPh = PharoahWebManager();
    webPh.availableFinancialYears = ['2026-27'];
    webPh.financialYear = '2026-27';

    final med = makeMed(stock: 50.0);
    webPh.medicines = [med];
    webPh.batchHistory[med.identityKey] = [makeOpeningBatch(openingQty: 50.0)];

    final sc = SaleChallan(
      id: 'WSC-1',
      billNo: 'WSC-1',
      partyId: 'P1',
      partyName: 'Web Party',
      partyGstin: '',
      partyState: 'Rajasthan',
      date: DateTime(2026, 5, 2),
      items: [makeSaleItem(id: 'WSCI-1', med: med, qty: 12.0)],
      totalAmount: 960.0,
      status: 'Pending',
      originalFy: '2026-27',
    );
    webPh.addSaleChallanAndSync(sc);
    expect(webPh.medicines.first.stock, equals(38.0));

    final pc = PurchaseChallan(
      id: 'WPC-1',
      internalNo: 'WPC-1',
      billNo: 'SUP-9',
      partyId: 'S1',
      distributorName: 'Web Supplier',
      date: DateTime(2026, 5, 3),
      items: [makePurItem(id: 'WPCI-1', med: med, qty: 20.0)],
      totalAmount: 1200.0,
      status: 'Pending',
      originalFy: '2026-27',
    );
    expect(webPh.addPurchaseChallanAndSync(pc), isTrue);
    expect(webPh.medicines.first.stock, equals(58.0));

    expect(webPh.cancelSaleChallan('WSC-1'), isTrue);
    expect(webPh.medicines.first.stock, equals(70.0));

    expect(webPh.deletePurchaseChallan('WPC-1'), isTrue);
    expect(webPh.medicines.first.stock, equals(50.0));
  });

  test('3. Challan-to-Bill conversion has zero double-counting and bill deletion reverts cleanly (App & Web)', () async {
    // APP flow
    final ph = createAppManager();
    final med = makeMed(stock: 100.0);
    final party = Party(id: 'P1', name: 'Customer One');
    ph.parties = [party];
    ph.medicines = [med];
    ph.batchHistory[med.identityKey] = [makeOpeningBatch(openingQty: 100.0)];

    final sc = await ph.finalizeSaleChallan(
      billNo: 'SC-101',
      date: DateTime(2026, 6, 1),
      party: party,
      partyId: party.id,
      items: [makeSaleItem(id: 'SCI-101', med: med, qty: 10.0)],
      total: 800.0,
    );
    expect(ph.medicines.first.stock, equals(90.0));

    // Convert SC-101 -> INV-101: Challan becomes Billed, live stock MUST stay 90.0 (NOT 80.0)
    await ph.finalizeSale(
      billNo: 'INV-101',
      date: DateTime(2026, 6, 5),
      party: party,
      items: [
        makeSaleItem(
          id: 'BI-101',
          med: med,
          qty: 10.0,
          sourceChallanId: sc!.id,
          sourceChallanNo: 'SC-101',
        ),
      ],
      total: 800.0,
      mode: 'CREDIT',
      linkedIds: [sc.id],
    );
    expect(ph.saleChallans.first.status, equals('Billed'));
    expect(ph.medicines.first.stock, equals(90.0));

    // Delete INV-101 -> reverts SC-101 to Pending, stock remains 90.0 (NOT 100.0)
    ph.deleteBill('INV-101');
    expect(ph.saleChallans.first.status, equals('Pending'));
    expect(ph.medicines.first.stock, equals(90.0));

    // WEB flow: Purchase Challan (+20) -> Purchase Bill -> Delete Purchase Bill
    final webPh = PharoahWebManager();
    webPh.availableFinancialYears = ['2026-27'];
    webPh.financialYear = '2026-27';
    final wMed = makeMed(stock: 100.0);
    webPh.medicines = [wMed];
    webPh.batchHistory[wMed.identityKey] = [makeOpeningBatch(openingQty: 100.0)];

    final wPc = PurchaseChallan(
      id: 'WPC-202',
      internalNo: 'WPC-202',
      billNo: 'SUP-202',
      partyId: 'S1',
      distributorName: 'Sup Alpha',
      date: DateTime(2026, 6, 10),
      items: [makePurItem(id: 'WPCI-202', med: wMed, qty: 20.0)],
      totalAmount: 1200.0,
      status: 'Pending',
      originalFy: '2026-27',
    );
    webPh.addPurchaseChallanAndSync(wPc);
    expect(webPh.medicines.first.stock, equals(120.0));

    webPh.addPurchaseAndSync(Purchase(
      id: 'WPUR-202',
      internalNo: 'WPUR-202',
      billNo: 'SUP-INV-202',
      partyId: 'S1',
      distributorName: 'Sup Alpha',
      date: DateTime(2026, 6, 12),
      entryDate: DateTime(2026, 6, 12),
      items: [
        makePurItem(
          id: 'WPI-202',
          med: wMed,
          qty: 20.0,
          sourceChallanId: wPc.id,
          sourceChallanNo: 'WPC-202',
        ),
      ],
      totalAmount: 1200.0,
      paymentMode: 'CREDIT',
      linkedChallanIds: [wPc.id],
    ));
    expect(webPh.purchaseChallans.first.status, equals('Billed'));
    expect(webPh.medicines.first.stock, equals(120.0));

    webPh.deletePurchase('WPUR-202');
    expect(webPh.purchaseChallans.first.status, equals('Pending'));
    expect(webPh.medicines.first.stock, equals(120.0));
  });

  test('4. Multi-FY carry-forward & cascade keep openingQty=PostedClosing while applying Pending challans live', () {
    final med = makeMed(stock: 70.0);
    final batch = makeOpeningBatch(openingQty: 100.0);
    final postedSale = Sale(
      id: 'S-POST-1',
      billNo: 'INV-1',
      partyId: 'P1',
      date: DateTime(2026, 7, 1),
      partyName: 'Customer One',
      partyGstin: '',
      partyState: 'Rajasthan',
      items: [makeSaleItem(id: 'SI-1', med: med, qty: 20.0)],
      totalAmount: 1600.0,
      paymentMode: 'CREDIT',
    );
    final pendingSc = SaleChallan(
      id: 'SC-CF-1',
      billNo: 'SC-CF-1',
      partyId: 'P1',
      partyName: 'Customer One',
      partyGstin: '',
      partyState: 'Rajasthan',
      date: DateTime(2027, 3, 20),
      items: [makeSaleItem(id: 'SCI-CF-1', med: med, qty: 15.0)],
      totalAmount: 1200.0,
      status: 'Pending',
      originalFy: '2026-27',
    );
    final pendingPc = PurchaseChallan(
      id: 'PC-CF-1',
      internalNo: 'PC-CF-1',
      billNo: 'SUP-CF-1',
      partyId: 'S1',
      distributorName: 'Supplier One',
      date: DateTime(2027, 3, 25),
      items: [makePurItem(id: 'PCI-CF-1', med: med, qty: 5.0)],
      totalAmount: 300.0,
      status: 'Pending',
      originalFy: '2026-27',
    );

    final fy1Files = <String, String>{
      'meds.json': jsonEncode([med.toMap()]),
      'parts.json': jsonEncode([]),
      'banks.json': jsonEncode([]),
      'bats.json': jsonEncode({med.identityKey: [batch.toMap()]}),
      'sales.json': jsonEncode([postedSale.toMap()]),
      'purc.json': jsonEncode([]),
      'vouc.json': jsonEncode([]),
      's_return.json': jsonEncode([]),
      'p_return.json': jsonEncode([]),
      's_challan.json': jsonEncode([pendingSc.toMap()]),
      'p_challan.json': jsonEncode([pendingPc.toMap()]),
      'routs.json': jsonEncode([]),
      'comps.json': jsonEncode([]),
      'salts.json': jsonEncode([]),
      'dtypes.json': jsonEncode([]),
      'series.json': jsonEncode([]),
      'config.json': jsonEncode({}),
    };

    // Posted Closing in FY1 = 100 - 20 = 80. Live Stock in FY1 = 80 - 15 + 5 = 70.
    final fy2Files = FYTransferEngine.computeCarryForwardFromFiles(
      sourceFiles: fy1Files,
      sourceFY: '2026-27',
      targetFY: '2027-28',
    );

    final fy2Meds = (jsonDecode(fy2Files['meds.json']!) as List).map((e) => Medicine.fromMap(e)).toList();
    final fy2Bats = (jsonDecode(fy2Files['bats.json']!) as Map<String, dynamic>)[med.identityKey] as List;
    final fy2Batch = BatchInfo.fromMap(fy2Bats.first);

    expect(fy2Batch.openingQty, equals(80.0)); // Posted Closing B/F
    expect(fy2Batch.qty, equals(70.0));        // Live Qty after pending challans
    expect(fy2Meds.first.stock, equals(70.0));

    // Billing carried-forward SC-CF-1 in FY2 MUST keep stock at 70.0 (no double deduction)
    final fy2ScBilled = SaleChallan.fromMap(pendingSc.toMap()..['status'] = 'Billed'..['billedInFy'] = '2027-28');
    final fy2Sale = Sale(
      id: 'S-FY2-1',
      billNo: 'INV-FY2-1',
      partyId: 'P1',
      date: DateTime(2027, 4, 5),
      partyName: 'Customer One',
      partyGstin: '',
      partyState: 'Rajasthan',
      items: [makeSaleItem(id: 'S2-I1', med: med, qty: 15.0, sourceChallanId: pendingSc.id, sourceChallanNo: pendingSc.billNo)],
      totalAmount: 1200.0,
      paymentMode: 'CREDIT',
      linkedChallanIds: [pendingSc.id],
    );
    InventoryLogicCenter.rebuildAllInventory(
      medicines: fy2Meds,
      batchHistory: {med.identityKey: [fy2Batch]},
      purchases: [],
      sales: [fy2Sale],
      saleReturns: [],
      purchaseReturns: [],
      saleChallans: [fy2ScBilled],
      purchaseChallans: [pendingPc],
    );
    expect(fy2Meds.first.stock, equals(70.0));

    // Cascade verification preserves both openingQty=80 & live stock=70
    final cascade = FYTransferEngine.cascadeSingleYearStep(
      prevFiles: fy1Files,
      targetFiles: fy2Files,
      prevFY: '2026-27',
      targetFY: '2027-28',
    );
    final cMed = Medicine.fromMap((jsonDecode(cascade.healedTargetFiles['meds.json']!) as List).first);
    final cBat = BatchInfo.fromMap(((jsonDecode(cascade.healedTargetFiles['bats.json']!) as Map)[med.identityKey] as List).first);
    expect(cBat.openingQty, equals(80.0));
    expect(cBat.qty, equals(70.0));
    expect(cMed.stock, equals(70.0));
  });

  test('5. ChallanPassbookHelper auto-groups high-volume pending challans, tags billed bills, and StockFlowEngine reconciles', () {
    final ph = createAppManager();
    final med = makeMed(stock: 100.0);
    ph.medicines = [med];
    ph.batchHistory[med.identityKey] = [
      makeOpeningBatch(openingQty: 90.0, batch: 'B1'),
      makeOpeningBatch(openingQty: 10.0, batch: 'B2'),
    ];

    final partyA = Party(id: 'PA', name: 'Apollo Medicos');
    final partyB = Party(id: 'PB', name: 'Bharat Pharma');
    ph.parties = [partyA, partyB];

    // 3 pending challans for Party A (Batch B1) + 1 for Party A (Batch B2) + 1 for Party B (Batch B1) = 5 pending
    ph.saleChallans = [
      for (int i = 1; i <= 3; i++)
        SaleChallan(
          id: 'SC-A1-$i',
          billNo: 'SC-A$i',
          partyId: partyA.id,
          partyName: partyA.name,
          partyGstin: '',
          partyState: 'Rajasthan',
          date: DateTime(2026, 4, i + 1),
          items: [makeSaleItem(id: 'I-A1-$i', med: med, batch: 'B1', qty: 4.0)],
          totalAmount: 320.0,
          status: 'Pending',
        ),
      SaleChallan(
        id: 'SC-A2-1',
        billNo: 'SC-A4',
        partyId: partyA.id,
        partyName: partyA.name,
        partyGstin: '',
        partyState: 'Rajasthan',
        date: DateTime(2026, 4, 8),
        items: [makeSaleItem(id: 'I-A2-1', med: med, batch: 'B2', qty: 3.0)],
        totalAmount: 240.0,
        status: 'Pending',
      ),
      SaleChallan(
        id: 'SC-B1-1',
        billNo: 'SC-B1',
        partyId: partyB.id,
        partyName: partyB.name,
        partyGstin: '',
        partyState: 'Rajasthan',
        date: DateTime(2026, 4, 9),
        items: [makeSaleItem(id: 'I-B1-1', med: med, batch: 'B1', qty: 5.0)],
        totalAmount: 400.0,
        status: 'Pending',
      ),
      // 1 Billed challan (linked to INV-99) + 1 Cancelled challan
      SaleChallan(
        id: 'SC-BILLED',
        billNo: 'SC-99',
        partyId: partyA.id,
        partyName: partyA.name,
        partyGstin: '',
        partyState: 'Rajasthan',
        date: DateTime(2026, 4, 10),
        items: [makeSaleItem(id: 'I-BILLED', med: med, batch: 'B1', qty: 10.0)],
        totalAmount: 800.0,
        status: 'Billed',
        billedInvoiceNo: 'INV-99',
      ),
      SaleChallan(
        id: 'SC-CANC',
        billNo: 'SC-00',
        partyId: partyB.id,
        partyName: partyB.name,
        partyGstin: '',
        partyState: 'Rajasthan',
        date: DateTime(2026, 4, 11),
        items: [makeSaleItem(id: 'I-CANC', med: med, batch: 'B1', qty: 8.0)],
        totalAmount: 640.0,
        status: 'Cancelled',
      ),
    ];

    ph.sales = [
      Sale(
        id: 'SALE-99',
        billNo: 'INV-99',
        partyId: partyA.id,
        date: DateTime(2026, 4, 12),
        partyName: partyA.name,
        partyGstin: '',
        partyState: 'Rajasthan',
        items: [makeSaleItem(id: 'BI-99', med: med, batch: 'B1', qty: 10.0, sourceChallanId: 'SC-BILLED', sourceChallanNo: 'SC-99')],
        totalAmount: 800.0,
        paymentMode: 'CREDIT',
        linkedChallanIds: ['SC-BILLED'],
      ),
    ];

    ph.rebuildInventory();

    // Live stock = Opening 100 - Billed Sale 10 - Pending Challans (12 + 3 + 5 = 20) = 70
    expect(ph.medicines.first.stock, equals(70.0));

    final summary = ChallanPassbookHelper.analyzeForMedicine(
      medicine: ph.medicines.first,
      saleChallans: ph.saleChallans,
      purchaseChallans: ph.purchaseChallans,
      sales: ph.sales,
      purchases: ph.purchases,
    );

    expect(summary.pendingOutCount, equals(5));
    expect(summary.pendingOutQty, equals(20.0));
    expect(summary.billedCount, equals(1));
    expect(summary.cancelledCount, equals(1));
    expect(summary.billToChallanTag['SALE:SALE-99'], equals('via SC-99'));

    // Auto-grouping collapses Party A's 3 B1 challans into 1 grouped row => 3 timeline challan rows total
    final groupedRows = summary.buildTimelineChallanRows(groupByParty: true);
    expect(groupedRows.length, equals(3));
    final groupedRow = groupedRows.firstWhere((r) => r['isGroupedChallan'] == true);
    expect(groupedRow['outQty'], equals(12.0));
    expect((groupedRow['groupEntries'] as List).length, equals(3));

    final ungroupedRows = summary.buildTimelineChallanRows(groupByParty: false);
    expect(ungroupedRows.length, equals(5));

    // StockFlowEngine reconciles identically to live stock 70.0
    final flow = StockFlowEngine.getItemFlow(
      med: ph.medicines.first,
      from: DateTime(2026, 4, 1),
      to: DateTime(2027, 3, 31),
      ph: ph,
    );
    expect(flow['closing'], equals(70.0));
    expect(flow['challanOut'], equals(20.0));
  });
}
