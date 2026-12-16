// FILE: lib/models.dart (FINAL UPDATED VERSION)

import 'dart:convert';
import 'package:flutter/material.dart';

// ===========================================================================
// 1. SYSTEM CONFIGURATION & SIGNATURE MODELS
// ===========================================================================

class NumberingSeries {
  String id, name, type, prefix;
  int startNumber;
  bool isDefault, isActive;

  NumberingSeries({
    required this.id, required this.name, required this.type, 
    required this.prefix, this.startNumber = 1, 
    this.isDefault = false, this.isActive = true
  });

  Map<String, dynamic> toMap() => {
    'id': id, 'name': name, 'type': type, 'prefix': prefix, 
    'startNumber': startNumber, 'isDefault': isDefault, 'isActive': isActive
  };

  factory NumberingSeries.fromMap(Map<String, dynamic> map) => NumberingSeries(
    id: map['id'] ?? '', name: map['name'] ?? '', type: map['type'] ?? 'SALE', 
    prefix: map['prefix'] ?? '', startNumber: map['startNumber'] ?? 1, 
    isDefault: map['isDefault'] ?? false, isActive: map['isActive'] ?? true
  );
}

class ChallanSignature {
  String id, imagePath, verificationCode;
  double signedAmount, signedQty, signX, signY;
  DateTime signDate;

  ChallanSignature({
    required this.id, required this.imagePath, required this.verificationCode,
    required this.signedAmount, required this.signedQty, required this.signDate,
    this.signX = 0.0, this.signY = 0.0,
  });

  Map<String, dynamic> toMap() => {
    'id': id, 'imagePath': imagePath, 'verificationCode': verificationCode,
    'signedAmount': signedAmount, 'signedQty': signedQty,
    'signDate': signDate.toIso8601String(), 'signX': signX, 'signY': signY,
  };

  factory ChallanSignature.fromMap(Map<String, dynamic> map) => ChallanSignature(
    id: map['id'] ?? '', imagePath: map['imagePath'] ?? '',
    verificationCode: map['verificationCode'] ?? '',
    signedAmount: (map['signedAmount'] ?? 0.0).toDouble(),
    signedQty: (map['signedQty'] ?? 0.0).toDouble(),
    signDate: DateTime.parse(map['signDate'] ?? DateTime.now().toIso8601String()),
    signX: (map['signX'] ?? 0.0).toDouble(),
    signY: (map['signY'] ?? 0.0).toDouble(),
  );
}

// ===========================================================================
// 2. MASTER MODELS (Static & Business Lists)
// ===========================================================================

class RouteArea { 
  String id, name;
  int updatedAt;
  int version;
  int isDeleted;

  RouteArea({
    required this.id,
    required this.name,
    this.updatedAt = 0,
    this.version = 1,
    this.isDeleted = 0,
  }); 

  Map<String, dynamic> toMap() => {
    'id': id,
    'name': name,
    'updatedAt': updatedAt,
    'version': version,
    'isDeleted': isDeleted,
  }; 

  factory RouteArea.fromMap(Map<String, dynamic> map) => RouteArea(
    id: (map['id'] ?? "").toString(),
    name: (map['name'] ?? "").toString(),
    updatedAt: int.tryParse(map['updatedAt']?.toString() ?? map['updated_at']?.toString() ?? '0') ?? 0,
    version: int.tryParse(map['version']?.toString() ?? '1') ?? 1,
    isDeleted: int.tryParse(map['isDeleted']?.toString() ?? map['is_deleted']?.toString() ?? '0') ?? 0,
  ); 
}

class Company { 
  String id, name;
  int updatedAt;
  int version;
  int isDeleted;

  Company({
    required this.id,
    required this.name,
    this.updatedAt = 0,
    this.version = 1,
    this.isDeleted = 0,
  }); 

  Map<String, dynamic> toMap() => {
    'id': id,
    'name': name,
    'updatedAt': updatedAt,
    'version': version,
    'isDeleted': isDeleted,
  }; 

  factory Company.fromMap(Map<String, dynamic> map) => Company(
    id: (map['id'] ?? "").toString(),
    name: (map['name'] ?? "").toString(),
    updatedAt: int.tryParse(map['updatedAt']?.toString() ?? map['updated_at']?.toString() ?? '0') ?? 0,
    version: int.tryParse(map['version']?.toString() ?? '1') ?? 1,
    isDeleted: int.tryParse(map['isDeleted']?.toString() ?? map['is_deleted']?.toString() ?? '0') ?? 0,
  ); 
}

class Salt { 
  String id, name, type;
  int updatedAt;
  int version;
  int isDeleted;

  Salt({
    required this.id,
    required this.name,
    this.type = "Mono",
    this.updatedAt = 0,
    this.version = 1,
    this.isDeleted = 0,
  }); 

  Map<String, dynamic> toMap() => {
    'id': id,
    'name': name,
    'type': type,
    'updatedAt': updatedAt,
    'version': version,
    'isDeleted': isDeleted,
  }; 

  factory Salt.fromMap(Map<String, dynamic> map) => Salt(
    id: (map['id'] ?? "").toString(),
    name: (map['name'] ?? "").toString(),
    type: (map['type'] ?? "Mono").toString(),
    updatedAt: int.tryParse(map['updatedAt']?.toString() ?? map['updated_at']?.toString() ?? '0') ?? 0,
    version: int.tryParse(map['version']?.toString() ?? '1') ?? 1,
    isDeleted: int.tryParse(map['isDeleted']?.toString() ?? map['is_deleted']?.toString() ?? '0') ?? 0,
  ); 
}

class DrugType { 
  String id, name; 
  DrugType({required this.id, required this.name}); 
  Map<String, dynamic> toMap() => {'id': id, 'name': name}; 
  factory DrugType.fromMap(Map<String, dynamic> map) => DrugType(id: map['id'] ?? "", name: map['name'] ?? ""); 
}

class Bank { 
  String id, name, branch, accountNo;
  double openingBalance; 
  Bank({required this.id, required this.name, this.branch = "", this.accountNo = "", this.openingBalance = 0.0});
  Map<String, dynamic> toMap() => {'id': id, 'name': name, 'branch': branch, 'accountNo': accountNo, 'openingBalance': openingBalance};
  factory Bank.fromMap(Map<String, dynamic> map) => Bank(id: map['id'] ?? "", name: map['name'] ?? "", branch: map['branch'] ?? "", accountNo: map['accountNo'] ?? "", openingBalance: (map['openingBalance'] ?? 0.0).toDouble());
}

class Salesman { 
  String id, name, phone, route; 
  Salesman({required this.id, required this.name, this.phone = "", this.route = ""});
  Map<String, dynamic> toMap() => {'id': id, 'name': name, 'phone': phone, 'route': route};
  factory Salesman.fromMap(Map<String, dynamic> map) => Salesman(id: map['id'] ?? "", name: map['name'] ?? "", phone: map['phone'] ?? "", route: map['route'] ?? "");
}

class BatchAdjustmentRecord {
  final String id;
  final int timestamp;
  final double previousQty;
  final double adjustmentQty;
  final double newQty;
  final String reason;
  final String adjustedBy;
  final String notes;

  BatchAdjustmentRecord({
    required this.id,
    required this.timestamp,
    required this.previousQty,
    required this.adjustmentQty,
    required this.newQty,
    required this.reason,
    this.adjustedBy = "User",
    this.notes = "",
  });

  Map<String, dynamic> toMap() => {
    'id': id,
    'timestamp': timestamp,
    'previousQty': previousQty,
    'adjustmentQty': adjustmentQty,
    'newQty': newQty,
    'reason': reason,
    'adjustedBy': adjustedBy,
    'notes': notes,
  };

  factory BatchAdjustmentRecord.fromMap(Map<String, dynamic> map) => BatchAdjustmentRecord(
    id: (map['id'] ?? '').toString(),
    timestamp: map['timestamp'] is int
        ? map['timestamp']
        : (int.tryParse(map['timestamp']?.toString() ?? '0') ?? 0),
    previousQty: (map['previousQty'] ?? 0.0).toDouble(),
    adjustmentQty: (map['adjustmentQty'] ?? 0.0).toDouble(),
    newQty: (map['newQty'] ?? 0.0).toDouble(),
    reason: (map['reason'] ?? '').toString(),
    adjustedBy: (map['adjustedBy'] ?? 'User').toString(),
    notes: (map['notes'] ?? '').toString(),
  );
}

class BatchInfo { 
  String batch, exp, packing, adjReason; 
  double mrp, rate, qty, openingQty, adjustmentQty, breakageQty; 
  bool isShell;
  
  // --- MARG-STYLE AUTONOMOUS BATCH DETAILS ---
  double purRate;
  double rateA;
  double rateB;
  double rateC;
  double rateCFormula;
  String appliedRateType;
  String status; // 'Active', 'Hold', 'Blocked'
  int version;
  int updatedAt;
  bool legacyOpeningHealPending;
  String openingSourceFY;
  String openingDate;
  List<BatchAdjustmentRecord> adjustmentHistory;

  BatchInfo({
    required this.batch, 
    required this.exp, 
    required this.packing, 
    required this.mrp, 
    required this.rate, 
    this.qty = 0.0, 
    this.openingQty = 0.0, 
    this.adjustmentQty = 0.0, 
    this.breakageQty = 0.0, 
    this.adjReason = "", 
    this.isShell = false,
    // Default safe fallbacks to prevent crash on old data
    this.purRate = 0.0,
    this.rateA = 0.0,
    this.rateB = 0.0,
    this.rateC = 0.0,
    this.rateCFormula = 0.0,
    this.appliedRateType = "A",
    this.status = "Active",
    this.version = 1,
    this.updatedAt = 0,
    this.legacyOpeningHealPending = false,
    this.openingSourceFY = "",
    this.openingDate = "",
    List<BatchAdjustmentRecord>? adjustmentHistory,
  }) : adjustmentHistory = adjustmentHistory ?? [];

  DateTime? get parsedOpeningDate =>
      openingDate.trim().isNotEmpty ? DateTime.tryParse(openingDate.trim()) : null;

