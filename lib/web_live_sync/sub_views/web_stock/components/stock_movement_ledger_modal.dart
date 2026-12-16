import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/gestures.dart';
import 'package:provider/provider.dart';
// FILE: lib/web_live_sync/sub_views/web_stock/components/stock_movement_ledger_modal.dart

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:pharoah_erp/logic/challan_passbook_helper.dart';
import 'package:pharoah_erp/web_live_sync/pharoah_web_manager.dart';
import 'package:pharoah_erp/web_live_sync/web_app_date_logic.dart';
import 'package:pharoah_erp/web_live_sync/web_models.dart';
import '../pdf/web_stock_analysis_pdf.dart';

class StockMovementLedgerModal extends StatefulWidget {
  final Medicine medicine;
  final String companyName;
  final String initialTab;

  const StockMovementLedgerModal({
    super.key,
    required this.medicine,
    required this.companyName,
    this.initialTab = "ALL",
  });

  @override
  State<StockMovementLedgerModal> createState() => _StockMovementLedgerModalState();
}

class _StockMovementLedgerModalState extends State<StockMovementLedgerModal> {
  late String _activeTab; // ALL, IN, OUT, RETURNS, CHALLANS

  @override
  void initState() {
    super.initState();
    _activeTab = widget.initialTab;
  }
  String _selectedBatch = "ALL_BATCHES";

  // 3-Layer Smart Challan Disclosure State (keeps high-volume challans crisp)
  bool _groupPendingChallans = true;
  bool _showChallanPartyBreakdown = false;
  String _challanStatusFilter = "ALL"; // ALL, Pending, Billed, Cancelled
  String _challanPartyQuery = "";
  int _challanPageLimit = 25;
  final TextEditingController _challanSearchCtrl = TextEditingController();

  // Dedicated scroll controllers for smooth web up/down scrolling (#PH-REV-743)
  final ScrollController _ledgerVerticalScroll = ScrollController();
  final ScrollController _ledgerHorizontalScroll = ScrollController();

