import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import 'package:pharoah_erp/app_date_logic.dart';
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

  @override Widget build(BuildContext context) {
    final ph = Provider.of<PharoahManager>(context);
    List<Map<String, dynamic>> history = [];
    Map<String, double> batchStockMap = {};

    bool matchesMed(String mId, [String mName = '']) =>
        mId == widget.medicine.id ||
        (widget.medicine.identityKey.isNotEmpty && mId == widget.medicine.identityKey) ||
        (mName.trim().isNotEmpty &&
            widget.medicine.name.trim().isNotEmpty &&
            mName.trim().toUpperCase() == widget.medicine.name.trim().toUpperCase());
    String bLabel(String raw) => raw.trim().isEmpty ? "NO BATCH" : raw.trim().toUpperCase();

    // 0. Seed Batch Opening Stock + Manual Adjustments so batch totals match ON HAND
    for (var b in (ph.batchHistory[widget.medicine.identityKey] ?? [])) {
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
      appBar: AppBar(title: Text(widget.medicine.name), backgroundColor: Colors.teal.shade800, foregroundColor: Colors.white),
      body: Column(children: [
        Container(padding: const EdgeInsets.all(20), decoration: const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.only(bottomLeft: Radius.circular(20), bottomRight: Radius.circular(20))), child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [_sumCol("ON HAND", widget.medicine.stock, Colors.blue.shade900)])),
        
        SizedBox(height: 65, child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10), children: [ChoiceChip(label: const Text("ALL BATCHES"), selected: selectedBatch == "ALL", onSelected: (v)=>setState(()=>selectedBatch="ALL")), ...batchStockMap.entries.map((e) => Padding(padding: const EdgeInsets.only(left: 8), child: ChoiceChip(label: Text("${e.key} (${formatQty(e.value)})"), selected: selectedBatch == e.key, onSelected: (v) => setState(() => selectedBatch = e.key)))).toList()])),
        
        Expanded(child: displayHistory.isEmpty ? const Center(child: Text("No transactions found")) : ListView.builder(padding: const EdgeInsets.all(10), itemCount: displayHistory.length, itemBuilder: (c, i) {
              final h = displayHistory[i];
              bool isIn = h['isIn'];
              bool isBrk = h['isBreakage'] == true;
              return Card(child: ListTile(
                onTap: () {
                   // Deep Linking logic according to type
                   if (h['type'] == 'SALE') {
                     Navigator.push(context, MaterialPageRoute(builder: (c) => BillViewOnly(sale: h['bill'], party: ph.parties.firstWhere((p)=>p.name == h['party'], orElse: ()=>Party(id:'0', name:h['party'])))));
                   } else if (h['type'] == 'PUR') {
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
  Widget _sumCol(String t, double v, Color c) => Column(children: [Text(t, style: const TextStyle(fontSize: 9, fontWeight: FontWeight.bold)), Text(formatQty(v), style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: c))]);
}