  Map<String, dynamic> toMap() => {
    'batch': batch, 
    'exp': exp, 
    'packing': packing, 
    'mrp': mrp, 
    'rate': rate, 
    'qty': qty, 
    'openingQty': openingQty, 
    'adjustmentQty': adjustmentQty, 
    'breakageQty': breakageQty, 
    'adjReason': adjReason, 
    'isShell': isShell,
    // Database mapping updates
    'purRate': purRate,
    'rateA': rateA,
    'rateB': rateB,
    'rateC': rateC,
    'rateCFormula': rateCFormula,
    'appliedRateType': appliedRateType,
    'status': status,
    'version': version,
    'updatedAt': updatedAt,
    if (openingSourceFY.isNotEmpty) 'openingSourceFY': openingSourceFY,
    if (openingDate.isNotEmpty) 'openingDate': openingDate,
    'adjustmentHistory': adjustmentHistory.map((a) => a.toMap()).toList(),
  };

  factory BatchInfo.fromMap(Map<String, dynamic> map) => BatchInfo(
    batch: map['batch'] ?? "", 
    exp: map['exp'] ?? "", 
    packing: map['packing'] ?? "", 
    mrp: (map['mrp'] ?? 0.0).toDouble(), 
    rate: (map['rate'] ?? 0.0).toDouble(), 
    qty: (map['qty'] ?? 0.0).toDouble(), 
    openingQty: (map['openingQty'] ?? 0.0).toDouble(), 
    adjustmentQty: (map['adjustmentQty'] ?? 0.0).toDouble(), 
    breakageQty: (map['breakageQty'] ?? 0.0).toDouble(), 
    adjReason: map['adjReason'] ?? "", 
    isShell: map['isShell'] ?? false,
    // Fallback support: system calculates previous rate as default purRate / rateA
    purRate: (map['purRate'] ?? (map['rate'] ?? 0.0)).toDouble(),
    rateA: (map['rateA'] ?? (map['mrp'] ?? 0.0)).toDouble(),
    rateB: (map['rateB'] ?? 0.0).toDouble(),
    rateC: (map['rateC'] ?? 0.0).toDouble(),
    rateCFormula: (map['rateCFormula'] ?? 0.0).toDouble(),
    appliedRateType: map['appliedRateType'] ?? "A",
    status: map['status'] ?? "Active",
    version: map['version'] is int ? map['version'] : (int.tryParse(map['version']?.toString() ?? "1") ?? 1),
    updatedAt: map['updatedAt'] is int ? map['updatedAt'] : (int.tryParse(map['updatedAt']?.toString() ?? "0") ?? 0),
    legacyOpeningHealPending: !map.containsKey('openingQty') &&
        ((map['qty'] ?? 0.0) as num).toDouble() > 0 &&
        ((map['adjustmentQty'] ?? 0.0) as num).toDouble() == 0.0 &&
        map['isShell'] != true,
    openingSourceFY: (map['openingSourceFY'] ?? "").toString().trim(),
    openingDate: (map['openingDate'] ?? "").toString().trim(),
    adjustmentHistory: map['adjustmentHistory'] != null && map['adjustmentHistory'] is List
        ? (map['adjustmentHistory'] as List)
            .map((e) => BatchAdjustmentRecord.fromMap(Map<String, dynamic>.from(e as Map)))
            .toList()
        : [],
  ); 
}

// ===========================================================================
// 3. CORE INVENTORY & PARTY MODELS
// ===========================================================================

class Medicine {
  String id, systemId, uniqueCode, name, packing, companyId, saltId, drugTypeId, rackNo, hsnCode, drugForm, storageCondition; 
  int conversion; double reorderLevel, gst, mrp, purRate, rateA, rateB, rateC, stock; bool isNarcotic, isScheduleH1;
  int updatedAt, version, isDeleted;
  String get identityKey => systemId.isNotEmpty ? systemId : id;

  Medicine({
    required this.id, this.systemId = "", this.uniqueCode = "", required this.name, required this.packing,
    this.companyId = "", this.saltId = "", this.drugTypeId = "", this.rackNo = "", this.hsnCode = "N/A",
    this.conversion = 1, this.reorderLevel = 0.0, this.gst = 12.0, this.mrp = 0.0, this.purRate = 0.0,
    this.rateA = 0.0, this.rateB = 0.0, this.rateC = 0.0, this.stock = 0.0, this.drugForm = "TAB",
    this.isNarcotic = false, this.isScheduleH1 = false, this.storageCondition = "Room Temp",
    this.updatedAt = 0, this.version = 1, this.isDeleted = 0,
  });

  Map<String, dynamic> toMap() => {
    'id': id, 'systemId': systemId, 'uniqueCode': uniqueCode, 'name': name, 'packing': packing,
    'companyId': companyId, 'saltId': saltId, 'drugTypeId': drugTypeId, 'rackNo': rackNo,
    'hsnCode': hsnCode, 'conversion': conversion, 'reorderLevel': reorderLevel, 'gst': gst,
    'mrp': mrp, 'purRate': purRate, 'rateA': rateA, 'rateB': rateB, 'rateC': rateC,
    'stock': stock, 'drugForm': drugForm, 'isNarcotic': isNarcotic, 'isScheduleH1': isScheduleH1,
    'storageCondition': storageCondition,
    'updatedAt': updatedAt > 0 ? updatedAt : DateTime.now().millisecondsSinceEpoch,
    'version': version,
    'isDeleted': isDeleted,
    'is_deleted': isDeleted,
    'sync_id': id,
  };

  factory Medicine.fromMap(Map<String, dynamic> map) => Medicine(
    id: map['id'] ?? "", systemId: map['systemId'] ?? "", uniqueCode: map['uniqueCode'] ?? "",
    name: map['name'] ?? "", packing: map['packing'] ?? "", companyId: map['companyId'] ?? "",
    saltId: map['saltId'] ?? "", drugTypeId: map['drugTypeId'] ?? "", rackNo: map['rackNo'] ?? "",
    hsnCode: map['hsnCode'] ?? "N/A", conversion: map['conversion'] ?? 1,
    reorderLevel: (map['reorderLevel'] ?? 0.0).toDouble(), gst: (map['gst'] ?? 12).toDouble(),
    mrp: (map['mrp'] ?? 0.0).toDouble(), purRate: (map['purRate'] ?? 0.0).toDouble(),
    rateA: (map['rateA'] ?? 0.0).toDouble(), rateB: (map['rateB'] ?? 0.0).toDouble(),
    rateC: (map['rateC'] ?? 0.0).toDouble(), stock: (map['stock'] ?? 0.0).toDouble(),
    drugForm: map['drugForm'] ?? "TAB", isNarcotic: map['isNarcotic'] ?? false,
    isScheduleH1: map['isScheduleH1'] ?? false,
    storageCondition: map['storageCondition'] ?? "Room Temp",
    updatedAt: (map['updatedAt'] ?? 0).toInt(),
    version: (map['version'] ?? 1).toInt(),
  );
}

class Party {
  String id, name, group, phone, email, address, city, state, route, gst, dl, dlExp, pan, transport, priceLevel, defaultSeriesId, hsnCode; 
  double opBal, creditLimit; int creditDays;
  int updatedAt, version, isDeleted;

  Party({
    required this.id, required this.name, this.group = "Sundry Debtors", this.phone = "",
    this.email = "", this.address = "", this.city = "", this.state = "Rajasthan", this.route = "",
    this.gst = "", this.dl = "", this.dlExp = "", this.pan = "", this.transport = "",
    this.priceLevel = "A", this.defaultSeriesId = "", this.hsnCode = "N/A", this.opBal = 0.0,
    this.creditLimit = 0.0, this.creditDays = 0,
    this.updatedAt = 0, this.version = 1, this.isDeleted = 0,
  });

  Map<String, dynamic> toMap() => {
    'id': id, 'name': name, 'group': group, 'phone': phone, 'email': email, 'address': address,
    'city': city, 'state': state, 'route': route, 'gst': gst, 'dl': dl, 'dlExp': dlExp,
    'pan': pan, 'transport': transport, 'priceLevel': priceLevel,
    'defaultSeriesId': defaultSeriesId, 'hsnCode': hsnCode, 'opBal': opBal,
    'creditLimit': creditLimit, 'creditDays': creditDays,
    'updatedAt': updatedAt > 0 ? updatedAt : DateTime.now().millisecondsSinceEpoch,
    'version': version,
    'isDeleted': isDeleted,
    'is_deleted': isDeleted,
    'sync_id': id,
  };

  factory Party.fromMap(Map<String, dynamic> map) => Party(
    id: map['id'] ?? "", name: map['name'] ?? "", group: map['group'] ?? "Sundry Debtors",
    phone: map['phone'] ?? "", email: map['email'] ?? "", address: map['address'] ?? "",
    city: map['city'] ?? "", state: map['state'] ?? "Rajasthan", route: map['route'] ?? "",
    gst: map['gst'] ?? "", dl: map['dl'] ?? "", dlExp: map['dlExp'] ?? "", pan: map['pan'] ?? "",
    transport: map['transport'] ?? "", priceLevel: map['priceLevel'] ?? "A",
    defaultSeriesId: map['defaultSeriesId'] ?? "", hsnCode: map['hsnCode'] ?? "N/A",
    opBal: (map['opBal'] ?? 0.0).toDouble(), creditLimit: (map['creditLimit'] ?? 0.0).toDouble(),
    creditDays: map['creditDays'] ?? 0,
    updatedAt: (map['updatedAt'] ?? 0).toInt(),
    version: (map['version'] ?? 1).toInt(),
  );
}

// ===========================================================================
// 4. TRANSACTION ITEM MODELS (DUAL DISCOUNT & COPY-WITH UPDATED)
// ===========================================================================

// ===========================================================================
// 🛒 UPDATED TRANSACTION ITEM MODELS (WITH MEMORY PERSISTENCE)
// ===========================================================================

class BillItem {
  String id, medicineID, name, packing, batch, exp, hsn, sourceChallanNo, sourceChallanId, appliedRateType, origBillNo; 
  int srNo; 
  double mrp, qty, freeQty, rate, gstRate, cgst, sgst, igst, total, discountRupees, discountPer, rateCFormula; 
  bool isBreakage, isManualOrigin;
  DateTime? origBillDate;

