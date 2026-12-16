// FILE: lib/fy_transfer_engine.dart
// Revision: #PH-REV-787 (MARG-GRADE-MULTI-FY-CASCADE-AND-CLOUD-VAULT)

import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'models.dart';
import 'app_date_logic.dart';
import 'inventory_logic_center.dart';
import 'expiry_master.dart';

class FYTransferEngine {
  static const List<String> allFyFileNames = [
    'meds.json',
    'parts.json',
    'banks.json',
    'bats.json',
    'pending_invoices.json',
    's_challan.json',
    'p_challan.json',
    's_return.json',
    'p_return.json',
    'routs.json',
    'comps.json',
    'salts.json',
    'dtypes.json',
    'series.json',
    'sales.json',
    'purc.json',
    'vouc.json',
    'gst_sessions.json',
    'cheques.json',
    'shortage.json',
    'config.json',
    'logs.json',
  ];

  static bool _sameName(String a, String b) {
    final ca = a.trim().toUpperCase();
    final cb = b.trim().toUpperCase();
    return ca.isNotEmpty && ca == cb;
  }

  /// Calculates exact Party Closing Balance for a given year (including Sales, Purchases,
  /// Sale Returns / Credit Notes, Purchase Returns / Debit Notes, and Vouchers).
  static double calculatePartyClosingBalance({
    required Party party,
    required List<Sale> sales,
    required List<Purchase> purchases,
    required List<SaleReturn> saleReturns,
    required List<PurchaseReturn> purchaseReturns,
    required List<Voucher> vouchers,
  }) {
    if (party.name.trim().toUpperCase() == "CASH") return party.opBal;
    double runningBal = party.opBal;
    final String pId = party.id.trim();
    final String pName = party.name.trim();

    // 1. Sales (Debit +) — Strictly deduplicated by billNo & credit sales only
    final Map<String, Sale> dedupSales = {};
    for (final s in sales) {
      if (s.isDeleted == 1 || s.status == "Cancelled") continue;
      final k = s.billNo.trim().toUpperCase().isNotEmpty ? s.billNo.trim().toUpperCase() : s.id.trim();
      if (k.isEmpty) continue;
      if (!dedupSales.containsKey(k) || (s.version > dedupSales[k]!.version) || (s.version == dedupSales[k]!.version && s.updatedAt >= dedupSales[k]!.updatedAt)) {
        dedupSales[k] = s;
      }
    }
    for (final s in dedupSales.values) {
      if ((pId.isNotEmpty && s.partyId.trim() == pId) || _sameName(s.partyName, pName)) {
        final mode = s.paymentMode.trim().toUpperCase();
        // Credit sale adds to outstanding. Cash sales are settled at counter immediately.
        if (mode == "CREDIT" || mode.isEmpty) {
          runningBal += s.totalAmount;
        }
      }
    }

    // 2. Purchases (Credit -) — Strictly deduplicated by internalNo/billNo & credit purchases only
    final Map<String, Purchase> dedupPurchases = {};
    for (final pr in purchases) {
      if (pr.isDeleted == 1) continue;
      final k = pr.internalNo.trim().toUpperCase().isNotEmpty
          ? pr.internalNo.trim().toUpperCase()
          : (pr.billNo.trim().toUpperCase().isNotEmpty ? "${pr.partyId.trim().toUpperCase()}_${pr.billNo.trim().toUpperCase()}" : pr.id.trim());
      if (k.isEmpty) continue;
      if (!dedupPurchases.containsKey(k) || (pr.version > dedupPurchases[k]!.version) || (pr.version == dedupPurchases[k]!.version && pr.updatedAt >= dedupPurchases[k]!.updatedAt)) {
        dedupPurchases[k] = pr;
      }
    }
    for (final pr in dedupPurchases.values) {
      if ((pId.isNotEmpty && pr.partyId.trim() == pId) || _sameName(pr.distributorName, pName)) {
        final mode = pr.paymentMode.trim().toUpperCase();
        if (mode == "CREDIT" || mode.isEmpty) {
          runningBal -= pr.totalAmount;
        }
      }
    }

    // 3. Sale Returns / Credit Notes (Credit -)
    final Map<String, SaleReturn> dedupSr = {};
    for (final sr in saleReturns) {
      if (sr.isDeleted == 1 || sr.status == "Cancelled") continue;
      final k = sr.billNo.trim().toUpperCase().isNotEmpty ? sr.billNo.trim().toUpperCase() : sr.id.trim();
      if (k.isEmpty) continue;
      if (!dedupSr.containsKey(k) || (sr.version >= dedupSr[k]!.version)) {
        dedupSr[k] = sr;
      }
    }
    for (final sr in dedupSr.values) {
      if (_sameName(sr.partyName, pName)) {
        runningBal -= sr.totalAmount;
      }
    }

    // 4. Purchase Returns / Debit Notes (Debit +)
    final Map<String, PurchaseReturn> dedupPr = {};
    for (final pr in purchaseReturns) {
      if (pr.isDeleted == 1 || pr.status == "Cancelled") continue;
      final k = pr.billNo.trim().toUpperCase().isNotEmpty ? pr.billNo.trim().toUpperCase() : pr.id.trim();
      if (k.isEmpty) continue;
      if (!dedupPr.containsKey(k) || (pr.version >= dedupPr[k]!.version)) {
        dedupPr[k] = pr;
      }
    }
    for (final pr in dedupPr.values) {
      if (_sameName(pr.distributorName, pName)) {
        runningBal += pr.totalAmount;
      }
    }

    // 5. Vouchers (Receipts, Payments, Expenses)
    final Map<String, Voucher> dedupVouchers = {};
    for (final v in vouchers) {
      if (v.isDeleted == 1 || v.status != "Active") continue;
      final k = v.voucherNo.trim().toUpperCase().isNotEmpty ? v.voucherNo.trim().toUpperCase() : v.id.trim();
      if (k.isEmpty) continue;
      if (!dedupVouchers.containsKey(k) || (v.version >= dedupVouchers[k]!.version)) {
        dedupVouchers[k] = v;
      }
    }
    for (final v in dedupVouchers.values) {
      if ((pId.isNotEmpty && v.partyId.trim() == pId) || _sameName(v.partyName, pName)) {
        final String type = v.type.trim().toUpperCase();
        if (type == "RECEIPT") {
          runningBal -= v.amount;
        } else if (type == "PAYMENT" || type == "EXPENSE") {
          runningBal += v.amount;
        }
      }
    }

    return double.parse(runningBal.toStringAsFixed(2));
  }

  /// Calculates Bank Closing Balance for a given year
  static double calculateBankClosingBalance({
    required Bank bank,
    required List<Voucher> vouchers,
  }) {
    double currentBal = bank.openingBalance;
    final String bankName = bank.name.trim().toUpperCase();
    for (final v in vouchers) {
      if (v.isDeleted == 1 || v.status != "Active") continue;
      if (v.depositedIn.trim().toUpperCase() == bankName) {
        final String type = v.type.trim().toUpperCase();
        if (type == "RECEIPT") {
          currentBal += v.amount;
        } else if (type == "PAYMENT" || type == "EXPENSE") {
          currentBal -= v.amount;
        }
      }
    }
    return double.parse(currentBal.toStringAsFixed(2));
  }

