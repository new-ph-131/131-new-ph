// FILE: lib/inventory_intel/app_stock/app_stock_movement_sheet.dart
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pharoah_erp/logic/challan_passbook_helper.dart';
import 'package:pharoah_erp/models.dart';
import 'package:pharoah_erp/pharoah_manager.dart';
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import 'app_stock_analytics_engine.dart';
import 'app_stock_pdf_and_export.dart';
import 'app_stock_theme.dart';

class AppStockMovementSheet extends StatefulWidget {
  final Medicine medicine;
  final String companyName;
  final String? initialBatch;
  final String initialTab;

  const AppStockMovementSheet({
    super.key,
    required this.medicine,
    required this.companyName,
    this.initialBatch,
    this.initialTab = "ALL",
  });

  @override
  State<AppStockMovementSheet> createState() => _AppStockMovementSheetState();
}

class _AppStockMovementSheetState extends State<AppStockMovementSheet> {
  late String _activeTab; // ALL, IN, OUT, RETURNS, CHALLANS
  late String _selectedBatch;
  bool _groupPendingChallans = true;
  bool _showChallanPartyBreakdown = false;
  String _challanStatusFilter = "ALL"; // ALL, Pending, Billed, Cancelled
  String _challanPartyQuery = "";
  int _challanPageLimit = 25;
  final TextEditingController _challanSearchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _activeTab = widget.initialTab;
    _selectedBatch = (widget.initialBatch != null && widget.initialBatch!.trim().isNotEmpty)
        ? widget.initialBatch!.trim()
        : "ALL_BATCHES";
  }

  @override
  void dispose() {
    _challanSearchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ph = Provider.of<PharoahManager>(context);
    final med = ph.medicines.firstWhere(
      (m) => (m.identityKey.isNotEmpty && m.identityKey == widget.medicine.identityKey) || m.id == widget.medicine.id,
      orElse: () => widget.medicine,
    );
    final result = AppStockAnalyticsEngine.buildMovementTransactions(
      ph,
      med,
      groupPendingChallans: _groupPendingChallans,
    );
    final rawTxns = result.rawTxns;
    final allBatches = result.batchLabels;
    final challanSummary = result.challanSummary;

    if (_selectedBatch != "ALL_BATCHES" && !allBatches.contains(_selectedBatch)) {
      allBatches.add(_selectedBatch);
    }

    final batchScopedTxns = _selectedBatch == "ALL_BATCHES"
        ? rawTxns
        : rawTxns.where((t) => t['batch'] == _selectedBatch).toList();

    double running = 0.0;
    for (final t in batchScopedTxns) {
      running += (t['inQty'] as double) - (t['outQty'] as double);
      t['balance'] = running;
    }

    final filteredTxns = batchScopedTxns.where((t) {
      if (_activeTab == "IN") return (t['inQty'] as double) > 0;
      if (_activeTab == "OUT") return (t['outQty'] as double) > 0;
      if (_activeTab == "RETURNS") {
        return t['type'] == 'CREDIT_NOTE' || t['type'] == 'DEBIT_NOTE';
      }
      return true;
    }).toList();

    final displayList = filteredTxns.reversed.toList();
    final double totalIn = filteredTxns.fold(0.0, (s, t) => s + (t['inQty'] as double));
    final double totalOut = filteredTxns.fold(0.0, (s, t) => s + (t['outQty'] as double));

    // Scoped challan drill-down entries
    final String partyQ = _challanPartyQuery.trim().toUpperCase();
    final List<ChallanPassbookEntry> scopedChallanEntries = challanSummary.allEntries.where((e) {
      if (_selectedBatch != "ALL_BATCHES" && e.batch != _selectedBatch) return false;
      if (_challanStatusFilter != "ALL" && e.status != _challanStatusFilter) return false;
      if (partyQ.isNotEmpty &&
          !e.partyName.toUpperCase().contains(partyQ) &&
          !e.docNo.toUpperCase().contains(partyQ)) {
        return false;
      }
      return true;
    }).toList();

    final double liveBal = _selectedBatch == "ALL_BATCHES" ? med.stock : running;
    final double postedBal = liveBal - challanSummary.netPendingImpact;

    return Scaffold(
      backgroundColor: MargStockTheme.canvas,
      appBar: AppBar(
        backgroundColor: MargStockTheme.headerDark,
        foregroundColor: Colors.white,
        elevation: 0,
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              med.name,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              "360° Passbook • ${widget.companyName} • ${med.packing}",
              style: const TextStyle(fontSize: 10.5, color: Colors.white70),
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: "Print Movement Passbook PDF",
            icon: const Icon(Icons.print_rounded),
            onPressed: () async {
              final bytes = await AppStockPdfAndExport.generateItemMovementLedgerPdfBytes(
                medicine: med,
                companyName: widget.companyName,
                movements: displayList,
                ph: ph,
              );
              await Printing.layoutPdf(
                onLayout: (_) async => bytes,
                name: "Item_Passbook_${med.name}",
              );
            },
          ),
        ],
      ),
      body: Column(
        children: [
          // Top Product Rate Strip
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            color: MargStockTheme.headerMid,
            child: Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                _headerInfo("Code", med.systemId.isNotEmpty ? med.systemId : med.id),
                _headerInfo("On Hand", "${formatQty(med.stock)} Qty"),
                _headerInfo("Pur Rate", "₹${med.purRate.toStringAsFixed(2)}"),
                _headerInfo("MRP", "₹${med.mrp.toStringAsFixed(2)}"),
              ],
            ),
          ),

          // 4 Summary KPI Tiles
          Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            color: MargStockTheme.cardBg,
            child: Row(
              children: [
                _kpiBox("TOTAL IN (+)", "+${formatQty(totalIn)}", MargStockTheme.stockOk, MargStockTheme.stockOkBg),
                const SizedBox(width: 8),
                _kpiBox("TOTAL OUT (-)", "-${formatQty(totalOut)}", MargStockTheme.stockAlert, MargStockTheme.stockAlertBg),
                const SizedBox(width: 8),
                _kpiBox(
                  _selectedBatch == "ALL_BATCHES" ? "LIVE BAL" : "BATCH BAL",
                  formatQty(liveBal),
                  MargStockTheme.codeBlue,
                  MargStockTheme.codeBlueBg,
                ),
                const SizedBox(width: 8),
                _kpiBox("TXNS", "${filteredTxns.length}", MargStockTheme.headerDark, MargStockTheme.accentLight),
              ],
            ),
          ),

          // Layer 1: Compact Collapsible Challan Impact Summary Strip
          if (challanSummary.totalAllRows > 0)
            _buildChallanSummaryStrip(challanSummary, postedBal, liveBal),

          // Tabs + Batch Filter Bar
          Container(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
            decoration: const BoxDecoration(
              color: MargStockTheme.cardBg,
              border: Border(bottom: BorderSide(color: MargStockTheme.border)),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            _tabChip("ALL", "All"),
                            const SizedBox(width: 6),
                            _tabChip("IN", "Inward (+)"),
                            const SizedBox(width: 6),
                            _tabChip("OUT", "Outward (-)"),
                            const SizedBox(width: 6),
                            _tabChip("RETURNS", "Returns"),
                            if (challanSummary.totalAllRows > 0) ...[
                              const SizedBox(width: 6),
                              _tabChip("CHALLANS", "Challans (${challanSummary.totalAllRows})"),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      height: 34,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: MargStockTheme.canvas,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: MargStockTheme.border),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: _selectedBatch,
                          style: const TextStyle(
                            color: MargStockTheme.textPrimary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.bold,
                          ),
                          items: [
                            const DropdownMenuItem(value: "ALL_BATCHES", child: Text("All Batches")),
                            ...allBatches.map((b) => DropdownMenuItem(value: b, child: Text(b))),
                          ],
                          onChanged: (v) {
                            if (v != null) setState(() => _selectedBatch = v);
                          },
                        ),
                      ),
                    ),
                  ],
                ),
                if (_activeTab != "CHALLANS" && challanSummary.pendingEntries.length > 3)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(
                      children: [
                        InkWell(
                          onTap: () => setState(() => _groupPendingChallans = !_groupPendingChallans),
                          borderRadius: BorderRadius.circular(6),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                            decoration: BoxDecoration(
                              color: _groupPendingChallans ? const Color(0xFFFEF3C7) : MargStockTheme.canvas,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: _groupPendingChallans ? const Color(0xFFF59E0B) : MargStockTheme.border,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  _groupPendingChallans ? Icons.layers_rounded : Icons.list_alt_rounded,
                                  size: 13,
                                  color: _groupPendingChallans ? const Color(0xFFB45309) : MargStockTheme.textSecondary,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  _groupPendingChallans
                                      ? "Pending Challans Grouped by Party (${challanSummary.pendingEntries.length})"
                                      : "Showing Individual Pending Challans (${challanSummary.pendingEntries.length})",
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    color: _groupPendingChallans ? const Color(0xFFB45309) : MargStockTheme.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),

          // Body: Either Layer 3 Dedicated Challans Tab OR Layer 2 Main Movement Timeline
          Expanded(
            child: _activeTab == "CHALLANS"
                ? _buildChallanDrilldownBody(scopedChallanEntries)
                : _buildTimelineBody(displayList),
          ),
        ],
      ),
    );
  }

  Widget _buildChallanSummaryStrip(ChallanPassbookSummary summary, double postedBal, double liveBal) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      color: MargStockTheme.cardBg,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFFFFFBEB),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFFFCD34D)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.local_shipping_outlined, size: 15, color: Color(0xFFB45309)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    "Challan: ${summary.totalPendingDocs} Pending "
                    "(${summary.pendingOutQty > 0 ? '-${formatQty(summary.pendingOutQty)} Out' : '0 Out'}"
                    "${summary.pendingInQty > 0 ? ', +${formatQty(summary.pendingInQty)} In' : ''})  •  "
                    "${summary.billedCount} Billed  •  Posted: ${formatQty(postedBal)} -> Live: ${formatQty(liveBal)}",
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF92400E),
                    ),
                  ),
                ),
                InkWell(
                  onTap: () => setState(() => _showChallanPartyBreakdown = !_showChallanPartyBreakdown),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFEF3C7),
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: const Color(0xFFF59E0B).withOpacity(0.5)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _showChallanPartyBreakdown ? "Hide" : "Parties (${summary.partySummaries.length})",
                          style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Color(0xFFB45309)),
                        ),
                        Icon(
                          _showChallanPartyBreakdown ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                          size: 14,
                          color: const Color(0xFFB45309),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            if (_showChallanPartyBreakdown) ...[
              const SizedBox(height: 6),
              const Divider(height: 1, color: Color(0xFFFDE68A)),
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 145),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: summary.partySummaries.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 4),
                  itemBuilder: (_, idx) {
                    final pg = summary.partySummaries[idx];
                    return InkWell(
                      onTap: () {
                        setState(() {
                          _activeTab = "CHALLANS";
                          _challanPartyQuery = pg.partyName;
                          _challanSearchCtrl.text = pg.partyName;
                          _challanPageLimit = 25;
                        });
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: const Color(0xFFFDE68A)),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                pg.partyName,
                                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: MargStockTheme.textPrimary),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (pg.pendingOutQty > 0)
                              Text(
                                "${pg.pendingOutCount} SC (-${formatQty(pg.pendingOutQty)})  ",
                                style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: Color(0xFFB45309)),
                              ),
                            if (pg.pendingInQty > 0)
                              Text(
                                "${pg.pendingInCount} PC (+${formatQty(pg.pendingInQty)})  ",
                                style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: Color(0xFF0F766E)),
                              ),
                            if (pg.billedCount > 0)
                              Text(
                                "${pg.billedCount} Billed",
                                style: const TextStyle(fontSize: 10, color: MargStockTheme.textMuted),
                              ),
                            const SizedBox(width: 4),
                            const Icon(Icons.chevron_right, size: 14, color: MargStockTheme.textMuted),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTimelineBody(List<Map<String, dynamic>> displayList) {
    if (displayList.isEmpty) {
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.history_toggle_off_rounded, size: 44, color: MargStockTheme.textMuted),
            SizedBox(height: 8),
            Text(
              "No stock movements found for this filter",
              style: TextStyle(color: MargStockTheme.textMuted, fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(12),
      itemCount: displayList.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final t = displayList[index];
        final double inQ = (t['inQty'] as double?) ?? 0.0;
        final double outQ = (t['outQty'] as double?) ?? 0.0;
        final double rate = (t['rate'] as double?) ?? 0.0;
        final double bal = (t['balance'] as double?) ?? 0.0;
        final Color tColor = t['color'] as Color;
        final IconData tIcon = t['icon'] as IconData;
        final DateTime dt = t['date'] as DateTime;
        final bool isGrouped = t['isGroupedChallan'] == true;
        final String sourceTag = (t['sourceChallanTag'] ?? '').toString();

        return InkWell(
          onTap: isGrouped
              ? () => _showGroupBreakdownDialog(
                    context,
                    t['party'].toString(),
                    (t['groupEntries'] as List<ChallanPassbookEntry>? ?? const []),
                  )
              : null,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: MargStockTheme.cardBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: t['isChallanPending'] == true
                    ? const Color(0xFFFCD34D)
                    : MargStockTheme.border,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: tColor.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Icon(tIcon, size: 15, color: tColor),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  t['typeLabel'].toString(),
                                  style: TextStyle(
                                    color: tColor,
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (sourceTag.isNotEmpty) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFE0F2FE),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    sourceTag,
                                    style: const TextStyle(fontSize: 9.5, fontWeight: FontWeight.bold, color: Color(0xFF0369A1)),
                                  ),
                                ),
                              ],
                              if (isGrouped) ...[
                                const SizedBox(width: 6),
                                const Text(
                                  "(Tap to expand)",
                                  style: TextStyle(fontSize: 9.5, color: Color(0xFFB45309), fontWeight: FontWeight.w600),
                                ),
                              ],
                            ],
                          ),
                          Text(
                            "${DateFormat('dd MMM yyyy').format(dt)}  •  Doc: ${t['docNo']}",
                            style: const TextStyle(color: MargStockTheme.textMuted, fontSize: 10.5),
                          ),
                        ],
                      ),
                    ),
                    if (inQ > 0)
                      MargStockTheme.badge(
                        label: "+${formatQty(inQ)}",
                        fg: MargStockTheme.stockOk,
                        bg: MargStockTheme.stockOkBg,
                      ),
                    if (outQ > 0)
                      MargStockTheme.badge(
                        label: "-${formatQty(outQ)}",
                        fg: MargStockTheme.stockAlert,
                        bg: MargStockTheme.stockAlertBg,
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                const Divider(height: 1, color: MargStockTheme.divider),
                const SizedBox(height: 7),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        t['party'].toString(),
                        style: const TextStyle(
                          color: MargStockTheme.textPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      "Batch: ${t['batch']}",
                      style: const TextStyle(
                        color: MargStockTheme.textSecondary,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      "Rate: ₹${rate.toStringAsFixed(2)}${(t['exp']?.toString().isNotEmpty == true) ? '  •  Exp: ${t['exp']}' : ''}",
                      style: const TextStyle(color: MargStockTheme.textMuted, fontSize: 10.5),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: MargStockTheme.goldBg,
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(color: MargStockTheme.goldBorder.withOpacity(0.4)),
                      ),
                      child: Text(
                        "Bal: ${formatQty(bal)} Qty",
                        style: MargStockTheme.tabularNum.copyWith(
                          fontSize: 10.5,
                          color: MargStockTheme.goldText,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildChallanDrilldownBody(List<ChallanPassbookEntry> entries) {
    final visible = entries.take(_challanPageLimit).toList();
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          color: MargStockTheme.cardBg,
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 36,
                      child: TextField(
                        controller: _challanSearchCtrl,
                        style: const TextStyle(fontSize: 12, color: MargStockTheme.textPrimary),
                        decoration: InputDecoration(
                          hintText: "Search party or challan #...",
                          hintStyle: const TextStyle(fontSize: 11.5, color: MargStockTheme.textMuted),
                          prefixIcon: const Icon(Icons.search, size: 17, color: MargStockTheme.textMuted),
                          suffixIcon: _challanPartyQuery.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.close, size: 16),
                                  onPressed: () => setState(() {
                                    _challanPartyQuery = "";
                                    _challanSearchCtrl.clear();
                                    _challanPageLimit = 25;
                                  }),
                                )
                              : null,
                          filled: true,
                          fillColor: MargStockTheme.canvas,
                          contentPadding: const EdgeInsets.symmetric(vertical: 0, horizontal: 10),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: const BorderSide(color: MargStockTheme.border),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: const BorderSide(color: MargStockTheme.border),
                          ),
                        ),
                        onChanged: (v) => setState(() {
                          _challanPartyQuery = v;
                          _challanPageLimit = 25;
                        }),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _statusChip("ALL", "All"),
                    const SizedBox(width: 6),
                    _statusChip("Pending", "Pending (Live Stock)"),
                    const SizedBox(width: 6),
                    _statusChip("Billed", "Billed (Converted)"),
                    const SizedBox(width: 6),
                    _statusChip("Cancelled", "Cancelled"),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: entries.isEmpty
              ? const Center(
                  child: Text(
                    "No challan records match this filter.",
                    style: TextStyle(color: MargStockTheme.textMuted, fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: visible.length + (entries.length > visible.length ? 1 : 0),
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    if (index == visible.length) {
                      final remaining = entries.length - visible.length;
                      return OutlinedButton.icon(
                        icon: const Icon(Icons.expand_more_rounded, size: 18),
                        label: Text("Load 25 more ($remaining remaining)"),
                        onPressed: () => setState(() => _challanPageLimit += 25),
                      );
                    }
                    final e = visible[index];
                    final Color stColor = e.isPendingLive
                        ? const Color(0xFFB45309)
                        : (e.status == "Billed" ? MargStockTheme.codeBlue : MargStockTheme.textMuted);
                    final Color stBg = e.isPendingLive
                        ? const Color(0xFFFEF3C7)
                        : (e.status == "Billed" ? MargStockTheme.codeBlueBg : MargStockTheme.canvas);

                    return Container(
                      padding: const EdgeInsets.all(11),
                      decoration: BoxDecoration(
                        color: MargStockTheme.cardBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: e.isPendingLive ? const Color(0xFFFCD34D) : MargStockTheme.border,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  "${e.isSale ? 'Sale Challan' : 'Purchase Challan'} • ${e.docNo}",
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: e.isSale ? const Color(0xFFB45309) : const Color(0xFF0F766E),
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              MargStockTheme.badge(
                                label: e.isPendingLive
                                    ? "PENDING (LIVE)"
                                    : (e.status == "Billed" ? "BILLED" : "CANCELLED"),
                                fg: stColor,
                                bg: stBg,
                              ),
                              const SizedBox(width: 6),
                              MargStockTheme.badge(
                                label: "${e.isSale ? '-' : '+'}${formatQty(e.qty)}",
                                fg: e.isSale ? MargStockTheme.stockAlert : MargStockTheme.stockOk,
                                bg: e.isSale ? MargStockTheme.stockAlertBg : MargStockTheme.stockOkBg,
                              ),
                            ],
                          ),
                          const SizedBox(height: 5),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  e.partyName,
                                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: MargStockTheme.textPrimary),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Text(
                                "${DateFormat('dd MMM yyyy').format(e.date)} • Batch: ${e.batch}",
                                style: const TextStyle(fontSize: 10.5, color: MargStockTheme.textMuted),
                              ),
                            ],
                          ),
                          if (e.billedRef.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              "Converted -> ${e.billedRef}",
                              style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: MargStockTheme.codeBlue),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  void _showGroupBreakdownDialog(
    BuildContext context,
    String title,
    List<ChallanPassbookEntry> groupEntries,
  ) {
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
        content: SizedBox(
          width: double.maxFinite,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: groupEntries.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (_, idx) {
                final e = groupEntries[idx];
                return ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(e.docNo, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                  subtitle: Text("${DateFormat('dd MMM yyyy').format(e.date)} • Batch: ${e.batch}", style: const TextStyle(fontSize: 11)),
                  trailing: Text(
                    "${e.isSale ? '-' : '+'}${formatQty(e.qty)} Qty",
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: e.isSale ? MargStockTheme.stockAlert : MargStockTheme.stockOk,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text("Close")),
        ],
      ),
    );
  }

  Widget _statusChip(String key, String label) {
    final bool isSel = _challanStatusFilter == key;
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.bold,
          color: isSel ? Colors.white : MargStockTheme.textPrimary,
        ),
      ),
      selected: isSel,
      selectedColor: MargStockTheme.codeBlue,
      backgroundColor: MargStockTheme.canvas,
      onSelected: (_) => setState(() {
        _challanStatusFilter = key;
        _challanPageLimit = 25;
      }),
    );
  }

  Widget _headerInfo(String label, String val) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text("$label: ", style: const TextStyle(color: Colors.white70, fontSize: 11)),
        Text(val, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
      ],
    );
  }

  Widget _kpiBox(String label, String val, Color fg, Color bg) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: fg.withOpacity(0.25)),
        ),
        child: Column(
          children: [
            Text(label, style: TextStyle(color: fg, fontSize: 8.5, fontWeight: FontWeight.bold)),
            const SizedBox(height: 2),
            Text(
              val,
              style: MargStockTheme.tabularNum.copyWith(color: fg, fontSize: 13.5),
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  Widget _tabChip(String key, String label) {
    final bool isSel = _activeTab == key;
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          color: isSel ? Colors.white : MargStockTheme.textPrimary,
          fontSize: 11.5,
          fontWeight: FontWeight.bold,
        ),
      ),
      selected: isSel,
      selectedColor: MargStockTheme.headerDark,
      backgroundColor: MargStockTheme.canvas,
      side: BorderSide(color: isSel ? MargStockTheme.headerDark : MargStockTheme.border),
      onSelected: (_) => setState(() => _activeTab = key),
    );
  }
}
