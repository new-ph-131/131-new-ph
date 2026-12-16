import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import 'package:pharoah_erp/app_date_logic.dart';
import 'package:pharoah_erp/logic/challan_passbook_helper.dart';
import 'package:pharoah_erp/pharoah_manager.dart';
import 'package:pharoah_erp/models.dart';
import 'package:pharoah_erp/bill_view_only.dart'; 
import 'package:pharoah_erp/purchase/purchase_view_only.dart';
import 'returns/sale_return_view.dart';
import 'returns/purchase_return_view.dart';

class ItemLedgerSearchView extends StatefulWidget {
  const ItemLedgerSearchView({super.key});
  @override State<ItemLedgerSearchView> createState() => _ItemLedgerSearchViewState();
}

class _ItemLedgerSearchViewState extends State<ItemLedgerSearchView> {
  String search = "";
  String filterType = "ALL"; 

  bool _isNearExpiry(String exp) {
    try {
      if (exp.isEmpty || !exp.contains('/')) return false;
      DateTime expiryDate = DateFormat('MM/yy').parse(exp);
      DateTime now = DateTime.now();
      int diffMonths = (expiryDate.year - now.year) * 12 + expiryDate.month - now.month;
      return diffMonths >= 0 && diffMonths <= 3;
    } catch (e) { return false; }
  }

  bool _isExpired(String exp) {
    try {
      if (exp.isEmpty || !exp.contains('/')) return false;
      DateTime expiryDate = DateFormat('MM/yy').parse(exp);
      DateTime lastDayOfMonth = DateTime(expiryDate.year, expiryDate.month + 1, 0);
      return lastDayOfMonth.isBefore(DateTime.now());
    } catch (e) { return false; }
  }

  @override Widget build(BuildContext context) {
    final ph = Provider.of<PharoahManager>(context);
    final filteredMeds = ph.medicines.where((m) {
      bool matchesSearch = m.name.toLowerCase().contains(search.toLowerCase());
      if (!matchesSearch) return false;
      var batches = ph.batchHistory[m.identityKey] ?? [];
      if (filterType == "NEAR") return batches.any((b) => _isNearExpiry(b.exp));
      if (filterType == "EXPIRED") return batches.any((b) => _isExpired(b.exp));
      return true;
    }).toList();

    return Scaffold(
      backgroundColor: const Color(0xFFF5F6F9),
      appBar: AppBar(title: const Text("Stock Ledger & Batch Tracker"), backgroundColor: Colors.teal.shade800, foregroundColor: Colors.white),
      body: Column(children: [
        Container(padding: const EdgeInsets.symmetric(vertical: 10), color: Colors.white, child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [_filterChip("ALL", Colors.blue), _filterChip("NEAR EXPIRY", Colors.orange), _filterChip("EXPIRED", Colors.red)])),
        Padding(padding: const EdgeInsets.all(15), child: TextField(decoration: InputDecoration(hintText: "Search Product Name...", prefixIcon: const Icon(Icons.search, color: Colors.teal), filled: true, fillColor: Colors.white, border: OutlineInputBorder(borderRadius: BorderRadius.circular(15), borderSide: BorderSide.none), contentPadding: EdgeInsets.zero), onChanged: (v) => setState(() => search = v))),
        Expanded(child: filteredMeds.isEmpty ? const Center(child: Text("No items found")) : ListView.builder(padding: const EdgeInsets.symmetric(horizontal: 10), itemCount: filteredMeds.length, itemBuilder: (c, i) {
              final med = filteredMeds[i];
              return Card(child: ListTile(leading: CircleAvatar(backgroundColor: Colors.teal.shade50, child: Icon(Icons.medication, color: Colors.teal.shade800)), title: Text(med.name, style: const TextStyle(fontWeight: FontWeight.bold)), subtitle: Text("Current Stock: ${med.stock.toStringAsFixed(1)} ${med.packing}"), trailing: const Icon(Icons.arrow_forward_ios, size: 14), onTap: () => Navigator.push(context, MaterialPageRoute(builder: (c) => ItemLedgerDetailView(medicine: med)))));
            }))
      ]),
    );
  }

  Widget _filterChip(String label, Color color) {
    bool isSel = filterType == label.split(" ")[0];
    return ActionChip(backgroundColor: isSel ? color : Colors.grey.shade100, label: Text(label, style: TextStyle(color: isSel ? Colors.white : Colors.black87, fontSize: 10, fontWeight: FontWeight.bold)), onPressed: () => setState(() => filterType = label.split(" ")[0]));
  }
}