  BillItem({
    required this.id, required this.srNo, required this.medicineID, required this.name, required this.packing, required this.batch, required this.exp, required this.hsn, required this.mrp, required this.qty, this.freeQty = 0, required this.rate, required this.gstRate, this.cgst = 0, this.sgst = 0, this.igst = 0, required this.total, this.discountRupees = 0, 
    this.discountPer = 0.0, 
    this.isBreakage = false,
    this.sourceChallanNo = "", this.sourceChallanId = "",
    this.appliedRateType = "A", // Naya field: Choice Memory
    this.rateCFormula = 0.0,    // Naya field: Formula Memory
    this.origBillNo = "",
    this.origBillDate,
    this.isManualOrigin = false,
  });

  BillItem copyWith({
    int? srNo,
    String? sourceChallanNo,
    String? sourceChallanId,
    double? discountPer,
    double? discountRupees,
    bool? isBreakage,
    String? origBillNo,
    DateTime? origBillDate,
    bool clearOrigBillDate = false,
    bool? isManualOrigin,
  }) => BillItem(
    id: id, srNo: srNo ?? this.srNo, medicineID: medicineID, name: name, packing: packing, batch: batch, exp: exp, hsn: hsn, mrp: mrp, qty: qty, freeQty: freeQty, rate: rate, gstRate: gstRate, cgst: cgst, sgst: sgst, igst: igst, total: total, 
    discountRupees: discountRupees ?? this.discountRupees, 
    discountPer: discountPer ?? this.discountPer, 
    isBreakage: isBreakage ?? this.isBreakage,
    sourceChallanNo: sourceChallanNo ?? this.sourceChallanNo, 
    sourceChallanId: sourceChallanId ?? this.sourceChallanId,
    appliedRateType: appliedRateType, rateCFormula: rateCFormula,
    origBillNo: origBillNo ?? this.origBillNo,
    origBillDate: clearOrigBillDate ? null : (origBillDate ?? this.origBillDate),
    isManualOrigin: isManualOrigin ?? this.isManualOrigin,
  );
  
  Map<String, dynamic> toMap() => {
    'id': id, 'srNo': srNo, 'medicineID': medicineID, 'name': name, 'packing': packing, 'batch': batch, 'exp': exp, 'hsn': hsn, 'mrp': mrp, 'qty': qty, 'freeQty': freeQty, 'rate': rate, 'gstRate': gstRate, 'cgst': cgst, 'sgst': sgst, 'igst': igst, 'total': total, 'discountRupees': discountRupees, 'discountPer': discountPer, 'isBreakage': isBreakage, 'sourceChallanNo': sourceChallanNo, 'sourceChallanId': sourceChallanId, 'appliedRateType': appliedRateType, 'rateCFormula': rateCFormula,
    'origBillNo': origBillNo,
    if (origBillDate != null) 'origBillDate': origBillDate!.toIso8601String(),
    'isManualOrigin': isManualOrigin,
  };
  
  factory BillItem.fromMap(Map<String, dynamic> map) => BillItem(
    id: map['id'] ?? "", srNo: map['srNo'] ?? 0, medicineID: map['medicineID'] ?? "", name: map['name'] ?? "", packing: map['packing'] ?? "", batch: map['batch'] ?? "", exp: map['exp'] ?? "", hsn: map['hsn'] ?? "", mrp: (map['mrp'] ?? 0.0).toDouble(), qty: (map['qty'] ?? 0.0).toDouble(), freeQty: (map['freeQty'] ?? 0.0).toDouble(), rate: (map['rate'] ?? 0.0).toDouble(), gstRate: (map['gstRate'] ?? 0.0).toDouble(), cgst: (map['cgst'] ?? 0.0).toDouble(), sgst: (map['sgst'] ?? 0.0).toDouble(), igst: (map['igst'] ?? 0.0).toDouble(), total: (map['total'] ?? 0.0).toDouble(), 
    discountRupees: (map['discountRupees'] ?? 0.0).toDouble(), 
    discountPer: (map['discountPer'] ?? 0.0).toDouble(), 
    isBreakage: map['isBreakage'] ?? false,
    sourceChallanNo: map['sourceChallanNo'] ?? "", sourceChallanId: map['sourceChallanId'] ?? "",
    appliedRateType: map['appliedRateType'] ?? "A",
    rateCFormula: (map['rateCFormula'] ?? 0.0).toDouble(),
    origBillNo: (map['origBillNo'] ?? "").toString(),
    origBillDate: map['origBillDate'] != null ? DateTime.tryParse(map['origBillDate'].toString()) : null,
    isManualOrigin: map['isManualOrigin'] == true || map['isManualOrigin'] == 1,
  );
}

class PurchaseItem {
  String id, medicineID, name, packing, batch, exp, hsn, sourceChallanNo, sourceChallanId, appliedRateType, origBillNo; 
  int srNo; 
  double mrp, qty, freeQty, purchaseRate, gstRate, total, rateA, rateB, rateC, discountPer, discountRupees, rateCFormula;
  bool isBreakage, isManualOrigin;
  DateTime? origBillDate;

  PurchaseItem({
    required this.id, required this.srNo, required this.medicineID, required this.name, required this.packing, required this.batch, required this.exp, required this.hsn, required this.mrp, required this.qty, this.freeQty = 0, required this.purchaseRate, required this.gstRate, required this.total, this.rateA = 0, this.rateB = 0, this.rateC = 0, 
    this.discountPer = 0.0, this.discountRupees = 0.0,
    this.isBreakage = false,
    this.sourceChallanNo = "", this.sourceChallanId = "",
    this.appliedRateType = "A", // Choice Memory
    this.rateCFormula = 0.0,    // Formula Memory
    this.origBillNo = "",
    this.origBillDate,
    this.isManualOrigin = false,
  });

  PurchaseItem copyWith({
    int? srNo,
    String? sourceChallanNo,
    String? sourceChallanId,
    double? discountPer,
    double? discountRupees,
    bool? isBreakage,
    String? origBillNo,
    DateTime? origBillDate,
    bool clearOrigBillDate = false,
    bool? isManualOrigin,
  }) => PurchaseItem(
    id: id, srNo: srNo ?? this.srNo, medicineID: medicineID, name: name, packing: packing, batch: batch, exp: exp, hsn: hsn, mrp: mrp, qty: qty, freeQty: freeQty, purchaseRate: purchaseRate, gstRate: gstRate, total: total, rateA: rateA, rateB: rateB, rateC: rateC, 
    discountPer: discountPer ?? this.discountPer, 
    discountRupees: discountRupees ?? this.discountRupees, 
    isBreakage: isBreakage ?? this.isBreakage,
    sourceChallanNo: sourceChallanNo ?? this.sourceChallanNo, 
    sourceChallanId: sourceChallanId ?? this.sourceChallanId,
    appliedRateType: appliedRateType, rateCFormula: rateCFormula,
    origBillNo: origBillNo ?? this.origBillNo,
    origBillDate: clearOrigBillDate ? null : (origBillDate ?? this.origBillDate),
    isManualOrigin: isManualOrigin ?? this.isManualOrigin,
  );

  Map<String, dynamic> toMap() => {
    'id': id, 'srNo': srNo, 'medicineID': medicineID, 'name': name, 'packing': packing, 'batch': batch, 'exp': exp, 'hsn': hsn, 'mrp': mrp, 'qty': qty, 'freeQty': freeQty, 'purchaseRate': purchaseRate, 'gstRate': gstRate, 'total': total, 'rateA': rateA, 'rateB': rateB, 'rateC': rateC, 'discountPer': discountPer, 'discountRupees': discountRupees, 'isBreakage': isBreakage, 'sourceChallanNo': sourceChallanNo, 'sourceChallanId': sourceChallanId, 'appliedRateType': appliedRateType, 'rateCFormula': rateCFormula,
    'origBillNo': origBillNo,
    if (origBillDate != null) 'origBillDate': origBillDate!.toIso8601String(),
    'isManualOrigin': isManualOrigin,
  };
  
  factory PurchaseItem.fromMap(Map<String, dynamic> map) => PurchaseItem(
    id: map['id'] ?? "", srNo: map['srNo'] ?? 0, medicineID: map['medicineID'] ?? "", name: map['name'] ?? "", packing: map['packing'] ?? "", batch: map['batch'] ?? "", exp: map['exp'] ?? "", hsn: map['hsn'] ?? "", mrp: (map['mrp'] ?? 0.0).toDouble(), qty: (map['qty'] ?? 0.0).toDouble(), freeQty: (map['freeQty'] ?? 0.0).toDouble(), purchaseRate: (map['purchaseRate'] ?? 0.0).toDouble(), gstRate: (map['gstRate'] ?? 0.0).toDouble(), total: (map['total'] ?? 0.0).toDouble(), rateA: (map['rateA'] ?? 0.0).toDouble(), rateB: (map['rateB'] ?? 0.0).toDouble(), rateC: (map['rateC'] ?? 0.0).toDouble(), 
    discountPer: (map['discountPer'] ?? 0.0).toDouble(), 
    discountRupees: (map['discountRupees'] ?? 0.0).toDouble(),
    isBreakage: map['isBreakage'] ?? false,
    sourceChallanNo: map['sourceChallanNo'] ?? "", sourceChallanId: map['sourceChallanId'] ?? "",
    appliedRateType: map['appliedRateType'] ?? "A",
    rateCFormula: (map['rateCFormula'] ?? 0.0).toDouble(),
    origBillNo: (map['origBillNo'] ?? "").toString(),
    origBillDate: map['origBillDate'] != null ? DateTime.tryParse(map['origBillDate'].toString()) : null,
    isManualOrigin: map['isManualOrigin'] == true || map['isManualOrigin'] == 1,
  );
}

// ===========================================================================
// 5. TRANSACTION HEADER MODELS (With P2P Support)
// ===========================================================================

class Sale { 
  String id, billNo, partyId, partyName, partyGstin, partyState, status, invoiceType, paymentMode, transporterName, transporterId, vehicleNo, salesmanName, sourceTag, partyPhone, partyEmail, partyAddress, partyCity, partyDl, partyPan; 
  DateTime date; List<BillItem> items; double totalAmount, extraDiscount, roundOff; List<String> linkedChallanIds; 
  int updatedAt, version, isDeleted;

