// FILE: lib/logic/challan_passbook_helper.dart

import 'package:flutter/material.dart';
import '../inventory_logic_center.dart';
import '../models.dart';

class ChallanPassbookEntry {
  final String challanId;
  final String docNo;
  final DateTime date;
  final bool isSale; // true = Sale Challan (OUT -), false = Purchase Challan (IN +)
  final String status; // "Pending", "Billed", "Cancelled"
  final String partyName;
  final String batch;
  final String exp;
  final double qty;
  final double rate;
  final String billedRef; // e.g. "INV-102 (FY 2026-27)"
  final bool isPendingLive;

  const ChallanPassbookEntry({
    required this.challanId,
    required this.docNo,
    required this.date,
    required this.isSale,
    required this.status,
    required this.partyName,
    required this.batch,
    required this.exp,
    required this.qty,
    required this.rate,
    required this.billedRef,
    required this.isPendingLive,
  });
}

class ChallanPartyGroupSummary {
  final String partyName;
  final int pendingOutCount;
  final double pendingOutQty;
  final int pendingInCount;
  final double pendingInQty;
  final int billedCount;
  final int cancelledCount;
  final List<ChallanPassbookEntry> entries;

  const ChallanPartyGroupSummary({
    required this.partyName,
    required this.pendingOutCount,
    required this.pendingOutQty,
    required this.pendingInCount,
    required this.pendingInQty,
    required this.billedCount,
    required this.cancelledCount,
    required this.entries,
  });
}

class ChallanPassbookSummary {
  final List<ChallanPassbookEntry> allEntries; // newest-first for drill-down tab
  final List<ChallanPassbookEntry> pendingEntries; // oldest-first for chronological running balance
  final double pendingInQty;
  final double pendingOutQty;
  final int pendingInCount;
  final int pendingOutCount;
  final int billedCount;
  final int cancelledCount;
  final List<ChallanPartyGroupSummary> partySummaries;
  final Map<String, String> billToChallanTag; // "SALE:<id>" or "PUR:<id>" -> "via SC-101"

  const ChallanPassbookSummary({
    required this.allEntries,
    required this.pendingEntries,
    required this.pendingInQty,
    required this.pendingOutQty,
    required this.pendingInCount,
    required this.pendingOutCount,
    required this.billedCount,
    required this.cancelledCount,
    required this.partySummaries,
    required this.billToChallanTag,
  });

  double get netPendingImpact => pendingInQty - pendingOutQty;
  int get totalPendingDocs => pendingInCount + pendingOutCount;
  int get totalAllRows => allEntries.length;