class ItemLedgerDetailView extends StatefulWidget {
  final Medicine medicine;
  const ItemLedgerDetailView({super.key, required this.medicine});
  @override State<ItemLedgerDetailView> createState() => _ItemLedgerDetailViewState();
}

class _ItemLedgerDetailViewState extends State<ItemLedgerDetailView> {
  String selectedBatch = "ALL";
  bool _groupPendingChallans = true;

  @override Widget build(BuildContext context) {
    final ph = Provider.of<PharoahManager>(context);
    final med = ph.medicines.firstWhere(
      (m) =>
          (widget.medicine.identityKey.isNotEmpty && m.identityKey == widget.medicine.identityKey) ||
          m.id == widget.medicine.id,
      orElse: () => widget.medicine,
    );
    List<Map<String, dynamic>> history = [];
    Map<String, double> batchStockMap = {};

    final challanSummary = ChallanPassbookHelper.analyzeForMedicine(
      medicine: med,
      saleChallans: ph.saleChallans,
      purchaseChallans: ph.purchaseChallans,
      sales: ph.sales,
      purchases: ph.purchases,
    );

    bool matchesMed(String mId, [String mName = '']) =>
        mId == med.id ||
        (med.systemId.isNotEmpty && mId == med.systemId) ||
        (med.identityKey.isNotEmpty && mId == med.identityKey) ||
        (mName.trim().isNotEmpty &&
            med.name.trim().isNotEmpty &&
            mName.trim().toUpperCase() == med.name.trim().toUpperCase());
    String bLabel(String raw) => raw.trim().isEmpty ? "NO BATCH" : raw.trim().toUpperCase();

    // 0. Seed Batch Opening Stock + Manual Adjustments so batch totals match ON HAND
    for (var b in (ph.batchHistory[med.identityKey] ?? [])) {
      final bKey = bLabel(b.batch);
      batchStockMap[bKey] = (batchStockMap[bKey] ?? 0) + b.openingQty + b.adjustmentQty;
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
          'qty': b.openingQty.abs(),
          'party': openCtx.isCarriedForward
              ? 'Opening Stock (B/F FY ${openCtx.sourceFY})'
              : 'Opening Stock',
          'bill': null,
          'batch': bKey,
          'isIn': b.openingQty > 0,
          'sortOrder': 0,
        });
      }
      if (b.adjustmentQty != 0) {
        history.add({
          'date': b.updatedAt > 0 ? DateTime.fromMillisecondsSinceEpoch(b.updatedAt) : DateTime.now(),
          'type': 'ADJ',
          'qty': b.adjustmentQty.abs(),
          'party': b.adjReason.isNotEmpty ? "Stock Adj (${b.adjReason})" : "Stock Adjustment",
          'bill': null,
          'batch': bKey,
          'isIn': b.adjustmentQty > 0,
        });
      }
    }

    // 1. Trace: Purchases (Stock IN +)
    for (var p in ph.purchases.where((p) => p.isDeleted != 1)) {
      for (var it in p.items.where((it) => matchesMed(it.medicineID, it.name))) {
        final bKey = bLabel(it.batch);
        history.add({'date': p.date, 'type': 'PUR', 'qty': it.qty + it.freeQty, 'party': p.distributorName, 'bill': p, 'batch': bKey, 'isIn': true});
        batchStockMap[bKey] = (batchStockMap[bKey] ?? 0) + (it.qty + it.freeQty);
      }
    }

    // 2. Trace: Sales (Stock OUT -)
    for (var s in ph.sales.where((s) => s.isDeleted != 1 && (s.status.isEmpty || s.status == "Active"))) {
      for (var it in s.items.where((it) => matchesMed(it.medicineID, it.name))) {
        final bKey = bLabel(it.batch);
        history.add({'date': s.date, 'type': 'SALE', 'qty': it.qty + it.freeQty, 'party': s.partyName, 'bill': s, 'batch': bKey, 'isIn': false});
        batchStockMap[bKey] = (batchStockMap[bKey] ?? 0) - (it.qty + it.freeQty);
      }
    }

    // 3. Sale Returns (CN) -> Stock IN + (If Sellable)
    for (var r in ph.saleReturns.where((r) => r.isDeleted != 1 && (r.status.isEmpty || r.status == "Active"))) {
      for (var it in r.items.where((it) => matchesMed(it.medicineID, it.name))) {
        final bKey = bLabel(it.batch);
        bool isSellable = it.isBreakage == false;
        history.add({'date': r.date, 'type': isSellable ? 'SR-SELL' : 'SR-EXP', 'qty': it.qty + it.freeQty, 'party': r.partyName, 'bill': r, 'batch': bKey, 'isIn': isSellable, 'isBreakage': !isSellable});
        if (isSellable) batchStockMap[bKey] = (batchStockMap[bKey] ?? 0) + (it.qty + it.freeQty);
      }
    }

    // 4. Purchase Returns (DN) -> Stock OUT - (Only Sellable; Breakage/Expiry non-sellable does not deduct good stock)
    for (var r in ph.purchaseReturns.where((r) => r.isDeleted != 1 && (r.status.isEmpty || r.status == "Active"))) {
      for (var it in r.items.where((it) => matchesMed(it.medicineID, it.name))) {
        final bKey = bLabel(it.batch);
        bool isSellable = it.isBreakage == false;
        history.add({'date': r.date, 'type': isSellable ? 'PR-OUT' : 'PR-EXP', 'qty': it.qty + it.freeQty, 'party': r.distributorName, 'bill': r, 'batch': bKey, 'isIn': false, 'isBreakage': !isSellable});
        if (isSellable) batchStockMap[bKey] = (batchStockMap[bKey] ?? 0) - (it.qty + it.freeQty);
      }
    }

    // 5. Tag billed invoices & seed Pending Challans into batchStockMap + timeline
    for (final h in history) {
      if (h['type'] == 'PUR' && h['bill'] is Purchase) {
        final tag = challanSummary.billToChallanTag["PUR:${(h['bill'] as Purchase).id.trim()}"] ?? "";
        if (tag.isNotEmpty) h['type'] = "PUR ($tag)";
      } else if (h['type'] == 'SALE' && h['bill'] is Sale) {
        final tag = challanSummary.billToChallanTag["SALE:${(h['bill'] as Sale).id.trim()}"] ?? "";
        if (tag.isNotEmpty) h['type'] = "SALE ($tag)";
      }
    }

    for (final pe in challanSummary.pendingEntries) {
      final bKey = pe.batch.trim().isEmpty ? "NO BATCH" : pe.batch.trim().toUpperCase();
      batchStockMap[bKey] = (batchStockMap[bKey] ?? 0) + (pe.isSale ? -pe.qty : pe.qty);
    }

    for (final cr in challanSummary.buildTimelineChallanRows(
      groupByParty: _groupPendingChallans,
      isDark: false,
    )) {
      final bKey = cr['batch'].toString().trim().isEmpty
          ? "NO BATCH"
          : cr['batch'].toString().trim().toUpperCase();
      final bool isSale = (cr['outQty'] as double) > 0;
      history.add({
        'date': cr['date'],
        'type': cr['isGroupedChallan'] == true
            ? (isSale ? 'CHALLAN OUT (GRP)' : 'CHALLAN IN (GRP)')
            : (isSale ? 'CHALLAN OUT' : 'CHALLAN IN'),
        'qty': isSale ? (cr['outQty'] as double) : (cr['inQty'] as double),
        'party': "${cr['party']} (${cr['docNo']})",
        'bill': null,
        'batch': bKey,
        'isIn': !isSale,
        'isChallan': true,
        'groupEntries': cr['groupEntries'],
        'isGroupedChallan': cr['isGroupedChallan'] == true,
      });
    }

    history.sort((a, b) {
      final int cmp = (b['date'] as DateTime).compareTo(a['date'] as DateTime);
      if (cmp != 0) return cmp;
      final int soA = (a['sortOrder'] as int?) ?? 1;
      final int soB = (b['sortOrder'] as int?) ?? 1;
      return soB.compareTo(soA); // Keep OPENING at bottom in newest-first view
    });
    var displayHistory = selectedBatch == "ALL" ? history : history.where((h) => h['batch'] == selectedBatch).toList();

    return Scaffold(
      backgroundColor: const Color(0xFFF5F6F9),
      appBar: AppBar(title: Text(med.name), backgroundColor: Colors.teal.shade800, foregroundColor: Colors.white),
      body: Column(children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.only(bottomLeft: Radius.circular(20), bottomRight: Radius.circular(20)),
          ),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _sumCol("ON HAND (LIVE)", med.stock, Colors.blue.shade900),
                  if (challanSummary.pendingOutQty > 0)
                    _sumCol("PENDING OUT", challanSummary.pendingOutQty, Colors.orange.shade800),
                  if (challanSummary.pendingInQty > 0)
                    _sumCol("PENDING IN", challanSummary.pendingInQty, Colors.teal.shade700),
                ],
              ),
              if (challanSummary.totalAllRows > 0) ...[
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    TextButton.icon(
                      onPressed: () => _showAllChallansSheet(context, challanSummary),
                      icon: const Icon(Icons.local_shipping_outlined, size: 16),
                      label: Text(
                        "View All Challans (${challanSummary.totalAllRows})",
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                    ),
                    if (challanSummary.pendingEntries.length > 3)
                      TextButton.icon(
                        onPressed: () => setState(() => _groupPendingChallans = !_groupPendingChallans),
                        icon: Icon(_groupPendingChallans ? Icons.layers : Icons.view_list, size: 16),
                        label: Text(
                          _groupPendingChallans ? "Grouped" : "Ungrouped",
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        
        SizedBox(height: 65, child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10), children: [ChoiceChip(label: const Text("ALL BATCHES"), selected: selectedBatch == "ALL", onSelected: (v)=>setState(()=>selectedBatch="ALL")), ...batchStockMap.entries.map((e) => Padding(padding: const EdgeInsets.only(left: 8), child: ChoiceChip(label: Text("${e.key} (${formatQty(e.value)})"), selected: selectedBatch == e.key, onSelected: (v) => setState(() => selectedBatch = e.key)))).toList()])),
        
        Expanded(child: displayHistory.isEmpty ? const Center(child: Text("No transactions found")) : ListView.builder(padding: const EdgeInsets.all(10), itemCount: displayHistory.length, itemBuilder: (c, i) {
              final h = displayHistory[i];
              bool isIn = h['isIn'];
              bool isBrk = h['isBreakage'] == true;
              return Card(child: ListTile(
                onTap: () {
                   if (h['isGroupedChallan'] == true && h['groupEntries'] is List<ChallanPassbookEntry>) {
                     final entries = h['groupEntries'] as List<ChallanPassbookEntry>;
                     showDialog(
                       context: context,
                       builder: (dc) => AlertDialog(
                         title: Text(h['party'].toString(), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
                         content: SizedBox(
                           width: double.maxFinite,
                           child: ListView(
                             shrinkWrap: true,
                             children: entries.map((e) => ListTile(
                               dense: true,
                               title: Text(e.docNo),
                               subtitle: Text("${DateFormat('dd/MM/yy').format(e.date)} • Batch: ${e.batch}"),
                               trailing: Text("${e.isSale ? '-' : '+'}${formatQty(e.qty)}"),
                             )).toList(),
                           ),
                         ),
                         actions: [TextButton(onPressed: () => Navigator.pop(dc), child: const Text("Close"))],
                       ),
                     );
                     return;
                   }
                   // Deep Linking logic according to type
                   if (h['type'].toString().startsWith('SALE')) {
                     Navigator.push(context, MaterialPageRoute(builder: (c) => BillViewOnly(sale: h['bill'], party: ph.parties.firstWhere((p)=>p.name == h['party'], orElse: ()=>Party(id:'0', name:h['party'])))));
                   } else if (h['type'].toString().startsWith('PUR')) {
                     Navigator.push(context, MaterialPageRoute(builder: (c) => PurchaseViewOnly(purchase: h['bill'])));
                   } else if (h['type'].startsWith('SR')) {
                     Navigator.push(context, MaterialPageRoute(builder: (c) => SaleReturnView(existingRecord: h['bill'], isReadOnly: true)));
                   } else if (h['type'].startsWith('PR')) {
                     Navigator.push(context, MaterialPageRoute(builder: (c) => PurchaseReturnView(existingRecord: h['bill'], isReadOnly: true)));
                   }
                },
                leading: CircleAvatar(backgroundColor: isBrk ? Colors.orange.shade50 : (isIn ? Colors.green.shade50 : Colors.red.shade50), child: Icon(isBrk ? Icons.inventory_2_outlined : (isIn ? Icons.south_west : Icons.north_east), color: isBrk ? Colors.orange.shade800 : (isIn ? Colors.green : Colors.red), size: 16)),
                title: Row(children: [
                  Container(padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2), decoration: BoxDecoration(color: isBrk ? Colors.orange.shade100 : Colors.blueGrey.shade100, borderRadius: BorderRadius.circular(4)), child: Text(h['type'], style: TextStyle(fontSize: 8, fontWeight: FontWeight.bold, color: isBrk ? Colors.orange.shade900 : Colors.black87))),
                  const SizedBox(width: 8),
                  Expanded(child: Text(h['party'], style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13), overflow: TextOverflow.ellipsis)),
                ]),
                subtitle: Text("${DateFormat('dd/MM/yy').format(h['date'])} | Batch: ${h['batch']}"),
                trailing: Text(isBrk ? "EXP ${formatQty(h['qty'])}" : "${isIn ? '+' : '-'} ${formatQty(h['qty'])}", style: TextStyle(fontWeight: FontWeight.bold, color: isBrk ? Colors.orange.shade800 : (isIn ? Colors.green : Colors.red))),
              ));
            }))
      ]),
    );
  }
  void _showAllChallansSheet(BuildContext context, ChallanPassbookSummary summary) {
    String statusFilter = "ALL";
    int limit = 25;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (sc) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final scoped = summary.allEntries.where((e) => statusFilter == "ALL" || e.status == statusFilter).toList();
          final visible = scoped.take(limit).toList();
          final hasMore = scoped.length > visible.length;
          return SizedBox(
            height: MediaQuery.of(context).size.height * 0.78,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Text("Challan History (${scoped.length})", style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                      const Spacer(),
                      IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(sc)),
                    ],
                  ),
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: ["ALL", "Pending", "Billed", "Cancelled"].map((st) => Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(st, style: const TextStyle(fontSize: 11)),
                        selected: statusFilter == st,
                        onSelected: (_) => setSheet(() { statusFilter = st; limit = 25; }),
                      ),
                    )).toList(),
                  ),
                ),
                const Divider(),
                Expanded(
                  child: ListView.builder(
                    itemCount: visible.length + (hasMore ? 1 : 0),
                    itemBuilder: (_, idx) {
                      if (idx == visible.length) {
                        return Padding(
                          padding: const EdgeInsets.all(12),
                          child: OutlinedButton(
                            onPressed: () => setSheet(() => limit += 25),
                            child: Text("Load 25 More (${visible.length}/${scoped.length})"),
                          ),
                        );
                      }
                      final e = visible[idx];
                      return ListTile(
                        dense: true,
                        title: Text("${e.docNo} • ${e.partyName}", style: const TextStyle(fontWeight: FontWeight.bold)),
                        subtitle: Text("${DateFormat('dd/MM/yy').format(e.date)} • ${e.status}${e.billedRef.isNotEmpty ? ' -> ${e.billedRef}' : ''}"),
                        trailing: Text("${e.isSale ? '-' : '+'}${formatQty(e.qty)}", style: TextStyle(fontWeight: FontWeight.bold, color: e.isSale ? Colors.orange.shade800 : Colors.green.shade700)),
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _sumCol(String t, double v, Color c) => Column(children: [Text(t, style: const TextStyle(fontSize: 9, fontWeight: FontWeight.bold)), Text(formatQty(v), style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: c))]);
}