  Sale({
    required this.id, required this.billNo, required this.partyId, required this.date,
    required this.partyName, required this.partyGstin, required this.partyState,
    required this.items, required this.totalAmount, required this.paymentMode,
    this.status = "Active", this.invoiceType = "B2C", this.transporterName = "",
    this.transporterId = "", this.vehicleNo = "", this.salesmanName = "", this.sourceTag = "",
    this.partyPhone = "", this.partyEmail = "", this.partyAddress = "", this.partyCity = "",
    this.partyDl = "", this.partyPan = "", this.extraDiscount = 0.0, this.roundOff = 0.0,
    this.linkedChallanIds = const [],
    this.updatedAt = 0, this.version = 1, this.isDeleted = 0,
  });  

  Map<String, dynamic> toMap() => {
    'id': id, 'billNo': billNo, 'partyId': partyId, 'date': date.toIso8601String(), 'partyName': partyName, 
    'partyGstin': partyGstin, 'partyState': partyState, 'paymentMode': paymentMode, 'totalAmount': totalAmount, 
    'status': status, 'invoiceType': invoiceType, 'transporterName': transporterName, 'transporterId': transporterId, 
    'vehicleNo': vehicleNo, 'salesmanName': salesmanName, 'items': items.map((i) => i.toMap()).toList(), 
    'linkedChallanIds': linkedChallanIds, 'extraDiscount': extraDiscount, 'roundOff': roundOff,
    'partyAddress': partyAddress, 'partyPhone': partyPhone, 'partyEmail': partyEmail, 'partyDl': partyDl,
    'partyPan': partyPan, 'partyCity': partyCity, 'sourceTag': sourceTag,
    'updatedAt': updatedAt > 0 ? updatedAt : DateTime.now().millisecondsSinceEpoch,
    'version': version,
    'isDeleted': isDeleted,
    'is_deleted': isDeleted,
    'sync_id': id,
  };  

  factory Sale.fromMap(Map<String, dynamic> map) => Sale(
    id: map['id'] ?? '', billNo: map['billNo'] ?? '', partyId: map['partyId'] ?? '',
    date: DateTime.parse(map['date'] ?? DateTime.now().toIso8601String()), 
    partyName: map['partyName'] ?? '', partyGstin: map['partyGstin'] ?? "",
    partyState: map['partyState'] ?? "Rajasthan", paymentMode: map['paymentMode'] ?? "CASH", 
    totalAmount: (map['totalAmount'] ?? 0.0).toDouble(), status: map['status'] ?? "Active",
    invoiceType: map['invoiceType'] ?? "B2C", 
    transporterName: map['transporterName'] ?? "", transporterId: map['transporterId'] ?? "",
    vehicleNo: map['vehicleNo'] ?? "", salesmanName: map['salesmanName'] ?? "", 
    items: (map['items'] as List?)?.map((i) => BillItem.fromMap(i)).toList() ?? [],
    linkedChallanIds: List<String>.from(map['linkedChallanIds'] ?? []),
    extraDiscount: (map['extraDiscount'] ?? 0.0).toDouble(), roundOff: (map['roundOff'] ?? 0.0).toDouble(),
    partyAddress: map['partyAddress'] ?? "", partyPhone: map['partyPhone'] ?? "",
    partyEmail: map['partyEmail'] ?? "", partyDl: map['partyDl'] ?? "",
    partyPan: map['partyPan'] ?? "", partyCity: map['partyCity'] ?? "", sourceTag: map['sourceTag'] ?? "",
    updatedAt: (map['updatedAt'] ?? (map['date'] != null ? (DateTime.tryParse(map['date'] ?? '')?.millisecondsSinceEpoch ?? 0) : 0)).toInt(),
    version: (map['version'] ?? 1).toInt(),
    isDeleted: (map['isDeleted'] ?? map['is_deleted'] ?? (map['status'] == 'Deleted' ? 1 : 0)).toInt(),
  );

  String get syncId => id;

  factory Sale.fromEnvelope(Map<String, dynamic> map) {
    if (map.containsKey('bill_data') && map['bill_data'] != null) {
      var d = map['bill_data'];
      if (d is String) {
        try { d = jsonDecode(d); } catch (_) {}
      }
      if (d is Map<String, dynamic>) {
        var s = Sale.fromMap(d);
        s.updatedAt = int.tryParse(map['updated_at']?.toString() ?? s.updatedAt.toString()) ?? s.updatedAt;
        s.version = int.tryParse(map['version']?.toString() ?? s.version.toString()) ?? s.version;
        s.isDeleted = int.tryParse(map['is_deleted']?.toString() ?? s.isDeleted.toString()) ?? s.isDeleted;
        return s;
      }
    }
    return Sale.fromMap(map);
  } 
}

class Purchase { 
  String id, internalNo, billNo, partyId, distributorName, paymentMode, gstStatus, sourceTag; 
  DateTime date, entryDate; List<PurchaseItem> items; double totalAmount; List<String> linkedChallanIds; 
  double extraDiscount;
  double roundOff;
  int updatedAt, version, isDeleted;

  Purchase({
    required this.id, 
    required this.internalNo, 
    required this.billNo, 
    required this.partyId, 
    required this.date, 
    required this.entryDate, 
    required this.distributorName, 
    required this.items, 
    required this.totalAmount, 
    required this.paymentMode, 
    this.gstStatus = "Pending", 
    this.linkedChallanIds = const [], 
    this.sourceTag = "",
    this.extraDiscount = 0.0,
    this.roundOff = 0.0,
    this.updatedAt = 0,
    this.version = 1,
    this.isDeleted = 0,
  });  

  Map<String, dynamic> toMap() => {
    'id': id, 'internalNo': internalNo, 'billNo': billNo, 'partyId': partyId, 'date': date.toIso8601String(), 
    'entryDate': entryDate.toIso8601String(), 'distributorName': distributorName, 'paymentMode': paymentMode, 
    'gstStatus': gstStatus, 'totalAmount': totalAmount, 'items': items.map((i) => i.toMap()).toList(), 
    'linkedChallanIds': linkedChallanIds, 'sourceTag': sourceTag,
    'extraDiscount': extraDiscount, 'roundOff': roundOff,
    'updatedAt': updatedAt > 0 ? updatedAt : DateTime.now().millisecondsSinceEpoch,
    'version': version,
    'isDeleted': isDeleted,
    'is_deleted': isDeleted,
    'sync_id': id,
  };  

  factory Purchase.fromMap(Map<String, dynamic> map) => Purchase(
    id: map['id'] ?? "", internalNo: map['internalNo'] ?? "", billNo: map['billNo'] ?? "",
    distributorName: map['distributorName'] ?? "", partyId: map['partyId'] ?? "",
    paymentMode: map['paymentMode'] ?? "CREDIT", gstStatus: map['gstStatus'] ?? "Pending",
    date: DateTime.parse(map['date'] ?? DateTime.now().toIso8601String()),
    entryDate: DateTime.parse(map['entryDate'] ?? DateTime.now().toIso8601String()),
    totalAmount: (map['totalAmount'] ?? 0.0).toDouble(),
    items: (map['items'] as List?)?.map((i) => PurchaseItem.fromMap(i)).toList() ?? [],
    sourceTag: map['sourceTag'] ?? "",
    linkedChallanIds: List<String>.from(map['linkedChallanIds'] ?? []),
    extraDiscount: (map['extraDiscount'] ?? 0.0).toDouble(),
    roundOff: (map['roundOff'] ?? 0.0).toDouble(),
    updatedAt: (map['updatedAt'] ?? (map['date'] != null ? (DateTime.tryParse(map['date'] ?? '')?.millisecondsSinceEpoch ?? 0) : 0)).toInt(),
    version: (map['version'] ?? 1).toInt(),
    isDeleted: (map['isDeleted'] ?? map['is_deleted'] ?? (map['status'] == 'Deleted' ? 1 : 0)).toInt(),
  );

  String get syncId => id;

  factory Purchase.fromEnvelope(Map<String, dynamic> map) {
    if (map.containsKey('bill_data') && map['bill_data'] != null) {
      var d = map['bill_data'];
      if (d is String) {
        try { d = jsonDecode(d); } catch (_) {}
      }
      if (d is Map<String, dynamic>) {
        var s = Purchase.fromMap(d);
        s.updatedAt = int.tryParse(map['updated_at']?.toString() ?? s.updatedAt.toString()) ?? s.updatedAt;
        s.version = int.tryParse(map['version']?.toString() ?? s.version.toString()) ?? s.version;
        s.isDeleted = int.tryParse(map['is_deleted']?.toString() ?? s.isDeleted.toString()) ?? s.isDeleted;
        return s;
      }
    }
    return Purchase.fromMap(map);
  } 
}

String normalizeFyString(String raw) {
  final clean = raw.trim();
  if (clean.isEmpty || !clean.contains('-')) return clean;
  final parts = clean.split('-');
  if (parts.length != 2) return clean;
  int? y1 = int.tryParse(parts[0].trim());
  int? y2 = int.tryParse(parts[1].trim());
  if (y1 == null || y2 == null) return clean;
  if (y1 < 100 && y1 >= 0) y1 += 2000;
  final endTwo = (y2 % 100).toString().padLeft(2, '0');
  return '$y1-$endTwo';
}

String deriveFyFromDate(DateTime dt) {
  final int startYr = dt.month >= 4 ? dt.year : dt.year - 1;
  final int endYr = startYr + 1;
  return '$startYr-${(endYr % 100).toString().padLeft(2, '0')}';
}

int parseFyStartYear(String raw) {
  final clean = normalizeFyString(raw);
  if (clean.isEmpty || !clean.contains('-')) return 0;
  final parts = clean.split('-');
  return int.tryParse(parts[0].trim()) ?? 0;
}

int compareFyStrings(String a, String b) {
  final yA = parseFyStartYear(a);
  final yB = parseFyStartYear(b);
  return yA.compareTo(yB);
}

bool isStrictCarryForwardFy(String recordFy, String activeFy) {
  final ofy = normalizeFyString(recordFy);
  final curr = normalizeFyString(activeFy);
  if (curr.isEmpty) return false;
  if (ofy.isEmpty) return true;
  return compareFyStrings(ofy, curr) < 0;
}

bool isFutureFyRecord(String recordFy, String activeFy) {
  final ofy = normalizeFyString(recordFy);
  final curr = normalizeFyString(activeFy);
  if (ofy.isEmpty || curr.isEmpty) return false;
  return compareFyStrings(ofy, curr) > 0;
}