  /// Builds timeline rows for Pending Challans.
  /// When [groupByParty] is true and matching pending rows > [autoGroupThreshold],
  /// consolidates multiple pending challans of the same (party, direction, batch) into a single summary row
  /// so high challan volumes never flood the passbook page.
  List<Map<String, dynamic>> buildTimelineChallanRows({
    required bool groupByParty,
    String batchFilter = "ALL_BATCHES",
    int autoGroupThreshold = 3,
    bool isDark = true,
  }) {
    final scoped = batchFilter == "ALL_BATCHES"
        ? pendingEntries
        : pendingEntries.where((e) => e.batch == batchFilter).toList();
    if (scoped.isEmpty) return const [];

    final Color outColor = isDark ? const Color(0xFFFBBF24) : const Color(0xFFB45309);
    final Color inColor = isDark ? const Color(0xFF2DD4BF) : const Color(0xFF0F766E);

    Map<String, dynamic> singleToRow(ChallanPassbookEntry e) {
      return {
        'date': e.date,
        'type': e.isSale ? 'CHALLAN_OUT' : 'CHALLAN_IN',
        'typeLabel': e.isSale ? 'Sale Challan (Pending)' : 'Pur. Challan (Pending)',
        'docNo': e.docNo,
        'party': e.partyName,
        'batch': e.batch,
        'exp': e.exp,
        'inQty': e.isSale ? 0.0 : e.qty,
        'outQty': e.isSale ? e.qty : 0.0,
        'rate': e.rate,
        'color': e.isSale ? outColor : inColor,
        'icon': Icons.local_shipping_outlined,
        'sortOrder': 1,
        'isChallanPending': true,
        'isGroupedChallan': false,
      };
    }

    if (!groupByParty || scoped.length <= autoGroupThreshold) {
      return scoped.map(singleToRow).toList();
    }

    // Group by (partyNameU, isSale, batch)
    final Map<String, List<ChallanPassbookEntry>> groups = {};
    for (final e in scoped) {
      final k = "${e.partyName.trim().toUpperCase()}||${e.isSale ? 'S' : 'P'}||${e.batch}";
      groups.putIfAbsent(k, () => []).add(e);
    }

    final List<Map<String, dynamic>> rows = [];
    for (final list in groups.values) {
      if (list.length == 1) {
        rows.add(singleToRow(list.first));
        continue;
      }
      final first = list.first;
      final bool isSale = first.isSale;
      DateTime latestDate = first.date;
      double sumQty = 0.0;
      double weightedRateSum = 0.0;
      final Set<String> docNos = {};
      for (final item in list) {
        if (item.date.isAfter(latestDate)) latestDate = item.date;
        sumQty += item.qty;
        weightedRateSum += item.rate * item.qty;
        if (item.docNo.isNotEmpty) docNos.add(item.docNo);
      }
      final double avgRate = sumQty > 0 ? (weightedRateSum / sumQty) : first.rate;
      final String docSummary = docNos.isEmpty
          ? "${list.length} Challans"
          : (docNos.length <= 2
              ? docNos.join(", ")
              : "${docNos.first} +${docNos.length - 1} more");

      rows.add({
        'date': latestDate,
        'type': isSale ? 'CHALLAN_OUT_GROUP' : 'CHALLAN_IN_GROUP',
        'typeLabel': isSale
            ? 'Pending Sale Challans (${list.length})'
            : 'Pending Pur. Challans (${list.length})',
        'docNo': docSummary,
        'party': "${first.partyName} (${list.length} Challans)",
        'batch': first.batch,
        'exp': first.exp,
        'inQty': isSale ? 0.0 : sumQty,
        'outQty': isSale ? sumQty : 0.0,
        'rate': avgRate,
        'color': isSale ? outColor : inColor,
        'icon': Icons.layers_rounded,
        'sortOrder': 1,
        'isChallanPending': true,
        'isGroupedChallan': true,
        'groupEntries': list,
      });
    }
    return rows;
  }
}