  /// Builds Bill-by-Bill Unsettled Credit Invoices list from a year's transactions
  static List<Map<String, dynamic>> buildPendingInvoices({
    required List<Sale> sales,
    required List<Purchase> purchases,
    required List<Voucher> vouchers,
  }) {
    final List<Map<String, dynamic>> pendingInvoices = [];
    final activeVouchers = vouchers.where((v) => v.isDeleted != 1 && v.status == "Active").toList();

    bool voucherMatchesParty(Voucher v, String partyId, String partyName) {
      final cleanId = partyId.trim();
      if (cleanId.isNotEmpty && v.partyId.trim() == cleanId) return true;
      return _sameName(v.partyName, partyName);
    }

    for (final s in sales.where((s) =>
        s.isDeleted != 1 &&
        (s.status.isEmpty || s.status == "Active") &&
        s.paymentMode.trim().toUpperCase() == "CREDIT")) {
      final double billTotal = s.totalAmount;
      double totalSettled = 0.0;
      for (final v in activeVouchers) {
        if (!voucherMatchesParty(v, s.partyId, s.partyName)) continue;
        totalSettled += v.getAllocatedAmount(s.billNo);
      }
      final double remainingDue = billTotal - totalSettled;
      if (remainingDue > 0.01) {
        pendingInvoices.add({
          'billNo': s.billNo,
          'partyId': s.partyId,
          'partyName': s.partyName,
          'date': s.date.toIso8601String(),
          'amount': double.parse(remainingDue.toStringAsFixed(2)),
          'type': 'SALE',
        });
      }
    }

    for (final p in purchases.where((p) => p.isDeleted != 1 && p.paymentMode.trim().toUpperCase() == "CREDIT")) {
      final double billTotal = p.totalAmount;
      double totalSettled = 0.0;
      for (final v in activeVouchers) {
        if (!voucherMatchesParty(v, p.partyId, p.distributorName)) continue;
        totalSettled += v.getAllocatedAmount(p.billNo);
      }
      final double remainingDue = billTotal - totalSettled;
      if (remainingDue > 0.01) {
        pendingInvoices.add({
          'billNo': p.billNo,
          'partyId': p.partyId,
          'partyName': p.distributorName,
          'date': p.date.toIso8601String(),
          'amount': double.parse(remainingDue.toStringAsFixed(2)),
          'type': 'PURCHASE',
        });
      }
    }

    return pendingInvoices;
  }

