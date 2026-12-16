import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../app_date_logic.dart';
import '../logic/challan_passbook_helper.dart';
import '../pharoah_manager.dart';
import '../models.dart';
import '../pdf/statements/item_ledger_pdf.dart';

class ItemMovementLedgerView extends StatefulWidget {
  const ItemMovementLedgerView({super.key});
  @override
  State<ItemMovementLedgerView> createState() => _ItemMovementLedgerViewState();
}

class _ItemMovementLedgerViewState extends State<ItemMovementLedgerView> {
  Medicine? selectedMed;
  String medSearch = "";
  bool _showChallanTab = false;
  bool _groupPendingChallans = true;
  int _challanPageLimit = 25;

  @override
  Widget build(BuildContext context) {
    final ph = Provider.of<PharoahManager>(context);
    final Medicine? liveMed = selectedMed == null
        ? null
        : ph.medicines.firstWhere(
            (m) =>
                (selectedMed!.identityKey.isNotEmpty && m.identityKey == selectedMed!.identityKey) ||
                m.id == selectedMed!.id,
            orElse: () => selectedMed!,
          );

    ChallanPassbookSummary? challanSummary;
    List<Map<String, dynamic>> movement = [];
    if (liveMed != null) {
      challanSummary = ChallanPassbookHelper.analyzeForMedicine(
        medicine: liveMed,
        saleChallans: ph.saleChallans,
        purchaseChallans: ph.purchaseChallans,
        sales: ph.sales,
        purchases: ph.purchases,
      );
      movement = _calculateMovement(ph, liveMed, challanSummary);
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF0F2F5),
      appBar: AppBar(
        title: Text(liveMed == null ? "Item Ledger" : liveMed.name),
        backgroundColor: Colors.blue.shade900,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            icon: const Icon(Icons.picture_as_pdf),
            onPressed: () async {
              if (liveMed == null) return;
              await ItemLedgerPdf.generate(
                shop: ph.activeCompany!,
                med: liveMed,
                movementData: movement.reversed.toList(),
              );
            },
          )
        ],
      ),
      body: Column(
        children: [
          _buildMedicineSelector(ph, liveMed),
          if (liveMed != null) _buildProductQuickStats(liveMed, challanSummary!),
          if (liveMed != null && challanSummary!.totalAllRows > 0)
            _buildChallanControlsBar(challanSummary),
          Expanded(
            child: liveMed == null
                ? _buildInitialState(ph)
                : (_showChallanTab
                    ? _buildChallanHistoryList(challanSummary!)
                    : _buildMovementTimeline(movement)),
          ),
        ],
      ),
    );
  }

  List<Map<String, dynamic>> _calculateMovement(
    PharoahManager ph,
    Medicine med,
    ChallanPassbookSummary challanSummary,
  ) {
    bool matchesMed(String mId, [String mName = '']) =>
        mId == med.id ||
        (med.systemId.isNotEmpty && mId == med.systemId) ||
        (med.identityKey.isNotEmpty && mId == med.identityKey) ||
        (mName.trim().isNotEmpty &&
            med.name.trim().isNotEmpty &&
            mName.trim().toUpperCase() == med.name.trim().toUpperCase());

    List<Map<String, dynamic>> history = [];
    for (var p in ph.purchases.where((p) => p.isDeleted != 1)) {
      final tag = challanSummary.billToChallanTag["PUR:${p.id.trim()}"] ?? "";
      for (var it in p.items.where((it) => matchesMed(it.medicineID, it.name))) {
        history.add({
          'date': p.date,
          'type': tag.isNotEmpty ? 'PURCHASE ($tag)' : 'PURCHASE',
          'party': p.distributorName,
          'in': it.qty + it.freeQty,
          'out': 0.0,
          'batch': it.batch,
          'ref': p.billNo,
        });
      }
    }
    for (var s in ph.sales.where((s) => s.isDeleted != 1 && (s.status.isEmpty || s.status == "Active"))) {
      final tag = challanSummary.billToChallanTag["SALE:${s.id.trim()}"] ?? "";
      for (var it in s.items.where((it) => matchesMed(it.medicineID, it.name))) {
        history.add({
          'date': s.date,
          'type': tag.isNotEmpty ? 'SALE ($tag)' : 'SALE',
          'party': s.partyName,
          'in': 0.0,
          'out': it.qty + it.freeQty,
          'batch': it.batch,
          'ref': s.billNo,
        });
      }
    }
    for (var r in ph.saleReturns.where((r) => r.isDeleted != 1 && (r.status.isEmpty || r.status == "Active"))) {
      for (var it in r.items.where((it) => matchesMed(it.medicineID, it.name) && !it.isBreakage)) {
        history.add({
          'date': r.date,
          'type': 'SALE RETURN',
          'party': r.partyName,
          'in': it.qty + it.freeQty,
          'out': 0.0,
          'batch': it.batch,
          'ref': r.billNo,
        });
      }
    }
    for (var r in ph.purchaseReturns.where((r) => r.isDeleted != 1 && (r.status.isEmpty || r.status == "Active"))) {
      for (var it in r.items.where((it) => matchesMed(it.medicineID, it.name) && !it.isBreakage)) {
        history.add({
          'date': r.date,
          'type': 'PURCHASE RETURN',
          'party': r.distributorName,
          'in': 0.0,
          'out': it.qty + it.freeQty,
          'batch': it.batch,
          'ref': r.billNo,
        });
      }
    }

    final batches = ph.getBatchesForMedicine(med);
    for (var b in batches) {
      if (b.openingQty != 0) {
        final openCtx = AppDateLogic.resolveOpeningContext(
          activeFY: ph.currentFY,
          availableFys: ph.activeCompany?.fYears,
          explicitSourceFY: b.openingSourceFY,
          explicitOpeningDate: b.parsedOpeningDate,
        );
        history.add({
          'date': openCtx.openingDate,
          'type': 'OPENING',
          'party': openCtx.isCarriedForward
              ? 'Opening Stock (B/F FY ${openCtx.sourceFY})'
              : 'Opening Stock',
          'in': b.openingQty > 0 ? b.openingQty : 0.0,
          'out': b.openingQty < 0 ? b.openingQty.abs() : 0.0,
          'batch': b.batch,
          'ref': openCtx.isCarriedForward ? 'FY ${openCtx.sourceFY}' : 'OPENING',
          'sortOrder': 0,
        });
      }
      if (b.adjustmentQty != 0) {
        history.add({
          'date': b.updatedAt > 0 ? DateTime.fromMillisecondsSinceEpoch(b.updatedAt) : DateTime.now(),
          'type': 'ADJ',
          'party': b.adjReason.isNotEmpty ? 'Stock Adj (${b.adjReason})' : 'Stock Adjustment',
          'in': b.adjustmentQty > 0 ? b.adjustmentQty : 0.0,
          'out': b.adjustmentQty < 0 ? b.adjustmentQty.abs() : 0.0,
          'batch': b.batch,
          'ref': 'ADJ',
          'sortOrder': 2,
        });
      }
    }

    // Pending Live Challans (grouped when > 3 to avoid clutter)
    final pendingRows = challanSummary.buildTimelineChallanRows(
      groupByParty: _groupPendingChallans,
      isDark: false,
    );
    for (final r in pendingRows) {
      history.add({
        'date': r['date'],
        'type': r['typeLabel'],
        'party': "${r['party']} (${r['docNo']})",
        'in': (r['inQty'] as double),
        'out': (r['outQty'] as double),
        'batch': r['batch'],
        'ref': r['docNo'],
        'groupEntries': r['groupEntries'],
        'isGroupedChallan': r['isGroupedChallan'] == true,
      });
    }

    history.sort((a, b) {
      final int soA = (a['sortOrder'] as int?) ?? 1;
      final int soB = (b['sortOrder'] as int?) ?? 1;
      if (soA == 0 && soB != 0) return -1;
      if (soB == 0 && soA != 0) return 1;
      return (a['date'] as DateTime).compareTo(b['date'] as DateTime);
    });
    double runningStock = 0.0;
    for (var entry in history) {
      runningStock += ((entry['in'] as double) - (entry['out'] as double));
      entry['bal'] = runningStock;
    }
    return history.reversed.toList();
  }

  Widget _buildMedicineSelector(PharoahManager ph, Medicine? liveMed) => Container(
        padding: const EdgeInsets.all(15),
        color: Colors.white,
        child: liveMed == null
            ? TextField(
                decoration: const InputDecoration(hintText: "Search Product...", prefixIcon: Icon(Icons.search)),
                onChanged: (v) => setState(() => medSearch = v),
              )
            : ListTile(
                tileColor: Colors.blue.shade50,
                title: Text(liveMed.name),
                trailing: IconButton(
                  icon: const Icon(Icons.cancel),
                  onPressed: () => setState(() {
                    selectedMed = null;
                    _showChallanTab = false;
                  }),
                ),
              ),
      );

  Widget _buildProductQuickStats(Medicine liveMed, ChallanPassbookSummary summary) => Container(
        padding: const EdgeInsets.all(10),
        color: Colors.blue.shade900,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            _quickStat("LIVE STOCK", formatQty(liveMed.stock)),
            _quickStat("PENDING CHALLAN", "In +${formatQty(summary.pendingInQty)} / Out -${formatQty(summary.pendingOutQty)}"),
            _quickStat("MRP", "₹${liveMed.mrp}"),
          ],
        ),
      );

  Widget _buildChallanControlsBar(ChallanPassbookSummary summary) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        color: Colors.white,
        child: Row(
          children: [
            ChoiceChip(
              label: const Text("Timeline", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
              selected: !_showChallanTab,
              onSelected: (_) => setState(() => _showChallanTab = false),
            ),
            const SizedBox(width: 8),
            ChoiceChip(
              label: Text("Challans (${summary.totalAllRows})", style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
              selected: _showChallanTab,
              onSelected: (_) => setState(() => _showChallanTab = true),
            ),
            const Spacer(),
            if (!_showChallanTab && summary.pendingEntries.length > 3)
              TextButton.icon(
                onPressed: () => setState(() => _groupPendingChallans = !_groupPendingChallans),
                icon: Icon(_groupPendingChallans ? Icons.layers : Icons.view_list, size: 15),
                label: Text(_groupPendingChallans ? "Grouped" : "Ungrouped", style: const TextStyle(fontSize: 11)),
              ),
          ],
        ),
      );

  Widget _buildChallanHistoryList(ChallanPassbookSummary summary) {
    final visible = summary.allEntries.take(_challanPageLimit).toList();
    final hasMore = summary.allEntries.length > visible.length;
    return ListView.builder(
      itemCount: visible.length + (hasMore ? 1 : 0),
      itemBuilder: (c, i) {
        if (i == visible.length) {
          return Padding(
            padding: const EdgeInsets.all(12),
            child: OutlinedButton(
              onPressed: () => setState(() => _challanPageLimit += 25),
              child: Text("Load 25 More (${visible.length}/${summary.allEntries.length})"),
            ),
          );
        }
        final e = visible[i];
        return ListTile(
          title: Text("${e.docNo} • ${e.partyName}", style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
          subtitle: Text(
            "${DateFormat('dd/MM/yy').format(e.date)} • ${e.status}${e.billedRef.isNotEmpty ? ' -> ${e.billedRef}' : ''}",
            style: const TextStyle(fontSize: 11),
          ),
          trailing: Text(
            "${e.isSale ? '-' : '+'}${formatQty(e.qty)}",
            style: TextStyle(fontWeight: FontWeight.bold, color: e.isSale ? Colors.orange.shade800 : Colors.green.shade700),
          ),
        );
      },
    );
  }

  Widget _buildMovementTimeline(List<Map<String, dynamic>> data) => ListView.builder(
        itemCount: data.length,
        itemBuilder: (c, i) {
          final row = data[i];
          final bool isGrouped = row['isGroupedChallan'] == true;
          return ListTile(
            onTap: isGrouped && row['groupEntries'] is List<ChallanPassbookEntry>
                ? () {
                    final entries = row['groupEntries'] as List<ChallanPassbookEntry>;
                    showDialog(
                      context: context,
                      builder: (dc) => AlertDialog(
                        title: Text(row['party'].toString(), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
                        content: SizedBox(
                          width: double.maxFinite,
                          child: ListView(
                            shrinkWrap: true,
                            children: entries
                                .map((e) => ListTile(
                                      dense: true,
                                      title: Text(e.docNo),
                                      subtitle: Text(DateFormat('dd/MM/yy').format(e.date)),
                                      trailing: Text("${e.isSale ? '-' : '+'}${formatQty(e.qty)}"),
                                    ))
                                .toList(),
                          ),
                        ),
                        actions: [TextButton(onPressed: () => Navigator.pop(dc), child: const Text("Close"))],
                      ),
                    );
                  }
                : null,
            title: Text(row['party'].toString()),
            subtitle: Text(
              "${DateFormat('dd/MM/yy').format(row['date'] as DateTime)} | ${row['type']} | Bal: ${formatQty((row['bal'] as num).toDouble())}",
            ),
            trailing: Text("${(row['in'] as double) > 0 ? '+' : '-'}${(row['in'] as double) > 0 ? formatQty(row['in']) : formatQty(row['out'])}"),
          );
        },
      );

  Widget _buildInitialState(PharoahManager ph) {
    final list = ph.medicines.where((m) => m.name.toLowerCase().contains(medSearch.toLowerCase())).toList();
    return ListView.builder(
      itemCount: list.length,
      itemBuilder: (c, i) => ListTile(title: Text(list[i].name), onTap: () => setState(() => selectedMed = list[i])),
    );
  }

  Widget _quickStat(String l, String v) => Column(
        children: [
          Text(l, style: const TextStyle(color: Colors.white70, fontSize: 8)),
          Text(v, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 11.5)),
        ],
      );
}