class ChallanPassbookHelper {
  static ChallanPassbookSummary analyzeForMedicine({
    required Medicine medicine,
    required List<SaleChallan> saleChallans,
    required List<PurchaseChallan> purchaseChallans,
    required List<Sale> sales,
    required List<Purchase> purchases,
  }) {
    final String medId = medicine.id.trim();
    final String sysId = medicine.systemId.trim();
    final String idKey = medicine.identityKey.trim();
    final String cleanMedName = medicine.name.trim().toUpperCase();

    bool matchesItem(String itMedId, String itName) {
      final cid = itMedId.trim();
      if (medId.isNotEmpty && cid == medId) return true;
      if (sysId.isNotEmpty && cid == sysId) return true;
      if (idKey.isNotEmpty && cid == idKey) return true;
      if (cleanMedName.isNotEmpty && itName.trim().toUpperCase() == cleanMedName) {
        return true;
      }
      return false;
    }

    String batchLabel(String raw) => raw.trim().isEmpty ? "NO BATCH" : raw.trim();

    // Build reverse lookup for billed challans & bill -> challan source tags
    final Map<String, String> saleRefByChallanId = {};
    final Map<String, String> purRefByChallanId = {};
    final Map<String, String> billToChallanTag = {};

    final Map<String, String> scNoById = {
      for (final sc in saleChallans)
        if (sc.id.trim().isNotEmpty && sc.billNo.trim().isNotEmpty) sc.id.trim(): sc.billNo.trim(),
    };
    final Map<String, String> pcNoById = {
      for (final pc in purchaseChallans)
        if (pc.id.trim().isNotEmpty)
          pc.id.trim(): (pc.internalNo.trim().isNotEmpty ? pc.internalNo.trim() : pc.billNo.trim()),
    };

    for (final s in sales) {
      if (s.isDeleted == 1 || s.status.trim().toUpperCase() == "CANCELLED") continue;
      final Set<String> linkedNos = {};
      for (final cid in s.linkedChallanIds) {
        final clean = cid.trim();
        if (clean.isEmpty) continue;
        saleRefByChallanId[clean] = s.billNo;
        linkedNos.add(scNoById[clean] ?? clean);
      }
      for (final it in s.items) {
        final clean = it.sourceChallanId.trim();
        if (clean.isNotEmpty) {
          saleRefByChallanId[clean] = s.billNo;
          linkedNos.add(it.sourceChallanNo.trim().isNotEmpty ? it.sourceChallanNo.trim() : (scNoById[clean] ?? clean));
        } else if (it.sourceChallanNo.trim().isNotEmpty) {
          linkedNos.add(it.sourceChallanNo.trim());
        }
      }
      if (linkedNos.isNotEmpty && s.id.trim().isNotEmpty) {
        final list = linkedNos.where((e) => e.isNotEmpty).toList();
        if (list.isNotEmpty) {
          billToChallanTag["SALE:${s.id.trim()}"] = list.length == 1
              ? "via ${list.first}"
              : "via ${list.first} +${list.length - 1}";
        }
      }
    }

    for (final p in purchases) {
      if (p.isDeleted == 1) continue;
      final String pDisp = p.billNo.trim().isNotEmpty ? p.billNo.trim() : p.internalNo.trim();
      final Set<String> linkedNos = {};
      for (final cid in p.linkedChallanIds) {
        final clean = cid.trim();
        if (clean.isEmpty) continue;
        purRefByChallanId[clean] = pDisp;
        linkedNos.add(pcNoById[clean] ?? clean);
      }
      for (final it in p.items) {
        final clean = it.sourceChallanId.trim();
        if (clean.isNotEmpty) {
          purRefByChallanId[clean] = pDisp;
          linkedNos.add(it.sourceChallanNo.trim().isNotEmpty ? it.sourceChallanNo.trim() : (pcNoById[clean] ?? clean));
        } else if (it.sourceChallanNo.trim().isNotEmpty) {
          linkedNos.add(it.sourceChallanNo.trim());
        }
      }
      if (linkedNos.isNotEmpty && p.id.trim().isNotEmpty) {
        final list = linkedNos.where((e) => e.isNotEmpty).toList();
        if (list.isNotEmpty) {
          billToChallanTag["PUR:${p.id.trim()}"] = list.length == 1
              ? "via ${list.first}"
              : "via ${list.first} +${list.length - 1}";
        }
      }
    }

    final billedSaleIds = InventoryLogicCenter.collectBilledSaleChallanIds(sales);
    final billedPurIds = InventoryLogicCenter.collectBilledPurchaseChallanIds(purchases);

    final List<ChallanPassbookEntry> allEntries = [];
    final List<ChallanPassbookEntry> pendingEntries = [];
    double pendingInQty = 0.0;
    double pendingOutQty = 0.0;
    final Set<String> pendingInDocIds = {};
    final Set<String> pendingOutDocIds = {};
    int billedCount = 0;
    int cancelledCount = 0;

    // 1. Scan Sale Challans
    for (final sc in saleChallans) {
      if (sc.isDeleted == 1) continue;
      final bool isPending = InventoryLogicCenter.isPendingStockActiveSaleChallan(
        sc,
        billedIds: billedSaleIds,
      );
      final bool isBilled = !isPending &&
          InventoryLogicCenter.isBilledSaleChallan(sc, billedIds: billedSaleIds);
      final String normStatus = isPending
          ? "Pending"
          : (isBilled ? "Billed" : "Cancelled");

      String billedRef = "";
      if (isBilled) {
        final invNo = sc.billedInvoiceNo.trim().isNotEmpty
            ? sc.billedInvoiceNo.trim()
            : (saleRefByChallanId[sc.id.trim()] ?? "");
        final fy = sc.billedInFy.trim();
        if (invNo.isNotEmpty && fy.isNotEmpty) {
          billedRef = "$invNo (FY $fy)";
        } else if (invNo.isNotEmpty) {
          billedRef = invNo;
        } else if (fy.isNotEmpty) {
          billedRef = "FY $fy";
        } else {
          billedRef = "Billed";
        }
      }

      for (final it in sc.items) {
        if (!matchesItem(it.medicineID, it.name)) continue;
        final double q = it.qty + it.freeQty;
        final entry = ChallanPassbookEntry(
          challanId: sc.id,
          docNo: sc.billNo.trim().isNotEmpty ? sc.billNo.trim() : sc.id,
          date: sc.date,
          isSale: true,
          status: normStatus,
          partyName: sc.partyName.trim().isNotEmpty ? sc.partyName.trim() : "Counter Customer",
          batch: batchLabel(it.batch),
          exp: it.exp,
          qty: q,
          rate: it.rate,
          billedRef: billedRef,
          isPendingLive: isPending,
        );
        allEntries.add(entry);
        if (isPending) {
          pendingEntries.add(entry);
          pendingOutQty += q;
          pendingOutDocIds.add(sc.id.trim().isNotEmpty ? sc.id.trim() : sc.billNo);
        } else if (isBilled) {
          billedCount++;
        } else {
          cancelledCount++;
        }
      }
    }

    // 2. Scan Purchase Challans
    for (final pc in purchaseChallans) {
      if (pc.isDeleted == 1) continue;
      final bool isPending = InventoryLogicCenter.isPendingStockActivePurchaseChallan(
        pc,
        billedIds: billedPurIds,
      );
      final bool isBilled = !isPending &&
          InventoryLogicCenter.isBilledPurchaseChallan(pc, billedIds: billedPurIds);
      final String normStatus = isPending
          ? "Pending"
          : (isBilled ? "Billed" : "Cancelled");

      String billedRef = "";
      if (isBilled) {
        final invNo = pc.billedInvoiceNo.trim().isNotEmpty
            ? pc.billedInvoiceNo.trim()
            : (purRefByChallanId[pc.id.trim()] ?? "");
        final fy = pc.billedInFy.trim();
        if (invNo.isNotEmpty && fy.isNotEmpty) {
          billedRef = "$invNo (FY $fy)";
        } else if (invNo.isNotEmpty) {
          billedRef = invNo;
        } else if (fy.isNotEmpty) {
          billedRef = "FY $fy";
        } else {
          billedRef = "Billed";
        }
      }

      final String docDisp = pc.internalNo.trim().isNotEmpty
          ? (pc.billNo.trim().isNotEmpty ? "${pc.internalNo.trim()} (${pc.billNo.trim()})" : pc.internalNo.trim())
          : (pc.billNo.trim().isNotEmpty ? pc.billNo.trim() : pc.id);

      for (final it in pc.items) {
        if (!matchesItem(it.medicineID, it.name)) continue;
        final double q = it.qty + it.freeQty;
        final entry = ChallanPassbookEntry(
          challanId: pc.id,
          docNo: docDisp,
          date: pc.date,
          isSale: false,
          status: normStatus,
          partyName: pc.distributorName.trim().isNotEmpty ? pc.distributorName.trim() : "Supplier",
          batch: batchLabel(it.batch),
          exp: it.exp,
          qty: q,
          rate: it.purchaseRate,
          billedRef: billedRef,
          isPendingLive: isPending,
        );
        allEntries.add(entry);
        if (isPending) {
          pendingEntries.add(entry);
          pendingInQty += q;
          pendingInDocIds.add(pc.id.trim().isNotEmpty ? pc.id.trim() : pc.internalNo);
        } else if (isBilled) {
          billedCount++;
        } else {
          cancelledCount++;
        }
      }
    }

    allEntries.sort((a, b) => b.date.compareTo(a.date));
    pendingEntries.sort((a, b) => a.date.compareTo(b.date));

    // Build party-wise grouped breakdown
    final Map<String, List<ChallanPassbookEntry>> byParty = {};
    for (final e in allEntries) {
      byParty.putIfAbsent(e.partyName.trim().toUpperCase(), () => []).add(e);
    }

    final List<ChallanPartyGroupSummary> partySummaries = [];
    byParty.forEach((_, list) {
      int pOutC = 0, pInC = 0, bC = 0, cC = 0;
      double pOutQ = 0.0, pInQ = 0.0;
      for (final e in list) {
        if (e.isPendingLive) {
          if (e.isSale) {
            pOutC++;
            pOutQ += e.qty;
          } else {
            pInC++;
            pInQ += e.qty;
          }
        } else if (e.status == "Billed") {
          bC++;
        } else {
          cC++;
        }
      }
      partySummaries.add(ChallanPartyGroupSummary(
        partyName: list.first.partyName,
        pendingOutCount: pOutC,
        pendingOutQty: pOutQ,
        pendingInCount: pInC,
        pendingInQty: pInQ,
        billedCount: bC,
        cancelledCount: cC,
        entries: list,
      ));
    });

    partySummaries.sort((a, b) {
      final double aPend = a.pendingOutQty + a.pendingInQty;
      final double bPend = b.pendingOutQty + b.pendingInQty;
      final int cmpPend = bPend.compareTo(aPend);
      if (cmpPend != 0) return cmpPend;
      return b.entries.length.compareTo(a.entries.length);
    });

    return ChallanPassbookSummary(
      allEntries: allEntries,
      pendingEntries: pendingEntries,
      pendingInQty: pendingInQty,
      pendingOutQty: pendingOutQty,
      pendingInCount: pendingInDocIds.length,
      pendingOutCount: pendingOutDocIds.length,
      billedCount: billedCount,
      cancelledCount: cancelledCount,
      partySummaries: partySummaries,
      billToChallanTag: billToChallanTag,
    );
  }
}