  /// Pure-Dart Carry Forward Engine (Works for both App Disk and Web In-Memory Vault):
  /// Takes a map of raw JSON strings for `sourceFY` and returns a complete map of raw JSON strings for a brand-new `targetFY`.
  static Map<String, String> computeCarryForwardFromFiles({
    required Map<String, String> sourceFiles,
    required String sourceFY,
    required String targetFY,
    bool filterZeroStock = false,
    bool filterExpired = false,
  }) {
    dynamic loadJson(String name) {
      final raw = sourceFiles[name];
      if (raw == null || raw.trim().isEmpty) return null;
      try {
        return jsonDecode(raw);
      } catch (_) {
        return null;
      }
    }

    final List<Medicine> oldMeds = (loadJson('meds.json') as List?)?.map((e) => Medicine.fromMap(e)).toList() ?? [];
    final List<Party> oldParties = (loadJson('parts.json') as List?)?.map((e) => Party.fromMap(e)).toList() ?? [];
    final List<Sale> oldSales = (loadJson('sales.json') as List?)
            ?.map((e) => Sale.fromMap(e))
            .where((s) => !s.id.startsWith('SESS_') && s.id != 'APP_CONFIG_MASTER' && s.billNo.trim().isNotEmpty)
            .toList() ??
        [];
    final List<Purchase> oldPurc = (loadJson('purc.json') as List?)?.map((e) => Purchase.fromMap(e)).toList() ?? [];
    final List<Voucher> oldVouc = (loadJson('vouc.json') as List?)?.map((e) => Voucher.fromMap(e)).toList() ?? [];
    final List<SaleReturn> oldSaleReturns = (loadJson('s_return.json') as List?)?.map((e) => SaleReturn.fromMap(e)).toList() ?? [];
    final List<PurchaseReturn> oldPurReturns = (loadJson('p_return.json') as List?)?.map((e) => PurchaseReturn.fromMap(e)).toList() ?? [];
    final List<Bank> oldBanks = (loadJson('banks.json') as List?)?.map((e) => Bank.fromMap(e)).toList() ?? [];
    final Map<String, dynamic> oldBatchesRaw = (loadJson('bats.json') is Map) ? Map<String, dynamic>.from(loadJson('bats.json')) : {};

    // STEP 0: Capture pre-rebuild loose stocks and identify items with zero active transactions
    final Map<String, double> preRebuildStocks = {
      for (final m in oldMeds) m.identityKey: m.stock,
    };
    final Set<String> medKeysWithTxns = {};
    void collectTxnMeds(Iterable<dynamic> items) {
      for (final it in items) {
        final String id = (it.medicineID ?? '').toString().trim();
        final String nameU = (it.name ?? '').toString().trim().toUpperCase();
        for (final m in oldMeds) {
          if ((id.isNotEmpty && (m.id.trim() == id || m.identityKey.trim() == id)) ||
              (nameU.isNotEmpty && m.name.trim().toUpperCase() == nameU)) {
            medKeysWithTxns.add(m.identityKey);
            break;
          }
        }
      }
    }
    for (final p in oldPurc.where((e) => e.isDeleted != 1)) {
      collectTxnMeds(p.items);
    }
    for (final s in oldSales.where((e) => e.isDeleted != 1 && (e.status.isEmpty || e.status == "Active"))) {
      collectTxnMeds(s.items);
    }
    for (final sr in oldSaleReturns.where((e) => e.isDeleted != 1 && (e.status.isEmpty || e.status == "Active"))) {
      collectTxnMeds(sr.items);
    }
    for (final pr in oldPurReturns.where((e) => e.isDeleted != 1 && (e.status.isEmpty || e.status == "Active"))) {
      collectTxnMeds(pr.items);
    }

    // Rebuild source year inventory first so every batch closing qty is 100% accurate
    final Map<String, List<BatchInfo>> sourceBatchHistory = {};
    oldBatchesRaw.forEach((medKey, bList) {
      if (bList is List) {
        sourceBatchHistory[medKey] = bList.map((b) => BatchInfo.fromMap(b)).toList();
      }
    });
    // Build Posted Closing Stock (without Pending Challans) for openingQty carry-forward
    // so carried-forward Pending Challans never double-deduct/double-add across FYs!
    InventoryLogicCenter.rebuildAllInventory(
      medicines: oldMeds,
      batchHistory: sourceBatchHistory,
      purchases: oldPurc,
      sales: oldSales,
      saleReturns: oldSaleReturns,
      purchaseReturns: oldPurReturns,
      includePendingChallans: false,
    );

    // Preserve unbatched / zero-batch loose positive stock (e.g. 0.5) when item had NO transactions
    // and NO explicit batch opening/adjustments that would otherwise legitimately zero it out.
    for (final m in oldMeds) {
      final double preStock = preRebuildStocks[m.identityKey] ?? 0.0;
      if (preStock > 0 && m.stock <= 0 && !medKeysWithTxns.contains(m.identityKey)) {
        final batches = sourceBatchHistory[m.identityKey] ?? [];
        final bool hasExplicitBatchHistory = batches.any((b) => b.openingQty != 0.0 || b.adjustmentQty != 0.0);
        if (!hasExplicitBatchHistory) {
          m.stock = preStock;
        }
      }
    }

    // 1. CALCULATE NEW PARTY OPENING BALANCES (Includes Sales, Purchases, Returns & Vouchers)
    final int nowTs = DateTime.now().millisecondsSinceEpoch;
    final List<Party> newParties = oldParties.map((p) {
      p.opBal = calculatePartyClosingBalance(
        party: p,
        sales: oldSales,
        purchases: oldPurc,
        saleReturns: oldSaleReturns,
        purchaseReturns: oldPurReturns,
        vouchers: oldVouc,
      );
      p.updatedAt = nowTs;
      p.version = (p.version < 1 ? 1 : p.version) + 1;
      return p;
    }).toList();

    // 2. BANK CLOSING TO OPENING BALANCE
    final List<Bank> newBanks = oldBanks.map((b) {
      b.openingBalance = calculateBankClosingBalance(bank: b, vouchers: oldVouc);
      return b;
    }).toList();

    // 3. BILL-BY-BILL OUTSTANDING (pending_invoices.json)
    final List<Map<String, dynamic>> pendingInvoices = buildPendingInvoices(
      sales: oldSales,
      purchases: oldPurc,
      vouchers: oldVouc,
    );

    // 4. PENDING CHALLANS CARRY-FORWARD
    final List<SaleChallan> oldSaleChallans = (loadJson('s_challan.json') as List?)?.map((e) => SaleChallan.fromMap(e)).toList() ?? [];
    final List<PurchaseChallan> oldPurChallans = (loadJson('p_challan.json') as List?)?.map((e) => PurchaseChallan.fromMap(e)).toList() ?? [];
    final String cleanSourceFy = normalizeFyString(sourceFY);
    final String cleanTargetFy = normalizeFyString(targetFY);
    final List<SaleChallan> pendingSaleChallans = oldSaleChallans
        .where((c) => c.isDeleted != 1 && c.status == "Pending" && (cleanTargetFy.isEmpty || !isFutureFyRecord(c.effectiveOriginalFy, cleanTargetFy)))
        .map((c) {
          final copy = SaleChallan.fromMap(c.toMap());
          if (copy.originalFy.trim().isEmpty) {
            copy.originalFy = copy.effectiveOriginalFy.isNotEmpty ? copy.effectiveOriginalFy : cleanSourceFy;
          }
          return copy;
        })
        .toList();
    final List<PurchaseChallan> pendingPurChallans = oldPurChallans
        .where((c) => c.isDeleted != 1 && c.status == "Pending" && (cleanTargetFy.isEmpty || !isFutureFyRecord(c.effectiveOriginalFy, cleanTargetFy)))
        .map((c) {
          final copy = PurchaseChallan.fromMap(c.toMap());
          if (copy.originalFy.trim().isEmpty) {
            copy.originalFy = copy.effectiveOriginalFy.isNotEmpty ? copy.effectiveOriginalFy : cleanSourceFy;
          }
          return copy;
        })
        .toList();

    // 5. BATCH HISTORY CARRY-FORWARD (Closing qty -> New Opening qty)
    final Map<String, dynamic> correctedBatches = {};
    final DateTime today = DateTime.now();

    sourceBatchHistory.forEach((medKey, batches) {
      // Offset any negative batch deficits against positive batches of the same medicine
      // so split batches (e.g. +1.5 and -1.0 -> net 0.5) do not inflate closing stock.
      double negDeficit = 0.0;
      for (final bObj in batches) {
        if (bObj.qty < 0) {
          negDeficit += (-bObj.qty);
          bObj.qty = 0.0;
        }
      }
      if (negDeficit > 0) {
        for (final bObj in batches) {
          if (bObj.qty > 0 && negDeficit > 0) {
            final double take = bObj.qty >= negDeficit ? negDeficit : bObj.qty;
            bObj.qty -= take;
            negDeficit -= take;
          }
        }
      }
      final List<Map<String, dynamic>> processedBatches = [];
      for (final bObj in batches) {
        if (bObj.qty < 0) bObj.qty = 0;

        if (filterZeroStock && bObj.qty <= 0) {
          continue;
        }

        if (filterExpired && !ExpiryMaster.isNonExpiryValue(bObj.exp)) {
          try {
            final String cleanExp = bObj.exp.trim().replaceAll('-', '/');
            final List<String> parts = cleanExp.split('/');
            if (parts.length == 2) {
              final int m = int.parse(parts[0]);
              int y = int.parse(parts[1]);
              if (y < 100) y += 2000;
              final DateTime lastDay = DateTime(y, m + 1, 0, 23, 59, 59);
              if (lastDay.isBefore(today)) {
                continue;
              }
            }
          } catch (_) {}
        }

        bObj.openingQty = bObj.qty;
        bObj.adjustmentQty = 0;
        if (bObj.openingQty > 0) {
          bObj.openingSourceFY = sourceFY;
          bObj.openingDate = AppDateLogic.getFYStart(targetFY).toIso8601String();
        } else {
          bObj.openingSourceFY = "";
          bObj.openingDate = "";
        }
        processedBatches.add(bObj.toMap());
      }

      if (processedBatches.isNotEmpty) {
        correctedBatches[medKey] = processedBatches;
      }
    });

    // 6. MEDICINE STOCK SYNC WITH CARRIED BATCHES (Preserves Loose Stock & Synthesizes Non-Expiry Batch)
    final List<Map<String, dynamic>> correctedMeds = oldMeds.map((m) {
      final String key = m.identityKey;
      double totalStock = 0.0;
      if (correctedBatches.containsKey(key)) {
        final List<dynamic> bList = correctedBatches[key];
        for (final b in bList) {
          totalStock += ((b['qty'] as num?)?.toDouble() ?? 0.0);
        }
        m.stock = totalStock >= 0 ? totalStock : 0.0;
      } else {
        final bool hadSourceBatches = sourceBatchHistory.containsKey(key) && sourceBatchHistory[key]!.isNotEmpty;
        // Any positive stock (e.g. 0.5) is NON-ZERO and must be preserved even when filterZeroStock == true!
        if (m.stock > 0 && (!hadSourceBatches || !medKeysWithTxns.contains(key))) {
          final BatchInfo openingBatch = BatchInfo(
            batch: "OPENING",
            exp: "N/A",
            packing: m.packing,
            mrp: m.mrp,
            rate: m.purRate > 0 ? m.purRate : m.rateA,
            qty: m.stock,
            openingQty: m.stock,
            adjustmentQty: 0,
            purRate: m.purRate,
            rateA: m.rateA > 0 ? m.rateA : m.mrp,
            rateB: m.rateB,
            rateC: m.rateC,
            openingSourceFY: sourceFY,
            openingDate: AppDateLogic.getFYStart(targetFY).toIso8601String(),
          );
          correctedBatches[key] = [openingBatch.toMap()];
        } else if (hadSourceBatches) {
          m.stock = 0.0;
        } else if (filterZeroStock && m.stock <= 0) {
          m.stock = 0.0;
        }
      }
      return m.toMap();
    }).toList();

    // 6B. Apply carried-forward Pending Challans to targetFY live stock (keeping openingQty == sourceFY Posted Closing)
    final List<Medicine> liveTargetMeds = correctedMeds
        .map((m) => Medicine.fromMap(Map<String, dynamic>.from(m)))
        .toList();
    final Map<String, List<BatchInfo>> liveTargetBatches = {};
    correctedBatches.forEach((k, v) {
      if (v is List) {
        liveTargetBatches[k] = v
            .map((b) => BatchInfo.fromMap(Map<String, dynamic>.from(b as Map)))
            .toList();
      }
    });
    InventoryLogicCenter.rebuildAllInventory(
      medicines: liveTargetMeds,
      batchHistory: liveTargetBatches,
      purchases: const [],
      sales: const [],
      saleReturns: const [],
      purchaseReturns: const [],
      saleChallans: pendingSaleChallans,
      purchaseChallans: pendingPurChallans,
      includePendingChallans: true,
    );
    final List<Map<String, dynamic>> finalTargetMeds = liveTargetMeds.map((m) => m.toMap()).toList();
    final Map<String, dynamic> finalTargetBatches = liveTargetBatches.map(
      (k, v) => MapEntry(k, v.map((b) => b.toMap()).toList()),
    );

    // 7. RESET NUMBERING SERIES TO START AT #1 FOR NEW FINANCIAL YEAR
    final List<NumberingSeries> oldSeries = (loadJson('series.json') as List?)?.map((e) => NumberingSeries.fromMap(e)).toList() ?? [];
    final List<Map<String, dynamic>> resetSeries = oldSeries.map((s) {
      s.startNumber = 1;
      return s.toMap();
    }).toList();

    final Map<String, String> targetFiles = {
      'meds.json': jsonEncode(finalTargetMeds),
      'parts.json': jsonEncode(newParties.map((e) => e.toMap()).toList()),
      'banks.json': jsonEncode(newBanks.map((e) => e.toMap()).toList()),
      'bats.json': jsonEncode(finalTargetBatches),
      'pending_invoices.json': jsonEncode(pendingInvoices),
      's_challan.json': jsonEncode(pendingSaleChallans.map((e) => e.toMap()).toList()),
      'p_challan.json': jsonEncode(pendingPurChallans.map((e) => e.toMap()).toList()),
      'routs.json': jsonEncode(loadJson('routs.json') ?? []),
      'comps.json': jsonEncode(loadJson('comps.json') ?? []),
      'salts.json': jsonEncode(loadJson('salts.json') ?? []),
      'dtypes.json': jsonEncode(loadJson('dtypes.json') ?? []),
      'series.json': jsonEncode(resetSeries),
      'config.json': jsonEncode(loadJson('config.json') ?? {}),
      // Fresh empty transaction registers for the new Financial Year
      'sales.json': jsonEncode([]),
      'purc.json': jsonEncode([]),
      'vouc.json': jsonEncode([]),
      's_return.json': jsonEncode([]),
      'p_return.json': jsonEncode([]),
      'gst_sessions.json': jsonEncode([]),
      'cheques.json': jsonEncode([]),
      'shortage.json': jsonEncode([]),
      'logs.json': jsonEncode([
        LogEntry(
          id: DateTime.now().millisecondsSinceEpoch.toString(),
          action: 'SYSTEM',
          details: 'New Financial Year $targetFY initialized from $sourceFY. Opening balances, stock & pending challans carried forward.',
          time: DateTime.now(),
        ).toMap(),
      ]),
    };

    return targetFiles;
  }