({DateTime date, bool isValid}) parseChallanDateWithValidity(dynamic raw, {dynamic hasValidFlag}) {
  DateTime? parsed;
  if (raw is DateTime) {
    parsed = raw;
  } else if (raw != null) {
    final s = raw.toString().trim();
    if (s.isNotEmpty) {
      parsed = DateTime.tryParse(s);
    }
  }
  final bool explicitlyInvalid = hasValidFlag == false || hasValidFlag?.toString().toLowerCase() == 'false';
  if (parsed == null || explicitlyInvalid) {
    return (date: parsed ?? DateTime(1970, 1, 1), isValid: false);
  }
  if (parsed.year <= 1971) {
    return (date: parsed, isValid: false);
  }
  return (date: parsed, isValid: true);
}

class SaleChallan {
  String id, billNo, partyId, partyName, partyGstin, partyState, status, salesmanName, remarks, originalFy;
  String billedInFy, billedInvoiceId, billedInvoiceNo, billedDate;
  DateTime date;
  bool hasValidDate;
  List<BillItem> items;
  double totalAmount;
  List<ChallanSignature> sigHistory;
  bool isSigned;
  int updatedAt, version, isDeleted;

  SaleChallan({
    required this.id, required this.billNo, required this.partyId, required this.date,
    required this.partyName, required this.partyGstin, required this.partyState,
    required this.items, required this.totalAmount, this.status = "Pending",
    this.salesmanName = "", this.remarks = "", this.sigHistory = const [], this.isSigned = false,
    this.updatedAt = 0, this.version = 1, this.isDeleted = 0,
    String originalFy = "",
    this.hasValidDate = true,
    this.billedInFy = "",
    this.billedInvoiceId = "",
    this.billedInvoiceNo = "",
    this.billedDate = "",
  }) : originalFy = normalizeFyString(originalFy);

  String get effectiveOriginalFy {
    final clean = normalizeFyString(originalFy);
    if (clean.isNotEmpty && clean.contains('-')) {
      return clean;
    }
    if (hasValidDate && date.year > 1971) {
      return deriveFyFromDate(date);
    }
    return '';
  }

  Map<String, dynamic> toMap() {
    final persistedOfy = normalizeFyString(originalFy);
    return {
      'id': id, 'billNo': billNo, 'partyId': partyId, 'date': date.toIso8601String(),
      'hasValidDate': hasValidDate,
      'partyName': partyName, 'partyGstin': partyGstin, 'partyState': partyState,
      'totalAmount': totalAmount, 'status': status, 'salesmanName': salesmanName,
      'remarks': remarks, 'items': items.map((i) => i.toMap()).toList(),
      'sigHistory': sigHistory.map((s) => s.toMap()).toList(), 'isSigned': isSigned,
      'updatedAt': updatedAt > 0 ? updatedAt : DateTime.now().millisecondsSinceEpoch,
      'version': version,
      'isDeleted': isDeleted,
      'is_deleted': isDeleted,
      'sync_id': id,
      'originalFy': persistedOfy,
      'original_fy': persistedOfy,
      'billedInFy': billedInFy,
      'billed_in_fy': billedInFy,
      'billedInvoiceId': billedInvoiceId,
      'billed_invoice_id': billedInvoiceId,
      'billedInvoiceNo': billedInvoiceNo,
      'billed_invoice_no': billedInvoiceNo,
      'billedDate': billedDate,
      'billed_date': billedDate,
    };
  }

  factory SaleChallan.fromMap(Map<String, dynamic> map) {
    final parsedDate = parseChallanDateWithValidity(
      map['date'],
      hasValidFlag: map['hasValidDate'],
    );
    final rawOfy = (map['originalFy'] ?? map['original_fy'] ?? '').toString().trim();
    return SaleChallan(
      id: (map['id'] ?? '').toString(),
      billNo: (map['billNo'] ?? '').toString(),
      partyId: (map['partyId'] ?? '').toString(),
      date: parsedDate.date,
      hasValidDate: parsedDate.isValid,
      partyName: (map['partyName'] ?? '').toString(),
      partyGstin: (map['partyGstin'] ?? '').toString(),
      partyState: (map['partyState'] ?? 'Rajasthan').toString(),
      totalAmount: ((map['totalAmount'] ?? 0.0) as num).toDouble(),
      status: (map['status'] ?? 'Pending').toString(),
      salesmanName: (map['salesmanName'] ?? '').toString(),
      remarks: (map['remarks'] ?? '').toString(),
      items: (map['items'] as List?)?.map((i) => BillItem.fromMap(i)).toList() ?? [],
      isSigned: map['isSigned'] == true,
      sigHistory: (map['sigHistory'] as List?)?.map((s) => ChallanSignature.fromMap(s)).toList() ?? [],
      updatedAt: int.tryParse((map['updatedAt'] ?? (parsedDate.isValid ? parsedDate.date.millisecondsSinceEpoch : 0)).toString()) ?? 0,
      version: int.tryParse((map['version'] ?? 1).toString()) ?? 1,
      isDeleted: int.tryParse((map['isDeleted'] ?? map['is_deleted'] ?? (map['status'] == 'Deleted' ? 1 : 0)).toString()) ?? 0,
      originalFy: normalizeFyString(rawOfy),
      billedInFy: (map['billedInFy'] ?? map['billed_in_fy'] ?? '').toString(),
      billedInvoiceId: (map['billedInvoiceId'] ?? map['billed_invoice_id'] ?? '').toString(),
      billedInvoiceNo: (map['billedInvoiceNo'] ?? map['billed_invoice_no'] ?? '').toString(),
      billedDate: (map['billedDate'] ?? map['billed_date'] ?? '').toString(),
    );
  }

  String get syncId => id;

  factory SaleChallan.fromEnvelope(Map<String, dynamic> map) {
    if (map.containsKey('bill_data') && map['bill_data'] != null) {
      var d = map['bill_data'];
      if (d is String) {
        try { d = jsonDecode(d); } catch (_) {}
      }
      if (d is Map<String, dynamic>) {
        var s = SaleChallan.fromMap(d);
        s.updatedAt = int.tryParse(map['updated_at']?.toString() ?? s.updatedAt.toString()) ?? s.updatedAt;
        s.version = int.tryParse(map['version']?.toString() ?? s.version.toString()) ?? s.version;
        s.isDeleted = int.tryParse(map['is_deleted']?.toString() ?? s.isDeleted.toString()) ?? s.isDeleted;
        final rawOfy = (d['originalFy'] ?? d['original_fy'] ?? map['originalFy'] ?? map['original_fy'] ?? map['fy'] ?? '').toString().trim();
        if (rawOfy.isNotEmpty) {
          s.originalFy = normalizeFyString(rawOfy);
        }
        final rawBilledFy = (d['billedInFy'] ?? d['billed_in_fy'] ?? map['billedInFy'] ?? map['billed_in_fy'] ?? '').toString().trim();
        if (rawBilledFy.isNotEmpty) s.billedInFy = normalizeFyString(rawBilledFy);
        final rawBilledId = (d['billedInvoiceId'] ?? d['billed_invoice_id'] ?? map['billedInvoiceId'] ?? map['billed_invoice_id'] ?? '').toString().trim();
        if (rawBilledId.isNotEmpty) s.billedInvoiceId = rawBilledId;
        final rawBilledNo = (d['billedInvoiceNo'] ?? d['billed_invoice_no'] ?? map['billedInvoiceNo'] ?? map['billed_invoice_no'] ?? '').toString().trim();
        if (rawBilledNo.isNotEmpty) s.billedInvoiceNo = rawBilledNo;
        final rawBilledDate = (d['billedDate'] ?? d['billed_date'] ?? map['billedDate'] ?? map['billed_date'] ?? '').toString().trim();
        if (rawBilledDate.isNotEmpty) s.billedDate = rawBilledDate;
        return s;
      }
    }
    return SaleChallan.fromMap(map);
  }

  void markBilled({
    required String invoiceFy,
    required String invoiceId,
    required String invoiceNo,
    dynamic invoiceDate,
  }) {
    status = "Billed";
    if (invoiceFy.trim().isNotEmpty) billedInFy = normalizeFyString(invoiceFy);
    if (invoiceId.trim().isNotEmpty) billedInvoiceId = invoiceId.trim();
    if (invoiceNo.trim().isNotEmpty) billedInvoiceNo = invoiceNo.trim();
    if (invoiceDate != null) {
      if (invoiceDate is DateTime) {
        billedDate = invoiceDate.toIso8601String();
      } else {
        billedDate = invoiceDate.toString().trim();
      }
    }
  }

  void clearBilledMeta() {
    billedInFy = "";
    billedInvoiceId = "";
    billedInvoiceNo = "";
    billedDate = "";
  }
}

class PurchaseChallan {
  String id, internalNo, billNo, partyId, distributorName, status, remarks, originalFy;
  String billedInFy, billedInvoiceId, billedInvoiceNo, billedDate;
  DateTime date;
  bool hasValidDate;
  List<PurchaseItem> items;
  double totalAmount;
  int updatedAt, version, isDeleted;

  PurchaseChallan({
    required this.id, required this.internalNo, required this.billNo, required this.partyId,
    required this.date, required this.distributorName, required this.items, required this.totalAmount,
    this.status = "Pending", this.remarks = "",
    this.updatedAt = 0, this.version = 1, this.isDeleted = 0,
    String originalFy = "",
    this.hasValidDate = true,
    this.billedInFy = "",
    this.billedInvoiceId = "",
    this.billedInvoiceNo = "",
    this.billedDate = "",
  }) : originalFy = normalizeFyString(originalFy);

  String get effectiveOriginalFy {
    final clean = normalizeFyString(originalFy);
    if (clean.isNotEmpty && clean.contains('-')) {
      return clean;
    }
    if (hasValidDate && date.year > 1971) {
      return deriveFyFromDate(date);
    }
    return '';
  }

  Map<String, dynamic> toMap() {
    final persistedOfy = normalizeFyString(originalFy);
    return {
      'id': id, 'internalNo': internalNo, 'billNo': billNo, 'partyId': partyId,
      'date': date.toIso8601String(), 'hasValidDate': hasValidDate,
      'distributorName': distributorName,
      'totalAmount': totalAmount, 'status': status, 'remarks': remarks,
      'items': items.map((i) => i.toMap()).toList(),
      'updatedAt': updatedAt > 0 ? updatedAt : DateTime.now().millisecondsSinceEpoch,
      'version': version,
      'isDeleted': isDeleted,
      'is_deleted': isDeleted,
      'sync_id': id,
      'originalFy': persistedOfy,
      'original_fy': persistedOfy,
      'billedInFy': billedInFy,
      'billed_in_fy': billedInFy,
      'billedInvoiceId': billedInvoiceId,
      'billed_invoice_id': billedInvoiceId,
      'billedInvoiceNo': billedInvoiceNo,
      'billed_invoice_no': billedInvoiceNo,
      'billedDate': billedDate,
      'billed_date': billedDate,
    };
  }