  @override
  void dispose() {
    _challanSearchCtrl.dispose();
    _ledgerVerticalScroll.dispose();
    _ledgerHorizontalScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final webPh = Provider.of<PharoahWebManager>(context);
    final med = webPh.medicines.firstWhere(
      (m) =>
          (m.identityKey.isNotEmpty && m.identityKey == widget.medicine.identityKey) ||
          m.id == widget.medicine.id,
      orElse: () => widget.medicine,
    );
    final cleanMedName = med.name.trim().toUpperCase();
    final medId = med.id.trim();
    final sysId = med.systemId.trim();
    final idKey = med.identityKey.trim();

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

    // Analyze all Challans (Sale + Purchase) for 3-Layer Disclosure + Billed Cross-Reference
    final challanSummary = ChallanPassbookHelper.analyzeForMedicine(
      medicine: med,
      saleChallans: webPh.saleChallans,
      purchaseChallans: webPh.purchaseChallans,
      sales: webPh.sales,
      purchases: webPh.purchases,
    );

    // 1. Gather all transaction streams (Reconciles 100% with InventoryLogicCenter & StockFlowEngine)
    List<Map<String, dynamic>> rawTxns = [];
    String batchLabel(String raw) => raw.trim().isEmpty ? "NO BATCH" : raw.trim();

    final batchesInHistory = webPh.getBatchesForMedicine(med);

    // 0. Opening Stock & Manual Stock Adjustments from Batch History
    for (var b in batchesInHistory) {
      final bDisp = batchLabel(b.batch);
      final double bRate = b.purRate > 0 ? b.purRate : b.rate;
      if (b.openingQty != 0) {
        final openCtx = WebAppDateLogic.resolveOpeningContext(
          activeFY: webPh.financialYear,
          availableFys: webPh.availableFinancialYears,
          explicitSourceFY: b.openingSourceFY,
          explicitOpeningDate: b.parsedOpeningDate,
        );
        rawTxns.add({
          'date': openCtx.openingDate,
          'type': 'OPENING',
          'typeLabel': 'Opening Stock',
          'docNo': openCtx.isCarriedForward ? 'FY ${openCtx.sourceFY}' : 'OPENING',
          'party': openCtx.isCarriedForward
              ? 'Opening Balance (B/F from FY ${openCtx.sourceFY})'
              : 'Opening Balance',
          'batch': bDisp,
          'exp': b.exp,
          'inQty': b.openingQty > 0 ? b.openingQty : 0.0,
          'outQty': b.openingQty < 0 ? b.openingQty.abs() : 0.0,
          'rate': bRate,
          'color': const Color(0xFF06B6D4),
          'icon': Icons.inventory_rounded,
          'sortOrder': 0,
        });
      }
      if (b.adjustmentHistory.isNotEmpty) {
        for (var adj in b.adjustmentHistory) {
          if (adj.adjustmentQty == 0) continue;
          rawTxns.add({
            'date': adj.timestamp > 0
                ? DateTime.fromMillisecondsSinceEpoch(adj.timestamp)
                : DateTime.now(),
            'type': 'ADJUSTMENT',
            'typeLabel': adj.reason.isNotEmpty ? "Stock Adj (${adj.reason})" : "Stock Adjustment",
            'docNo': adj.id,
            'party': adj.adjustedBy.isNotEmpty ? adj.adjustedBy : "Manual Audit",
            'batch': bDisp,
            'exp': b.exp,
            'inQty': adj.adjustmentQty > 0 ? adj.adjustmentQty : 0.0,
            'outQty': adj.adjustmentQty < 0 ? adj.adjustmentQty.abs() : 0.0,
            'rate': bRate,
            'color': const Color(0xFFF59E0B),
            'icon': Icons.tune_rounded,
            'sortOrder': 2,
          });
        }
      } else if (b.adjustmentQty != 0) {
        rawTxns.add({
          'date': b.updatedAt > 0
              ? DateTime.fromMillisecondsSinceEpoch(b.updatedAt)
              : DateTime.now(),
          'type': 'ADJUSTMENT',
          'typeLabel': b.adjReason.isNotEmpty ? "Stock Adj (${b.adjReason})" : "Stock Adjustment",
          'docNo': 'ADJ',
          'party': 'Manual Audit',
          'batch': bDisp,
          'exp': b.exp,
          'inQty': b.adjustmentQty > 0 ? b.adjustmentQty : 0.0,
          'outQty': b.adjustmentQty < 0 ? b.adjustmentQty.abs() : 0.0,
          'rate': bRate,
          'color': const Color(0xFFF59E0B),
          'icon': Icons.tune_rounded,
          'sortOrder': 2,
        });
      }
    }

    // Purchases (IN)
    for (var p in webPh.purchases) {
      if (p.isDeleted == 1) continue;
      final String challanTag = challanSummary.billToChallanTag["PUR:${p.id.trim()}"] ?? "";
      for (var it in p.items) {
        if (matchesItem(it.medicineID, it.name)) {
          rawTxns.add({
            'date': p.date,
            'type': 'PURCHASE',
            'typeLabel': 'Purchase Inward',
            'docNo': p.billNo.isNotEmpty ? p.billNo : p.internalNo,
            'party': p.distributorName.isNotEmpty ? p.distributorName : 'Supplier',
            'batch': batchLabel(it.batch),
            'exp': it.exp,
            'inQty': it.qty + it.freeQty,
            'outQty': 0.0,
            'rate': it.purchaseRate,
            'color': const Color(0xFF10B981),
            'icon': Icons.downloading_rounded,
            'sortOrder': 1,
            if (challanTag.isNotEmpty) 'sourceChallanTag': challanTag,
          });
        }
      }
    }

    // Sales (OUT)
    for (var s in webPh.sales) {
      if (s.isDeleted == 1 || s.status.toUpperCase() == "CANCELLED") continue;
      final String challanTag = challanSummary.billToChallanTag["SALE:${s.id.trim()}"] ?? "";
      for (var it in s.items) {
        if (matchesItem(it.medicineID, it.name)) {
          rawTxns.add({
            'date': s.date,
            'type': 'SALE',
            'typeLabel': 'Sale Invoice',
            'docNo': s.billNo,
            'party': s.partyName.isNotEmpty ? s.partyName : 'Counter Customer',
            'batch': batchLabel(it.batch),
            'exp': it.exp,
            'inQty': 0.0,
            'outQty': it.qty + it.freeQty,
            'rate': it.rate,
            'color': const Color(0xFF3B82F6),
            'icon': Icons.shopping_cart_checkout_rounded,
            'sortOrder': 1,
            if (challanTag.isNotEmpty) 'sourceChallanTag': challanTag,
          });
        }
      }
    }

    // Sale Returns / Credit Notes (Sellable Return = IN +, Breakage = non-stock)
    for (var r in webPh.saleReturns) {
      if (r.isDeleted == 1 || r.status.toUpperCase() == "CANCELLED") continue;
      for (var it in r.items) {
        if (matchesItem(it.medicineID, it.name)) {
          final bool isSellable = !it.isBreakage;
          rawTxns.add({
            'date': r.date,
            'type': 'CREDIT_NOTE',
            'typeLabel': isSellable ? 'Credit Note (Return In +)' : 'Credit Note (Breakage/Exp)',
            'docNo': r.billNo,
            'party': r.partyName,
            'batch': batchLabel(it.batch),
            'exp': it.exp,
            'inQty': isSellable ? (it.qty + it.freeQty) : 0.0,
            'outQty': 0.0,
            'rate': it.rate,
            'color': const Color(0xFFA855F7),
            'icon': Icons.assignment_return_rounded,
            'sortOrder': 1,
          });
        }
      }
    }

    // Purchase Returns / Debit Notes (Sellable Return = OUT -, Breakage = non-stock)
    for (var r in webPh.purchaseReturns) {
      if (r.isDeleted == 1 || r.status.toUpperCase() == "CANCELLED") continue;
      for (var it in r.items) {
        if (matchesItem(it.medicineID, it.name)) {
          final bool isSellable = !it.isBreakage;
          rawTxns.add({
            'date': r.date,
            'type': 'DEBIT_NOTE',
            'typeLabel': isSellable ? 'Debit Note (Return Out -)' : 'Debit Note (Breakage/Exp)',
            'docNo': r.billNo,
            'party': r.distributorName,
            'batch': batchLabel(it.batch),
            'exp': it.exp,
            'inQty': 0.0,
            'outQty': isSellable ? (it.qty + it.freeQty) : 0.0,
            'rate': it.purchaseRate,
            'color': const Color(0xFFEF4444),
            'icon': Icons.remove_shopping_cart_rounded,
            'sortOrder': 1,
          });
        }
      }
    }

    // Pending Live Challan Rows (auto-grouped by Party+Direction+Batch when > 3)
    rawTxns.addAll(
      challanSummary.buildTimelineChallanRows(
        groupByParty: _groupPendingChallans,
        batchFilter: "ALL_BATCHES",
        isDark: true,
      ),
    );

    // Sort chronologically ascending (with Opening Stock first)
    rawTxns.sort((a, b) {
      final int soA = (a['sortOrder'] as int?) ?? 1;
      final int soB = (b['sortOrder'] as int?) ?? 1;
      if (soA == 0 && soB != 0) return -1;
      if (soB == 0 && soA != 0) return 1;
      return (a['date'] as DateTime).compareTo(b['date'] as DateTime);
    });

    // Extract all unique batch labels (including NO BATCH when present)
    final Set<String> allBatches = {};
    for (var t in rawTxns) {
      if ((t['batch'] as String).isNotEmpty) {
        allBatches.add(t['batch'] as String);
      }
    }
    for (var b in batchesInHistory) {
      allBatches.add(batchLabel(b.batch));
    }
    for (var c in challanSummary.allEntries) {
      if (c.batch.isNotEmpty) allBatches.add(c.batch);
    }

    // Filter by Batch first so running balance is accurate for both ALL_BATCHES and specific batch selection
    final batchScopedTxns = _selectedBatch == "ALL_BATCHES"
        ? rawTxns
        : rawTxns.where((t) => t['batch'] == _selectedBatch).toList();

    double running = 0.0;
    for (var t in batchScopedTxns) {
      running += (t['inQty'] as double) - (t['outQty'] as double);
      t['balance'] = running;
    }

    // Filter by Active Tab
    var filteredTxns = batchScopedTxns.where((t) {
      if (_activeTab == "IN") return (t['inQty'] as double) > 0;
      if (_activeTab == "OUT") return (t['outQty'] as double) > 0;
      if (_activeTab == "RETURNS") {
        return t['type'] == 'CREDIT_NOTE' || t['type'] == 'DEBIT_NOTE';
      }
      return true;
    }).toList();

    // Display newest transactions first
    final displayList = filteredTxns.reversed.toList();

    double totalIn = filteredTxns.fold(0.0, (s, t) => s + (t['inQty'] as double));
    double totalOut = filteredTxns.fold(0.0, (s, t) => s + (t['outQty'] as double));

    final double scopedPendingIn = _selectedBatch == "ALL_BATCHES"
        ? challanSummary.pendingInQty
        : challanSummary.pendingEntries
            .where((e) => !e.isSale && e.batch == _selectedBatch)
            .fold(0.0, (s, e) => s + e.qty);
    final double scopedPendingOut = _selectedBatch == "ALL_BATCHES"
        ? challanSummary.pendingOutQty
        : challanSummary.pendingEntries
            .where((e) => e.isSale && e.batch == _selectedBatch)
            .fold(0.0, (s, e) => s + e.qty);
    final double liveBal = _selectedBatch == "ALL_BATCHES" ? med.stock : running;
    final double postedBal = liveBal - (scopedPendingIn - scopedPendingOut);

    final screenHeight = MediaQuery.of(context).size.height;
    final screenWidth = MediaQuery.of(context).size.width;
    final modalHeight = screenHeight > 800 ? 780.0 : (screenHeight * 0.94);
    final modalWidth = screenWidth > 1180 ? 1140.0 : (screenWidth * 0.96);

    return Dialog(
      backgroundColor: const Color(0xFF0F172A),
      insetPadding: EdgeInsets.symmetric(
        horizontal: screenWidth > 600 ? 24 : 10,
        vertical: screenHeight > 700 ? 18 : 10,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: Colors.white12),
      ),
      child: Container(
        width: modalWidth,
        height: modalHeight,
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // HEADER WITH AUDIT METRICS
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF3B82F6).withOpacity(0.2),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFF60A5FA).withOpacity(0.3)),
                  ),
                  child: const Icon(Icons.menu_book_rounded, color: Color(0xFF60A5FA), size: 24),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              med.name,
                              style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFF7C3AED).withOpacity(0.2),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              med.packing,
                              style: const TextStyle(color: Color(0xFFA78BFA), fontSize: 10, fontWeight: FontWeight.bold),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.white10,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              widget.companyName,
                              style: const TextStyle(color: Colors.white70, fontSize: 10),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        "Code: ${med.systemId}  •  Live Stock: ${formatQty(med.stock)} Units  •  Pur Rate: ₹${med.purRate.toStringAsFixed(2)}  •  MRP: ₹${med.mrp.toStringAsFixed(2)}",
                        style: const TextStyle(color: Colors.white54, fontSize: 11),
                      ),
                    ],
                  ),
                ),
                // PRINT STATEMENT BUTTON
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF1E293B),
                    foregroundColor: const Color(0xFF38BDF8),
                    side: const BorderSide(color: Color(0xFF0284C7)),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  ),
                  icon: const Icon(Icons.print_rounded, size: 16),
                  label: const Text("PRINT LEDGER", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                  onPressed: () async {
                    final bytes = await WebStockAnalysisPdf.generateItemMovementLedgerPdf(
                      medicine: med,
                      companyName: widget.companyName,
                      movements: rawTxns,
                      webPh: webPh,
                    );
                    await Printing.layoutPdf(
                      onLayout: (_) async => bytes,
                      name: "Ledger_${med.name.replaceAll(' ', '_')}",
                      format: PdfPageFormat.a4,
                    );
                  },
                ),
                const SizedBox(width: 10),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 22),
                  tooltip: "Close",
                ),
              ],
            ),
            const SizedBox(height: 14),

            // SUMMARY KPI BANNER
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
              decoration: BoxDecoration(
                color: const Color(0xFF1E293B),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white10),
              ),
              child: Row(
                children: [
                  _metricTile("TOTAL INWARD (+)", "+${formatQty(totalIn)} Units", Icons.arrow_downward_rounded, Colors.greenAccent),
                  _divider(),
                  _metricTile("TOTAL OUTWARD (-)", "-${formatQty(totalOut)} Units", Icons.arrow_upward_rounded, Colors.orangeAccent),
                  _divider(),
                  _metricTile(
                    _selectedBatch == "ALL_BATCHES" ? "LIVE BALANCE" : "BATCH BALANCE",
                    "${formatQty(liveBal)} Units",
                    Icons.account_balance_wallet_rounded,
                    const Color(0xFF38BDF8),
                  ),
                  _divider(),
                  _metricTile("TIMELINE ENTRIES", "${filteredTxns.length} Records", Icons.receipt_long_rounded, Colors.white70),
                ],
              ),
            ),

            // LAYER 1: COMPACT COLLAPSIBLE CHALLAN IMPACT SUMMARY STRIP
            if (challanSummary.totalAllRows > 0) ...[
              const SizedBox(height: 10),
              _buildWebChallanSummaryStrip(challanSummary, postedBal, liveBal),
            ],
            const SizedBox(height: 12),

            // FILTER CONTROLS & BATCH PICKER
            Row(
              children: [
                _tabFilterButton("ALL TRANSACTIONS", "ALL"),
                const SizedBox(width: 6),
                _tabFilterButton("PURCHASES (IN +)", "IN"),
                const SizedBox(width: 6),
                _tabFilterButton("SALES (OUT -)", "OUT"),
                const SizedBox(width: 6),
                _tabFilterButton("RETURNS & REVERSALS", "RETURNS"),
                const SizedBox(width: 6),
                _tabFilterButton(
                  "CHALLANS (${challanSummary.totalAllRows})",
                  "CHALLANS",
                  accentColor: (challanSummary.pendingInCount + challanSummary.pendingOutCount) > 0
                      ? const Color(0xFFFBBF24)
                      : null,
                ),
                const Spacer(),

                if (_activeTab != "CHALLANS" && challanSummary.pendingEntries.length > 3) ...[
                  InkWell(
                    onTap: () => setState(() => _groupPendingChallans = !_groupPendingChallans),
                    borderRadius: BorderRadius.circular(6),
                    child: Container(
                      height: 34,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: _groupPendingChallans
                            ? const Color(0xFFFBBF24).withOpacity(0.15)
                            : const Color(0xFF1E293B),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: _groupPendingChallans
                              ? const Color(0xFFFBBF24).withOpacity(0.45)
                              : Colors.white12,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _groupPendingChallans ? Icons.layers_rounded : Icons.view_list_rounded,
                            size: 14,
                            color: _groupPendingChallans ? const Color(0xFFFBBF24) : Colors.white54,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            _groupPendingChallans ? "Grouped Challans" : "Ungrouped",
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                              color: _groupPendingChallans ? const Color(0xFFFBBF24) : Colors.white70,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],

                // BATCH FILTER DROPDOWN
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  height: 34,
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E293B),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: allBatches.contains(_selectedBatch) ? _selectedBatch : "ALL_BATCHES",
                      dropdownColor: const Color(0xFF1E293B),
                      style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                      icon: const Icon(Icons.filter_list_rounded, color: Color(0xFFA78BFA), size: 16),
                      items: [
                        const DropdownMenuItem(value: "ALL_BATCHES", child: Text("All Batches")),
                        ...allBatches.map((b) => DropdownMenuItem(value: b, child: Text("Batch: $b"))),
                      ],
                      onChanged: (val) {
                        if (val != null) {
                          setState(() {
                            _selectedBatch = val;
                            _challanPageLimit = 25;
                          });
                        }
                      },
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // PASSBOOK CHRONOLOGY OR CHALLAN DRILLDOWN VIEW
            Expanded(
              child: _activeTab == "CHALLANS"
                  ? _buildWebChallanDrilldownTable(challanSummary)
                  : Container(
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E293B),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white10),
                      ),
                      child: displayList.isEmpty
                          ? const Center(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(Icons.history_toggle_off_rounded, size: 42, color: Colors.white24),
                                  SizedBox(height: 10),
                                  Text(
                                    "No movement entries match the current filter.",
                                    style: TextStyle(color: Colors.white38, fontSize: 12),
                                  ),
                                ],
                              ),
                            )
                          : ScrollConfiguration(
                              behavior: const MaterialScrollBehavior().copyWith(
                                dragDevices: {
                                  PointerDeviceKind.mouse,
                                  PointerDeviceKind.touch,
                                  PointerDeviceKind.stylus,
                                  PointerDeviceKind.trackpad,
                                },
                              ),
                              child: Listener(
                                onPointerSignal: (pointerSignal) {
                                  if (pointerSignal is PointerScrollEvent) {
                                    if (pointerSignal.scrollDelta.dy != 0 && _ledgerVerticalScroll.hasClients) {
                                      final double target = (_ledgerVerticalScroll.offset + pointerSignal.scrollDelta.dy)
                                          .clamp(0.0, _ledgerVerticalScroll.position.maxScrollExtent);
                                      _ledgerVerticalScroll.jumpTo(target);
                                    } else if (pointerSignal.scrollDelta.dx != 0 && _ledgerHorizontalScroll.hasClients) {
                                      final double target = (_ledgerHorizontalScroll.offset + pointerSignal.scrollDelta.dx)
                                          .clamp(0.0, _ledgerHorizontalScroll.position.maxScrollExtent);
                                      _ledgerHorizontalScroll.jumpTo(target);
                                    }
                                  }
                                },
                                child: Scrollbar(
                                  controller: _ledgerVerticalScroll,
                                  thumbVisibility: true,
                                  interactive: true,
                                  child: SingleChildScrollView(
                                    controller: _ledgerVerticalScroll,
                                    scrollDirection: Axis.vertical,
                                    physics: const AlwaysScrollableScrollPhysics(),
                                    child: Scrollbar(
                                      controller: _ledgerHorizontalScroll,
                                      thumbVisibility: true,
                                      interactive: true,
                                      notificationPredicate: (notif) => notif.depth == 0,
                                      child: SingleChildScrollView(
                                        controller: _ledgerHorizontalScroll,
                                        scrollDirection: Axis.horizontal,
                                        physics: const AlwaysScrollableScrollPhysics(),
                                        child: SizedBox(
                                          width: 1040,
                                          child: Table(
                                            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                                            columnWidths: const {
                                              0: FlexColumnWidth(1.2), // Date
                                              1: FlexColumnWidth(2.0), // Type
                                              2: FlexColumnWidth(1.5), // Doc No
                                              3: FlexColumnWidth(2.2), // Party
                                              4: FlexColumnWidth(1.3), // Batch
                                              5: FlexColumnWidth(1.0), // In Qty
                                              6: FlexColumnWidth(1.0), // Out Qty
                                              7: FlexColumnWidth(1.1), // Rate
                                              8: FlexColumnWidth(1.3), // Balance
                                            },
                                            children: [
                                              TableRow(
                                                decoration: const BoxDecoration(
                                                  color: Color(0xFF0F172A),
                                                  border: Border(bottom: BorderSide(color: Colors.white12)),
                                                ),
                                                children: [
                                                  _th("DATE"),
                                                  _th("TRANSACTION TYPE", isLeft: true),
                                                  _th("DOC / INVOICE #"),
                                                  _th("PARTY / CUSTOMER", isLeft: true),
                                                  _th("BATCH"),
                                                  _th("IN (+)", isRight: true),
                                                  _th("OUT (-)", isRight: true),
                                                  _th("RATE", isRight: true),
                                                  _th("RUNNING BAL", isRight: true),
                                                ],
                                              ),
                                              for (final t in displayList)
                                                TableRow(
                                                  decoration: BoxDecoration(
                                                    color: t['isChallanPending'] == true
                                                        ? const Color(0xFFFBBF24).withOpacity(0.04)
                                                        : null,
                                                    border: const Border(bottom: BorderSide(color: Colors.white10)),
                                                  ),
                                                  children: [
                                                    _td(DateFormat('dd/MM/yyyy').format(t['date'] as DateTime)),
                                                    _buildTypeCell(t),
                                                    _buildDocCell(t),
                                                    _td(t['party'].toString(), isLeft: true),
                                                    _td(t['batch'].toString()),
                                                    _td(
                                                      (t['inQty'] as double) > 0 ? "+${formatQty(t['inQty'])}" : "-",
                                                      isRight: true,
                                                      isBold: (t['inQty'] as double) > 0,
                                                      color: Colors.greenAccent,
                                                    ),
                                                    _td(
                                                      (t['outQty'] as double) > 0 ? "-${formatQty(t['outQty'])}" : "-",
                                                      isRight: true,
                                                      isBold: (t['outQty'] as double) > 0,
                                                      color: Colors.orangeAccent,
                                                    ),
                                                    _td("₹${(t['rate'] as double).toStringAsFixed(2)}", isRight: true),
                                                    _td(
                                                      "${formatQty(t['balance'])} Qty",
                                                      isRight: true,
                                                      isBold: true,
                                                      color: (t['balance'] as double) > 0
                                                          ? const Color(0xFF38BDF8)
                                                          : Colors.redAccent,
                                                    ),
                                                  ],
                                                ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  // LAYER 1: COMPACT COLLAPSIBLE CHALLAN IMPACT STRIP
  Widget _buildWebChallanSummaryStrip(
    ChallanPassbookSummary summary,
    double postedBal,
    double liveBal,
  ) {
    final bool hasPending = (summary.pendingInCount + summary.pendingOutCount) > 0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: hasPending
            ? const Color(0xFFFBBF24).withOpacity(0.08)
            : const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: hasPending
              ? const Color(0xFFFBBF24).withOpacity(0.35)
              : Colors.white12,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.local_shipping_outlined,
                size: 16,
                color: hasPending ? const Color(0xFFFBBF24) : const Color(0xFF38BDF8),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      "Posted Stock: ${formatQty(postedBal)} -> Live Stock: ${formatQty(liveBal)} Qty",
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (summary.pendingOutQty > 0)
                      _miniPill(
                        "Pending Out: -${formatQty(summary.pendingOutQty)} (${summary.pendingOutCount})",
                        const Color(0xFFFBBF24),
                      ),
                    if (summary.pendingInQty > 0)
                      _miniPill(
                        "Pending In: +${formatQty(summary.pendingInQty)} (${summary.pendingInCount})",
                        const Color(0xFF2DD4BF),
                      ),
                    if (summary.billedCount > 0)
                      _miniPill(
                        "Billed: ${summary.billedCount} (in Invoices)",
                        const Color(0xFF60A5FA),
                      ),
                    if (summary.cancelledCount > 0)
                      _miniPill(
                        "Cancelled: ${summary.cancelledCount}",
                        Colors.white54,
                      ),
                  ],
                ),
              ),
              if (summary.partySummaries.isNotEmpty)
                InkWell(
                  onTap: () => setState(() => _showChallanPartyBreakdown = !_showChallanPartyBreakdown),
                  borderRadius: BorderRadius.circular(6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.06),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _showChallanPartyBreakdown ? "Hide Parties" : "Party Breakdown (${summary.partySummaries.length})",
                          style: const TextStyle(color: Colors.white70, fontSize: 10.5, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          _showChallanPartyBreakdown ? Icons.expand_less : Icons.expand_more,
                          size: 16,
                          color: Colors.white70,
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          if (_showChallanPartyBreakdown && summary.partySummaries.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: summary.partySummaries.take(12).map((p) {
                final parts = <String>[];
                if (p.pendingOutQty > 0) parts.add("-${formatQty(p.pendingOutQty)} Pending Out");
                if (p.pendingInQty > 0) parts.add("+${formatQty(p.pendingInQty)} Pending In");
                if (p.billedCount > 0) parts.add("${p.billedCount} Billed");
                if (p.cancelledCount > 0) parts.add("${p.cancelledCount} Canc.");
                return InkWell(
                  onTap: () {
                    setState(() {
                      _activeTab = "CHALLANS";
                      _challanPartyQuery = p.partyName;
                      _challanSearchCtrl.text = p.partyName;
                      _challanStatusFilter = "ALL";
                      _challanPageLimit = 25;
                    });
                  },
                  borderRadius: BorderRadius.circular(6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Text(
                      "${p.partyName}: ${parts.join(' • ')}",
                      style: const TextStyle(color: Colors.white70, fontSize: 10.5),
                    ),
                  ),
                );
              }).toList(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTypeCell(Map<String, dynamic> t) {
    final String tag = (t['sourceChallanTag'] ?? "").toString();
    final bool isGrouped = t['isGroupedChallan'] == true;
    final Color c = t['color'] as Color;
    final Widget content = Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
      child: Row(
        children: [
          Icon(t['icon'] as IconData, size: 14, color: c),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  t['typeLabel'].toString(),
                  style: TextStyle(color: c, fontSize: 10.5, fontWeight: FontWeight.bold),
                  overflow: TextOverflow.ellipsis,
                ),
                if (tag.isNotEmpty)
                  Text(
                    tag,
                    style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 9.5, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                if (isGrouped)
                  const Text(
                    "Click to inspect breakdown",
                    style: TextStyle(color: Color(0xFFFBBF24), fontSize: 9.0, decoration: TextDecoration.underline),
                  ),
              ],
            ),
          ),
        ],
      ),
    );

    if (isGrouped && t['groupEntries'] is List<ChallanPassbookEntry>) {
      return InkWell(
        onTap: () => _showWebChallanGroupDialog(
          context,
          t['party'].toString(),
          t['groupEntries'] as List<ChallanPassbookEntry>,
        ),
        child: content,
      );
    }
    return content;
  }

  Widget _buildDocCell(Map<String, dynamic> t) {
    final bool isGrouped = t['isGroupedChallan'] == true;
    final docText = _td(t['docNo'].toString(), isBold: true, color: const Color(0xFF38BDF8));
    if (isGrouped && t['groupEntries'] is List<ChallanPassbookEntry>) {
      return InkWell(
        onTap: () => _showWebChallanGroupDialog(
          context,
          t['party'].toString(),
          t['groupEntries'] as List<ChallanPassbookEntry>,
        ),
        child: docText,
      );
    }
    return docText;
  }

  // LAYER 3: DEDICATED CHALLANS TAB WITH SUB-FILTERS, SEARCH & 25-ROW PAGINATION
  Widget _buildWebChallanDrilldownTable(ChallanPassbookSummary summary) {
    final String partyQ = _challanPartyQuery.trim().toUpperCase();
    final List<ChallanPassbookEntry> scoped = summary.allEntries.where((e) {
      if (_selectedBatch != "ALL_BATCHES" && e.batch != _selectedBatch) return false;
      if (_challanStatusFilter != "ALL" && e.status != _challanStatusFilter) return false;
      if (partyQ.isNotEmpty &&
          !e.partyName.toUpperCase().contains(partyQ) &&
          !e.docNo.toUpperCase().contains(partyQ)) {
        return false;
      }
      return true;
    }).toList();

    final visible = scoped.take(_challanPageLimit).toList();
    final bool hasMore = scoped.length > visible.length;

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white10),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                _challanSubChip("ALL", "All (${summary.allEntries.length})"),
                const SizedBox(width: 6),
                _challanSubChip("Pending", "Pending (${summary.pendingEntries.length})"),
                const SizedBox(width: 6),
                _challanSubChip("Billed", "Billed (${summary.billedCount})"),
                const SizedBox(width: 6),
                _challanSubChip("Cancelled", "Cancelled (${summary.cancelledCount})"),
                const Spacer(),
                SizedBox(
                  width: 260,
                  height: 34,
                  child: TextField(
                    controller: _challanSearchCtrl,
                    style: const TextStyle(color: Colors.white, fontSize: 11),
                    decoration: InputDecoration(
                      hintText: "Search party or challan no...",
                      hintStyle: const TextStyle(color: Colors.white38, fontSize: 11),
                      prefixIcon: const Icon(Icons.search, size: 16, color: Colors.white54),
                      suffixIcon: _challanPartyQuery.isNotEmpty
                          ? IconButton(
                              padding: EdgeInsets.zero,
                              icon: const Icon(Icons.close, size: 14, color: Colors.white54),
                              onPressed: () {
                                _challanSearchCtrl.clear();
                                setState(() {
                                  _challanPartyQuery = "";
                                  _challanPageLimit = 25;
                                });
                              },
                            )
                          : null,
                      filled: true,
                      fillColor: const Color(0xFF0F172A),
                      contentPadding: const EdgeInsets.symmetric(vertical: 0, horizontal: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: const BorderSide(color: Colors.white12),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: const BorderSide(color: Colors.white12),
                      ),
                    ),
                    onChanged: (v) => setState(() {
                      _challanPartyQuery = v;
                      _challanPageLimit = 25;
                    }),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white10),
          Expanded(
            child: visible.isEmpty
                ? const Center(
                    child: Text(
                      "No challan entries match this filter.",
                      style: TextStyle(color: Colors.white38, fontSize: 12),
                    ),
                  )
                : SingleChildScrollView(
                    child: Column(
                      children: [
                        Table(
                          defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                          columnWidths: const {
                            0: FlexColumnWidth(1.1), // Date
                            1: FlexColumnWidth(1.3), // Kind
                            2: FlexColumnWidth(1.4), // Doc No
                            3: FlexColumnWidth(2.2), // Party
                            4: FlexColumnWidth(1.2), // Batch
                            5: FlexColumnWidth(1.0), // Qty
                            6: FlexColumnWidth(1.0), // Rate
                            7: FlexColumnWidth(2.0), // Status / Billed Ref
                          },
                          children: [
                            TableRow(
                              decoration: const BoxDecoration(
                                color: Color(0xFF0F172A),
                                border: Border(bottom: BorderSide(color: Colors.white12)),
                              ),
                              children: [
                                _th("DATE"),
                                _th("CHALLAN TYPE", isLeft: true),
                                _th("CHALLAN #"),
                                _th("PARTY / SUPPLIER", isLeft: true),
                                _th("BATCH"),
                                _th("QTY IMPACT", isRight: true),
                                _th("RATE", isRight: true),
                                _th("STATUS / BILL REF", isLeft: true),
                              ],
                            ),
                            for (final e in visible)
                              TableRow(
                                decoration: const BoxDecoration(
                                  border: Border(bottom: BorderSide(color: Colors.white10)),
                                ),
                                children: [
                                  _td(DateFormat('dd/MM/yyyy').format(e.date)),
                                  _td(
                                    e.isSale ? "Sale Challan" : "Pur. Challan",
                                    isLeft: true,
                                    isBold: true,
                                    color: e.isSale ? const Color(0xFFFBBF24) : const Color(0xFF2DD4BF),
                                  ),
                                  _td(e.docNo, isBold: true, color: const Color(0xFF38BDF8)),
                                  _td(e.partyName, isLeft: true),
                                  _td(e.batch),
                                  _td(
                                    "${e.isSale ? '-' : '+'}${formatQty(e.qty)}",
                                    isRight: true,
                                    isBold: true,
                                    color: e.isSale ? Colors.orangeAccent : Colors.greenAccent,
                                  ),
                                  _td("₹${e.rate.toStringAsFixed(2)}", isRight: true),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
                                    child: Row(
                                      children: [
                                        _miniPill(
                                          e.isPendingLive
                                              ? "PENDING (LIVE)"
                                              : (e.status == "Billed" ? "BILLED" : "CANCELLED"),
                                          e.isPendingLive
                                              ? const Color(0xFFFBBF24)
                                              : (e.status == "Billed"
                                                  ? const Color(0xFF60A5FA)
                                                  : Colors.white38),
                                        ),
                                        if (e.billedRef.isNotEmpty) ...[
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Text(
                                              "-> ${e.billedRef}",
                                              style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 10.5, fontWeight: FontWeight.w600),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                          ],
                        ),
                        if (hasMore)
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: const Color(0xFF38BDF8),
                                side: const BorderSide(color: Color(0xFF0284C7)),
                              ),
                              onPressed: () => setState(() => _challanPageLimit += 25),
                              icon: const Icon(Icons.expand_more_rounded, size: 16),
                              label: Text("Load 25 More (Showing ${visible.length} of ${scoped.length})"),
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  void _showWebChallanGroupDialog(
    BuildContext context,
    String title,
    List<ChallanPassbookEntry> entries,
  ) {
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: const Color(0xFF0F172A),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: Colors.white12),
        ),
        title: Text(title, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold)),
        content: SizedBox(
          width: 480,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 340),
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: entries.length,
              separatorBuilder: (_, __) => const Divider(color: Colors.white10, height: 1),
              itemBuilder: (_, idx) {
                final e = entries[idx];
                return ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(e.docNo, style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 12, fontWeight: FontWeight.bold)),
                  subtitle: Text(
                    "${DateFormat('dd/MM/yyyy').format(e.date)} • Batch: ${e.batch} • Rate: ₹${e.rate.toStringAsFixed(2)}",
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                  trailing: Text(
                    "${e.isSale ? '-' : '+'}${formatQty(e.qty)} Qty",
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: e.isSale ? Colors.orangeAccent : Colors.greenAccent,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text("Close", style: TextStyle(color: Color(0xFF38BDF8))),
          ),
        ],
      ),
    );
  }

  Widget _miniPill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withOpacity(0.14),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      child: Text(
        text,
        style: TextStyle(color: color, fontSize: 9.5, fontWeight: FontWeight.bold),
      ),
    );
  }

  Widget _challanSubChip(String key, String label) {
    final bool isSel = _challanStatusFilter == key;
    return InkWell(
      onTap: () => setState(() {
        _challanStatusFilter = key;
        _challanPageLimit = 25;
      }),
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: isSel ? const Color(0xFF3B82F6) : const Color(0xFF0F172A),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: isSel ? const Color(0xFF60A5FA) : Colors.white12),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSel ? Colors.white : Colors.white70,
            fontSize: 10.5,
            fontWeight: isSel ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    );
  }

  Widget _metricTile(String label, String value, IconData icon, Color color) {
    return Expanded(
      child: Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: const TextStyle(color: Colors.white38, fontSize: 8.5, fontWeight: FontWeight.bold), overflow: TextOverflow.ellipsis),
                Text(value, style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.bold), overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _divider() => Container(
        height: 24,
        width: 1,
        color: Colors.white10,
        margin: const EdgeInsets.symmetric(horizontal: 10),
      );

  Widget _tabFilterButton(String title, String tabKey, {Color? accentColor}) {
    final isSelected = _activeTab == tabKey;
    return InkWell(
      onTap: () => setState(() => _activeTab = tabKey),
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFF3B82F6) : Colors.white.withOpacity(0.06),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: isSelected
                ? const Color(0xFF60A5FA)
                : (accentColor != null ? accentColor.withOpacity(0.5) : Colors.white10),
          ),
        ),
        child: Text(
          title,
          style: TextStyle(
            color: isSelected ? Colors.white : (accentColor ?? Colors.white70),
            fontSize: 10,
            fontWeight: isSelected || accentColor != null ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    );
  }

  Widget _th(String t, {bool isLeft = false, bool isRight = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
        child: Text(
          t,
          textAlign: isLeft ? TextAlign.left : (isRight ? TextAlign.right : TextAlign.center),
          style: const TextStyle(color: Colors.white54, fontSize: 9.5, fontWeight: FontWeight.bold),
        ),
      );

  Widget _td(String t, {bool isLeft = false, bool isRight = false, bool isBold = false, Color color = Colors.white}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 6),
        child: Text(
          t,
          textAlign: isLeft ? TextAlign.left : (isRight ? TextAlign.right : TextAlign.center),
          style: TextStyle(color: color, fontSize: 11, fontWeight: isBold ? FontWeight.bold : FontWeight.normal),
          overflow: TextOverflow.ellipsis,
        ),
      );
}