  /// Pure-Dart Multi-Year Cascade Step (Marg ERP Back-Year Edit -> Next Year Auto-Heal):
  /// Rebuilds `prevFiles` stock/balances, cascades closing balances into `targetFiles` opening balances
  /// while preserving `targetFiles` own transactions and new batches, and rebuilds `targetFiles` live stock!
  /// LWW- and tombstone-safe Pending Sale Challan carry-forward/reconciliation between `prevChallans` (back FY)
  /// and `targetChallans` (newer FY).
  /// - Never resurrects a challan deleted in targetFY (`isDeletedInTarget`).
  /// - Never downgrades a challan already converted to "Billed" in targetFY unless prevFY has a strictly newer
  ///   version/timestamp (e.g. edited or reverted-to-Pending after Bill delete).
  /// - Syncs newer "Pending" revisions/recoveries from prevFY even if the ID already exists in targetFY.
  /// - Syncs newer "Billed"/deleted status from prevFY onto an already-carried older "Pending" copy in targetFY
  ///   so it cannot be double-billed.
  static List<SaleChallan> reconcileCarryForwardSaleChallans({
    required List<SaleChallan> prevChallans,
    required List<SaleChallan> targetChallans,
    bool Function(SaleChallan)? isDeletedInTarget,
    String? prevFY,
    String? targetFY,
  }) {
    final String cleanPrevFy = normalizeFyString(prevFY ?? '');
    final String cleanTargetFy = normalizeFyString(targetFY ?? '');
    final List<SaleChallan> out = targetChallans
        .where((e) => cleanTargetFy.isEmpty || !isFutureFyRecord(e.effectiveOriginalFy, cleanTargetFy))
        .map((e) => SaleChallan.fromMap(e.toMap()))
        .toList();
    int findMatch(SaleChallan sc) {
      final cleanId = sc.id.trim();
      final cleanBill = sc.billNo.trim().toUpperCase();
      return out.indexWhere((t) =>
          (cleanId.isNotEmpty && t.id.trim() == cleanId) ||
          ((cleanId.isEmpty || t.id.trim().isEmpty) &&
              cleanBill.isNotEmpty &&
              t.billNo.trim().toUpperCase() == cleanBill));
    }

    for (final sc in prevChallans) {
      if (cleanTargetFy.isNotEmpty && isFutureFyRecord(sc.effectiveOriginalFy, cleanTargetFy)) {
        continue;
      }
      final int idx = findMatch(sc);
      final bool prevIsPending = sc.isDeleted != 1 && sc.status == "Pending";
      final bool targetBlocked = isDeletedInTarget?.call(sc) ?? false;

      SaleChallan stampedCopy(SaleChallan src, [SaleChallan? existing]) {
        final copy = SaleChallan.fromMap(src.toMap());
        if (copy.originalFy.trim().isEmpty) {
          copy.originalFy = copy.effectiveOriginalFy.isNotEmpty ? copy.effectiveOriginalFy : cleanPrevFy;
        }
        if (existing != null && existing.status == "Billed" && copy.billedInvoiceNo.isEmpty && existing.billedInvoiceNo.isNotEmpty) {
          copy.billedInFy = existing.billedInFy;
          copy.billedInvoiceId = existing.billedInvoiceId;
          copy.billedInvoiceNo = existing.billedInvoiceNo;
          copy.billedDate = existing.billedDate;
        }
        return copy;
      }
      if (prevIsPending) {
        if (targetBlocked) {
          if (idx != -1) out.removeAt(idx);
          continue;
        }
        if (idx == -1) {
          out.add(stampedCopy(sc));
        } else {
          final existing = out[idx];
          final bool existingNewerBilled = existing.status == "Billed" &&
              (existing.version > sc.version ||
                  (existing.version == sc.version && existing.updatedAt >= sc.updatedAt));
          if (existingNewerBilled) continue;

          final bool prevStrictlyNewer = sc.version > existing.version ||
              (sc.version == existing.version && sc.updatedAt > existing.updatedAt);
          if (prevStrictlyNewer) {
            out[idx] = stampedCopy(sc, existing);
          }
        }
      } else if (idx != -1) {
        final existing = out[idx];
        final bool prevStrictlyNewer = sc.version > existing.version ||
            (sc.version == existing.version && sc.updatedAt > existing.updatedAt);
        if (existing.status == "Pending" && prevStrictlyNewer) {
          if (sc.isDeleted == 1 || sc.status == "Cancelled") {
            out.removeAt(idx);
          } else if (sc.status == "Billed") {
            out[idx] = stampedCopy(sc, existing);
          }
        }
      }
    }
    return out;
  }