  factory PurchaseChallan.fromMap(Map<String, dynamic> map) {
    final parsedDate = parseChallanDateWithValidity(
      map['date'],
      hasValidFlag: map['hasValidDate'],
    );
    final rawOfy = (map['originalFy'] ?? map['original_fy'] ?? '').toString().trim();
    return PurchaseChallan(
      id: (map['id'] ?? '').toString(),
      internalNo: (map['internalNo'] ?? '').toString(),
      billNo: (map['billNo'] ?? '').toString(),
      partyId: (map['partyId'] ?? '').toString(),
      distributorName: (map['distributorName'] ?? '').toString(),
      date: parsedDate.date,
      hasValidDate: parsedDate.isValid,
      totalAmount: ((map['totalAmount'] ?? 0.0) as num).toDouble(),
      status: (map['status'] ?? 'Pending').toString(),
      remarks: (map['remarks'] ?? '').toString(),
      items: (map['items'] as List?)?.map((i) => PurchaseItem.fromMap(i)).toList() ?? [],
      updatedAt: int.tryParse((map['updatedAt'] ?? (parsedDate.isValid ? parsedDate.date.millisecondsSinceEpoch : 0)).toString()) ?? 0,
      version: int.tryParse((map['version'] ?? 1).toString()) ?? 1,
      isDeleted: int.tryParse((map['isDeleted'] ?? map['is_deleted'] ?? (map['status'] == 'Deleted' ? 1 : 0)).toString()) ?? 0,
      originalFy: normalizeFyString(rawOfy),
      billedInFy: (map['billedInFy'] ?? map['billed_in_fy'] ?? '').toString(),
      billedInvoiceId: (map['billedInvoiceId'] ?? map['billed_invoice_id'] ?? '').toString(),
      billedInvoiceNo: (map['billedInvoiceNo'] ?? map['billed_invoice_no'] ?? '').toString(),
      billedDate: (map['billedDate'] ?? map['billed_date'] ?? '').toString(),
    );
  }

  String get syncId => id;

  factory PurchaseChallan.fromEnvelope(Map<String, dynamic> map) {
    if (map.containsKey('bill_data') && map['bill_data'] != null) {
      var d = map['bill_data'];
      if (d is String) {
        try { d = jsonDecode(d); } catch (_) {}
      }
      if (d is Map<String, dynamic>) {
        var s = PurchaseChallan.fromMap(d);
        s.updatedAt = int.tryParse(map['updated_at']?.toString() ?? s.updatedAt.toString()) ?? s.updatedAt;
        s.version = int.tryParse(map['version']?.toString() ?? s.version.toString()) ?? s.version;
        s.isDeleted = int.tryParse(map['is_deleted']?.toString() ?? s.isDeleted.toString()) ?? s.isDeleted;
        final rawOfy = (d['originalFy'] ?? d['original_fy'] ?? map['originalFy'] ?? map['original_fy'] ?? map['fy'] ?? '').toString().trim();
        if (rawOfy.isNotEmpty) {
          s.originalFy = normalizeFyString(rawOfy);
        }
        final rawBilledFy = (d['billedInFy'] ?? d['billed_in_fy'] ?? map['billedInFy'] ?? map['billed_in_fy'] ?? '').toString().trim();
        if (rawBilledFy.isNotEmpty) s.billedInFy = normalizeFyString(rawBilledFy);
        final rawBilledId = (d['billedInvoiceId'] ?? d['billed_invoice_id'] ?? map['billedInvoiceId'] ?? map['billed_invoice_id'] ?? '').toString().trim();
        if (rawBilledId.isNotEmpty) s.billedInvoiceId = rawBilledId;
        final rawBilledNo = (d['billedInvoiceNo'] ?? d['billed_invoice_no'] ?? map['billedInvoiceNo'] ?? map['billed_invoice_no'] ?? '').toString().trim();
        if (rawBilledNo.isNotEmpty) s.billedInvoiceNo = rawBilledNo;
        final rawBilledDate = (d['billedDate'] ?? d['billed_date'] ?? map['billedDate'] ?? map['billed_date'] ?? '').toString().trim();
        if (rawBilledDate.isNotEmpty) s.billedDate = rawBilledDate;
        return s;
      }
    }
    return PurchaseChallan.fromMap(map);
  }

  void markBilled({
    required String invoiceFy,
    required String invoiceId,
    required String invoiceNo,
    dynamic invoiceDate,
  }) {
    status = "Billed";
    if (invoiceFy.trim().isNotEmpty) billedInFy = normalizeFyString(invoiceFy);
    if (invoiceId.trim().isNotEmpty) billedInvoiceId = invoiceId.trim();
    if (invoiceNo.trim().isNotEmpty) billedInvoiceNo = invoiceNo.trim();
    if (invoiceDate != null) {
      if (invoiceDate is DateTime) {
        billedDate = invoiceDate.toIso8601String();
      } else {
        billedDate = invoiceDate.toString().trim();
      }
    }
  }

  void clearBilledMeta() {
    billedInFy = "";
    billedInvoiceId = "";
    billedInvoiceNo = "";
    billedDate = "";
  }
}

class SaleReturn {
  String id, billNo, partyId, partyName, partyGstin, partyState, status, returnType, paymentMode, origBillNo, reason;
  DateTime date;
  DateTime? origBillDate;
  List<BillItem> items;
  double totalAmount, extraDiscount, roundOff;
  int updatedAt, version, isDeleted;
  bool isCommercial;
  SaleReturn({
    required this.id, required this.billNo, required this.date,
    required this.partyName, required this.items, required this.totalAmount,
    this.partyId = "", this.partyGstin = "", this.partyState = "",
    this.status = "Active", this.returnType = "Sellable",
    this.paymentMode = "CREDIT", this.origBillNo = "", this.origBillDate,
    this.reason = "", this.isCommercial = false,
    this.extraDiscount = 0.0, this.roundOff = 0.0,
    this.updatedAt = 0, this.version = 1, this.isDeleted = 0,
  });
  Map<String, dynamic> toMap() => {
    'id': id, 'billNo': billNo, 'date': date.toIso8601String(),
    'partyId': partyId, 'partyName': partyName, 'partyGstin': partyGstin, 'partyState': partyState,
    'totalAmount': totalAmount,
    'status': status, 'returnType': returnType,
    'paymentMode': paymentMode, 'origBillNo': origBillNo,
    'origBillDate': origBillDate?.toIso8601String(),
    'reason': reason, 'isCommercial': isCommercial,
    'extraDiscount': extraDiscount, 'roundOff': roundOff,
    'items': items.map((i) => i.toMap()).toList(),
    'updatedAt': updatedAt > 0 ? updatedAt : DateTime.now().millisecondsSinceEpoch,
    'version': version,
    'isDeleted': isDeleted,
    'is_deleted': isDeleted,
    'sync_id': id,
  };
  factory SaleReturn.fromMap(Map<String, dynamic> map) => SaleReturn(
    id: map['id'] ?? "", billNo: map['billNo'] ?? "",
    date: DateTime.parse(map['date'] ?? DateTime.now().toIso8601String()),
    partyId: map['partyId'] ?? "",
    partyName: map['partyName'] ?? "",
    partyGstin: map['partyGstin'] ?? "",
    partyState: map['partyState'] ?? "",
    totalAmount: (map['totalAmount'] ?? 0.0).toDouble(),
    extraDiscount: (map['extraDiscount'] ?? 0.0).toDouble(),
    roundOff: (map['roundOff'] ?? 0.0).toDouble(),
    status: map['status'] ?? "Active",
    returnType: map['returnType'] ?? "Sellable",
    paymentMode: map['paymentMode'] ?? "CREDIT",
    origBillNo: map['origBillNo'] ?? "",
    origBillDate: map['origBillDate'] != null ? DateTime.tryParse(map['origBillDate']) : null,
    reason: map['reason'] ?? "",
    isCommercial: map['isCommercial'] == true || map['isCommercial'] == 1,
    items: (map['items'] as List?)?.map((i) => BillItem.fromMap(i)).toList() ?? [],
    updatedAt: (map['updatedAt'] ?? (map['date'] != null ? (DateTime.tryParse(map['date'] ?? '')?.millisecondsSinceEpoch ?? 0) : 0)).toInt(),
    version: (map['version'] ?? 1).toInt(),
    isDeleted: (map['isDeleted'] ?? map['is_deleted'] ?? (map['status'] == 'Deleted' ? 1 : 0)).toInt(),
  );
}