  /// LWW- and tombstone-safe Pending Purchase Challan carry-forward/reconciliation between `prevChallans`
  /// and `targetChallans`. Mirrors Sale Challan isolation while respecting composite `internalNo` + `partyId` + `billNo`.
  static List<PurchaseChallan> reconcileCarryForwardPurchaseChallans({
    required List<PurchaseChallan> prevChallans,
    required List<PurchaseChallan> targetChallans,
    bool Function(PurchaseChallan)? isDeletedInTarget,
    String? prevFY,
    String? targetFY,
  }) {
    final String cleanPrevFy = normalizeFyString(prevFY ?? '');
    final String cleanTargetFy = normalizeFyString(targetFY ?? '');
    final List<PurchaseChallan> out = targetChallans
        .where((e) => cleanTargetFy.isEmpty || !isFutureFyRecord(e.effectiveOriginalFy, cleanTargetFy))
        .map((e) => PurchaseChallan.fromMap(e.toMap()))
        .toList();
    int findMatch(PurchaseChallan pc) {
      final cleanId = pc.id.trim();
      final cleanInt = pc.internalNo.trim().toUpperCase();
      final cleanParty = pc.partyId.trim().toUpperCase();
      final cleanBill = pc.billNo.trim();
      return out.indexWhere((t) {
        if (cleanId.isNotEmpty && t.id.trim() == cleanId) return true;
        if ((cleanId.isEmpty || t.id.trim().isEmpty) &&
            cleanInt.isNotEmpty &&
            t.internalNo.trim().toUpperCase() == cleanInt) {
          if (cleanParty.isNotEmpty && cleanBill.isNotEmpty && t.partyId.trim().isNotEmpty && t.billNo.trim().isNotEmpty) {
            return t.partyId.trim().toUpperCase() == cleanParty && t.billNo.trim() == cleanBill;
          }
          return true;
        }
        return false;
      });
    }

    for (final pc in prevChallans) {
      if (cleanTargetFy.isNotEmpty && isFutureFyRecord(pc.effectiveOriginalFy, cleanTargetFy)) {
        continue;
      }
      final int idx = findMatch(pc);
      final bool prevIsPending = pc.isDeleted != 1 && pc.status == "Pending";
      final bool targetBlocked = isDeletedInTarget?.call(pc) ?? false;

      PurchaseChallan stampedCopy(PurchaseChallan src, [PurchaseChallan? existing]) {
        final copy = PurchaseChallan.fromMap(src.toMap());
        if (copy.originalFy.trim().isEmpty) {
          copy.originalFy = copy.effectiveOriginalFy.isNotEmpty ? copy.effectiveOriginalFy : cleanPrevFy;
        }
        if (existing != null && existing.status == "Billed" && copy.billedInvoiceNo.isEmpty && existing.billedInvoiceNo.isNotEmpty) {
          copy.billedInFy = existing.billedInFy;
          copy.billedInvoiceId = existing.billedInvoiceId;
          copy.billedInvoiceNo = existing.billedInvoiceNo;
          copy.billedDate = existing.billedDate;
        }
        return copy;
      }
      if (prevIsPending) {
        if (targetBlocked) {
          if (idx != -1) out.removeAt(idx);
          continue;
        }
        if (idx == -1) {
          out.add(stampedCopy(pc));
        } else {
          final existing = out[idx];
          final bool existingNewerBilled = existing.status == "Billed" &&
              (existing.version > pc.version ||
                  (existing.version == pc.version && existing.updatedAt >= pc.updatedAt));
          if (existingNewerBilled) continue;

          final bool prevStrictlyNewer = pc.version > existing.version ||
              (pc.version == existing.version && pc.updatedAt > existing.updatedAt);
          if (prevStrictlyNewer) {
            out[idx] = stampedCopy(pc, existing);
          }
        }
      } else if (idx != -1) {
        final existing = out[idx];
        final bool prevStrictlyNewer = pc.version > existing.version ||
            (pc.version == existing.version && pc.updatedAt > existing.updatedAt);
        if (existing.status == "Pending" && prevStrictlyNewer) {
          if (pc.isDeleted == 1 || pc.status == "Cancelled") {
            out.removeAt(idx);
          } else if (pc.status == "Billed") {
            out[idx] = stampedCopy(pc, existing);
          }
        }
      }
    }
    return out;
  }

  /// Challan-only single-step carry-forward (NEVER touches Opening Balances, Batches, Parties, Banks, or Stock).
  static ({String sChallanJson, String pChallanJson, bool sChanged, bool pChanged}) cascadePendingChallansOnlyStep({
    required Map<String, String> prevFiles,
    required Map<String, String> targetFiles,
    bool Function(SaleChallan)? isSaleChallanDeletedInTarget,
    bool Function(PurchaseChallan)? isPurchaseChallanDeletedInTarget,
    String? prevFY,
    String? targetFY,
  }) {
    dynamic decodeMapJson(Map<String, String> map, String key) {
      try {
        final raw = map[key];
        if (raw == null || raw.trim().isEmpty) return null;
        return jsonDecode(raw);
      } catch (_) {
        return null;
      }
    }

    final prevSc = (decodeMapJson(prevFiles, 's_challan.json') as List?)
            ?.map((e) => SaleChallan.fromMap(Map<String, dynamic>.from(e as Map)))
            .toList() ??
        [];
    final targetSc = (decodeMapJson(targetFiles, 's_challan.json') as List?)
            ?.map((e) => SaleChallan.fromMap(Map<String, dynamic>.from(e as Map)))
            .toList() ??
        [];
    final reconciledSc = reconcileCarryForwardSaleChallans(
      prevChallans: prevSc,
      targetChallans: targetSc,
      isDeletedInTarget: isSaleChallanDeletedInTarget,
      prevFY: prevFY,
      targetFY: targetFY,
    );
    final String newScJson = jsonEncode(reconciledSc.map((e) => e.toMap()).toList());
    final bool sChanged = newScJson != (targetFiles['s_challan.json'] ?? '');

    final prevPc = (decodeMapJson(prevFiles, 'p_challan.json') as List?)
            ?.map((e) => PurchaseChallan.fromMap(Map<String, dynamic>.from(e as Map)))
            .toList() ??
        [];
    final targetPc = (decodeMapJson(targetFiles, 'p_challan.json') as List?)
            ?.map((e) => PurchaseChallan.fromMap(Map<String, dynamic>.from(e as Map)))
            .toList() ??
        [];
    final reconciledPc = reconcileCarryForwardPurchaseChallans(
      prevChallans: prevPc,
      targetChallans: targetPc,
      isDeletedInTarget: isPurchaseChallanDeletedInTarget,
      prevFY: prevFY,
      targetFY: targetFY,
    );
    final String newPcJson = jsonEncode(reconciledPc.map((e) => e.toMap()).toList());
    final bool pChanged = newPcJson != (targetFiles['p_challan.json'] ?? '');

    return (
      sChallanJson: newScJson,
      pChallanJson: newPcJson,
      sChanged: sChanged,
      pChanged: pChanged,
    );
  }

  static ({Map<String, String> healedPrevFiles, Map<String, String> healedTargetFiles}) cascadeSingleYearStep({
    required Map<String, String> prevFiles,
    required Map<String, String> targetFiles,
    required String prevFY,
    required String targetFY,
    bool Function(SaleChallan)? isSaleChallanDeletedInTarget,
    bool Function(PurchaseChallan)? isPurchaseChallanDeletedInTarget,
  }) {
    dynamic loadMapJson(Map<String, String> map, String name) {
      final raw = map[name];
      if (raw == null || raw.trim().isEmpty) return null;
      try {
        return jsonDecode(raw);
      } catch (_) {
        return null;
      }
    }

    final Map<String, String> outPrev = Map<String, String>.from(prevFiles);
    final Map<String, String> outTarget = Map<String, String>.from(targetFiles);

    // 1. Parse Previous Year
    final List<Medicine> prevMeds = (loadMapJson(outPrev, 'meds.json') as List?)?.map((e) => Medicine.fromMap(e)).toList() ?? [];
    final List<Party> prevParties = (loadMapJson(outPrev, 'parts.json') as List?)?.map((e) => Party.fromMap(e)).toList() ?? [];
    final List<Sale> prevSales = (loadMapJson(outPrev, 'sales.json') as List?)
            ?.map((e) => Sale.fromMap(e))
            .where((s) => !s.id.startsWith('SESS_') && s.id != 'APP_CONFIG_MASTER' && s.billNo.trim().isNotEmpty)
            .toList() ??
        [];
    final List<Purchase> prevPurc = (loadMapJson(outPrev, 'purc.json') as List?)?.map((e) => Purchase.fromMap(e)).toList() ?? [];
    final List<Voucher> prevVouc = (loadMapJson(outPrev, 'vouc.json') as List?)?.map((e) => Voucher.fromMap(e)).toList() ?? [];
    final List<SaleReturn> prevSaleReturns = (loadMapJson(outPrev, 's_return.json') as List?)?.map((e) => SaleReturn.fromMap(e)).toList() ?? [];
    final List<PurchaseReturn> prevPurReturns = (loadMapJson(outPrev, 'p_return.json') as List?)?.map((e) => PurchaseReturn.fromMap(e)).toList() ?? [];
    final List<Bank> prevBanks = (loadMapJson(outPrev, 'banks.json') as List?)?.map((e) => Bank.fromMap(e)).toList() ?? [];
    final Map<String, dynamic> prevBatchesRaw = (loadMapJson(outPrev, 'bats.json') is Map)
        ? Map<String, dynamic>.from(loadMapJson(outPrev, 'bats.json'))
        : {};

    final Map<String, List<BatchInfo>> prevBatchHistory = {};
    prevBatchesRaw.forEach((medKey, bList) {
      if (bList is List) {
        prevBatchHistory[medKey] = bList.map((b) => BatchInfo.fromMap(b)).toList();
      }
    });

    final List<SaleChallan> prevSaleChallans = (loadMapJson(outPrev, 's_challan.json') as List?)?.map((e) => SaleChallan.fromMap(e)).toList() ?? [];
    final List<PurchaseChallan> prevPurChallans = (loadMapJson(outPrev, 'p_challan.json') as List?)?.map((e) => PurchaseChallan.fromMap(e)).toList() ?? [];

    // Rebuild Previous Year Posted Closing Stock (excluding Pending Challans) for targetFY openingQty carry-forward
    InventoryLogicCenter.rebuildAllInventory(
      medicines: prevMeds,
      batchHistory: prevBatchHistory,
      purchases: prevPurc,
      sales: prevSales,
      saleReturns: prevSaleReturns,
      purchaseReturns: prevPurReturns,
      includePendingChallans: false,
    );
    final List<Medicine> postedPrevMeds = prevMeds.map((m) => Medicine.fromMap(m.toMap())).toList();
    final Map<String, List<BatchInfo>> postedPrevBatchHistory = prevBatchHistory.map(
      (k, v) => MapEntry(k, v.map((b) => BatchInfo.fromMap(b.toMap())).toList()),
    );

    // Also rebuild prevFY with Pending Challans so outPrev stores accurate Live Stock
    InventoryLogicCenter.rebuildAllInventory(
      medicines: prevMeds,
      batchHistory: prevBatchHistory,
      purchases: prevPurc,
      sales: prevSales,
      saleReturns: prevSaleReturns,
      purchaseReturns: prevPurReturns,
      saleChallans: prevSaleChallans,
      purchaseChallans: prevPurChallans,
      includePendingChallans: true,
    );

    outPrev['meds.json'] = jsonEncode(prevMeds.map((e) => e.toMap()).toList());
    outPrev['bats.json'] = jsonEncode(
      prevBatchHistory.map((k, v) => MapEntry(k, v.map((b) => b.toMap()).toList())),
    );

    // 2. Parse Target Year
    final List<Medicine> targetMeds = (loadMapJson(outTarget, 'meds.json') as List?)?.map((e) => Medicine.fromMap(e)).toList() ?? [];
    final List<Party> targetParties = (loadMapJson(outTarget, 'parts.json') as List?)?.map((e) => Party.fromMap(e)).toList() ?? [];
    final List<Bank> targetBanks = (loadMapJson(outTarget, 'banks.json') as List?)?.map((e) => Bank.fromMap(e)).toList() ?? [];
    final List<Sale> targetSales = (loadMapJson(outTarget, 'sales.json') as List?)
            ?.map((e) => Sale.fromMap(e))
            .where((s) => !s.id.startsWith('SESS_') && s.id != 'APP_CONFIG_MASTER' && s.billNo.trim().isNotEmpty)
            .toList() ??
        [];
    final List<Purchase> targetPurc = (loadMapJson(outTarget, 'purc.json') as List?)?.map((e) => Purchase.fromMap(e)).toList() ?? [];
    final List<SaleReturn> targetSaleReturns = (loadMapJson(outTarget, 's_return.json') as List?)?.map((e) => SaleReturn.fromMap(e)).toList() ?? [];
    final List<PurchaseReturn> targetPurReturns = (loadMapJson(outTarget, 'p_return.json') as List?)?.map((e) => PurchaseReturn.fromMap(e)).toList() ?? [];
    final Map<String, dynamic> targetBatchesRaw = (loadMapJson(outTarget, 'bats.json') is Map)
        ? Map<String, dynamic>.from(loadMapJson(outTarget, 'bats.json'))
        : {};

    final Map<String, List<BatchInfo>> targetBatchHistory = {};
    targetBatchesRaw.forEach((medKey, bList) {
      if (bList is List) {
        targetBatchHistory[medKey] = bList.map((b) => BatchInfo.fromMap(b)).toList();
      }
    });

    // 3. Re-calculate Party Closing Balances from prevFY -> targetFY opBal
    final Set<String> prevPartyIds = prevParties.map((p) => p.id.trim()).where((s) => s.isNotEmpty).toSet();
    final Set<String> prevPartyNames = prevParties.map((p) => p.name.trim().toUpperCase()).where((s) => s.isNotEmpty).toSet();
    bool prevPartiesHealed = false;
    for (final tp in targetParties) {
      final String tId = tp.id.trim();
      final String tName = tp.name.trim().toUpperCase();
      if ((tId.isNotEmpty && prevPartyIds.contains(tId)) || (tName.isNotEmpty && prevPartyNames.contains(tName))) {
        continue;
      }
      final bool hasPrevActivity =
          prevSales.any((s) => s.isDeleted != 1 && ((tId.isNotEmpty && s.partyId.trim() == tId) || _sameName(s.partyName, tName))) ||
          prevPurc.any((p) => p.isDeleted != 1 && ((tId.isNotEmpty && p.partyId.trim() == tId) || _sameName(p.distributorName, tName))) ||
          prevSaleReturns.any((r) => r.isDeleted != 1 && _sameName(r.partyName, tName)) ||
          prevPurReturns.any((r) => r.isDeleted != 1 && _sameName(r.distributorName, tName)) ||
          prevVouc.any((v) => v.isDeleted != 1 && ((tId.isNotEmpty && v.partyId.trim() == tId) || _sameName(v.partyName, tName)));
      if (hasPrevActivity) {
        final seeded = Party.fromMap(tp.toMap());
        seeded.opBal = 0.0;
        prevParties.add(seeded);
        if (tId.isNotEmpty) prevPartyIds.add(tId);
        if (tName.isNotEmpty) prevPartyNames.add(tName);
        prevPartiesHealed = true;
      }
    }
    if (prevPartiesHealed) {
      outPrev['parts.json'] = jsonEncode(prevParties.map((e) => e.toMap()).toList());
    }

    final Map<String, double> recalculatedPartyBalsById = {};
    final Map<String, double> recalculatedPartyBalsByName = {};
    for (final p in prevParties) {
      if (p.name.trim().toUpperCase() == "CASH") continue;
      final double closingBal = calculatePartyClosingBalance(
        party: p,
        sales: prevSales,
        purchases: prevPurc,
        saleReturns: prevSaleReturns,
        purchaseReturns: prevPurReturns,
        vouchers: prevVouc,
      );
      if (p.id.trim().isNotEmpty) recalculatedPartyBalsById[p.id.trim()] = closingBal;
      recalculatedPartyBalsByName[p.name.trim().toUpperCase()] = closingBal;
    }

    final Set<String> targetPartyIds = targetParties.map((p) => p.id.trim()).toSet();
    final Set<String> targetPartyNames = targetParties.map((p) => p.name.trim().toUpperCase()).toSet();
    final int nowTs = DateTime.now().millisecondsSinceEpoch;
    final List<Party> updatedParties = targetParties.map((p) {
      double? newBal;
      if (recalculatedPartyBalsById.containsKey(p.id.trim())) {
        newBal = recalculatedPartyBalsById[p.id.trim()]!;
      } else if (recalculatedPartyBalsByName.containsKey(p.name.trim().toUpperCase())) {
        newBal = recalculatedPartyBalsByName[p.name.trim().toUpperCase()]!;
      }
      if (newBal != null) {
        if (p.opBal != newBal) {
          p.opBal = newBal;
          p.version = (p.version < 1 ? 1 : p.version) + 1;
          p.updatedAt = nowTs;
        }
      }
      return p;
    }).toList();

    for (final p in prevParties) {
      if (!targetPartyIds.contains(p.id.trim()) && !targetPartyNames.contains(p.name.trim().toUpperCase())) {
        p.opBal = recalculatedPartyBalsById[p.id.trim()] ?? recalculatedPartyBalsByName[p.name.trim().toUpperCase()] ?? p.opBal;
        p.version = (p.version < 1 ? 1 : p.version) + 1;
        p.updatedAt = nowTs;
        updatedParties.add(p);
      }
    }

    // 4. Re-calculate Bank Closing Balances from prevFY -> targetFY openingBalance
    final Map<String, double> recalculatedBankBals = {};
    for (final b in prevBanks) {
      recalculatedBankBals[b.id] = calculateBankClosingBalance(bank: b, vouchers: prevVouc);
      recalculatedBankBals[b.name.trim().toUpperCase()] = recalculatedBankBals[b.id]!;
    }
    final List<Bank> updatedBanks = targetBanks.map((b) {
      double? newBankBal;
      if (recalculatedBankBals.containsKey(b.id)) {
        newBankBal = recalculatedBankBals[b.id]!;
      } else if (recalculatedBankBals.containsKey(b.name.trim().toUpperCase())) {
        newBankBal = recalculatedBankBals[b.name.trim().toUpperCase()]!;
      }
      if (newBankBal != null && b.openingBalance != newBankBal) {
        b.openingBalance = newBankBal;
      }
      return b;
    }).toList();
    final Set<String> targetBankNames = updatedBanks.map((b) => b.name.trim().toUpperCase()).toSet();
    for (final b in prevBanks) {
      if (!targetBankNames.contains(b.name.trim().toUpperCase())) {
        b.openingBalance = recalculatedBankBals[b.id] ?? b.openingBalance;
        updatedBanks.add(b);
      }
    }

    // 5. Cascade Posted Batch Opening Stock (`openingQty`) into targetFY while preserving targetFY new batches & adjustments!
    postedPrevBatchHistory.forEach((medKey, prevBatches) {
      double negDeficit = 0.0;
      for (final pb in prevBatches) {
        if (pb.qty < 0) {
          negDeficit += (-pb.qty);
          pb.qty = 0.0;
        }
      }
      if (negDeficit > 0) {
        for (final pb in prevBatches) {
          if (pb.qty > 0 && negDeficit > 0) {
            final double take = pb.qty >= negDeficit ? negDeficit : pb.qty;
            pb.qty -= take;
            negDeficit -= take;
          }
        }
      }
      final List<BatchInfo> targetList = targetBatchHistory[medKey] ?? [];
      final Set<int> matchedTargetIndices = {};
      for (final pb in prevBatches) {
        final double carriedOpening = pb.qty >= 0 ? pb.qty : 0.0;
        final String cleanBatchNo = pb.batch.trim().toUpperCase();
        final double pbPur = pb.purRate > 0 ? pb.purRate : pb.rate;
        final int idx = InventoryLogicCenter.findMatchingBatchIndex(
          targetList,
          batchNo: cleanBatchNo,
          exp: pb.exp,
          mrp: pb.mrp,
          purRate: pbPur,
          exactEmptyBatchLot: true,
        );
        final String targetFyStartIso = AppDateLogic.getFYStart(targetFY).toIso8601String();
        if (idx != -1) {
          matchedTargetIndices.add(idx);
          if (targetList[idx].openingQty != carriedOpening) {
            targetList[idx].openingQty = carriedOpening;
            targetList[idx].openingSourceFY = carriedOpening > 0 ? prevFY : "";
            targetList[idx].openingDate = carriedOpening > 0 ? targetFyStartIso : "";
            targetList[idx].version = (targetList[idx].version < 1 ? 1 : targetList[idx].version) + 1;
            targetList[idx].updatedAt = nowTs;
          } else if (carriedOpening > 0 && targetList[idx].openingSourceFY.isEmpty) {
            targetList[idx].openingSourceFY = prevFY;
            targetList[idx].openingDate = targetFyStartIso;
          }
        } else {
          final BatchInfo carriedCopy = BatchInfo.fromMap(pb.toMap());
          carriedCopy.openingQty = carriedOpening;
          carriedCopy.qty = carriedOpening;
          carriedCopy.adjustmentQty = 0;
          carriedCopy.adjustmentHistory = [];
          carriedCopy.openingSourceFY = carriedOpening > 0 ? prevFY : "";
          carriedCopy.openingDate = carriedOpening > 0 ? targetFyStartIso : "";
          carriedCopy.version = (carriedCopy.version < 1 ? 1 : carriedCopy.version) + 1;
          carriedCopy.updatedAt = nowTs;
          targetList.add(carriedCopy);
          matchedTargetIndices.add(targetList.length - 1);
        }
      }
      // If a batch existed in targetList with openingQty > 0 from an old carry-forward
      // but was deleted from prevBatches in prevFY, clear its stale openingQty.
      for (int ti = 0; ti < targetList.length; ti++) {
        if (!matchedTargetIndices.contains(ti) && targetList[ti].openingQty != 0.0) {
          if (prevBatches.isNotEmpty || targetList[ti].batch.trim().toUpperCase() != "OPENING") {
            targetList[ti].openingQty = 0.0;
            targetList[ti].openingSourceFY = "";
            targetList[ti].openingDate = "";
            targetList[ti].version = (targetList[ti].version < 1 ? 1 : targetList[ti].version) + 1;
            targetList[ti].updatedAt = nowTs;
          }
        }
      }
      if (targetList.isNotEmpty) {
        targetBatchHistory[medKey] = targetList;
      }
    });

    // Ensure any missing Medicines from prevFY are present in targetMeds
    final Set<String> targetMedKeys = targetMeds.map((m) => m.identityKey).toSet();
    final List<Medicine> updatedMeds = List<Medicine>.from(targetMeds);
    final Map<String, double> prevMedStocks = {for (final m in updatedMeds) m.identityKey: m.stock};
    for (final pm in postedPrevMeds) {
      if (!targetMedKeys.contains(pm.identityKey)) {
        final clonedMed = Medicine.fromMap(pm.toMap());
        clonedMed.version = (clonedMed.version < 1 ? 1 : clonedMed.version) + 1;
        clonedMed.updatedAt = nowTs;
        updatedMeds.add(clonedMed);
      }
      final prevList = postedPrevBatchHistory[pm.identityKey];
      if (pm.stock > 0 && (prevList == null || prevList.isEmpty)) {
        final targetList = targetBatchHistory.putIfAbsent(pm.identityKey, () => []);
        final int opIdx = targetList.indexWhere((b) => b.batch.trim().toUpperCase() == "OPENING");
        final bool hasNonBatchOpening = targetList.any((b) => b.batch.trim().isEmpty && b.openingQty > 0);
        if (opIdx == -1 && !hasNonBatchOpening) {
          targetList.add(BatchInfo(
            batch: "OPENING",
            exp: "N/A",
            packing: pm.packing,
            mrp: pm.mrp,
            rate: pm.purRate > 0 ? pm.purRate : pm.rateA,
            qty: pm.stock,
            openingQty: pm.stock,
            adjustmentQty: 0,
            purRate: pm.purRate,
            rateA: pm.rateA > 0 ? pm.rateA : pm.mrp,
            rateB: pm.rateB,
            rateC: pm.rateC,
            openingSourceFY: prevFY,
            openingDate: AppDateLogic.getFYStart(targetFY).toIso8601String(),
            version: 1,
            updatedAt: nowTs,
          ));
        } else if (opIdx != -1 && targetList[opIdx].openingQty != pm.stock) {
          targetList[opIdx].openingQty = pm.stock;
          targetList[opIdx].openingSourceFY = prevFY;
          targetList[opIdx].openingDate = AppDateLogic.getFYStart(targetFY).toIso8601String();
          targetList[opIdx].version = (targetList[opIdx].version < 1 ? 1 : targetList[opIdx].version) + 1;
          targetList[opIdx].updatedAt = nowTs;
        }
      }
    }

    // 6A. Carry Forward / Reconcile Pending Challans BEFORE targetFY live stock rebuild
    final List<SaleChallan> rawTargetSaleChallans = (loadMapJson(outTarget, 's_challan.json') as List?)?.map((e) => SaleChallan.fromMap(e)).toList() ?? [];
    final List<SaleChallan> targetSaleChallans = reconcileCarryForwardSaleChallans(
      prevChallans: prevSaleChallans,
      targetChallans: rawTargetSaleChallans,
      isDeletedInTarget: isSaleChallanDeletedInTarget,
      prevFY: prevFY,
      targetFY: targetFY,
    );

    final List<PurchaseChallan> rawTargetPurChallans = (loadMapJson(outTarget, 'p_challan.json') as List?)?.map((e) => PurchaseChallan.fromMap(e)).toList() ?? [];
    final List<PurchaseChallan> targetPurChallans = reconcileCarryForwardPurchaseChallans(
      prevChallans: prevPurChallans,
      targetChallans: rawTargetPurChallans,
      isDeletedInTarget: isPurchaseChallanDeletedInTarget,
      prevFY: prevFY,
      targetFY: targetFY,
    );

    // 6B. CRITICAL MARG STEP: Rebuild targetFY Live Inventory (`newOpeningQty + targetFY_Purc - targetFY_Sales + Returns + Pending Challans`)!
    InventoryLogicCenter.rebuildAllInventory(
      medicines: updatedMeds,
      batchHistory: targetBatchHistory,
      purchases: targetPurc,
      sales: targetSales,
      saleReturns: targetSaleReturns,
      purchaseReturns: targetPurReturns,
      saleChallans: targetSaleChallans,
      purchaseChallans: targetPurChallans,
      includePendingChallans: true,
    );

    // Bump version & updatedAt on medicines whose calculated stock changed after carry-forward cascade
    for (final m in updatedMeds) {
      final double? oldStock = prevMedStocks[m.identityKey];
      if (oldStock != null && m.stock != oldStock) {
        m.version = (m.version < 1 ? 1 : m.version) + 1;
        m.updatedAt = nowTs;
      }
    }

    // 7. Update Pending Invoices
    final List<Map<String, dynamic>> pendingInvoices = buildPendingInvoices(
      sales: prevSales,
      purchases: prevPurc,
      vouchers: prevVouc,
    );

    // Delta merge static master lists (Routes, Companies, Salts)
    final List<RouteArea> prevRouts = (loadMapJson(outPrev, 'routs.json') as List?)?.map((e) => RouteArea.fromMap(e)).toList() ?? [];
    final List<RouteArea> targetRouts = (loadMapJson(outTarget, 'routs.json') as List?)?.map((e) => RouteArea.fromMap(e)).toList() ?? [];
    final Set<String> targetRouteIds = targetRouts.map((r) => r.id).toSet();
    targetRouts.addAll(prevRouts.where((r) => !targetRouteIds.contains(r.id)));

    final List<Company> prevComps = (loadMapJson(outPrev, 'comps.json') as List?)?.map((e) => Company.fromMap(e)).toList() ?? [];
    final List<Company> targetComps = (loadMapJson(outTarget, 'comps.json') as List?)?.map((e) => Company.fromMap(e)).toList() ?? [];
    final Set<String> targetCompIds = targetComps.map((c) => c.id).toSet();
    targetComps.addAll(prevComps.where((c) => !targetCompIds.contains(c.id)));

    final List<Salt> prevSalts = (loadMapJson(outPrev, 'salts.json') as List?)?.map((e) => Salt.fromMap(e)).toList() ?? [];
    final List<Salt> targetSalts = (loadMapJson(outTarget, 'salts.json') as List?)?.map((e) => Salt.fromMap(e)).toList() ?? [];
    final Set<String> targetSaltIds = targetSalts.map((s) => s.id).toSet();
    targetSalts.addAll(prevSalts.where((s) => !targetSaltIds.contains(s.id)));

    outTarget['meds.json'] = jsonEncode(updatedMeds.map((e) => e.toMap()).toList());
    outTarget['parts.json'] = jsonEncode(updatedParties.map((e) => e.toMap()).toList());
    outTarget['banks.json'] = jsonEncode(updatedBanks.map((e) => e.toMap()).toList());
    outTarget['bats.json'] = jsonEncode(
      targetBatchHistory.map((k, v) => MapEntry(k, v.map((b) => b.toMap()).toList())),
    );
    outTarget['pending_invoices.json'] = jsonEncode(pendingInvoices);
    outTarget['s_challan.json'] = jsonEncode(targetSaleChallans.map((e) => e.toMap()).toList());
    outTarget['p_challan.json'] = jsonEncode(targetPurChallans.map((e) => e.toMap()).toList());
    outTarget['routs.json'] = jsonEncode(targetRouts.map((e) => e.toMap()).toList());
    outTarget['comps.json'] = jsonEncode(targetComps.map((e) => e.toMap()).toList());
    outTarget['salts.json'] = jsonEncode(targetSalts.map((e) => e.toMap()).toList());

    return (healedPrevFiles: outPrev, healedTargetFiles: outTarget);
  }