class PurchaseReturn {
  String id, billNo, partyId, distributorName, partyGstin, partyState, status, returnType, paymentMode, origBillNo, reason;
  DateTime date;
  DateTime? origBillDate;
  List<PurchaseItem> items;
  double totalAmount, extraDiscount, roundOff;
  int updatedAt, version, isDeleted;
  bool isCommercial;
  PurchaseReturn({
    required this.id, required this.billNo, required this.distributorName,
    required this.items, required this.totalAmount, required this.date,
    this.partyId = "", this.partyGstin = "", this.partyState = "",
    this.status = "Active", this.returnType = "Sellable",
    this.paymentMode = "CREDIT", this.origBillNo = "", this.origBillDate,
    this.reason = "", this.isCommercial = false,
    this.extraDiscount = 0.0, this.roundOff = 0.0,
    this.updatedAt = 0, this.version = 1, this.isDeleted = 0,
  });
  Map<String, dynamic> toMap() => {
    'id': id, 'billNo': billNo, 'date': date.toIso8601String(),
    'partyId': partyId, 'distributorName': distributorName, 'partyGstin': partyGstin, 'partyState': partyState,
    'totalAmount': totalAmount,
    'status': status, 'returnType': returnType,
    'paymentMode': paymentMode, 'origBillNo': origBillNo,
    'origBillDate': origBillDate?.toIso8601String(),
    'reason': reason, 'isCommercial': isCommercial,
    'extraDiscount': extraDiscount, 'roundOff': roundOff,
    'items': items.map((i) => i.toMap()).toList(),
    'updatedAt': updatedAt > 0 ? updatedAt : DateTime.now().millisecondsSinceEpoch,
    'version': version,
    'isDeleted': isDeleted,
    'is_deleted': isDeleted,
    'sync_id': id,
  };
  factory PurchaseReturn.fromMap(Map<String, dynamic> map) => PurchaseReturn(
    id: map['id'] ?? "", billNo: map['billNo'] ?? "",
    date: DateTime.parse(map['date'] ?? DateTime.now().toIso8601String()),
    partyId: map['partyId'] ?? "",
    distributorName: map['distributorName'] ?? "",
    partyGstin: map['partyGstin'] ?? "",
    partyState: map['partyState'] ?? "",
    totalAmount: (map['totalAmount'] ?? 0.0).toDouble(),
    status: map['status'] ?? "Active",
    returnType: map['returnType'] ?? "Sellable",
    paymentMode: map['paymentMode'] ?? "CREDIT",
    origBillNo: map['origBillNo'] ?? "",
    origBillDate: map['origBillDate'] != null ? DateTime.tryParse(map['origBillDate']) : null,
    reason: map['reason'] ?? "",
    isCommercial: map['isCommercial'] == true || map['isCommercial'] == 1,
    extraDiscount: (map['extraDiscount'] ?? 0.0).toDouble(),
    roundOff: (map['roundOff'] ?? 0.0).toDouble(),
    items: (map['items'] as List?)?.map((i) => PurchaseItem.fromMap(i)).toList() ?? [],
    updatedAt: (map['updatedAt'] ?? (map['date'] != null ? (DateTime.tryParse(map['date'] ?? '')?.millisecondsSinceEpoch ?? 0) : 0)).toInt(),
    version: (map['version'] ?? 1).toInt(),
    isDeleted: (map['isDeleted'] ?? map['is_deleted'] ?? (map['status'] == 'Deleted' ? 1 : 0)).toInt(),
  );
}
// 6. SYSTEM
class LogEntry { String id, action, details; DateTime time; LogEntry({required this.id, required this.action, required this.details, required this.time}); Map<String, dynamic> toMap() => {'id': id, 'action': action, 'details': details, 'time': time.toIso8601String()}; factory LogEntry.fromMap(Map<String, dynamic> map) => LogEntry(id: map['id'] ?? "", action: map['action'] ?? "", details: map['details'] ?? "", time: DateTime.parse(map['time'] ?? DateTime.now().toIso8601String())); }
class Voucher {
  String id, type, voucherNo, status; // Added status: 'Active' or 'Cancelled'
  DateTime date;
  String partyId, partyName, paymentMode, narration;
  double amount;
  List<String> linkedBillNumbers;
  Map<String, double> billAllocations; // Bill-by-Bill partial allocation: { 'INV-101': 500.0, 'INV-102': 250.0 }
  List<Map<String, dynamic>> chequeInstruments; // Multi-cheque / multi-bank instruments per bill
  String chequeNo;
  String bankName;
  String depositedIn;
  DateTime? chequeDate;
  double roundOff;
  int updatedAt, version, isDeleted;

  Voucher({
    required this.id,
    required this.type,
    required this.voucherNo,
    required this.date,
    required this.partyId,
    required this.partyName,
    required this.amount,
    required this.paymentMode,
    this.status = "Active", // Default Active
    this.narration = "",
    this.linkedBillNumbers = const [],
    this.billAllocations = const {},
    this.chequeInstruments = const [],
    this.chequeNo = "",
    this.bankName = "",
    this.depositedIn = "",
    this.chequeDate,
    this.roundOff = 0.0,
    this.updatedAt = 0,
    this.version = 1,
    this.isDeleted = 0,
  });

  double getAllocatedAmount(String billNo) {
    if (billAllocations.containsKey(billNo)) {
      return billAllocations[billNo] ?? 0.0;
    }
    if (linkedBillNumbers.contains(billNo)) {
      if (linkedBillNumbers.length == 1) return amount;
      return linkedBillNumbers.isNotEmpty ? amount / linkedBillNumbers.length : 0.0;
    }
    return 0.0;
  }

  Map<String, dynamic> toMap() => {
    'id': id, 'type': type, 'voucherNo': voucherNo, 'date': date.toIso8601String(),
    'partyId': partyId, 'partyName': partyName, 'amount': amount,
    'paymentMode': paymentMode, 'narration': narration, 'status': status,
    'linkedBillNumbers': linkedBillNumbers.isNotEmpty ? linkedBillNumbers : billAllocations.keys.toList(),
    'billAllocations': billAllocations,
    'chequeInstruments': chequeInstruments,
    'chequeNo': chequeNo, 'bankName': bankName, 'depositedIn': depositedIn,
    'chequeDate': chequeDate?.toIso8601String(), 'roundOff': roundOff,
    'updatedAt': updatedAt > 0 ? updatedAt : DateTime.now().millisecondsSinceEpoch,
    'version': version,
    'isDeleted': isDeleted,
    'is_deleted': isDeleted,
    'sync_id': id,
  };

  factory Voucher.fromMap(Map<String, dynamic> map) {
    Map<String, double> parsedAllocations = {};
    if (map['billAllocations'] != null && map['billAllocations'] is Map) {
      (map['billAllocations'] as Map).forEach((k, v) {
        parsedAllocations[k.toString()] = (v as num).toDouble();
      });
    }
    List<String> parsedLinkedBills = List<String>.from(map['linkedBillNumbers'] ?? []);
    if (parsedAllocations.isEmpty && parsedLinkedBills.isNotEmpty) {
      double totalAmt = (map['amount'] ?? 0.0).toDouble();
      if (parsedLinkedBills.length == 1) {
        parsedAllocations[parsedLinkedBills.first] = totalAmt;
      } else {
        double split = totalAmt / parsedLinkedBills.length;
        for (var b in parsedLinkedBills) {
          parsedAllocations[b] = split;
        }
      }
    } else if (parsedLinkedBills.isEmpty && parsedAllocations.isNotEmpty) {
      parsedLinkedBills = parsedAllocations.keys.toList();
    }

    return Voucher(
      id: map['id'] ?? "", type: map['type'] ?? "",
      voucherNo: map['voucherNo'] ?? "LEGACY",
      date: DateTime.parse(map['date'] ?? DateTime.now().toIso8601String()),
      partyId: map['partyId'] ?? "", partyName: map['partyName'] ?? "",
      amount: (map['amount'] ?? 0.0).toDouble(),
      paymentMode: map['paymentMode'] ?? "Cash", 
      narration: map['narration'] ?? "",
      status: map['status'] ?? "Active",
      linkedBillNumbers: parsedLinkedBills,
      billAllocations: parsedAllocations,
      chequeInstruments: List<Map<String, dynamic>>.from(
          (map['chequeInstruments'] as List?)?.map((e) => Map<String, dynamic>.from(e)) ?? []
      ),
      chequeNo: map['chequeNo'] ?? "", bankName: map['bankName'] ?? "",
      depositedIn: map['depositedIn'] ?? "",
      chequeDate: map['chequeDate'] != null ? DateTime.parse(map['chequeDate']) : null,
      roundOff: (map['roundOff'] ?? 0.0).toDouble(),
      updatedAt: (map['updatedAt'] ?? (map['date'] != null ? (DateTime.tryParse(map['date'] ?? '')?.millisecondsSinceEpoch ?? 0) : 0)).toInt(),
      version: (map['version'] ?? 1).toInt(),
      isDeleted: (map['isDeleted'] ?? map['is_deleted'] ?? (map['status'] == 'Deleted' ? 1 : 0)).toInt(),
    );
  }

  String get syncId => id;

  factory Voucher.fromEnvelope(Map<String, dynamic> map) {
    if (map.containsKey('bill_data') && map['bill_data'] != null) {
      var d = map['bill_data'];
      if (d is String) {
        try { d = jsonDecode(d); } catch (_) {}
      }
      if (d is Map<String, dynamic>) {
        var s = Voucher.fromMap(d);
        s.updatedAt = int.tryParse(map['updated_at']?.toString() ?? s.updatedAt.toString()) ?? s.updatedAt;
        s.version = int.tryParse(map['version']?.toString() ?? s.version.toString()) ?? s.version;
        s.isDeleted = int.tryParse(map['is_deleted']?.toString() ?? s.isDeleted.toString()) ?? s.isDeleted;
        return s;
      }
    }
    return Voucher.fromMap(map);
  }
}

class ChequeEntry { String id, partyName, billNo, chequeNo, partyBank, depositBank, status, remark; DateTime date, chequeDate; double amount; ChequeEntry({required this.id, required this.partyName, this.billNo = "", required this.amount, required this.chequeNo, required this.date, required this.chequeDate, this.partyBank = "", this.depositBank = "", this.status = "Received", this.remark = ""}); Map<String, dynamic> toMap() => {'id': id, 'partyName': partyName, 'billNo': billNo, 'amount': amount, 'chequeNo': chequeNo, 'date': date.toIso8601String(), 'chequeDate': chequeDate.toIso8601String(), 'partyBank': partyBank, 'depositBank': depositBank, 'status': status, 'remark': remark}; factory ChequeEntry.fromMap(Map<String, dynamic> map) => ChequeEntry(id: map['id'] ?? "", partyName: map['partyName'] ?? "", billNo: map['billNo'] ?? "", amount: (map['amount'] ?? 0.0).toDouble(), chequeNo: map['chequeNo'] ?? "", date: DateTime.parse(map['date'] ?? DateTime.now().toIso8601String()), chequeDate: DateTime.parse(map['chequeDate'] ?? DateTime.now().toIso8601String()), partyBank: map['partyBank'] ?? "", depositBank: map['depositBank'] ?? "", status: map['status'] ?? "Received", remark: map['remark'] ?? ""); }
class ShortageItem { String id, medicineId, medicineName, companyName, distributorName, customerName, source; double qtyRequired, currentStock; DateTime date; Map<String, dynamic> toMap() => {'id': id, 'medicineId': medicineId, 'medicineName': medicineName, 'companyName': companyName, 'distributorName': distributorName, 'customerName': customerName, 'source': source, 'qtyRequired': qtyRequired, 'currentStock': currentStock, 'date': date.toIso8601String()}; ShortageItem({required this.id, required this.medicineId, required this.medicineName, required this.companyName, this.distributorName = "", this.customerName = "", this.source = "Manual", required this.qtyRequired, required this.currentStock, required this.date}); factory ShortageItem.fromMap(Map<String, dynamic> map) => ShortageItem(id: map['id'] ?? "", medicineId: map['medicineId'] ?? "", medicineName: map['medicineName'] ?? "", companyName: map['companyId'] ?? "N/A", distributorName: map['distributorName'] ?? "", customerName: map['customerName'] ?? "", source: map['source'] ?? "Manual", qtyRequired: (map['qtyRequired'] ?? 0.0).toDouble(), currentStock: (map['currentStock'] ?? 0.0).toDouble(), date: DateTime.parse(map['date'] ?? DateTime.now().toIso8601String())); }
class ModuleAction { final String title; final IconData icon; final Color color; final Widget? targetScreen; final String? navModule; ModuleAction({required this.title, required this.icon, required this.color, this.targetScreen, this.navModule}); }