  // ===========================================================================
  // DISK-BASED FINANCIAL YEAR TRANSFER (APP)
  // ===========================================================================
  static Future<bool> transferData({
    required String companyID,
    required String businessType,
    required String sourceFY,
    required String targetFY,
    bool filterZeroStock = false,
    bool filterExpired = false,
  }) async {
    try {
      final root = await getApplicationDocumentsDirectory();
      final sourcePath = '${root.path}/Pharoah_Data/$companyID/$businessType/$sourceFY';
      final targetPath = '${root.path}/Pharoah_Data/$companyID/$businessType/$targetFY';

      final targetDir = Directory(targetPath);
      if (!await targetDir.exists()) {
        await targetDir.create(recursive: true);
      }
      // 🛡️ Yield to UI event loop so progress screen renders without freezing
      await Future.delayed(const Duration(milliseconds: 60));

      final Map<String, String> sourceFiles = {};
      for (final fileName in allFyFileNames) {
        final f = File('$sourcePath/$fileName');
        if (f.existsSync()) {
          sourceFiles[fileName] = await f.readAsString();
        }
      }

      final Map<String, String> targetFiles = computeCarryForwardFromFiles(
        sourceFiles: sourceFiles,
        sourceFY: sourceFY,
        targetFY: targetFY,
        filterZeroStock: filterZeroStock,
        filterExpired: filterExpired,
      );

      for (final entry in targetFiles.entries) {
        await File('$targetPath/${entry.key}').writeAsString(entry.value);
      }

      return true;
    } catch (e) {
      print("FY Transfer Error: $e");
      return false;
    }
  }
}