// ===========================================================================
// DECIMAL QUANTITY & SUPPLIER INVOICE DUPLICATE HELPERS
// ===========================================================================

/// Formats fractional quantities cleanly (e.g. 0.5 -> "0.5", 1.0 -> "1", 2.25 -> "2.25")
/// without floating-point noise or integer truncation.
String formatQty(dynamic val) {
  final double d = (val is num)
      ? val.toDouble()
      : (double.tryParse(val?.toString() ?? '') ?? 0.0);
  if (d.isNaN || d.isInfinite) return "0";
  final double rounded = (d * 10000).roundToDouble() / 10000;
  if (rounded == 0) return "0";
  if (rounded == rounded.truncateToDouble()) {
    return rounded.toInt().toString();
  }
  return rounded
      .toStringAsFixed(4)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}

String formatQtyPair(dynamic qty, [dynamic freeQty = 0.0]) {
  final double fq = (freeQty is num)
      ? freeQty.toDouble()
      : (double.tryParse(freeQty?.toString() ?? '') ?? 0.0);
  final String qStr = formatQty(qty);
  return fq > 0 ? "$qStr + ${formatQty(fq)}" : qStr;
}

/// Exact case-sensitive & punctuation-preserving comparison for supplier bill numbers.
/// Rules:
/// - "ax1" vs "ax1"  -> true (DUPLICATE)
/// - "ax1" vs "Ax1"  -> false (ALLOWED)
/// - "ax1" vs "aX1"  -> false (ALLOWED)
/// - "ax1" vs "ax-1" -> false (ALLOWED)
bool isSameSupplierInvoiceNo(String a, String b) {
  final String ca = a.trim();
  final String cb = b.trim();
  return ca.isNotEmpty && cb.isNotEmpty && ca == cb;
}

Purchase? findDuplicateSupplierPurchase({
  required List<Purchase> purchases,
  required String partyId,
  required String billNo,
  String? partyName,
  String? excludeId,
  String? excludeInternalNo,
}) {
  final String cleanParty = partyId.trim().toUpperCase();
  final String cleanPartyName = (partyName ?? '').trim().toUpperCase();
  final String cleanBill = billNo.trim();
  final String cleanExId = (excludeId ?? '').trim();
  final String cleanExInt = (excludeInternalNo ?? '').trim().toUpperCase();
  if ((cleanParty.isEmpty && cleanPartyName.isEmpty) || cleanBill.isEmpty) return null;
  for (final p in purchases) {
    if (p.isDeleted == 1) continue;
    if (cleanExId.isNotEmpty && p.id.trim() == cleanExId) continue;
    if (cleanExInt.isNotEmpty && p.internalNo.trim().toUpperCase() == cleanExInt) continue;
    final String pParty = p.partyId.trim().toUpperCase();
    final bool sameParty = (cleanParty.isNotEmpty && pParty.isNotEmpty)
        ? pParty == cleanParty
        : (cleanPartyName.isNotEmpty && p.distributorName.trim().toUpperCase() == cleanPartyName);
    if (sameParty && isSameSupplierInvoiceNo(p.billNo, cleanBill)) {
      return p;
    }
  }
  return null;
}

PurchaseChallan? findDuplicateSupplierChallan({
  required List<PurchaseChallan> challans,
  required String partyId,
  required String billNo,
  String? partyName,
  String? excludeId,
  String? excludeInternalNo,
  String? targetFy,
}) {
  final String cleanParty = partyId.trim().toUpperCase();
  final String cleanPartyName = (partyName ?? '').trim().toUpperCase();
  final String cleanBill = billNo.trim();
  final String cleanExId = (excludeId ?? '').trim();
  final String cleanExInt = (excludeInternalNo ?? '').trim().toUpperCase();
  final String cleanTargetFy = normalizeFyString(targetFy ?? '');
  if ((cleanParty.isEmpty && cleanPartyName.isEmpty) || cleanBill.isEmpty) return null;
  for (final c in challans) {
    if (c.isDeleted == 1) continue;
    if (c.status.trim().toUpperCase() == "CANCELLED") continue;
    if (cleanExId.isNotEmpty && c.id.trim() == cleanExId) continue;
    if (cleanExInt.isNotEmpty && c.internalNo.trim().toUpperCase() == cleanExInt) continue;
    final String cOfy = normalizeFyString(c.effectiveOriginalFy);
    if (cleanTargetFy.isNotEmpty && cOfy.isNotEmpty && cOfy != cleanTargetFy) {
      continue; // 🛡️ FY-Isolated: Carry-forward challan from another FY does not block active FY supplier billNo
    }
    final String cParty = c.partyId.trim().toUpperCase();
    final bool sameParty = (cleanParty.isNotEmpty && cParty.isNotEmpty)
        ? cParty == cleanParty
        : (cleanPartyName.isNotEmpty && c.distributorName.trim().toUpperCase() == cleanPartyName);
    if (sameParty && isSameSupplierInvoiceNo(c.billNo, cleanBill)) {
      return c;
    }
  }
  return null;
}

/// Typed Bill-to-Challan Identity Resolution (#PH-CHALLAN-ID):
/// Separates explicit immutable challan UUID links from legacy number-only fallback.
class ChallanLinkMatcher {
  static ({Set<String> explicitIds, Set<String> legacyNos}) extractLinks({
    Iterable<dynamic> linkedChallanIds = const [],
    Iterable<dynamic> items = const [],
  }) {
    final Set<String> explicitIds = {};
    final Set<String> legacyNos = {};
    for (final raw in linkedChallanIds) {
      if (raw == null) continue;
      final s = raw.toString().trim().toUpperCase();
      if (s.isNotEmpty) explicitIds.add(s);
    }
    for (final it in items) {
      String scId = '';
      String scNo = '';
      if (it is Map) {
        scId = (it['sourceChallanId'] ?? '').toString().trim().toUpperCase();
        scNo = (it['sourceChallanNo'] ?? '').toString().trim().toUpperCase();
      } else {
        try {
          scId = (it.sourceChallanId as String).trim().toUpperCase();
        } catch (_) {}
        try {
          scNo = (it.sourceChallanNo as String).trim().toUpperCase();
        } catch (_) {}
      }
      if (scId.isNotEmpty) {
        explicitIds.add(scId);
      } else if (scNo.isNotEmpty) {
        legacyNos.add(scNo);
      }
    }
    return (explicitIds: explicitIds, legacyNos: legacyNos);
  }

  static bool matchesSaleChallan(
    SaleChallan c, {
    required Set<String> explicitIds,
    required Set<String> legacyNos,
    String? billPartyId,
    String? billFy,
  }) {
    final String cleanBillFy = normalizeFyString(billFy ?? '');
    final String cOfy = normalizeFyString(c.effectiveOriginalFy);
    if (cleanBillFy.isNotEmpty && cOfy.isNotEmpty && compareFyStrings(cOfy, cleanBillFy) > 0) {
      return false; // 🛡️ Future-FY challan can never link to older FY bill
    }

    final String cid = c.id.trim().toUpperCase();
    if (cid.isNotEmpty && explicitIds.contains(cid)) {
      return true;
    }
    if (legacyNos.isEmpty) return false;
    final String bNo = c.billNo.trim().toUpperCase();
    if (bNo.isEmpty || !legacyNos.contains(bNo)) return false;

    // Legacy fallback is strictly scoped to the same FY to avoid number collisions across years
    if (cleanBillFy.isNotEmpty && cOfy.isNotEmpty && cOfy != cleanBillFy) {
      return false;
    }
    final String bParty = (billPartyId ?? '').trim().toUpperCase();
    final String cParty = c.partyId.trim().toUpperCase();
    if (bParty.isNotEmpty && cParty.isNotEmpty && bParty != cParty) {
      return false;
    }
    return true;
  }

  static bool matchesPurchaseChallan(
    PurchaseChallan c, {
    required Set<String> explicitIds,
    required Set<String> legacyNos,
    String? billPartyId,
    String? billFy,
  }) {
    final String cleanBillFy = normalizeFyString(billFy ?? '');
    final String cOfy = normalizeFyString(c.effectiveOriginalFy);
    if (cleanBillFy.isNotEmpty && cOfy.isNotEmpty && compareFyStrings(cOfy, cleanBillFy) > 0) {
      return false; // 🛡️ Future-FY challan can never link to older FY bill
    }

    final String cid = c.id.trim().toUpperCase();
    if (cid.isNotEmpty && explicitIds.contains(cid)) {
      return true;
    }
    if (legacyNos.isEmpty) return false;
    final String iNo = c.internalNo.trim().toUpperCase();
    final String bNo = c.billNo.trim().toUpperCase();
    final bool noMatch = (iNo.isNotEmpty && legacyNos.contains(iNo)) ||
        (bNo.isNotEmpty && legacyNos.contains(bNo));
    if (!noMatch) return false;

    // Legacy fallback is strictly scoped to the same FY to avoid number collisions across years
    if (cleanBillFy.isNotEmpty && cOfy.isNotEmpty && cOfy != cleanBillFy) {
      return false;
    }
    final String bParty = (billPartyId ?? '').trim().toUpperCase();
    final String cParty = c.partyId.trim().toUpperCase();
    if (bParty.isNotEmpty && cParty.isNotEmpty && bParty != cParty) {
      return false;
    }
    return true;
  }
}
