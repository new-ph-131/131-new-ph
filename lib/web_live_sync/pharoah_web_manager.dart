import "../inventory_logic_center.dart";
import '../sync_core/modules/settings_sync_module.dart';
import '../gst/gst_diary/services/gst_diary_d1_sync_service.dart';
import '../sync_core/modules/gst_diary_sync_module.dart';
import '../sync_core/outbox/sync_queue_manager.dart';
import 'sub_views/web_accounts/services/web_voucher_d1_sync_service.dart';
import 'sub_views/web_accounts/services/web_accounts_calculator.dart';
import "../logic/master_cascade_service.dart";
import "../logic/product_integrity_service.dart";
import '../sync_core/modules/party_sync_module.dart';
import '../sync_core/modules/medicine_sync_module.dart';
import '../sync_core/modules/company_sync_module.dart';
import '../sync_core/modules/salt_sync_module.dart';
import '../sync_core/modules/route_sync_module.dart';
import "../logic/party_integrity_service.dart";
import '../sync_core/modules/returns_sync_module.dart';
import '../sync_core/modules/credit_note_sync_module.dart';
import '../sync_core/modules/debit_note_sync_module.dart';
import "../sync_core/d1_sales_ledger_service.dart";
import '../sync_core/modules/sales_sync_module.dart';
import '../sync_core/modules/purchase_sync_module.dart';
import '../sync_core/modules/sale_challan_sync_module.dart';
import '../sync_core/modules/purchase_challan_sync_module.dart';
import '../sync_core/modules/challan_sync_module.dart';
import '../sync_core/modules/voucher_sync_module.dart';
import '../sync_core/modules/batch_sync_module.dart';
import '../sync_core/modules/batch_delta_merge_module.dart';
import '../logic/batch_cascade_engine.dart';
// FILE: lib/web_live_sync/pharoah_web_manager.dart

import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'web_models.dart';
import 'web_inventory_logic_center.dart';
import 'web_sync_engine.dart';
import 'web_pharoah_numbering_engine.dart';
import 'web_app_date_logic.dart';
import 'services/web_fy_date_range_helper.dart';
import 'services/web_batch_resolver.dart';
import '../fy_transfer_engine.dart';
import 'web_cloud_config.dart';
import 'sync_protocol/tombstone_engine.dart';
import '../sync_core/models/sync_envelope.dart';
import 'pharoah_auto_sync_service.dart';

class PharoahWebManager with ChangeNotifier {
  List<LogEntry> logs = [];

  void addLog(String action, String details) {
    logs.add(LogEntry(
      id: 'LOG_${DateTime.now().millisecondsSinceEpoch}',
      action: action,
      details: details,
      time: DateTime.now(),
    ));
    _snapshotActiveFyToVault();
  }

  bool isLoading = false;
  bool isAutoLoggingIn = true;
  bool isAuthenticated = false;
  bool isCloudPushInProgress = false;
  String _lastRemoteSyncedAt = "";
  int _fyParseGeneration = 0;
  Future<void>? _pendingD1DeltaFuture;
  final List<Future<void>> _pendingD1WriteFutures = [];

  void trackPendingD1Write(Future<dynamic> future) {
    late final Future<void> tracked;
    tracked = future.then((_) {}).catchError((_) {}).whenComplete(() {
      _pendingD1WriteFutures.remove(tracked);
    });
    _pendingD1WriteFutures.add(tracked);
  }

  Future<void> awaitPendingD1Writes() async {
    while (_pendingD1WriteFutures.isNotEmpty) {
      final snapshot = List<Future<void>>.from(_pendingD1WriteFutures);
      await Future.wait(snapshot);
    }
  }
  String errorMessage = "";
  String successMessage = "";

  // Session & Store Metadata
  String activeStoreToken = "";
  String activeUsername = "";
  String activePassword = "";
  String companyName = "PHAROAH STORE";
  String financialYear = "2026-27";
  String get currentFY => financialYear;
  List<String> availableFinancialYears = ["2026-27"];
  Map<String, Map<String, String>> fyVault = {};
  bool isExplicitBackYearSelected = false;
  bool get isBackYearActive =>
      availableFinancialYears.length > 1 && financialYear != availableFinancialYears.last;
  Map<String, dynamic> companyProfile = {};
  AppConfig appConfig = AppConfig();

  // 🛡️ TOMBSTONE DELETION REGISTRY (MONOTONIC CLOCK REGISTRY)
  Set<String> deletedRecordIds = {};
  Set<String> unmarkedRecordIds = {};
  Map<String, int> localTombstoneRegistry = {};

  // Auto-Sync Background Watchdog
  late final PharoahAutoSyncService _autoSyncService;

  // Strongly-Typed Business Models
  List<Medicine> medicines = [];
  List<Party> parties = [];
  List<Sale> sales = [];
  List<GstDiarySession> gstDiarySessions = [];
  List<Purchase> purchases = [];
  List<Voucher> vouchers = [];
  List<Map<String, dynamic>> carriedPendingInvoices = [];
  List<SaleChallan> saleChallans = [];
  List<PurchaseChallan> purchaseChallans = [];
  List<SaleReturn> saleReturns = [];
  List<PurchaseReturn> purchaseReturns = [];
  List<ShortageItem> shortages = [];
  List<Company> companies = [];
  List<Salt> salts = [];
  List<RouteArea> routes = [];
  List<Bank> banks = [];
  List<NumberingSeries> numberingSeries = [];
  Map<String, List<BatchInfo>> batchHistory = {};

  PharoahWebManager() {
    _autoSyncService = PharoahAutoSyncService(webManager: this);
    _loadLocalTombstones();
    tryAutoLogin();
  }

  Future<void> _loadLocalTombstones() async {
    try {
      await D1SalesLedgerService.loadPersistedGravestones();
      await WebPharoahNumberingEngine.loadFromPrefs();
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList('web_tombstone_ids') ?? [];
      deletedRecordIds = list
          .where((id) => !id.contains('/') && !D1SalesLedgerService.isUnscopedSeriesKey(id))
          .toSet();
      final uList = prefs.getStringList('web_unmarked_ids') ?? [];
      unmarkedRecordIds = uList.toSet();
      final rawRegistry = prefs.getString('web_tombstone_registry') ?? '';
      if (rawRegistry.isNotEmpty) {
        final decoded = jsonDecode(rawRegistry) as Map<String, dynamic>;
        localTombstoneRegistry = decoded.map((k, v) => MapEntry(k, int.tryParse(v.toString()) ?? 0));
        localTombstoneRegistry.removeWhere(
          (k, _) => k.contains('/') || D1SalesLedgerService.isUnscopedSeriesKey(k),
        );
      }
    } catch (_) {}
  }

  Future<void> _saveLocalTombstones() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cleanDeleted = deletedRecordIds
          .where((id) => !id.contains('/') && !D1SalesLedgerService.isUnscopedSeriesKey(id))
          .toList();
      await prefs.setStringList('web_tombstone_ids', cleanDeleted);
      await prefs.setStringList('web_unmarked_ids', unmarkedRecordIds.toList());
      final cleanRegistry = Map<String, int>.from(localTombstoneRegistry);
      cleanRegistry.removeWhere(
        (k, _) => k.contains('/') || D1SalesLedgerService.isUnscopedSeriesKey(k),
      );
      await prefs.setString('web_tombstone_registry', jsonEncode(cleanRegistry));
    } catch (_) {}
  }

  /// Atomically purges deleted IDs across all transaction collections in memory
  /// Evaluates ID ONLY and checks deleteTimestamp >= recordTimestamp. Series keys are strictly FY-scoped.
  void purgeDeletedIds(List<String> ids, {bool fromCumulativePoll = false}) {
    if (ids.isEmpty) return;
    final nowTs = DateTime.now().millisecondsSinceEpoch;
    final rawSet = ids.map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();
    final Set<String> set = {};
    for (final rawId in rawSet) {
      if (fromCumulativePoll) {
        final bool isUnmarked = unmarkedRecordIds.contains(rawId) ||
            (!rawId.contains('_') && unmarkedRecordIds.contains(rawId.toUpperCase()));
        if (isUnmarked) continue;
      }
      set.add(rawId);
    }
    if (set.isEmpty) return;
    final upperSet = set.map((e) => e.toUpperCase()).toSet();
    if (!fromCumulativePoll) {
      unmarkedRecordIds.removeAll(set);
      unmarkedRecordIds.removeAll(upperSet);
    }
    for (var id in set) {
      final bool keepCase = id.contains('_');
      if (D1SalesLedgerService.isUnscopedSeriesKey(id)) {
        final scoped = D1SalesLedgerService.scopeSecondaryKey(id, financialYear, keepCase);
        if (scoped.isNotEmpty) {
          if (fromCumulativePoll && (unmarkedRecordIds.contains(scoped) || (!keepCase && unmarkedRecordIds.contains(scoped.toUpperCase())))) {
            continue;
          }
          if (!fromCumulativePoll || !localTombstoneRegistry.containsKey(scoped)) {
            localTombstoneRegistry[scoped] = nowTs;
          }
          deletedRecordIds.add(scoped);
          if (!fromCumulativePoll) unmarkedRecordIds.remove(scoped);
          if (!keepCase) {
            if (!fromCumulativePoll || !localTombstoneRegistry.containsKey(scoped.toUpperCase())) {
              localTombstoneRegistry[scoped.toUpperCase()] = nowTs;
            }
            deletedRecordIds.add(scoped.toUpperCase());
            if (!fromCumulativePoll) unmarkedRecordIds.remove(scoped.toUpperCase());
          }
        }
      } else {
        if (!fromCumulativePoll || !localTombstoneRegistry.containsKey(id)) {
          localTombstoneRegistry[id] = nowTs;
        }
        deletedRecordIds.add(id);
        if (!fromCumulativePoll) unmarkedRecordIds.remove(id);
        if (!keepCase) {
          if (!fromCumulativePoll || !localTombstoneRegistry.containsKey(id.toUpperCase())) {
            localTombstoneRegistry[id.toUpperCase()] = nowTs;
          }
          deletedRecordIds.add(id.toUpperCase());
          if (!fromCumulativePoll) unmarkedRecordIds.remove(id.toUpperCase());
        }
      }
    }
    _saveLocalTombstones();

    sales.removeWhere((s) {
      final bNo = s.billNo.trim().toUpperCase();
      final scopedBNo = bNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(bNo, financialYear) : "";
      final bool idMatch = set.contains(s.id) || upperSet.contains(s.id.toUpperCase());
      if (idMatch) return true;
      if (s.id.trim().isNotEmpty && unmarkedRecordIds.contains(s.id.trim())) return false;
      final bool scopedMatch = scopedBNo.isNotEmpty && (set.contains(scopedBNo) || upperSet.contains(scopedBNo));
      return scopedMatch;
    });

    purchases.removeWhere((p) {
      final cleanId = p.id.trim();
      final iNo = p.internalNo.trim().toUpperCase();
      final bNo = p.billNo.trim();
      final party = p.partyId.trim().toUpperCase();
      final compKey = (party.isNotEmpty && bNo.isNotEmpty) ? "${party}_$bNo" : "";
      final compKey3 = PurchaseSyncModule.makeCompositeKey(party, bNo, iNo);
      final scopedINo = iNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(iNo, financialYear) : "";
      final scopedComp = compKey.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(compKey, financialYear, true) : "";
      final scopedComp3 = compKey3.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(compKey3, financialYear, true) : "";
      final bool idMatch = cleanId.isNotEmpty && (set.contains(cleanId) || upperSet.contains(cleanId.toUpperCase()));
      if (idMatch) return true;
      // Do not allow stale secondary keys from an older deleted Purchase to wipe out
      // a distinct re-created Purchase entity whose own UUID is NOT tombstoned and was freshly unmarked.
      if (cleanId.isNotEmpty && unmarkedRecordIds.contains(cleanId)) {
        return false;
      }
      final bool scopedMatch = (scopedINo.isNotEmpty && (set.contains(scopedINo) || upperSet.contains(scopedINo))) ||
                               (scopedComp.isNotEmpty && set.contains(scopedComp)) ||
                               (scopedComp3.isNotEmpty && set.contains(scopedComp3));
      return scopedMatch;
    });

    saleChallans.removeWhere((c) {
      if (c.status == "Billed") return false;
      final cleanId = c.id.trim();
      final bNo = c.billNo.trim().toUpperCase();
      final String cFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : financialYear;
      final scopedBNo = bNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(bNo, cFy) : "";
      final bool idMatches = cleanId.isNotEmpty && (set.contains(cleanId) || upperSet.contains(cleanId.toUpperCase()));
      if (idMatches) return true;
      if (cleanId.isNotEmpty) return false;
      final bool numMatches = (scopedBNo.isNotEmpty && (set.contains(scopedBNo) || upperSet.contains(scopedBNo))) ||
          (bNo.isNotEmpty && (set.contains(bNo) || upperSet.contains(bNo)));
      if (numMatches && c.status != "Pending" && c.status != "Active") return true;
      return false;
    });

    purchaseChallans.removeWhere((c) {
      if (c.status == "Billed") return false;
      final cleanId = c.id.trim();
      final iNo = c.internalNo.trim().toUpperCase();
      final bNo = c.billNo.trim();
      final party = c.partyId.trim().toUpperCase();
      final String cFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : financialYear;
      final comp2 = (party.isNotEmpty && bNo.isNotEmpty) ? "${party}_$bNo" : "";
      final comp3 = PurchaseChallanSyncModule.makeCompositeKey(party, bNo, iNo);
      final scopedINo = iNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(iNo, cFy) : "";
      final scopedComp2 = comp2.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(comp2, cFy, true) : "";
      final scopedComp3 = comp3.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(comp3, cFy, true) : "";
      final bool idMatches = cleanId.isNotEmpty && (set.contains(cleanId) || upperSet.contains(cleanId.toUpperCase()));
      if (idMatches) return true;
      if (cleanId.isNotEmpty) return false;
      final bool compMatches = (scopedINo.isNotEmpty && (set.contains(scopedINo) || upperSet.contains(scopedINo))) ||
          (scopedComp2.isNotEmpty && set.contains(scopedComp2)) ||
          (scopedComp3.isNotEmpty && set.contains(scopedComp3));
      if (compMatches && c.status != "Pending" && c.status != "Active") return true;
      return false;
    });

    saleReturns.removeWhere((r) {
      final bNo = r.billNo.trim().toUpperCase();
      return set.contains(r.id) || (bNo.isNotEmpty && (set.contains(bNo) || upperSet.contains(bNo)));
    });

    purchaseReturns.removeWhere((r) => set.contains(r.id) || (r.billNo.trim().isNotEmpty && (set.contains(r.billNo.trim().toUpperCase()) || upperSet.contains(r.billNo.trim().toUpperCase()))));

    vouchers.removeWhere((v) {
      final vNo = v.voucherNo.trim().toUpperCase();
      return set.contains(v.id) || (vNo.isNotEmpty && (set.contains(vNo) || upperSet.contains(vNo)));
    });
    gstDiarySessions.removeWhere((gs) => set.contains(gs.id) || upperSet.contains(gs.id.toUpperCase()));

    rebuildInventory();
    notifyListeners();
  }

  Future<bool> tryAutoLogin() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      bool wasLoggedIn = prefs.getBool('web_auth_logged_in') ?? false;
      String? savedToken = prefs.getString('web_auth_store_token');
      String? savedUser = prefs.getString('web_auth_username');
      String? savedPass = prefs.getString('web_auth_password');

      if (wasLoggedIn && savedToken != null && savedUser != null && savedPass != null) {
        isLoading = true;
        notifyListeners();

        final result = await WebSyncEngine.fetchStoreData(
          storeToken: savedToken,
          username: savedUser,
          password: savedPass,
        );

        if (result['success'] == true) {
          _populateDataFromCloud(savedToken, savedUser, savedPass, result);
          isAuthenticated = true;
          isLoading = false;
          isAutoLoggingIn = false;
          _autoSyncService.startRealtimeSync();
          notifyListeners();
          return true;
        }
      }
    } catch (e) {
      debugPrint("Auto-login Error: $e");
    }
    isAutoLoggingIn = false;
    isLoading = false;
    notifyListeners();
    return false;
  }

  Future<bool> loginWithStoreKey({
    required String storeToken,
    required String username,
    required String password,
  }) async {
    isLoading = true;
    errorMessage = "";
    successMessage = "";
    notifyListeners();

    final result = await WebSyncEngine.fetchStoreData(
      storeToken: storeToken,
      username: username,
      password: password,
    );

    if (result['success'] == true) {
      _populateDataFromCloud(storeToken, username, password, result);

      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('web_auth_logged_in', true);
      await prefs.setString('web_auth_store_token', activeStoreToken);
      await prefs.setString('web_auth_username', activeUsername);
      await prefs.setString('web_auth_password', activePassword);

      isAuthenticated = true;
      isLoading = false;
      successMessage = "Store connected successfully!";
      _autoSyncService.startRealtimeSync();
      notifyListeners();
      return true;
    } else {
      isLoading = false;
      isAuthenticated = false;
      errorMessage = result['message'] ?? 'Authentication failed.';
      notifyListeners();
      return false;
    }
  }

  Map<String, String> _captureCurrentMemoryToFyFilesMap() {
    return {
      'meds.json': jsonEncode(medicines.map((e) => e.toMap()).toList()),
      'parts.json': jsonEncode(parties.map((e) => e.toMap()).toList()),
      'sales.json': jsonEncode(sales.map((e) => e.toMap()).toList()),
      'purc.json': jsonEncode(purchases.map((e) => e.toMap()).toList()),
      'vouc.json': jsonEncode(vouchers.map((e) => e.toMap()).toList()),
      's_challan.json': jsonEncode(saleChallans.map((e) => e.toMap()).toList()),
      'p_challan.json': jsonEncode(purchaseChallans.map((e) => e.toMap()).toList()),
      's_return.json': jsonEncode(saleReturns.map((e) => e.toMap()).toList()),
      'p_return.json': jsonEncode(purchaseReturns.map((e) => e.toMap()).toList()),
      'comps.json': jsonEncode(companies.map((e) => e.toMap()).toList()),
      'salts.json': jsonEncode(salts.map((e) => e.toMap()).toList()),
      'routs.json': jsonEncode(routes.map((e) => e.toMap()).toList()),
      'banks.json': jsonEncode(banks.map((e) => e.toMap()).toList()),
      'series.json': jsonEncode(numberingSeries.map((e) => e.toMap()).toList()),
      'gst_sessions.json': jsonEncode(gstDiarySessions.map((e) => e.toMap()).toList()),
      'pending_invoices.json': jsonEncode(carriedPendingInvoices),
      'config.json': jsonEncode(appConfig.toMap()),
      'logs.json': jsonEncode(logs.map((e) => e.toMap()).toList()),
      'bats.json': jsonEncode(batchHistory.map((k, v) => MapEntry(k, v.map((b) => b.toMap()).toList()))),
      if (appConfig.challanHwm.isNotEmpty) 'challan_hwm.json': jsonEncode(appConfig.challanHwm),
      if (appConfig.challanHwmMeta.isNotEmpty)
        'challan_hwm_meta.json': jsonEncode(
          appConfig.challanHwmMeta.map((k, v) => MapEntry(k, v.toMap())),
        ),
    };
  }

  List<BatchInfo> getBatchesForMedicine(Medicine med) {
    return WebBatchResolver.resolveBatchesForMedicine(med, batchHistory);
  }

  void _clearYearScopedMemory() {
    _fyParseGeneration++;
    sales.clear();
    purchases.clear();
    vouchers.clear();
    carriedPendingInvoices.clear();
    saleChallans.clear();
    purchaseChallans.clear();
    saleReturns.clear();
    purchaseReturns.clear();
    gstDiarySessions.clear();
    batchHistory.clear();
    parties.clear();
    medicines.clear();
    banks.clear();
    numberingSeries.clear();
    logs.clear();
  }

  void snapshotActiveFyToVault() {
    if (financialYear.trim().isNotEmpty) {
      fyVault[financialYear.trim()] = _captureCurrentMemoryToFyFilesMap();
      if (isBackYearActive) {
        _cascadeWebFyVaultFrom(financialYear.trim());
      }
    }
  }

  void _snapshotActiveFyToVault() => snapshotActiveFyToVault();

  Map<String, Map<String, String>> _extractAndSyncFyVaultFromCloud(
    Map<String, dynamic> files, {
    String? cloudTopFy,
    bool overwriteActiveYearInVault = false,
  }) {
    final rawTomb = files['tombstones.json'];
    if (rawTomb != null) {
      try {
        final decTomb = rawTomb is String ? jsonDecode(rawTomb) : rawTomb;
        if (decTomb is List) {
          for (final id in decTomb) {
            final cleanId = id.toString().trim();
            if (cleanId.isNotEmpty && !cleanId.contains('/')) {
              deletedRecordIds.add(cleanId);
              deletedRecordIds.add(cleanId.toUpperCase());
            }
          }
        }
      } catch (_) {}
    }
    final rawReg = files['tombstone_registry.json'];
    if (rawReg != null) {
      try {
        final decReg = rawReg is String ? jsonDecode(rawReg) : rawReg;
        if (decReg is Map) {
          decReg.forEach((k, v) {
            final key = k.toString().trim();
            final ts = int.tryParse(v.toString()) ?? 0;
            if (key.isNotEmpty && ts > (localTombstoneRegistry[key] ?? 0)) {
              localTombstoneRegistry[key] = ts;
              localTombstoneRegistry[key.toUpperCase()] = ts;
            }
          });
        }
      } catch (_) {}
    }

    final Map<String, Map<String, String>> cloudVaultParsed = {};
    final rawVault = files['fy_vault.json'];
    if (rawVault != null) {
      try {
        final decoded = rawVault is String ? jsonDecode(rawVault) : rawVault;
        if (decoded is Map) {
          decoded.forEach((fyKey, fyFiles) {
            final cleanFy = fyKey.toString().trim();
            if (cleanFy.isNotEmpty && fyFiles is Map) {
              final Map<String, String> fMap = {};
              fyFiles.forEach((fName, fVal) {
                if (fVal != null) {
                  fMap[fName.toString()] = fVal is String ? fVal : jsonEncode(fVal);
                }
              });
              cloudVaultParsed[cleanFy] = fMap;
              // 🛡️ ANTI-DATA-LOSS VAULT SHIELD (#PH-REV-800 & #PH-REV-809):
              // For inactive/back financial years, always accept the authoritative cloud snapshot so deletions & edits made on other devices are NEVER lost or revived by stale local memory!
              if (!fyVault.containsKey(cleanFy) || overwriteActiveYearInVault) {
                fyVault[cleanFy] = fMap;
              } else {
                // If local vault already has records (e.g. freshly created bills in back-year or active year),
                // preserve local transaction registers and merge so newly created bills are NEVER lost!
                final existingYearFiles = fyVault[cleanFy]!;
                final Map<String, String> mergedYearFiles = Map<String, String>.from(existingYearFiles);
                fMap.forEach((fname, fcontent) {
                  if (!mergedYearFiles.containsKey(fname) || mergedYearFiles[fname]!.trim().length <= 2) {
                    mergedYearFiles[fname] = fcontent;
                  } else if (fname == 'sales.json' || fname == 'purc.json' || fname == 'vouc.json' || 
                             fname == 's_challan.json' || fname == 'p_challan.json' || 
                             fname == 's_return.json' || fname == 'p_return.json' ||
                             fname == 'parts.json' || fname == 'meds.json') {
                    try {
                      final localArr = jsonDecode(mergedYearFiles[fname]!) as List;
                      final cloudArr = jsonDecode(fcontent) as List;
                      if (fname == 's_challan.json' || fname == 'p_challan.json') {
                        localArr.removeWhere((item) => item is Map && isFutureFyRecord((item['originalFy'] ?? item['original_fy'] ?? '').toString(), cleanFy));
                        cloudArr.removeWhere((item) => item is Map && isFutureFyRecord((item['originalFy'] ?? item['original_fy'] ?? '').toString(), cleanFy));
                      }
                      String itemPrimaryKey(Map m) {
                        final rawId = (m['id'] ?? '').toString().trim();
                        if (rawId.isNotEmpty) return rawId;
                        if (fname == 'purc.json' || fname == 'p_challan.json') {
                          final intNo = (m['internalNo'] ?? '').toString().trim().toUpperCase();
                          final party = (m['partyId'] ?? '').toString().trim().toUpperCase();
                          final bNo = (m['billNo'] ?? '').toString().trim();
                          if (party.isNotEmpty && bNo.isNotEmpty) return "${party}_${bNo}_$intNo";
                          if (intNo.isNotEmpty) return intNo;
                        }
                        if (fname == 'sales.json' || fname == 's_challan.json' || fname == 's_return.json' || fname == 'p_return.json') {
                          final bNo = (m['billNo'] ?? '').toString().trim().toUpperCase();
                          if (bNo.isNotEmpty) return bNo;
                        }
                        if (fname == 'vouc.json') {
                          final vNo = (m['voucherNo'] ?? '').toString().trim().toUpperCase();
                          if (vNo.isNotEmpty) return vNo;
                        }
                        return (m['id'] ?? m['name'] ?? '').toString().trim();
                      }
                      bool isVaultItemDeleted(Map m) {
                        final int isDel = int.tryParse((m['isDeleted'] ?? m['is_deleted'] ?? '0').toString()) ?? 0;
                        if (isDel == 1) return true;
                        final String id = (m['id'] ?? '').toString().trim();
                        if (id.isNotEmpty && (deletedRecordIds.contains(id) || deletedRecordIds.contains(id.toUpperCase()))) {
                          return true;
                        }
                        final int itemUpd = int.tryParse((m['updatedAt'] ?? m['updated_at'] ?? '0').toString()) ?? 0;
                        if (fname == 'p_challan.json') {
                          final String st = (m['status'] ?? '').toString().trim();
                          if (st == 'Billed') return false;
                          final String effFy = (m['originalFy'] ?? m['original_fy'] ?? m['fy'] ?? cleanFy).toString().trim();
                          return D1SalesLedgerService.isPurchaseChallanDeleted(
                            id,
                            (m['partyId'] ?? '').toString(),
                            (m['billNo'] ?? '').toString(),
                            (m['internalNo'] ?? '').toString(),
                            effFy.isNotEmpty ? effFy : cleanFy,
                            itemUpd,
                          );
                        }
                        if (fname == 'purc.json') {
                          return D1SalesLedgerService.isPurchaseDeleted(
                            id,
                            (m['partyId'] ?? '').toString(),
                            (m['billNo'] ?? '').toString(),
                            (m['internalNo'] ?? '').toString(),
                            cleanFy,
                            itemUpd,
                          );
                        }
                        final String sec = (m['billNo'] ?? m['voucherNo'] ?? '').toString().trim();
                        if (fname == 's_challan.json') {
                          final String st = (m['status'] ?? '').toString().trim();
                          if (st == 'Billed') return false;
                          final String effFy = (m['originalFy'] ?? m['original_fy'] ?? m['fy'] ?? cleanFy).toString().trim();
                          return D1SalesLedgerService.isSaleChallanDeleted(id, sec, effFy.isNotEmpty ? effFy : cleanFy, itemUpd);
                        }
                        return D1SalesLedgerService.isBillDeleted(id, sec, "", cleanFy);
                      }
                      final Map<String, dynamic> mergedMap = {};
                      for (var item in cloudArr) {
                        if (item is Map && !isVaultItemDeleted(item)) {
                          final k = itemPrimaryKey(item);
                          if (k.isNotEmpty) mergedMap[k] = item;
                        }
                      }
                      for (var item in localArr) {
                        if (item is Map && !isVaultItemDeleted(item)) {
                          final k = itemPrimaryKey(item);
                          if (k.isNotEmpty) {
                            if (!mergedMap.containsKey(k)) {
                              mergedMap[k] = item;
                            } else {
                              final int lVer = int.tryParse(item['version']?.toString() ?? '1') ?? 1;
                              final int cVer = int.tryParse(mergedMap[k]['version']?.toString() ?? '1') ?? 1;
                              final int lTs = int.tryParse(item['updatedAt']?.toString() ?? item['updated_at']?.toString() ?? '0') ?? 0;
                              final int cTs = int.tryParse(mergedMap[k]['updatedAt']?.toString() ?? mergedMap[k]['updated_at']?.toString() ?? '0') ?? 0;
                              bool localWins = lVer > cVer || (lVer == cVer && lTs > cTs);
                              if (fname == 's_challan.json' || fname == 'p_challan.json') {
                                final int lRank = (item['status'] == 'Billed') ? 3 : ((item['status'] == 'Cancelled') ? 2 : 1);
                                final int cRank = (mergedMap[k]['status'] == 'Billed') ? 3 : ((mergedMap[k]['status'] == 'Cancelled') ? 2 : 1);
                                if (lVer == cVer) {
                                  if (lRank > cRank) localWins = true;
                                  else if (cRank > lRank) localWins = false;
                                }
                              }
                              if (localWins) {
                                mergedMap[k] = item;
                              }
                            }
                          }
                        }
                      }
                      mergedYearFiles[fname] = jsonEncode(mergedMap.values.toList());
                    } catch (_) {
                      // Preserve local in case of parse error
                    }
                  } else if (fname == 'bats.json') {
                    try {
                      final rawLocalBats = jsonDecode(mergedYearFiles[fname]!);
                      final rawCloudBats = jsonDecode(fcontent);
                      if (rawLocalBats is Map && rawCloudBats is Map) {
                        final Map<String, List<BatchInfo>> tempBats = {};
                        rawLocalBats.forEach((k, v) {
                          if (v is List) {
                            tempBats[k.toString()] = v
                                .whereType<Map>()
                                .map((e) => BatchInfo.fromMap(Map<String, dynamic>.from(e)))
                                .toList();
                          }
                        });
                        BatchDeltaMergeModule.mergeBatchHistoryFromCloudJson(
                          targetBatchHistory: tempBats,
                          incomingJson: rawCloudBats,
                          tombstones: deletedRecordIds,
                          registry: localTombstoneRegistry,
                        );
                        mergedYearFiles[fname] = jsonEncode(
                          tempBats.map((k, v) => MapEntry(k, v.map((b) => b.toMap()).toList())),
                        );
                      } else {
                        mergedYearFiles[fname] = fcontent;
                      }
                    } catch (_) {
                      // Preserve local bats.json if parse fails
                    }
                  } else {
                    mergedYearFiles[fname] = fcontent;
                  }
                });
                fyVault[cleanFy] = mergedYearFiles;
              }
            }
          });
        }
      } catch (_) {}
    }

    final Set<String> discoveredFys = Set<String>.from(availableFinancialYears);
    if (files.containsKey('registered_fyears.json')) {
      try {
        final rawRf = files['registered_fyears.json'];
        final rfList = rawRf is String ? jsonDecode(rawRf) : rawRf;
        if (rfList is List) {
          for (final y in rfList) {
            final cy = y.toString().trim();
            if (cy.isNotEmpty) discoveredFys.add(cy);
          }
        }
      } catch (_) {}
    }
    if (companyProfile['fYears'] is List) {
      for (final y in (companyProfile['fYears'] as List)) {
        final cy = y.toString().trim();
        if (cy.isNotEmpty) discoveredFys.add(cy);
      }
    }
    for (final k in fyVault.keys) {
      if (k.trim().isNotEmpty) discoveredFys.add(k.trim());
    }
    for (final k in cloudVaultParsed.keys) {
      if (k.trim().isNotEmpty) discoveredFys.add(k.trim());
    }
    if (cloudTopFy != null && cloudTopFy.trim().isNotEmpty) {
      discoveredFys.add(cloudTopFy.trim());
    }
    if (discoveredFys.isEmpty) {
      discoveredFys.add(WebAppDateLogic.getCurrentFYString());
    }
    availableFinancialYears = WebAppDateLogic.sortFYList(discoveredFys);
    companyProfile['fYears'] = availableFinancialYears;
    return cloudVaultParsed;
  }

  void _populateDataFromCloud(String token, String user, String pass, Map<String, dynamic> result) {
    _lastRemoteSyncedAt = (result['syncedAt'] ?? '').toString().trim();
    activeStoreToken = token.trim().toUpperCase();
    activeUsername = user.trim();
    activePassword = pass.trim();
    companyName = result['companyName'] ?? 'STORE WORKSTATION';
    final String cloudTopFy = (result['fy'] != null && result['fy'].toString().trim().isNotEmpty)
        ? result['fy'].toString().trim()
        : WebAppDateLogic.getCurrentFYString();
    companyProfile = (result['profile'] is Map)
        ? Map<String, dynamic>.from(result['profile'])
        : {};
    appConfig = AppConfig();
    WebPharoahNumberingEngine.setActiveCompanyScopes([
      activeStoreToken,
      (companyProfile['id'] ?? '').toString(),
    ]);

    final Map<String, dynamic> files = (result['files'] is Map)
        ? Map<String, dynamic>.from(result['files'])
        : {};
    fyVault.clear();
    final Set<String> preDiscovered = {};
    if (companyProfile['fYears'] is List) {
      for (final y in (companyProfile['fYears'] as List)) {
        final cy = y.toString().trim();
        if (cy.isNotEmpty) preDiscovered.add(cy);
      }
    }
    if (files.containsKey('registered_fyears.json')) {
      try {
        final rawRf = files['registered_fyears.json'];
        final rfList = rawRf is String ? jsonDecode(rawRf) : rawRf;
        if (rfList is List) {
          for (final y in rfList) {
            final cy = y.toString().trim();
            if (cy.isNotEmpty) preDiscovered.add(cy);
          }
        }
      } catch (_) {}
    }
    if (cloudTopFy.trim().isNotEmpty) preDiscovered.add(cloudTopFy.trim());
    availableFinancialYears = preDiscovered.isNotEmpty
        ? WebAppDateLogic.sortFYList(preDiscovered)
        : [cloudTopFy];
    _extractAndSyncFyVaultFromCloud(files, cloudTopFy: cloudTopFy, overwriteActiveYearInVault: true);

    if (!isExplicitBackYearSelected || !availableFinancialYears.contains(financialYear)) {
      financialYear = availableFinancialYears.isNotEmpty ? availableFinancialYears.last : cloudTopFy;
      isExplicitBackYearSelected = false;
    }
    D1SalesLedgerService.activeFinancialYear = financialYear;

    _clearYearScopedMemory();

    if (fyVault.containsKey(financialYear) && fyVault[financialYear]!.isNotEmpty) {
      final Map<String, dynamic> scopedFiles = Map<String, dynamic>.from(fyVault[financialYear]!);
      scopedFiles['_targetFy'] = financialYear;
      if (files.containsKey('tombstones.json')) scopedFiles['tombstones.json'] = files['tombstones.json'];
      if (files.containsKey('tombstone_registry.json')) scopedFiles['tombstone_registry.json'] = files['tombstone_registry.json'];
      _parseDownloadedFiles(scopedFiles);
    } else if (cloudTopFy == financialYear || fyVault.isEmpty) {
      final Map<String, dynamic> rootScoped = Map<String, dynamic>.from(files);
      rootScoped['_targetFy'] = cloudTopFy;
      _parseDownloadedFiles(rootScoped);
      fyVault[financialYear] = _captureCurrentMemoryToFyFilesMap();
    }

    rebuildInventory();
    _snapshotActiveFyToVault();
  }

  void debugParseDownloadedFiles(Map<String, dynamic> files) => _parseDownloadedFiles(files);
  void debugCascadeVaultFrom(String startYear) => _cascadeWebFyVaultFrom(startYear);

  void _parseDownloadedFiles(Map<String, dynamic> files) {
    dynamic decodeJson(String fileName) {
      if (files.containsKey(fileName) && files[fileName] != null) {
        try {
          return jsonDecode(files[fileName]);
        } catch (_) {
          return null;
        }
      }
      return null;
    }

    var rawPending = decodeJson('pending_invoices.json');
    if (rawPending is List) {
      carriedPendingInvoices = rawPending.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    }

    final Map<String, int> cloudUnmarkedTs = {};
    var rawUnmarked = decodeJson('unmarked_tombstones.json');
    if (rawUnmarked is List) {
      for (var e in rawUnmarked) {
        final u = e.toString().trim();
        if (u.isEmpty) continue;
        unmarkedRecordIds.add(u);
        deletedRecordIds.remove(u);
        localTombstoneRegistry.remove(u);
        if (!u.contains('_')) {
          unmarkedRecordIds.add(u.toUpperCase());
          deletedRecordIds.remove(u.toUpperCase());
          localTombstoneRegistry.remove(u.toUpperCase());
        }
      }
    } else if (rawUnmarked is Map) {
      rawUnmarked.forEach((k, v) {
        final u = k.toString().trim();
        if (u.isEmpty) return;
        final int uTs = int.tryParse(v.toString()) ?? 0;
        cloudUnmarkedTs[u] = uTs;
        if (!u.contains('_')) cloudUnmarkedTs[u.toUpperCase()] = uTs;
        final int localDelTs = localTombstoneRegistry[u] ?? (!u.contains('_') ? (localTombstoneRegistry[u.toUpperCase()] ?? 0) : 0);
        if (uTs == 0 || localDelTs == 0 || uTs >= localDelTs) {
          unmarkedRecordIds.add(u);
          deletedRecordIds.remove(u);
          localTombstoneRegistry.remove(u);
          if (!u.contains('_')) {
            unmarkedRecordIds.add(u.toUpperCase());
            deletedRecordIds.remove(u.toUpperCase());
            localTombstoneRegistry.remove(u.toUpperCase());
          }
        }
      });
    }

    var tData = decodeJson('tombstones.json');
    if (tData != null && tData is List) {
      for (var e in tData) {
        final k = e.toString().trim();
        final bool isUnmarked = unmarkedRecordIds.contains(k) || (!k.contains('_') && unmarkedRecordIds.contains(k.toUpperCase()));
        if (k.isNotEmpty && !isUnmarked) {
          deletedRecordIds.add(k);
          deletedRecordIds.add(k.toUpperCase());
        }
      }
      _saveLocalTombstones();
    }

    var regData = decodeJson('tombstone_registry.json');
    if (regData != null && regData is Map) {
      regData.forEach((k, v) {
        final cleanK = k.toString().trim();
        final bool isUnmarked = unmarkedRecordIds.contains(cleanK) || (!cleanK.contains('_') && unmarkedRecordIds.contains(cleanK.toUpperCase()));
        if (cleanK.isNotEmpty) {
          final cloudTs = int.tryParse(v.toString()) ?? 0;
          final int uTs = cloudUnmarkedTs[cleanK] ?? (!cleanK.contains('_') ? (cloudUnmarkedTs[cleanK.toUpperCase()] ?? 0) : 0);
          final bool overriddenByNewerTombstone = uTs > 0 && cloudTs > uTs;
          if (!isUnmarked || overriddenByNewerTombstone) {
            final localTs = localTombstoneRegistry[cleanK] ?? 0;
            if (cloudTs > localTs) {
              if (overriddenByNewerTombstone) {
                unmarkedRecordIds.remove(cleanK);
                if (!cleanK.contains('_')) unmarkedRecordIds.remove(cleanK.toUpperCase());
              }
              localTombstoneRegistry[cleanK] = cloudTs;
              localTombstoneRegistry[cleanK.toUpperCase()] = cloudTs;
              deletedRecordIds.add(cleanK);
              deletedRecordIds.add(cleanK.toUpperCase());
            }
          }
        }
      });
      _saveLocalTombstones();
    }

    // 🛡️ NON-DESTRUCTIVE LWW DELTA MERGE (#PH-REV-737): Never wipe in-flight local medicine edits!
    var rawSessions = decodeJson('gst_sessions.json') as List?;
    if (rawSessions != null) {
      GstDiarySyncModule.mergeSessionList(
        cloudSessionList: rawSessions,
        localSessionList: gstDiarySessions,
        tombstoneRegistry: localTombstoneRegistry,
        deletedIds: deletedRecordIds,
      );
    }
    var rawMeds = decodeJson('meds.json') as List?;
    if (rawMeds != null) {
      MedicineSyncModule.mergeMedicineList(
        cloudMedicineList: rawMeds,
        localMedicineList: medicines,
        tombstoneRegistry: localTombstoneRegistry,
        deletedRecordIds: deletedRecordIds,
      );
    }

    // 🛡️ NON-DESTRUCTIVE LWW DELTA MERGE (#PH-REV-734): Never wipe in-flight local party edits!
    var rawParts = decodeJson('parts.json') as List?;
    if (rawParts != null) {
      PartySyncModule.mergePartyList(
        cloudPartyList: rawParts,
        localPartyList: parties,
        tombstoneRegistry: localTombstoneRegistry,
      );
    } else if (parties.isEmpty) {
      parties = [Party(id: 'cash', name: "CASH", group: "Cash in Hand")];
    }
    if (!parties.any((p) => p.name.trim().toUpperCase() == "CASH" || p.id == "cash")) {
      parties.insert(0, Party(id: 'cash', name: "CASH", group: "Cash in Hand"));
    }
    // 1. Sales Sync with Anti-Zombie Shield & Strict LWW Guard (MANDATE 1 & 2)
    var allParsedSales = (decodeJson('sales.json') as List?)
        ?.map((e) => Sale.fromMap(e))
        .toList();
    sales.removeWhere((s) =>
        s.id.startsWith('SESS_') ||
        s.id == 'APP_CONFIG_MASTER' ||
        s.billNo.trim().isEmpty ||
        (s.items.isEmpty && s.totalAmount <= 0));
    if (allParsedSales != null) {
      for (var s in allParsedSales) {
        if (s.id.isEmpty ||
            s.id.startsWith('SESS_') ||
            s.id == 'APP_CONFIG_MASTER' ||
            s.billNo.trim().isEmpty ||
            (s.items.isEmpty && s.totalAmount <= 0)) {
          continue;
        }

        // 🛡️ D1 MASTER GRAVESTONE SHIELD: If deleted in D1, Google Drive can NEVER resurrect!
        if (D1SalesLedgerService.isBillDeleted(s.id, s.billNo, "", financialYear)) {
          continue;
        }

        // 🛡️ D1 MASTER VERSION SHIELD: If D1 has higher version, Google Drive can NEVER downgrade!
        final int knownVer = D1SalesLedgerService.getKnownVersion(s.id, s.billNo, "", financialYear);
        if (knownVer > s.version) {
          continue;
        }

        // 🛡️ SHIELD 1: Anti-Zombie / Permanent Tombstone Check (ID & BillNo Protected)
        final String cleanBillNo = s.billNo.trim().toUpperCase();
        if (s.id.isNotEmpty && (deletedRecordIds.contains(s.id) || deletedRecordIds.contains(s.id.toUpperCase()))) {
          continue; // Blocked by immutable ID tombstone
        }
        int secDelTs = 0;
        if (cleanBillNo.isNotEmpty) {
          final t = localTombstoneRegistry[cleanBillNo] ?? localTombstoneRegistry[cleanBillNo.toUpperCase()] ?? 0;
          if (t > secDelTs) secDelTs = t;
        }
        if (secDelTs > 0 && secDelTs >= s.updatedAt) {
          continue; // Blocked because tombstone is newer or same age
        }
        // Newer record re-created: clean stale series tombstones
        if (cleanBillNo.isNotEmpty) {
          deletedRecordIds.remove(cleanBillNo);
          deletedRecordIds.remove(cleanBillNo.toUpperCase());
          localTombstoneRegistry.remove(cleanBillNo);
          localTombstoneRegistry.remove(cleanBillNo.toUpperCase());
          unmarkedRecordIds.add(cleanBillNo);
        }

        int idx = sales.indexWhere((ls) => ls.id == s.id || (s.billNo.trim().isNotEmpty && ls.billNo.trim().toUpperCase() == s.billNo.trim().toUpperCase()));
        if (idx != -1) {
          // 🛡️ VERSION SHIELD: Never allow Google Drive to downgrade a locally modified / D1 bill!
          if (sales[idx].version > s.version) {
            continue; // Local/D1 is newer! Reject stale Google Drive snapshot!
          }
          if (s.version > sales[idx].version || (s.version == sales[idx].version && s.updatedAt >= sales[idx].updatedAt) || sales[idx].updatedAt == 0) {
            sales[idx] = s;
          }
        } else {
          sales.insert(0, s);
        }
      }

      // 🛡️ STRICT DEDUPLICATION: Exactly 1 record per BillNo (Keep highest version)
      Map<String, Sale> masterSalesMap = {};
      for (var s in sales) {
        String key = s.billNo.trim().toUpperCase();
        if (key.isEmpty) key = s.id.trim();
        if (!masterSalesMap.containsKey(key)) {
          masterSalesMap[key] = s;
        } else {
          var existing = masterSalesMap[key]!;
          if (s.version > existing.version || (s.version == existing.version && s.updatedAt >= existing.updatedAt)) {
            masterSalesMap[key] = s;
          }
        }
      }
      sales = masterSalesMap.values.toList();

      // (Unified D1 Edge Harvest runs after Vouchers sync below so Sales, Purchases & Vouchers all share the same delta batch)
    }

    // 2. Purchases Sync with Anti-Zombie Composite Key Shield & Strict Multi-Key Protection
    var allParsedPurc = (decodeJson('purc.json') as List?)
        ?.map((e) => Purchase.fromMap(e))
        .toList();
    if (allParsedPurc != null) {
      for (var p in allParsedPurc) {
        if (p.isDeleted == 1) continue;
        final String cleanIntNo = p.internalNo.trim().toUpperCase();
        final String cleanBillNo = p.billNo.trim();
        final String cleanPartyId = p.partyId.trim().toUpperCase();
        final String compKey = PurchaseSyncModule.makeCompositeKey(p.partyId, p.billNo, p.internalNo);

        // 🛡️ D1 MASTER GRAVESTONE SHIELD: If deleted in D1, Google Drive can NEVER resurrect,
        // while a brand-new UUID re-created after secondary tombstone can supersede it!
        if (D1SalesLedgerService.isPurchaseDeleted(p.id, p.partyId, p.billNo, p.internalNo, financialYear, p.updatedAt)) {
          continue;
        }

        // 🛡️ D1 MASTER VERSION SHIELD: If D1 has higher version, Google Drive can NEVER downgrade!
        final int knownVer = p.id.trim().isNotEmpty
            ? D1SalesLedgerService.getPurchaseIdKnownVersion(p.id, financialYear)
            : D1SalesLedgerService.getPurchaseKnownVersion(p.id, p.partyId, p.billNo, p.internalNo, financialYear);
        if (knownVer > p.version) {
          continue;
        }

        // 🛡️ Anti-Zombie / Permanent Tombstone Check (Immutable ID vs Chronological Series/Composite Keys)
        final String rawCompKey = (cleanPartyId.isNotEmpty && cleanBillNo.isNotEmpty) ? "${cleanPartyId}_$cleanBillNo" : "";
        if (p.id.isNotEmpty && (deletedRecordIds.contains(p.id) || deletedRecordIds.contains(p.id.toUpperCase()))) {
          continue; // Blocked by immutable ID tombstone
        }

        int secDelTs = 0;
        final scopedIntNo = cleanIntNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(cleanIntNo, financialYear) : "";
        final scopedCompKey = compKey.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(compKey, financialYear, true) : "";
        final scopedRawCompKey = rawCompKey.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(rawCompKey, financialYear, true) : "";
        if (scopedIntNo.isNotEmpty) {
          final t = localTombstoneRegistry[scopedIntNo] ?? localTombstoneRegistry[scopedIntNo.toUpperCase()] ?? 0;
          if (t > secDelTs) secDelTs = t;
        }
        if (scopedCompKey.isNotEmpty) {
          final t = localTombstoneRegistry[scopedCompKey] ?? 0;
          if (t > secDelTs) secDelTs = t;
        }
        if (scopedRawCompKey.isNotEmpty) {
          final t = localTombstoneRegistry[scopedRawCompKey] ?? 0;
          if (t > secDelTs) secDelTs = t;
        }

        if (secDelTs > 0 && secDelTs >= p.updatedAt) {
          continue; // Blocked because tombstone is newer or same age
        }

        // Newer record re-created: clean stale series tombstones (exact case for composite keys!)
        D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(p.id, p.partyId, p.billNo, p.internalNo, financialYear);
        if (scopedIntNo.isNotEmpty) {
          deletedRecordIds.remove(scopedIntNo);
          deletedRecordIds.remove(scopedIntNo.toUpperCase());
          localTombstoneRegistry.remove(scopedIntNo);
          localTombstoneRegistry.remove(scopedIntNo.toUpperCase());
        }
        if (scopedCompKey.isNotEmpty) {
          deletedRecordIds.remove(scopedCompKey);
          localTombstoneRegistry.remove(scopedCompKey);
        }
        if (scopedRawCompKey.isNotEmpty) {
          deletedRecordIds.remove(scopedRawCompKey);
          localTombstoneRegistry.remove(scopedRawCompKey);
        }

        int idx = purchases.indexWhere((lp) => 
          (p.id.isNotEmpty && lp.id == p.id) ||
          ((p.id.isEmpty || lp.id.isEmpty || lp.id == p.id) &&
           ((cleanIntNo.isNotEmpty && lp.internalNo.trim().toUpperCase() == cleanIntNo) ||
            (cleanBillNo.isNotEmpty && cleanPartyId.isNotEmpty &&
             lp.billNo.trim() == cleanBillNo && lp.partyId.trim().toUpperCase() == cleanPartyId)))
        );
        if (idx != -1) {
          if (purchases[idx].version > p.version) continue;
          if (p.version > purchases[idx].version || (p.version == purchases[idx].version && p.updatedAt >= purchases[idx].updatedAt) || purchases[idx].updatedAt == 0) {
            purchases[idx] = p;
          }
        } else {
          purchases.insert(0, p);
        }
      }
      // 🛡️ STRICT DEDUPLICATION: Primary key is immutable ID, fallback to case-preserving composite key
      Map<String, Purchase> masterPurcMap = {};
      for (var p in purchases) {
        String key = p.id.trim();
        if (key.isEmpty) {
          if (p.partyId.isNotEmpty && p.billNo.trim().isNotEmpty) {
            key = "${p.partyId.trim().toUpperCase()}_${p.billNo.trim()}_${p.internalNo.trim().toUpperCase()}";
          } else if (p.internalNo.trim().isNotEmpty) {
            key = p.internalNo.trim().toUpperCase();
          }
        }
        if (key.isEmpty) key = p.id.trim();
        if (!masterPurcMap.containsKey(key) || p.version >= masterPurcMap[key]!.version) {
          masterPurcMap[key] = p;
        }
      }
      purchases = masterPurcMap.values.where((p) {
        final iNo = p.internalNo.trim().toUpperCase();
        final comp2 = (p.partyId.isNotEmpty && p.billNo.trim().isNotEmpty) ? "${p.partyId.trim().toUpperCase()}_${p.billNo.trim()}" : "";
        final comp3 = PurchaseSyncModule.makeCompositeKey(p.partyId, p.billNo, p.internalNo);
        if (D1SalesLedgerService.isPurchaseDeleted(p.id, p.partyId, p.billNo, p.internalNo, financialYear, p.updatedAt)) return false;
        if (p.id.isNotEmpty && (deletedRecordIds.contains(p.id) || deletedRecordIds.contains(p.id.toUpperCase()))) return false;

        int secDelTs = 0;
        final scopedINo = iNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(iNo, financialYear) : "";
        final scopedComp2 = comp2.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(comp2, financialYear, true) : "";
        final scopedComp3 = comp3.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(comp3, financialYear, true) : "";
        if (scopedINo.isNotEmpty) {
          final t = localTombstoneRegistry[scopedINo] ?? localTombstoneRegistry[scopedINo.toUpperCase()] ?? 0;
          if (t > secDelTs) secDelTs = t;
        }
        if (scopedComp2.isNotEmpty) {
          final t = localTombstoneRegistry[scopedComp2] ?? 0;
          if (t > secDelTs) secDelTs = t;
        }
        if (scopedComp3.isNotEmpty) {
          final t = localTombstoneRegistry[scopedComp3] ?? 0;
          if (t > secDelTs) secDelTs = t;
        }
        if (secDelTs > 0 && secDelTs >= p.updatedAt) return false;
        return true;
      }).toList();

    }

    // 3. Vouchers Sync with Anti-Zombie Multi-Key Protection & D1 Shield
    var allParsedVouc = (decodeJson('vouc.json') as List?)
        ?.map((e) => Voucher.fromMap(e))
        .toList();
    if (allParsedVouc != null) {
      for (var v in allParsedVouc) {
        if (v.isDeleted == 1 || v.status == "Deleted") continue;
        final String cleanVNo = v.voucherNo.trim().toUpperCase();
        if (D1SalesLedgerService.isBillDeleted(v.id, cleanVNo, "", financialYear)) continue;
        final int knownVer = D1SalesLedgerService.getKnownVersion(v.id, cleanVNo, "", financialYear);
        if (knownVer > v.version) continue;

        if (v.id.isNotEmpty && (deletedRecordIds.contains(v.id) || deletedRecordIds.contains(v.id.toUpperCase()))) {
          continue;
        }
        final int idDelTs = localTombstoneRegistry[v.id] ?? localTombstoneRegistry[v.id.toUpperCase()] ?? 0;
        if (idDelTs > 0) continue;

        final int secDelTs = cleanVNo.isNotEmpty
            ? (localTombstoneRegistry[cleanVNo] ?? localTombstoneRegistry[cleanVNo.toUpperCase()] ?? 0)
            : 0;
        if (secDelTs > 0 && (v.updatedAt == 0 || secDelTs >= v.updatedAt)) {
          continue;
        }
        if (cleanVNo.isNotEmpty) {
          deletedRecordIds.remove(cleanVNo);
          deletedRecordIds.remove(cleanVNo.toUpperCase());
        }

        int idx = vouchers.indexWhere((lv) => 
          (v.id.isNotEmpty && lv.id == v.id) ||
          (cleanVNo.isNotEmpty && lv.voucherNo.trim().toUpperCase() == cleanVNo)
        );
        if (idx != -1) {
          if (vouchers[idx].version > v.version) continue;
          if (v.version > vouchers[idx].version || (v.version == vouchers[idx].version && v.updatedAt >= vouchers[idx].updatedAt) || vouchers[idx].updatedAt == 0) {
            vouchers[idx] = v;
          }
        } else {
          vouchers.insert(0, v);
        }
      }
      Map<String, Voucher> masterVoucMap = {};
      for (var v in vouchers) {
        String key = v.voucherNo.trim().toUpperCase();
        if (key.isEmpty) key = v.id.trim();
        if (!masterVoucMap.containsKey(key) ||
            v.version > masterVoucMap[key]!.version ||
            (v.version == masterVoucMap[key]!.version && v.updatedAt >= masterVoucMap[key]!.updatedAt)) {
          masterVoucMap[key] = v;
        }
      }
      vouchers = masterVoucMap.values.where((v) {
        if (v.isDeleted == 1 || v.status == "Deleted") return false;
        final String vNo = v.voucherNo.trim().toUpperCase();
        if (D1SalesLedgerService.isBillDeleted(v.id, vNo, "", financialYear)) return false;
        if (v.id.isNotEmpty && (deletedRecordIds.contains(v.id) || deletedRecordIds.contains(v.id.toUpperCase()))) return false;
        if (v.id.isNotEmpty && (localTombstoneRegistry.containsKey(v.id) || localTombstoneRegistry.containsKey(v.id.toUpperCase()))) return false;
        final int secDelTs = vNo.isNotEmpty
            ? (localTombstoneRegistry[vNo] ?? localTombstoneRegistry[vNo.toUpperCase()] ?? 0)
            : 0;
        if (secDelTs > 0 && (v.updatedAt == 0 || secDelTs >= v.updatedAt)) return false;
        return true;
      }).toList();
    }

    // 🚀 UNIFIED D1 EDGE REAL-TIME DELTAS HARVEST (SALES + PURCHASES + VOUCHERS)
    if (D1SalesLedgerService.USE_D1_EDGE_LEDGER && activeStoreToken.isNotEmpty) {
      final int expectedGen = _fyParseGeneration;
      final String expectedFy = financialYear;
      _pendingD1DeltaFuture = _harvestD1EdgeDeltas(
        expectedGen: expectedGen,
        expectedFy: expectedFy,
      );
    }

    // 4. Sale Challans Sync with Anti-Zombie Multi-Key Protection & Chronological LWW Guard
    var allParsedSCh = (decodeJson('s_challan.json') as List?)
        ?.map((e) => SaleChallan.fromMap(e))
        .toList();
    if (allParsedSCh != null) {
      int chStatusRank(String s) {
        final up = s.trim().toUpperCase();
        if (up == 'BILLED') return 3;
        if (up == 'CANCELLED') return 2;
        return 1;
      }
      for (var c in allParsedSCh) {
        if (c.isDeleted == 1) continue;
        final String cleanBNo = c.billNo.trim().toUpperCase();
        final String cFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : financialYear;
        final bool isBilled = c.status.trim().toUpperCase() == "BILLED";
        final bool isUnmarked = c.id.trim().isNotEmpty &&
            (unmarkedRecordIds.contains(c.id.trim()) ||
             unmarkedRecordIds.contains(c.id.trim().toUpperCase()));
        if (!isBilled && !isUnmarked && D1SalesLedgerService.isSaleChallanDeleted(c.id, c.billNo, cFy, c.updatedAt)) {
          continue;
        }
        if (!isBilled && !isUnmarked && c.id.isNotEmpty && (deletedRecordIds.contains(c.id) || deletedRecordIds.contains(c.id.toUpperCase()))) {
          final int idDelTs = localTombstoneRegistry[c.id] ?? localTombstoneRegistry[c.id.toUpperCase()] ?? 0;
          if (idDelTs == 0 || c.updatedAt == 0 || idDelTs >= c.updatedAt) {
            continue; // Blocked by immutable ID tombstone
          }
        }
        final scopedSCBNo = cleanBNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(cleanBNo, cFy) : "";
        final scopedCurrBNo = cleanBNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(cleanBNo, financialYear) : "";
        int secDelTs = 0;
        if (!isBilled && !isUnmarked && c.id.trim().isEmpty && cleanBNo.isNotEmpty) {
          final t1 = scopedSCBNo.isNotEmpty ? (localTombstoneRegistry[scopedSCBNo] ?? localTombstoneRegistry[scopedSCBNo.toUpperCase()] ?? 0) : 0;
          final t2 = scopedCurrBNo.isNotEmpty ? (localTombstoneRegistry[scopedCurrBNo] ?? localTombstoneRegistry[scopedCurrBNo.toUpperCase()] ?? 0) : 0;
          secDelTs = t1 > t2 ? t1 : t2;
        }
        if (secDelTs > 0 && c.updatedAt > 0 && secDelTs >= c.updatedAt) {
          continue; // Blocked by newer or same age series tombstone
        }
        if (scopedSCBNo.isNotEmpty) {
          deletedRecordIds.remove(scopedSCBNo);
          deletedRecordIds.remove(scopedSCBNo.toUpperCase());
        }
        if (scopedCurrBNo.isNotEmpty) {
          deletedRecordIds.remove(scopedCurrBNo);
          deletedRecordIds.remove(scopedCurrBNo.toUpperCase());
        }
        if (cleanBNo.isNotEmpty) {
          deletedRecordIds.remove(cleanBNo);
          deletedRecordIds.remove(cleanBNo.toUpperCase());
        }
        int idx = saleChallans.indexWhere((lc) =>
          (c.id.isNotEmpty && lc.id == c.id) ||
          ((c.id.isEmpty || lc.id.isEmpty || lc.id == c.id) &&
           cleanBNo.isNotEmpty &&
           lc.billNo.trim().toUpperCase() == cleanBNo &&
           lc.effectiveOriginalFy == c.effectiveOriginalFy)
        );
        if (idx != -1) {
          final existing = saleChallans[idx];
          if (existing.version > c.version) continue;
          final bool takeIncoming = c.version > existing.version ||
              (c.version == existing.version &&
                  (c.updatedAt > existing.updatedAt ||
                      (c.updatedAt == existing.updatedAt && chStatusRank(c.status) >= chStatusRank(existing.status)))) ||
              existing.updatedAt == 0;
          if (takeIncoming) {
            saleChallans[idx] = c;
          }
        } else {
          saleChallans.insert(0, c);
        }
      }
      Map<String, SaleChallan> masterSChMap = {};
      for (var c in saleChallans) {
        String key = c.id.trim().isNotEmpty
            ? c.id.trim()
            : "${c.effectiveOriginalFy}::${c.billNo.trim().toUpperCase()}";
        final prev = masterSChMap[key];
        if (prev == null ||
            c.version > prev.version ||
            (c.version == prev.version &&
                (c.updatedAt > prev.updatedAt ||
                    (c.updatedAt == prev.updatedAt && chStatusRank(c.status) >= chStatusRank(prev.status))))) {
          masterSChMap[key] = c;
        }
      }
      saleChallans = masterSChMap.values.where((c) {
        if (isFutureFyRecord(c.effectiveOriginalFy, financialYear)) return false;
        final bNo = c.billNo.trim().toUpperCase();
        final String cFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : financialYear;
        final bool isBilled = c.status.trim().toUpperCase() == "BILLED";
        final bool isUnmarked = c.id.trim().isNotEmpty &&
            (unmarkedRecordIds.contains(c.id.trim()) ||
             unmarkedRecordIds.contains(c.id.trim().toUpperCase()));
        if (isBilled || isUnmarked) return true;
        if (c.id.isNotEmpty && (deletedRecordIds.contains(c.id) || deletedRecordIds.contains(c.id.toUpperCase()))) {
          final int idDelTs = localTombstoneRegistry[c.id] ?? localTombstoneRegistry[c.id.toUpperCase()] ?? 0;
          if (idDelTs == 0 || c.updatedAt == 0 || idDelTs >= c.updatedAt) return false;
        }
        if (c.status != "Pending" && c.status != "Active" && c.status != "Billed" && c.status != "Cancelled") {
          if (D1SalesLedgerService.isSaleChallanDeleted(c.id, c.billNo, cFy, c.updatedAt)) return false;
        } else {
          if (D1SalesLedgerService.isSaleChallanIdDeleted(c.id, cFy)) return false;
        }
        final scopedBNo = bNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(bNo, cFy) : "";
        int secDelTs = 0;
        if (bNo.isNotEmpty) {
          secDelTs = scopedBNo.isNotEmpty ? (localTombstoneRegistry[scopedBNo] ?? localTombstoneRegistry[scopedBNo.toUpperCase()] ?? 0) : 0;
        }
        if (secDelTs > 0 && c.updatedAt > 0 && secDelTs >= c.updatedAt && c.status != "Pending" && c.status != "Active" && c.status != "Billed" && c.status != "Cancelled") return false;
        return true;
      }).toList();
    }

    // 5. Purchase Challans Sync with Anti-Zombie Multi-Key Protection & Chronological LWW Guard
    var allParsedPCh = (decodeJson('p_challan.json') as List?)
        ?.map((e) => PurchaseChallan.fromMap(e))
        .toList();
    if (allParsedPCh != null) {
      int pChStatusRank(String s) {
        final up = s.trim().toUpperCase();
        if (up == 'BILLED') return 3;
        if (up == 'CANCELLED') return 2;
        return 1;
      }
      for (var c in allParsedPCh) {
        if (c.isDeleted == 1) continue;
        final String cleanINo = c.internalNo.trim().toUpperCase();
        final String cleanBNo = c.billNo.trim();
        final String cleanPId = c.partyId.trim().toUpperCase();
        final String cFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : financialYear;
        final String rawCompKey = (cleanPId.isNotEmpty && cleanBNo.isNotEmpty) ? "${cleanPId}_$cleanBNo" : "";
        final String compKey = PurchaseChallanSyncModule.makeCompositeKey(c.partyId, c.billNo, c.internalNo);
        final bool isBilled = c.status.trim().toUpperCase() == "BILLED";
        final bool isUnmarked = c.id.trim().isNotEmpty &&
            (unmarkedRecordIds.contains(c.id.trim()) ||
             unmarkedRecordIds.contains(c.id.trim().toUpperCase()));
        if (!isBilled && !isUnmarked && D1SalesLedgerService.isPurchaseChallanDeleted(c.id, c.partyId, c.billNo, c.internalNo, cFy, c.updatedAt)) {
          continue;
        }
        if (!isBilled && !isUnmarked && c.id.isNotEmpty && (deletedRecordIds.contains(c.id) || deletedRecordIds.contains(c.id.toUpperCase()))) {
          final int idDelTs = localTombstoneRegistry[c.id] ?? localTombstoneRegistry[c.id.toUpperCase()] ?? 0;
          if (idDelTs == 0 || c.updatedAt == 0 || idDelTs >= c.updatedAt) {
            continue; // Blocked by immutable ID tombstone
          }
        }
        final scopedINo = cleanINo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(cleanINo, cFy) : "";
        final scopedRawCompKey = rawCompKey.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(rawCompKey, cFy, true) : "";
        final scopedCompKey = compKey.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(compKey, cFy, true) : "";
        int secDelTs = 0;
        if (!isBilled && !isUnmarked && c.id.trim().isEmpty) {
          if (scopedINo.isNotEmpty) {
            final t = localTombstoneRegistry[scopedINo] ?? localTombstoneRegistry[scopedINo.toUpperCase()] ?? 0;
            if (t > secDelTs) secDelTs = t;
          }
          if (scopedRawCompKey.isNotEmpty) {
            final t = localTombstoneRegistry[scopedRawCompKey] ?? 0;
            if (t > secDelTs) secDelTs = t;
          }
          if (scopedCompKey.isNotEmpty) {
            final t = localTombstoneRegistry[scopedCompKey] ?? 0;
            if (t > secDelTs) secDelTs = t;
          }
        }
        if (secDelTs > 0 && c.updatedAt > 0 && secDelTs >= c.updatedAt) {
          continue; // Blocked by newer or same age series tombstone (legacy empty-ID only)
        }
        if (scopedINo.isNotEmpty) {
          deletedRecordIds.remove(scopedINo);
          deletedRecordIds.remove(scopedINo.toUpperCase());
        }
        if (scopedRawCompKey.isNotEmpty) {
          deletedRecordIds.remove(scopedRawCompKey);
        }
        if (scopedCompKey.isNotEmpty) {
          deletedRecordIds.remove(scopedCompKey);
        }

        int idx = purchaseChallans.indexWhere((lc) =>
          (c.id.isNotEmpty && lc.id == c.id) ||
          ((c.id.isEmpty || lc.id.isEmpty || lc.id == c.id) &&
           lc.effectiveOriginalFy == c.effectiveOriginalFy &&
           ((cleanINo.isNotEmpty && lc.internalNo.trim().toUpperCase() == cleanINo) ||
            (cleanPId.isNotEmpty && cleanBNo.isNotEmpty &&
             lc.partyId.trim().toUpperCase() == cleanPId && lc.billNo.trim() == cleanBNo)))
        );
        if (idx != -1) {
          final existing = purchaseChallans[idx];
          if (existing.version > c.version) continue;
          final bool takeIncoming = c.version > existing.version ||
              (c.version == existing.version &&
                  (c.updatedAt > existing.updatedAt ||
                      (c.updatedAt == existing.updatedAt && pChStatusRank(c.status) >= pChStatusRank(existing.status)))) ||
              existing.updatedAt == 0;
          if (takeIncoming) {
            purchaseChallans[idx] = c;
          }
        } else {
          purchaseChallans.insert(0, c);
        }
      }
      Map<String, PurchaseChallan> masterPChMap = {};
      for (var c in purchaseChallans) {
        String key = c.id.trim();
        if (key.isEmpty) {
          if (c.partyId.isNotEmpty && c.billNo.trim().isNotEmpty) {
            key = "${c.effectiveOriginalFy}::${c.partyId.trim().toUpperCase()}_${c.billNo.trim()}_${c.internalNo.trim().toUpperCase()}";
          } else if (c.internalNo.trim().isNotEmpty) {
            key = "${c.effectiveOriginalFy}::${c.internalNo.trim().toUpperCase()}";
          }
        }
        if (key.isEmpty) key = c.id.trim();
        final prev = masterPChMap[key];
        if (prev == null ||
            c.version > prev.version ||
            (c.version == prev.version &&
                (c.updatedAt > prev.updatedAt ||
                    (c.updatedAt == prev.updatedAt && pChStatusRank(c.status) >= pChStatusRank(prev.status))))) {
          masterPChMap[key] = c;
        }
      }
      purchaseChallans = masterPChMap.values.where((c) {
        if (isFutureFyRecord(c.effectiveOriginalFy, financialYear)) return false;
        final iNo = c.internalNo.trim().toUpperCase();
        final bNo = c.billNo.trim();
        final pId = c.partyId.trim().toUpperCase();
        final String cFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : financialYear;
        final comp2 = (pId.isNotEmpty && bNo.isNotEmpty) ? "${pId}_$bNo" : "";
        final comp = PurchaseChallanSyncModule.makeCompositeKey(pId, bNo, iNo);
        final bool isBilled = c.status.trim().toUpperCase() == "BILLED";
        final bool isUnmarked = c.id.trim().isNotEmpty &&
            (unmarkedRecordIds.contains(c.id.trim()) ||
             unmarkedRecordIds.contains(c.id.trim().toUpperCase()));
        if (isBilled || isUnmarked) return true;
        if (c.id.isNotEmpty && (deletedRecordIds.contains(c.id) || deletedRecordIds.contains(c.id.toUpperCase()))) {
          final int idDelTs = localTombstoneRegistry[c.id] ?? localTombstoneRegistry[c.id.toUpperCase()] ?? 0;
          if (idDelTs == 0 || c.updatedAt == 0 || idDelTs >= c.updatedAt) return false;
        }
        if (c.status != "Pending" && c.status != "Active" && c.status != "Billed") {
          if (D1SalesLedgerService.isPurchaseChallanDeleted(c.id, c.partyId, c.billNo, c.internalNo, cFy, c.updatedAt)) return false;
        } else {
          if (D1SalesLedgerService.isPurchaseIdDeleted(c.id, cFy)) return false;
        }
        final scopedINo = iNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(iNo, cFy) : "";
        final scopedComp2 = comp2.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(comp2, cFy, true) : "";
        final scopedComp = comp.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(comp, cFy, true) : "";
        int secDelTs = 0;
        if (c.id.trim().isEmpty) {
          if (scopedINo.isNotEmpty) {
            final t = localTombstoneRegistry[scopedINo] ?? localTombstoneRegistry[scopedINo.toUpperCase()] ?? 0;
            if (t > secDelTs) secDelTs = t;
          }
          if (scopedComp2.isNotEmpty) {
            final t = localTombstoneRegistry[scopedComp2] ?? 0;
            if (t > secDelTs) secDelTs = t;
          }
          if (scopedComp.isNotEmpty) {
            final t = localTombstoneRegistry[scopedComp] ?? 0;
            if (t > secDelTs) secDelTs = t;
          }
        }
        if (secDelTs > 0 && c.updatedAt > 0 && secDelTs >= c.updatedAt && c.status != "Pending" && c.status != "Active" && c.status != "Billed") return false;
        return true;
      }).toList();
    }

    // 6. Sale Returns Sync with Anti-Zombie Multi-Key Protection
    var allParsedSRet = (decodeJson('s_return.json') as List?)
        ?.map((e) => SaleReturn.fromMap(e))
        .toList();
    if (allParsedSRet != null) {
      for (var r in allParsedSRet) {
        if (r.isDeleted == 1) continue;
        final String cleanBNo = r.billNo.trim().toUpperCase();
        if (r.id.isNotEmpty && (deletedRecordIds.contains(r.id) || deletedRecordIds.contains(r.id.toUpperCase()))) {
          continue; // Blocked by immutable ID tombstone
        }
        int secDelTs = 0;
        if (cleanBNo.isNotEmpty) {
          final t = localTombstoneRegistry[cleanBNo] ?? localTombstoneRegistry[cleanBNo.toUpperCase()] ?? 0;
          if (t > secDelTs) secDelTs = t;
        }
        if (secDelTs > 0 && secDelTs >= r.updatedAt) {
          continue; // Blocked by newer or same age series tombstone
        }
        if (cleanBNo.isNotEmpty) {
          deletedRecordIds.remove(cleanBNo);
          deletedRecordIds.remove(cleanBNo.toUpperCase());
        }
        int idx = saleReturns.indexWhere((lr) => 
          (r.id.isNotEmpty && lr.id == r.id) ||
          (cleanBNo.isNotEmpty && lr.billNo.trim().toUpperCase() == cleanBNo)
        );
        if (idx != -1) {
          if (saleReturns[idx].version > r.version) continue;
          if (r.version > saleReturns[idx].version || (r.version == saleReturns[idx].version && r.updatedAt >= saleReturns[idx].updatedAt) || saleReturns[idx].updatedAt == 0) {
            saleReturns[idx] = r;
          }
        } else {
          saleReturns.insert(0, r);
        }
      }
      Map<String, SaleReturn> masterSRetMap = {};
      for (var r in saleReturns) {
        String key = r.billNo.trim().toUpperCase();
        if (key.isEmpty) key = r.id.trim();
        if (!masterSRetMap.containsKey(key) || r.version >= masterSRetMap[key]!.version) {
          masterSRetMap[key] = r;
        }
      }
      saleReturns = masterSRetMap.values.where((r) {
        final bNo = r.billNo.trim().toUpperCase();
        if (D1SalesLedgerService.isBillDeleted(r.id, r.billNo, "", financialYear)) return false;
        if (r.id.isNotEmpty && (deletedRecordIds.contains(r.id) || deletedRecordIds.contains(r.id.toUpperCase()))) return false;
        int secDelTs = 0;
        if (bNo.isNotEmpty) {
          final t = localTombstoneRegistry[bNo] ?? localTombstoneRegistry[bNo.toUpperCase()] ?? 0;
          if (t > secDelTs) secDelTs = t;
        }
        if (secDelTs > 0 && secDelTs >= r.updatedAt) return false;
        return true;
      }).toList();
    }

    // 7. Purchase Returns Sync with Anti-Zombie Multi-Key Protection
    var allParsedPRet = (decodeJson('p_return.json') as List?)
        ?.map((e) => PurchaseReturn.fromMap(e))
        .toList();
    if (allParsedPRet != null) {
      for (var r in allParsedPRet) {
        if (r.isDeleted == 1) continue;
        final String cleanBNo = r.billNo.trim().toUpperCase();
        if (r.id.isNotEmpty && (deletedRecordIds.contains(r.id) || deletedRecordIds.contains(r.id.toUpperCase()))) {
          continue; // Blocked by immutable ID tombstone
        }
        int secDelTs = 0;
        if (cleanBNo.isNotEmpty) {
          final t = localTombstoneRegistry[cleanBNo] ?? localTombstoneRegistry[cleanBNo.toUpperCase()] ?? 0;
          if (t > secDelTs) secDelTs = t;
        }
        if (secDelTs > 0 && secDelTs >= r.updatedAt) {
          continue; // Blocked by newer or same age series tombstone
        }
        if (cleanBNo.isNotEmpty) {
          deletedRecordIds.remove(cleanBNo);
          deletedRecordIds.remove(cleanBNo.toUpperCase());
        }
        int idx = purchaseReturns.indexWhere((lr) => 
          (r.id.isNotEmpty && lr.id == r.id) ||
          (cleanBNo.isNotEmpty && lr.billNo.trim().toUpperCase() == cleanBNo)
        );
        if (idx != -1) {
          if (purchaseReturns[idx].version > r.version) continue;
          if (r.version > purchaseReturns[idx].version || (r.version == purchaseReturns[idx].version && r.updatedAt >= purchaseReturns[idx].updatedAt) || purchaseReturns[idx].updatedAt == 0) {
            purchaseReturns[idx] = r;
          }
        } else {
          purchaseReturns.insert(0, r);
        }
      }
      Map<String, PurchaseReturn> masterPRetMap = {};
      for (var r in purchaseReturns) {
        String key = r.billNo.trim().toUpperCase();
        if (key.isEmpty) key = r.id.trim();
        if (!masterPRetMap.containsKey(key) || r.version >= masterPRetMap[key]!.version) {
          masterPRetMap[key] = r;
        }
      }
      purchaseReturns = masterPRetMap.values.where((r) {
        final bNo = r.billNo.trim().toUpperCase();
        if (D1SalesLedgerService.isBillDeleted(r.id, r.billNo, "", financialYear)) return false;
        if (r.id.isNotEmpty && (deletedRecordIds.contains(r.id) || deletedRecordIds.contains(r.id.toUpperCase()))) return false;
        int secDelTs = 0;
        if (bNo.isNotEmpty) {
          final t = localTombstoneRegistry[bNo] ?? localTombstoneRegistry[bNo.toUpperCase()] ?? 0;
          if (t > secDelTs) secDelTs = t;
        }
        if (secDelTs > 0 && secDelTs >= r.updatedAt) return false;
        return true;
      }).toList();
    }

    CompanySyncModule.mergeCompanyList(
      cloudCompanyList: decodeJson('comps.json') as List?,
      localCompanyList: companies,
      tombstoneRegistry: localTombstoneRegistry,
      deletedIds: deletedRecordIds,
      medicines: medicines,
      shortages: shortages,
    );
    SaltSyncModule.mergeSaltList(
      cloudSaltList: decodeJson('salts.json') as List?,
      localSaltList: salts,
      tombstoneRegistry: localTombstoneRegistry,
      deletedIds: deletedRecordIds,
      medicines: medicines,
    );
    RouteSyncModule.mergeRouteList(
      cloudRouteList: decodeJson('routs.json') as List?,
      localRouteList: routes,
      tombstoneRegistry: localTombstoneRegistry,
      deletedIds: deletedRecordIds,
      parties: parties,
    );
    banks = (decodeJson('banks.json') as List?)?.map((e) => Bank.fromMap(e)).toList() ?? [];
    numberingSeries = (decodeJson('series.json') as List?)?.map((e) => NumberingSeries.fromMap(e)).toList() ?? [];

    final rawLogs = decodeJson('logs.json');
    if (rawLogs is List) {
      logs = rawLogs.whereType<Map>().map((e) => LogEntry.fromMap(Map<String, dynamic>.from(e))).toList();
    }

    final webFloor = AppConfig.computeChallanRecordFloor(
      companyID: activeStoreToken,
      saleChallans: saleChallans,
      purchaseChallans: purchaseChallans,
      targetFy: financialYear,
    );
    var cData = decodeJson('config.json');
    if (cData != null && cData is Map<String, dynamic>) {
      final incomingCfg = AppConfig.fromMap(cData);
      final bool fieldsWin = appConfig.updatedAt == 0 ||
          incomingCfg.updatedAt >= appConfig.updatedAt ||
          incomingCfg.version > appConfig.version;
      appConfig = AppConfig.mergeAppConfigWithCausalHwm(
        local: appConfig,
        incoming: incomingCfg,
        recordFloor: webFloor,
        incomingFieldsWin: fieldsWin,
      );
    }
    var hwmData = decodeJson('challan_hwm.json');
    var hwmMetaData = decodeJson('challan_hwm_meta.json');
    if (hwmData != null || hwmMetaData != null) {
      final parsedHwm = AppConfig.parseHwmMap(hwmData);
      final parsedMeta = AppConfig.parseHwmMetaMap(hwmMetaData);
      final mergedSlice = AppConfig.mergeHwmMapsWithMeta(
        localHwm: appConfig.challanHwm,
        localMeta: appConfig.challanHwmMeta,
        remoteHwm: parsedHwm,
        remoteMeta: parsedMeta,
        recordFloor: webFloor,
      );
      appConfig.challanHwm = mergedSlice.hwm;
      appConfig.challanHwmMeta = mergedSlice.meta;
    }
    WebPharoahNumberingEngine.reconcileLegacyHwmOnLoad(
      companyID: activeStoreToken,
      fy: financialYear,
      config: appConfig,
      saleChallans: saleChallans,
      purchaseChallans: purchaseChallans,
    );
    WebPharoahNumberingEngine.absorbChallanHwmState(
      hwm: appConfig.challanHwm,
      meta: appConfig.challanHwmMeta,
      recordFloor: webFloor,
      companyScopes: [
        activeStoreToken,
        (companyProfile['id'] ?? '').toString(),
      ],
    );

    // 🛡️ NON-DESTRUCTIVE LWW DELTA MERGE (#PH-REV-764): Never wipe in-flight local batch edits!
    var bData = decodeJson('bats.json');
    if (bData != null) {
      BatchDeltaMergeModule.mergeBatchHistoryFromCloudJson(
        targetBatchHistory: batchHistory,
        incomingJson: bData,
        tombstones: deletedRecordIds,
        registry: localTombstoneRegistry,
      );
    } else {
      BatchDeltaMergeModule.purgeTombstonedBatches(
        batchHistory,
        tombstones: deletedRecordIds,
        registry: localTombstoneRegistry,
      );
    }
  }

  void rebuildInventory() {
    WebBatchResolver.normalizeAndHealBatchHistory(
      medicines: medicines,
      batchHistory: batchHistory,
      purchases: purchases,
    );
    WebInventoryLogicCenter.rebuildWebInventory(
      medicines: medicines,
      batchHistory: batchHistory,
      purchases: purchases,
      sales: sales,
      saleReturns: saleReturns,
      purchaseReturns: purchaseReturns,
      saleChallans: saleChallans,
      purchaseChallans: purchaseChallans,
    );
  }

  bool registerBatchActivity({
    required String productKey,
    required String batchNo,
    required String exp,
    required String packing,
    required double mrp,
    required double rate,
    double rateA = 0.0,
    double rateB = 0.0,
    double rateC = 0.0,
    double rateCFormula = 0.0,
    String appliedRateType = "A",
    double qtyChange = 0.0,
    String status = "Active",
    bool isPurchaseRate = true,
    bool syncToCloud = true,
  }) {
    String resolvedKey = productKey;
    try {
      final med = medicines.firstWhere(
        (m) => m.id == productKey || m.identityKey == productKey || m.name.trim().toUpperCase() == productKey.trim().toUpperCase(),
      );
      resolvedKey = med.identityKey;
    } catch (_) {}

    if (!batchHistory.containsKey(resolvedKey)) {
      batchHistory[resolvedKey] = [];
    }

    List<BatchInfo> history = batchHistory[resolvedKey]!;
    int existingIdx = InventoryLogicCenter.findMatchingBatchIndex(
      history,
      batchNo: batchNo,
      exp: exp,
      mrp: mrp,
      purRate: isPurchaseRate ? rate : 0.0,
      exactEmptyBatchLot: isPurchaseRate,
    );

    double finalRateA = rateA == 0.0 ? mrp : rateA;
    double finalRateB = rateB == 0.0 ? (rateA == 0.0 ? mrp * 0.95 : rateA * 0.95) : rateB;
    double finalRateC = rateC == 0.0 ? (rateA == 0.0 ? mrp * 0.92 : rateA * 0.92) : rateC;

    bool didMutate = false;
    if (existingIdx != -1) {
      final existing = history[existingIdx];
      // 🛡️ LWW Protection: If batch was already configured in Master (version > 1), preserve its master pricing & expiry!
      if (existing.version <= 1) {
        if (exp.trim().isNotEmpty && existing.exp != exp) {
          existing.exp = exp;
          didMutate = true;
        }
        if (mrp > 0 && existing.mrp != mrp) {
          existing.mrp = mrp;
          didMutate = true;
        }
        if (packing.trim().isNotEmpty && existing.packing != packing) {
          existing.packing = packing;
          didMutate = true;
        }
        if (isPurchaseRate && rate > 0 && (existing.rate != rate || existing.purRate != rate)) {
          existing.rate = rate;
          existing.purRate = rate;
          didMutate = true;
        }
        if (finalRateA > 0 && existing.rateA != finalRateA) {
          existing.rateA = finalRateA;
          didMutate = true;
        }
        if (finalRateB > 0 && existing.rateB != finalRateB) {
          existing.rateB = finalRateB;
          didMutate = true;
        }
        if (finalRateC > 0 && existing.rateC != finalRateC) {
          existing.rateC = finalRateC;
          didMutate = true;
        }
        if (existing.rateCFormula != rateCFormula) {
          existing.rateCFormula = rateCFormula;
          didMutate = true;
        }
        if (existing.appliedRateType != appliedRateType) {
          existing.appliedRateType = appliedRateType;
          didMutate = true;
        }
        if (existing.status != status) {
          existing.status = status;
          didMutate = true;
        }
      }
      if (qtyChange != 0.0) {
        existing.qty += qtyChange;
        didMutate = true;
      }
    } else {
      history.add(BatchInfo(
        batch: batchNo.trim(),
        exp: exp,
        packing: packing,
        mrp: mrp,
        rate: isPurchaseRate ? rate : 0.0,
        qty: qtyChange,
        openingQty: qtyChange,
        isShell: false,
        purRate: isPurchaseRate ? rate : 0.0,
        rateA: finalRateA,
        rateB: finalRateB,
        rateC: finalRateC,
        rateCFormula: rateCFormula,
        appliedRateType: appliedRateType,
        status: status,
      ));
      didMutate = true;
    }

    if (activeStoreToken.trim().isNotEmpty && syncToCloud && didMutate) {
      final savedBatch = history[existingIdx != -1 ? existingIdx : history.length - 1];
      BatchSyncModule.onBatchSaved(
        batch: savedBatch,
        medIdentityKey: resolvedKey,
        storeToken: activeStoreToken,
        isDelete: false,
      );
    }
    return didMutate;
  }

  void autoHydrateBatchHistoryFromTransactions() {
    bool hasUpdates = false;

    void processBillItems(List<BillItem> items) {
      for (var item in items) {
        String resolvedKey = item.medicineID;
        try {
          final med = medicines.firstWhere((m) => m.id == item.medicineID || m.name.trim().toUpperCase() == item.name.trim().toUpperCase());
          resolvedKey = med.identityKey;
        } catch (_) {}
        if (resolvedKey.isEmpty) resolvedKey = item.name.trim().toUpperCase();

        if (registerBatchActivity(
          productKey: resolvedKey,
          batchNo: item.batch,
          exp: item.exp,
          packing: item.packing,
          mrp: item.mrp,
          rate: item.rate,
          appliedRateType: item.appliedRateType,
          rateCFormula: item.rateCFormula,
          isPurchaseRate: false,
          syncToCloud: false,
        )) {
          hasUpdates = true;
        }
      }
    }

    void processPurchaseItems(List<PurchaseItem> items) {
      for (var item in items) {
        String resolvedKey = item.medicineID;
        try {
          final med = medicines.firstWhere((m) => m.id == item.medicineID || m.name.trim().toUpperCase() == item.name.trim().toUpperCase());
          resolvedKey = med.identityKey;
        } catch (_) {}
        if (resolvedKey.isEmpty) resolvedKey = item.name.trim().toUpperCase();

        if (registerBatchActivity(
          productKey: resolvedKey,
          batchNo: item.batch,
          exp: item.exp,
          packing: item.packing,
          mrp: item.mrp,
          rate: item.purchaseRate,
          rateA: item.rateA,
          rateB: item.rateB,
          rateC: item.rateC,
          appliedRateType: item.appliedRateType,
          rateCFormula: item.rateCFormula,
          syncToCloud: false,
        )) {
          hasUpdates = true;
        }
      }
    }

    for (var p in purchases.where((e) => e.isDeleted != 1)) processPurchaseItems(p.items);
    for (var pc in purchaseChallans.where((e) => e.isDeleted != 1)) processPurchaseItems(pc.items);
    for (var pr in purchaseReturns.where((e) => e.isDeleted != 1)) processPurchaseItems(pr.items);

    for (var s in sales.where((e) => e.isDeleted != 1)) processBillItems(s.items);
    for (var sc in saleChallans.where((e) => e.isDeleted != 1)) processBillItems(sc.items);
    for (var sr in saleReturns.where((e) => e.isDeleted != 1)) processBillItems(sr.items);

    if (hasUpdates) {
      notifyListeners();
    }
  }

  void _cascadeWebFyVaultFrom(String startYear) {
    if (availableFinancialYears.length < 2) return;
    int startIdx = availableFinancialYears.indexOf(startYear);
    if (startIdx == -1) startIdx = 0;
    for (int i = startIdx; i < availableFinancialYears.length - 1; i++) {
      final String prevFy = availableFinancialYears[i];
      final String targetFy = availableFinancialYears[i + 1];
      final prevFiles = fyVault[prevFy];
      final targetFiles = fyVault[targetFy];
      if (prevFiles == null || targetFiles == null) continue;
      bool isScBlocked(SaleChallan sc) {
        if (sc.status == "Billed") return false;
        final String scFy = sc.effectiveOriginalFy.isNotEmpty ? sc.effectiveOriginalFy : targetFy;
        if (sc.id.trim().isNotEmpty &&
            (deletedRecordIds.contains(sc.id.trim()) || deletedRecordIds.contains(sc.id.trim().toUpperCase()))) {
          final ts = localTombstoneRegistry[sc.id.trim()] ?? localTombstoneRegistry[sc.id.trim().toUpperCase()] ?? 0;
          if (ts == 0 || ts >= sc.updatedAt) return true;
        }
        if (D1SalesLedgerService.isSaleChallanDeleted(sc.id, sc.billNo, scFy, sc.updatedAt)) return true;
        final cleanB = sc.billNo.trim().toUpperCase();
        if (sc.id.trim().isEmpty && cleanB.isNotEmpty) {
          final scopedB = D1SalesLedgerService.scopeSecondaryKey(cleanB, scFy);
          final ts = localTombstoneRegistry[scopedB] ?? localTombstoneRegistry[cleanB] ?? 0;
          if (ts > 0 && ts >= sc.updatedAt) return true;
        }
        return false;
      }

      bool isPcBlocked(PurchaseChallan pc) {
        if (pc.status == "Billed") return false;
        final String pcFy = pc.effectiveOriginalFy.isNotEmpty ? pc.effectiveOriginalFy : targetFy;
        if (pc.id.trim().isNotEmpty &&
            (deletedRecordIds.contains(pc.id.trim()) || deletedRecordIds.contains(pc.id.trim().toUpperCase()))) {
          final ts = localTombstoneRegistry[pc.id.trim()] ?? localTombstoneRegistry[pc.id.trim().toUpperCase()] ?? 0;
          if (ts == 0 || ts >= pc.updatedAt) return true;
        }
        if (D1SalesLedgerService.isPurchaseChallanDeleted(pc.id, pc.partyId, pc.billNo, pc.internalNo, pcFy, pc.updatedAt)) {
          return true;
        }
        final cleanI = pc.internalNo.trim().toUpperCase();
        if (pc.id.trim().isEmpty && cleanI.isNotEmpty) {
          final scopedI = D1SalesLedgerService.scopeSecondaryKey(cleanI, pcFy);
          final ts = localTombstoneRegistry[scopedI] ?? 0;
          if (ts > 0 && ts >= pc.updatedAt) return true;
        }
        return false;
      }

      final res = FYTransferEngine.cascadeSingleYearStep(
        prevFiles: prevFiles,
        targetFiles: targetFiles,
        prevFY: prevFy,
        targetFY: targetFy,
        isSaleChallanDeletedInTarget: isScBlocked,
        isPurchaseChallanDeletedInTarget: isPcBlocked,
      );
      fyVault[prevFy] = res.healedPrevFiles;
      fyVault[targetFy] = res.healedTargetFiles;
    }
    _hotSwapActiveYearMastersFromVault();
  }

  /// 🏛️ IN-MEMORY LIVE MASTER HOT-SWAP (#PH-REV-809):
  /// Directly updates active in-memory masters (Parties opBal, Batch openingQty, Live Stock, Banks)
  /// from fyVault[financialYear] with ZERO page reload and ZERO flicker!
  void _hotSwapActiveYearMastersFromVault() {
    if (financialYear.isEmpty || !fyVault.containsKey(financialYear)) return;
    final activeFiles = fyVault[financialYear];
    if (activeFiles == null) return;

    // 1. Party Opening Balances (Sundry Debtors & Creditors)
    if (activeFiles.containsKey('parts.json') && activeFiles['parts.json'] != null) {
      try {
        final cascadedParts = (jsonDecode(activeFiles['parts.json']!) as List?)
            ?.map((e) => Party.fromMap(e)).toList();
        if (cascadedParts != null) {
          final Map<String, double> newOpBals = {
            for (var p in cascadedParts)
              if (p.id.isNotEmpty) p.id: p.opBal
          };
          final Map<String, double> newOpBalsByName = {
            for (var p in cascadedParts)
              if (p.name.trim().isNotEmpty) p.name.trim().toUpperCase(): p.opBal
          };
          final int nowTs = DateTime.now().millisecondsSinceEpoch;
          for (var p in parties) {
            double? targetOp;
            if (newOpBals.containsKey(p.id)) {
              targetOp = newOpBals[p.id]!;
            } else if (newOpBalsByName.containsKey(p.name.trim().toUpperCase())) {
              targetOp = newOpBalsByName[p.name.trim().toUpperCase()]!;
            }
            if (targetOp != null && (p.opBal - targetOp).abs() > 0.005) {
              p.opBal = targetOp;
              p.version += 1;
              p.updatedAt = nowTs;
            }
          }
          for (var cp in cascadedParts) {
            final bool exists = parties.any((p) =>
                (cp.id.isNotEmpty && p.id == cp.id) ||
                (cp.name.trim().isNotEmpty && p.name.trim().toUpperCase() == cp.name.trim().toUpperCase()));
            if (!exists) {
              parties.add(cp);
            }
          }
        }
      } catch (_) {}
    }

    if (activeFiles.containsKey('pending_invoices.json') && activeFiles['pending_invoices.json'] != null) {
      try {
        final rawPend = jsonDecode(activeFiles['pending_invoices.json']!) as List?;
        if (rawPend != null) {
          carriedPendingInvoices = rawPend
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
      } catch (_) {}
    }

    // 2. Batch History & Opening Stock
    if (activeFiles.containsKey('bats.json') && activeFiles['bats.json'] != null) {
      try {
        final rawBats = jsonDecode(activeFiles['bats.json']!) as Map<String, dynamic>?;
        if (rawBats != null) {
          rawBats.forEach((k, v) {
            if (v is List) {
              batchHistory[k] = v.map((b) => BatchInfo.fromMap(b)).toList();
            }
          });
        }
      } catch (_) {}
    }

    // 3. Bank Opening Balances
    if (activeFiles.containsKey('banks.json') && activeFiles['banks.json'] != null) {
      try {
        final cascadedBanks = (jsonDecode(activeFiles['banks.json']!) as List?)
            ?.map((e) => Bank.fromMap(e)).toList();
        if (cascadedBanks != null) {
          final Map<String, double> newBankBals = {
            for (var b in cascadedBanks)
              if (b.id.isNotEmpty) b.id: b.openingBalance
          };
          for (var b in banks) {
            if (newBankBals.containsKey(b.id)) {
              b.openingBalance = newBankBals[b.id]!;
            }
          }
        }
      } catch (_) {}
    }

    // 3b. Sale Challans Hot-Swap (LWW + Tombstone Safe — NEVER overwrites fresher local edits/billing!)
    if (activeFiles.containsKey('s_challan.json') && activeFiles['s_challan.json'] != null) {
      try {
        final vaultScList = (jsonDecode(activeFiles['s_challan.json']!) as List?)
            ?.map((e) => SaleChallan.fromMap(Map<String, dynamic>.from(e as Map)))
            .toList();
        if (vaultScList != null) {
          for (final vc in vaultScList) {
            if (vc.isDeleted == 1) continue;
            if (isFutureFyRecord(vc.effectiveOriginalFy, financialYear)) continue;
            final cleanId = vc.id.trim();
            final cleanBNo = vc.billNo.trim().toUpperCase();
            if (cleanId.isNotEmpty &&
                (deletedRecordIds.contains(cleanId) || deletedRecordIds.contains(cleanId.toUpperCase()))) {
              continue;
            }
            final String vcFy = vc.effectiveOriginalFy.isNotEmpty ? vc.effectiveOriginalFy : financialYear;
            if (vc.status != "Billed") {
              if (D1SalesLedgerService.isSaleChallanDeleted(cleanId, vc.billNo, vcFy, vc.updatedAt)) continue;
            }
            final scopedBNo = cleanBNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(cleanBNo, vcFy) : "";
            final int secDelTs = (cleanId.isEmpty && cleanBNo.isNotEmpty)
                ? ((localTombstoneRegistry[scopedBNo] ?? 0) > (localTombstoneRegistry[cleanBNo] ?? 0)
                    ? (localTombstoneRegistry[scopedBNo] ?? 0)
                    : (localTombstoneRegistry[cleanBNo] ?? 0))
                : 0;
            if (secDelTs > 0 && vc.updatedAt > 0 && secDelTs >= vc.updatedAt) continue;

            final int idx = saleChallans.indexWhere((lc) =>
                (cleanId.isNotEmpty && lc.id.trim() == cleanId) ||
                ((cleanId.isEmpty || lc.id.trim().isEmpty) &&
                    cleanBNo.isNotEmpty &&
                    lc.billNo.trim().toUpperCase() == cleanBNo));
            if (idx != -1) {
              final local = saleChallans[idx];
              final bool vaultStrictlyNewer = vc.version > local.version ||
                  (vc.version == local.version && vc.updatedAt > local.updatedAt);
              if (vaultStrictlyNewer) {
                saleChallans[idx] = vc;
              }
            } else {
              saleChallans.insert(0, vc);
            }
          }
        }
      } catch (_) {}
    }

    // 3c. Purchase Challans Hot-Swap (LWW + Tombstone Safe — NEVER overwrites fresher local edits/billing!)
    if (activeFiles.containsKey('p_challan.json') && activeFiles['p_challan.json'] != null) {
      try {
        final vaultPcList = (jsonDecode(activeFiles['p_challan.json']!) as List?)
            ?.map((e) => PurchaseChallan.fromMap(Map<String, dynamic>.from(e as Map)))
            .toList();
        if (vaultPcList != null) {
          for (final vc in vaultPcList) {
            if (vc.isDeleted == 1) continue;
            if (isFutureFyRecord(vc.effectiveOriginalFy, financialYear)) continue;
            final cleanId = vc.id.trim();
            final cleanINo = vc.internalNo.trim().toUpperCase();
            final cleanBNo = vc.billNo.trim();
            final cleanPId = vc.partyId.trim().toUpperCase();
            if (cleanId.isNotEmpty &&
                (deletedRecordIds.contains(cleanId) || deletedRecordIds.contains(cleanId.toUpperCase()))) {
              continue;
            }
            if (D1SalesLedgerService.isPurchaseDeleted(cleanId, vc.partyId, vc.billNo, vc.internalNo, financialYear, vc.updatedAt)) {
              continue;
            }
            final int idx = purchaseChallans.indexWhere((lc) =>
                (cleanId.isNotEmpty && lc.id.trim() == cleanId) ||
                ((cleanId.isEmpty || lc.id.trim().isEmpty) &&
                    ((cleanINo.isNotEmpty && lc.internalNo.trim().toUpperCase() == cleanINo) ||
                     (cleanPId.isNotEmpty && cleanBNo.isNotEmpty &&
                      lc.partyId.trim().toUpperCase() == cleanPId && lc.billNo.trim() == cleanBNo))));
            if (idx != -1) {
              final local = purchaseChallans[idx];
              final bool vaultStrictlyNewer = vc.version > local.version ||
                  (vc.version == local.version && vc.updatedAt > local.updatedAt);
              if (vaultStrictlyNewer) {
                purchaseChallans[idx] = vc;
              }
            } else {
              purchaseChallans.insert(0, vc);
            }
          }
        }
      } catch (_) {}
    }

    saleChallans.removeWhere((c) => isFutureFyRecord(c.effectiveOriginalFy, financialYear));
    purchaseChallans.removeWhere((c) => isFutureFyRecord(c.effectiveOriginalFy, financialYear));
    // 4. Rebuild live inventory stock from updated opening batches
    rebuildInventory();
  }

  /// 🏛️ REAL-TIME SILENT MULTI-YEAR AUTO-CASCADE (#PH-REV-809):
  /// Automatically re-cascades closing balances & stock from startYear forward into newer years
  /// and silently hot-swaps active in-memory masters (Parties, Batches, Stock, Banks)
  /// with ZERO screen flicker and without requiring manual year switches!
  /// Safely applies a cross-FY batch envelope (`SALE`/`PURCHASE` DELETE or `SALE_CHALLAN`/`PURCHASE_CHALLAN`)
  /// into `fyVault[eventFy]` and cascades recovered Pending Challans forward into `financialYear`.
  bool applyCrossFyBatchEnvelopeToVault({
    required String eventFy,
    required String docType,
    required SyncEnvelope envelope,
  }) {
    final cleanFy = eventFy.trim();
    if (cleanFy.isEmpty || !fyVault.containsKey(cleanFy)) return false;
    final Map<String, String> targetFiles = Map<String, String>.from(fyVault[cleanFy]!);
    bool changed = false;
    final bool isDelete = envelope.isDeleted == 1 || envelope.action.toUpperCase() == 'DELETE';

    try {
      if (docType == 'SALE' && isDelete) {
        List<Sale> vSales = [];
        if (targetFiles['sales.json']?.trim().isNotEmpty == true) {
          final raw = jsonDecode(targetFiles['sales.json']!);
          if (raw is List) vSales = raw.map((e) => Sale.fromMap(Map<String, dynamic>.from(e as Map))).toList();
        }
        List<SaleChallan> vSc = [];
        if (targetFiles['s_challan.json']?.trim().isNotEmpty == true) {
          final raw = jsonDecode(targetFiles['s_challan.json']!);
          if (raw is List) vSc = raw.map((e) => SaleChallan.fromMap(Map<String, dynamic>.from(e as Map))).toList();
        }
        final String sBNo = (envelope.billData['billNo'] ?? '').toString().trim().toUpperCase();
        D1SalesLedgerService.markPermanentlyDeleted(envelope.syncId, sBNo, "", cleanFy);
        final rev = D1SalesLedgerService.revertLinkedChallansFromDeleteEvents(
          events: [
            {
              'bill_id': envelope.syncId,
              'bill_no': envelope.billData['billNo'] ?? '',
              'action': 'DELETE_SALE',
              'fy': cleanFy,
              'created_at': envelope.updatedAt,
              'sale_data': {...envelope.billData, 'fy': cleanFy, 'is_deleted': 1},
            }
          ],
          targetFy: cleanFy,
          existingSalesBeforeDelete: vSales,
          saleChallans: vSc,
          onSaleChallanReverted: (ch) => unmarkDeletedId(ch.id, referenceNo: ch.billNo, fy: cleanFy),
        );
        final int beforeLen = vSales.length;
        vSales.removeWhere((s) => (s.id == envelope.syncId || (sBNo.isNotEmpty && s.billNo.trim().toUpperCase() == sBNo)) && (envelope.updatedAt <= 0 || s.updatedAt <= envelope.updatedAt));
        if (vSales.length != beforeLen) {
          targetFiles['sales.json'] = jsonEncode(vSales.map((e) => e.toMap()).toList());
          changed = true;
        }
        if (rev.saleChallansMutated) {
          targetFiles['s_challan.json'] = jsonEncode(vSc.map((e) => e.toMap()).toList());
          changed = true;
        }
      } else if (docType == 'PURCHASE' && isDelete) {
        List<Purchase> vPurc = [];
        if (targetFiles['purc.json']?.trim().isNotEmpty == true) {
          final raw = jsonDecode(targetFiles['purc.json']!);
          if (raw is List) vPurc = raw.map((e) => Purchase.fromMap(Map<String, dynamic>.from(e as Map))).toList();
        }
        List<PurchaseChallan> vPc = [];
        if (targetFiles['p_challan.json']?.trim().isNotEmpty == true) {
          final raw = jsonDecode(targetFiles['p_challan.json']!);
          if (raw is List) vPc = raw.map((e) => PurchaseChallan.fromMap(Map<String, dynamic>.from(e as Map))).toList();
        }
        final String pId = (envelope.billData['partyId'] ?? '').toString().trim().toUpperCase();
        final String bNo = (envelope.billData['billNo'] ?? '').toString().trim();
        final String iNo = (envelope.billData['internalNo'] ?? '').toString().trim().toUpperCase();
        D1SalesLedgerService.markPurchasePermanentlyDeleted(
          envelope.syncId,
          pId,
          bNo,
          iNo,
          cleanFy,
          envelope.updatedAt > 0 ? envelope.updatedAt : null,
        );
        final rev = D1SalesLedgerService.revertLinkedChallansFromDeleteEvents(
          events: [
            {
              'bill_id': envelope.syncId,
              'bill_no': bNo,
              'action': 'DELETE_PURCHASE',
              'fy': cleanFy,
              'created_at': envelope.updatedAt,
              'sale_data': {...envelope.billData, 'doc_type': 'PURCHASE', 'fy': cleanFy, 'is_deleted': 1},
            }
          ],
          targetFy: cleanFy,
          existingPurchasesBeforeDelete: vPurc,
          purchaseChallans: vPc,
          onPurchaseChallanReverted: (ch) {
            unmarkDeletedId(ch.id, referenceNo: ch.internalNo, fy: cleanFy);
            final c3 = PurchaseChallanSyncModule.makeCompositeKey(ch.partyId, ch.billNo, ch.internalNo);
            if (c3.isNotEmpty) unmarkDeletedId(c3, preserveCase: true, fy: cleanFy);
          },
        );
        final int beforeLen = vPurc.length;
        vPurc.removeWhere((p) =>
            (p.id == envelope.syncId ||
             (iNo.isNotEmpty && p.internalNo.trim().toUpperCase() == iNo) ||
             (pId.isNotEmpty && bNo.isNotEmpty && p.partyId.trim().toUpperCase() == pId && p.billNo.trim() == bNo)) &&
            (envelope.updatedAt <= 0 || p.updatedAt <= envelope.updatedAt));
        if (vPurc.length != beforeLen) {
          targetFiles['purc.json'] = jsonEncode(vPurc.map((e) => e.toMap()).toList());
          changed = true;
        }
        if (rev.purchaseChallansMutated) {
          targetFiles['p_challan.json'] = jsonEncode(vPc.map((e) => e.toMap()).toList());
          changed = true;
        }
      } else if (docType == 'CHALLAN' || docType == 'SALE_CHALLAN') {
        List<SaleChallan> vSc = [];
        if (targetFiles['s_challan.json']?.trim().isNotEmpty == true) {
          final raw = jsonDecode(targetFiles['s_challan.json']!);
          if (raw is List) vSc = raw.map((e) => SaleChallan.fromMap(Map<String, dynamic>.from(e as Map))).toList();
        }
        final String bNo = (envelope.billData['billNo'] ?? '').toString().trim().toUpperCase();
        if (isDelete) {
          D1SalesLedgerService.markSaleChallanPermanentlyDeleted(envelope.syncId, bNo, cleanFy, envelope.updatedAt > 0 ? envelope.updatedAt : null);
        } else {
          D1SalesLedgerService.unmarkSaleChallanPermanentlyDeleted(envelope.syncId, bNo, cleanFy);
          unmarkDeletedId(envelope.syncId, referenceNo: bNo, fy: cleanFy);
        }
        if (SaleChallanSyncModule.mergeIncomingSaleChallanEnvelope(vSc, envelope)) {
          targetFiles['s_challan.json'] = jsonEncode(vSc.map((e) => e.toMap()).toList());
          changed = true;
        }
      } else if (docType == 'PURCHASE_CHALLAN') {
        List<PurchaseChallan> vPc = [];
        if (targetFiles['p_challan.json']?.trim().isNotEmpty == true) {
          final raw = jsonDecode(targetFiles['p_challan.json']!);
          if (raw is List) vPc = raw.map((e) => PurchaseChallan.fromMap(Map<String, dynamic>.from(e as Map))).toList();
        }
        final String bNo = (envelope.billData['billNo'] ?? '').toString().trim();
        final String pId = (envelope.billData['partyId'] ?? '').toString().trim().toUpperCase();
        final String iNo = (envelope.billData['internalNo'] ?? '').toString().trim().toUpperCase();
        if (isDelete) {
          D1SalesLedgerService.markPurchasePermanentlyDeleted(envelope.syncId, pId, bNo, iNo, cleanFy, envelope.updatedAt > 0 ? envelope.updatedAt : null);
        } else {
          D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(envelope.syncId, pId, bNo, iNo, cleanFy);
          unmarkDeletedId(envelope.syncId, referenceNo: iNo, fy: cleanFy);
        }
        if (PurchaseChallanSyncModule.mergeIncomingPurchaseChallanEnvelope(vPc, envelope)) {
          targetFiles['p_challan.json'] = jsonEncode(vPc.map((e) => e.toMap()).toList());
          changed = true;
        }
      }

      if (isDelete && (docType == 'CHALLAN' || docType == 'SALE_CHALLAN' || docType == 'PURCHASE_CHALLAN')) {
        final bool isPur = docType == 'PURCHASE_CHALLAN';
        propagateChallanDeletionAcrossVault(
          challanId: envelope.syncId,
          sourceFy: cleanFy,
          isPurchase: isPur,
          customDeletedAt: envelope.updatedAt > 0 ? envelope.updatedAt : null,
        );
        if (availableFinancialYears.isNotEmpty) {
          final normEv = normalizeFyString(cleanFy);
          final normAct = normalizeFyString(financialYear);
          final int evIdx = availableFinancialYears.indexWhere((y) => normalizeFyString(y) == normEv);
          final int actIdx = availableFinancialYears.indexWhere((y) => normalizeFyString(y) == normAct);
          if (evIdx != -1 && actIdx > evIdx) {
            if (isPur) {
              purchaseChallans.removeWhere((c) => c.id.trim() == envelope.syncId.trim() && c.status != "Billed");
            } else {
              saleChallans.removeWhere((c) => c.id.trim() == envelope.syncId.trim() && c.status != "Billed");
            }
          }
        }
      }
      if (changed) {
        fyVault[cleanFy] = targetFiles;
        silentAutoCascadeMultiYear(cleanFy);
      }
    } catch (e) {
      debugPrint("⚠ applyCrossFyBatchEnvelopeToVault error: $e");
    }
    return changed;
  }

  void silentAutoCascadeMultiYear([String? startYear]) {
    if (availableFinancialYears.length < 2) return;
    final String start = (startYear != null && startYear.trim().isNotEmpty)
        ? startYear.trim()
        : availableFinancialYears.first;
    _cascadeWebFyVaultFrom(start);
    _hotSwapActiveYearMastersFromVault();
    notifyListeners();
  }

  Future<void> _harvestD1EdgeDeltas({
    required int expectedGen,
    required String expectedFy,
  }) async {
    try {
      final deltaRes = await D1SalesLedgerService.fetchSaleDeltasWithCursor(activeStoreToken);
      final edgeEvents = deltaRes.events;
      if (expectedGen != _fyParseGeneration || financialYear != expectedFy) {
        return; // Aborted: FY switched while D1 pull was in-flight
      }
      if (edgeEvents.isNotEmpty) {
        _applyEdgeEventsToFyVault(edgeEvents);
        final List<Sale> salesBeforeEdge = List<Sale>.from(sales);
        final List<Purchase> purcBeforeEdge = List<Purchase>.from(purchases);
        final d1ChBill = D1SalesLedgerService.billLinkedChallansFromSaveEvents(
          events: edgeEvents,
          targetFy: expectedFy,
          saleChallans: saleChallans,
          purchaseChallans: purchaseChallans,
          onSaleChallanBilled: (ch) => propagateChallanStatusAcrossVault(
            challanId: ch.id,
            newStatus: "Billed",
            isPurchase: false,
            customVersion: ch.version,
            customUpdatedAt: ch.updatedAt,
            billedInFy: ch.billedInFy,
            billedInvoiceId: ch.billedInvoiceId,
            billedInvoiceNo: ch.billedInvoiceNo,
            billedDate: ch.billedDate,
          ),
          onPurchaseChallanBilled: (ch) => propagateChallanStatusAcrossVault(
            challanId: ch.id,
            newStatus: "Billed",
            isPurchase: true,
            customVersion: ch.version,
            customUpdatedAt: ch.updatedAt,
            billedInFy: ch.billedInFy,
            billedInvoiceId: ch.billedInvoiceId,
            billedInvoiceNo: ch.billedInvoiceNo,
            billedDate: ch.billedDate,
          ),
        );
        final d1ChRev = D1SalesLedgerService.revertLinkedChallansFromDeleteEvents(
          events: edgeEvents,
          targetFy: expectedFy,
          existingSalesBeforeDelete: salesBeforeEdge,
          existingPurchasesBeforeDelete: purcBeforeEdge,
          saleChallans: saleChallans,
          purchaseChallans: purchaseChallans,
          onSaleChallanReverted: (ch) {
            final String chFy = ch.effectiveOriginalFy.isNotEmpty ? ch.effectiveOriginalFy : expectedFy;
            unmarkDeletedId(ch.id, referenceNo: ch.billNo, fy: expectedFy);
            if (chFy != expectedFy) {
              unmarkDeletedId(ch.id, referenceNo: ch.billNo, fy: chFy);
            }
            propagateChallanStatusAcrossVault(
              challanId: ch.id,
              newStatus: "Pending",
              isPurchase: false,
              customVersion: ch.version,
              customUpdatedAt: ch.updatedAt,
              clearBilledMeta: true,
            );
          },
          onPurchaseChallanReverted: (ch) {
            final String chFy = ch.effectiveOriginalFy.isNotEmpty ? ch.effectiveOriginalFy : expectedFy;
            unmarkDeletedId(ch.id, referenceNo: ch.internalNo, fy: expectedFy);
            if (chFy != expectedFy) {
              unmarkDeletedId(ch.id, referenceNo: ch.internalNo, fy: chFy);
            }
            final c2 = (ch.partyId.trim().isNotEmpty && ch.billNo.trim().isNotEmpty)
                ? "${ch.partyId.trim().toUpperCase()}_${ch.billNo.trim()}"
                : "";
            final c3 = PurchaseChallanSyncModule.makeCompositeKey(ch.partyId, ch.billNo, ch.internalNo);
            if (c2.isNotEmpty) {
              unmarkDeletedId(c2, preserveCase: true, fy: expectedFy);
              if (chFy != expectedFy) unmarkDeletedId(c2, preserveCase: true, fy: chFy);
            }
            if (c3.isNotEmpty) {
              unmarkDeletedId(c3, preserveCase: true, fy: expectedFy);
              if (chFy != expectedFy) unmarkDeletedId(c3, preserveCase: true, fy: chFy);
            }
            propagateChallanStatusAcrossVault(
              challanId: ch.id,
              newStatus: "Pending",
              isPurchase: true,
              customVersion: ch.version,
              customUpdatedAt: ch.updatedAt,
              clearBilledMeta: true,
            );
          },
        );
        final bool scDirectMut = D1SalesLedgerService.applyEventsToLocalSaleChallans(saleChallans, edgeEvents, expectedFy);
        final bool pcDirectMut = D1SalesLedgerService.applyEventsToLocalPurchaseChallans(purchaseChallans, edgeEvents, expectedFy);
        final bool scRevMut = d1ChRev.saleChallansMutated || d1ChBill.saleChallansMutated || scDirectMut;
        final bool pcRevMut = d1ChRev.purchaseChallansMutated || d1ChBill.purchaseChallansMutated || pcDirectMut;
        if (scDirectMut) {
          for (final sc in saleChallans) {
            final String scFy = sc.effectiveOriginalFy.isNotEmpty ? sc.effectiveOriginalFy : expectedFy;
            if (sc.isDeleted != 1 && sc.id.trim().isNotEmpty && !D1SalesLedgerService.isSaleChallanIdDeleted(sc.id, scFy)) {
              unmarkDeletedId(sc.id, referenceNo: sc.billNo.isNotEmpty ? sc.billNo : null, fy: scFy);
            }
          }
        }
        if (pcDirectMut) {
          for (final pc in purchaseChallans) {
            final String pcFy = pc.effectiveOriginalFy.isNotEmpty ? pc.effectiveOriginalFy : expectedFy;
            if (pc.isDeleted != 1 && pc.id.trim().isNotEmpty && !D1SalesLedgerService.isPurchaseIdDeleted(pc.id, pcFy)) {
              final c2 = (pc.partyId.trim().isNotEmpty && pc.billNo.trim().isNotEmpty)
                  ? "${pc.partyId.trim().toUpperCase()}_${pc.billNo.trim()}"
                  : "";
              final c3 = PurchaseChallanSyncModule.makeCompositeKey(pc.partyId, pc.billNo, pc.internalNo);
              unmarkDeletedId(pc.id, referenceNo: pc.internalNo.isNotEmpty ? pc.internalNo : null, fy: pcFy);
              if (c2.isNotEmpty) unmarkDeletedId(c2, preserveCase: true, fy: pcFy);
              if (c3.isNotEmpty) unmarkDeletedId(c3, preserveCase: true, fy: pcFy);
            }
          }
        }
        final bool sMut = D1SalesLedgerService.applyEventsToLocalSales(sales, edgeEvents, expectedFy);
        final bool pMut = D1SalesLedgerService.applyEventsToLocalPurchases(purchases, edgeEvents, expectedFy);
        final bool srMut = D1SalesLedgerService.applyEventsToLocalSaleReturns(saleReturns, edgeEvents, expectedFy);
        final bool prMut = D1SalesLedgerService.applyEventsToLocalPurchaseReturns(purchaseReturns, edgeEvents, expectedFy);
        final bool vMut = WebVoucherD1SyncService.applyEdgeEventsToLocalVouchers(vouchers, edgeEvents, expectedFy);
        final bool gMut = GstDiaryD1SyncService.applyEdgeEventsToLocalSessions(gstDiarySessions, edgeEvents);
        final webHarvestFloor = AppConfig.computeChallanRecordFloor(
          companyID: activeStoreToken,
          saleChallans: saleChallans,
          purchaseChallans: purchaseChallans,
          targetFy: expectedFy,
        );
        final bool hwmAuditMut = D1SalesLedgerService.applyEdgeHwmAndAuditFromEvents(
          currentConfig: appConfig,
          edgeEvents: edgeEvents,
          companyID: activeStoreToken,
          recordFloor: webHarvestFloor,
          targetLogs: logs,
        );
        final bool cMut = SettingsSyncModule.applyEdgeEventsToLocalConfig(
          currentConfig: appConfig,
          edgeEvents: edgeEvents,
          onConfigMutated: (cfg) => appConfig = cfg,
          recordFloor: webHarvestFloor,
        );
        if (hwmAuditMut || cMut) {
          WebPharoahNumberingEngine.absorbChallanHwmState(
            hwm: appConfig.challanHwm,
            meta: appConfig.challanHwmMeta,
            recordFloor: webHarvestFloor,
            companyScopes: [
              activeStoreToken,
              (companyProfile['id'] ?? '').toString(),
            ],
          );
        }
        final bool serMut = SettingsSyncModule.applyEdgeEventsToLocalSeries(
          currentSeries: numberingSeries,
          edgeEvents: edgeEvents,
          onSeriesMutated: (serList) => numberingSeries = serList,
        );
        if (sMut) {
          Map<String, Sale> postD1Map = {};
          for (var s in sales) {
            String key = s.billNo.trim().toUpperCase();
            if (key.isEmpty) key = s.id.trim();
            if (!postD1Map.containsKey(key) || s.version >= postD1Map[key]!.version) {
              postD1Map[key] = s;
            }
          }
          sales = postD1Map.values.toList();
        }
        if (pMut) {
          for (final p in purchases) {
            if (p.isDeleted != 1 && p.id.trim().isNotEmpty && !D1SalesLedgerService.isPurchaseIdDeleted(p.id, expectedFy)) {
              final c2 = (p.partyId.trim().isNotEmpty && p.billNo.trim().isNotEmpty)
                  ? "${p.partyId.trim().toUpperCase()}_${p.billNo.trim()}"
                  : "";
              final c3 = PurchaseSyncModule.makeCompositeKey(p.partyId, p.billNo, p.internalNo);
              unmarkDeletedId(p.id, referenceNo: p.internalNo.isNotEmpty ? p.internalNo : null, fy: expectedFy);
              if (c2.isNotEmpty) unmarkDeletedId(c2, preserveCase: true, fy: expectedFy);
              if (c3.isNotEmpty) unmarkDeletedId(c3, preserveCase: true, fy: expectedFy);
            }
          }
        }
        if (sMut || pMut || srMut || prMut) {
          rebuildInventory();
        }
        if (sMut || pMut || srMut || prMut || vMut || gMut || cMut || serMut || scRevMut || pcRevMut || hwmAuditMut) {
          _snapshotActiveFyToVault();
          notifyListeners();
        }
        if (deltaRes.maxSeq > 0) {
          await D1SalesLedgerService.commitSaleDeltaSeq(activeStoreToken, deltaRes.maxSeq);
        }
      }
    } catch (_) {}
  }

  void _applyEdgeEventsToFyVault(List<Map<String, dynamic>> edgeEvents) {
    if (edgeEvents.isEmpty || fyVault.isEmpty) return;
    final Set<String> mutatedFys = {};
    final Map<String, List<Map<String, dynamic>>> eventsByFy = {};
    for (final ev in edgeEvents) {
      final dynamic rawPayload = ev["sale_data"];
      final String explicitFy = (ev["fy"] ?? (rawPayload is Map ? rawPayload["fy"] : "") ?? "").toString().trim();
      final String action = (ev["action"] ?? "").toString().toUpperCase();
      if (explicitFy.isEmpty && action.contains("DELETE")) {
        for (final vaultFy in fyVault.keys) {
          if (vaultFy != financialYear) {
            eventsByFy.putIfAbsent(vaultFy, () => []).add(ev);
          }
        }
        continue;
      }
      DateTime? recDate;
      if (rawPayload is Map && rawPayload["date"] != null) {
        try {
          recDate = DateTime.parse(rawPayload["date"].toString());
        } catch (_) {}
      }
      final String eventFy = explicitFy.isNotEmpty
          ? explicitFy
          : D1SalesLedgerService.extractEventFy(rawPayload, recDate);
      if (eventFy.isEmpty || eventFy == financialYear || !fyVault.containsKey(eventFy)) {
        continue;
      }
      eventsByFy.putIfAbsent(eventFy, () => []).add(ev);
    }

    for (final entry in eventsByFy.entries) {
      final String eventFy = entry.key;
      final List<Map<String, dynamic>> fyEvents = entry.value;
      final Map<String, String> targetFiles = Map<String, String>.from(fyVault[eventFy]!);
      try {
        List<Sale> vaultSales = [];
        if (targetFiles.containsKey('sales.json') && targetFiles['sales.json']!.trim().isNotEmpty) {
          final raw = jsonDecode(targetFiles['sales.json']!);
          if (raw is List) {
            vaultSales = raw.map((e) => Sale.fromMap(Map<String, dynamic>.from(e as Map))).toList();
          }
        }
        List<Purchase> vaultPurc = [];
        if (targetFiles.containsKey('purc.json') && targetFiles['purc.json']!.trim().isNotEmpty) {
          final raw = jsonDecode(targetFiles['purc.json']!);
          if (raw is List) {
            vaultPurc = raw.map((e) => Purchase.fromMap(Map<String, dynamic>.from(e as Map))).toList();
          }
        }
        List<SaleReturn> vaultSRet = [];
        if (targetFiles.containsKey('s_return.json') && targetFiles['s_return.json']!.trim().isNotEmpty) {
          final raw = jsonDecode(targetFiles['s_return.json']!);
          if (raw is List) {
            vaultSRet = raw.map((e) => SaleReturn.fromMap(Map<String, dynamic>.from(e as Map))).toList();
          }
        }
        List<PurchaseReturn> vaultPRet = [];
        if (targetFiles.containsKey('p_return.json') && targetFiles['p_return.json']!.trim().isNotEmpty) {
          final raw = jsonDecode(targetFiles['p_return.json']!);
          if (raw is List) {
            vaultPRet = raw.map((e) => PurchaseReturn.fromMap(Map<String, dynamic>.from(e as Map))).toList();
          }
        }
        List<Voucher> vaultVouc = [];
        if (targetFiles.containsKey('vouc.json') && targetFiles['vouc.json']!.trim().isNotEmpty) {
          final raw = jsonDecode(targetFiles['vouc.json']!);
          if (raw is List) {
            vaultVouc = raw.map((e) => Voucher.fromMap(Map<String, dynamic>.from(e as Map))).toList();
          }
        }
        List<SaleChallan> vaultSCh = [];
        if (targetFiles.containsKey('s_challan.json') && targetFiles['s_challan.json']!.trim().isNotEmpty) {
          final raw = jsonDecode(targetFiles['s_challan.json']!);
          if (raw is List) {
            vaultSCh = raw.map((e) => SaleChallan.fromMap(Map<String, dynamic>.from(e as Map))).toList();
          }
        }
        List<PurchaseChallan> vaultPCh = [];
        if (targetFiles.containsKey('p_challan.json') && targetFiles['p_challan.json']!.trim().isNotEmpty) {
          final raw = jsonDecode(targetFiles['p_challan.json']!);
          if (raw is List) {
            vaultPCh = raw.map((e) => PurchaseChallan.fromMap(Map<String, dynamic>.from(e as Map))).toList();
          }
        }
        final vaultBill = D1SalesLedgerService.billLinkedChallansFromSaveEvents(
          events: fyEvents,
          targetFy: eventFy,
          saleChallans: vaultSCh,
          purchaseChallans: vaultPCh,
        );
        final vaultRev = D1SalesLedgerService.revertLinkedChallansFromDeleteEvents(
          events: fyEvents,
          targetFy: eventFy,
          existingSalesBeforeDelete: List<Sale>.from(vaultSales),
          existingPurchasesBeforeDelete: List<Purchase>.from(vaultPurc),
          saleChallans: vaultSCh,
          purchaseChallans: vaultPCh,
          onSaleChallanReverted: (ch) {
            final String chFy = ch.effectiveOriginalFy.isNotEmpty ? ch.effectiveOriginalFy : eventFy;
            unmarkDeletedId(ch.id, referenceNo: ch.billNo, fy: eventFy);
            if (chFy != eventFy) unmarkDeletedId(ch.id, referenceNo: ch.billNo, fy: chFy);
          },
          onPurchaseChallanReverted: (ch) {
            final String chFy = ch.effectiveOriginalFy.isNotEmpty ? ch.effectiveOriginalFy : eventFy;
            unmarkDeletedId(ch.id, referenceNo: ch.internalNo, fy: eventFy);
            if (chFy != eventFy) unmarkDeletedId(ch.id, referenceNo: ch.internalNo, fy: chFy);
          },
        );
        final bool scDirect = D1SalesLedgerService.applyEventsToLocalSaleChallans(vaultSCh, fyEvents, eventFy);
        final bool pcDirect = D1SalesLedgerService.applyEventsToLocalPurchaseChallans(vaultPCh, fyEvents, eventFy);
        final bool scChanged = vaultRev.saleChallansMutated || vaultBill.saleChallansMutated || scDirect;
        final bool pcChanged = vaultRev.purchaseChallansMutated || vaultBill.purchaseChallansMutated || pcDirect;
        final bool sChanged = D1SalesLedgerService.applyEventsToLocalSales(vaultSales, fyEvents, eventFy);
        final bool pChanged = D1SalesLedgerService.applyEventsToLocalPurchases(vaultPurc, fyEvents, eventFy);
        final bool srChanged = D1SalesLedgerService.applyEventsToLocalSaleReturns(vaultSRet, fyEvents, eventFy);
        final bool prChanged = D1SalesLedgerService.applyEventsToLocalPurchaseReturns(vaultPRet, fyEvents, eventFy);
        final bool vChanged = WebVoucherD1SyncService.applyEdgeEventsToLocalVouchers(vaultVouc, fyEvents, eventFy);
        if (sChanged) {
          targetFiles['sales.json'] = jsonEncode(vaultSales.map((e) => e.toMap()).toList());
        }
        if (pChanged) {
          targetFiles['purc.json'] = jsonEncode(vaultPurc.map((e) => e.toMap()).toList());
        }
        if (srChanged) {
          targetFiles['s_return.json'] = jsonEncode(vaultSRet.map((e) => e.toMap()).toList());
        }
        if (prChanged) {
          targetFiles['p_return.json'] = jsonEncode(vaultPRet.map((e) => e.toMap()).toList());
        }
        if (vChanged) {
          targetFiles['vouc.json'] = jsonEncode(vaultVouc.map((e) => e.toMap()).toList());
        }
        if (scChanged) {
          targetFiles['s_challan.json'] = jsonEncode(vaultSCh.map((e) => e.toMap()).toList());
        }
        if (pcChanged) {
          targetFiles['p_challan.json'] = jsonEncode(vaultPCh.map((e) => e.toMap()).toList());
        }
        if (sChanged || pChanged || srChanged || prChanged || vChanged || scChanged || pcChanged) {
          fyVault[eventFy] = targetFiles;
          mutatedFys.add(eventFy);
        }
      } catch (e) {
        debugPrint("⚠ Error applying D1 edge events to vault $eventFy: $e");
      }
    }

    if (mutatedFys.isNotEmpty) {
      final List<String> sortedMutated = WebAppDateLogic.sortFYList(mutatedFys);
      _cascadeWebFyVaultFrom(sortedMutated.first);
      if (fyVault.containsKey(financialYear)) {
        final currentFyFiles = fyVault[financialYear]!;
        if (currentFyFiles.containsKey('parts.json')) {
          try {
            final rawParts = jsonDecode(currentFyFiles['parts.json']!) as List?;
            if (rawParts != null) {
              PartySyncModule.mergePartyList(
                cloudPartyList: rawParts,
                localPartyList: parties,
                tombstoneRegistry: localTombstoneRegistry,
              );
            }
          } catch (_) {}
        }
        if (currentFyFiles.containsKey('banks.json')) {
          try {
            final rawBanks = jsonDecode(currentFyFiles['banks.json']!) as List?;
            if (rawBanks != null) {
              banks = rawBanks.map((e) => Bank.fromMap(e)).toList();
            }
          } catch (_) {}
        }
        if (currentFyFiles.containsKey('bats.json')) {
          try {
            final rawBats = jsonDecode(currentFyFiles['bats.json']!);
            if (rawBats is Map) {
              BatchDeltaMergeModule.mergeBatchHistoryFromCloudJson(
                targetBatchHistory: batchHistory,
                incomingJson: rawBats,
                registry: localTombstoneRegistry,
              );
            }
          } catch (_) {}
        }
        if (currentFyFiles.containsKey('meds.json')) {
          try {
            final rawMeds = jsonDecode(currentFyFiles['meds.json']!) as List?;
            if (rawMeds != null) {
              MedicineSyncModule.mergeMedicineList(
                cloudMedicineList: rawMeds,
                localMedicineList: medicines,
                tombstoneRegistry: localTombstoneRegistry,
                deletedRecordIds: deletedRecordIds,
              );
            }
          } catch (_) {}
        }
        rebuildInventory();
        _snapshotActiveFyToVault();
      }
    }
  }

  Future<bool> pushUpdatedDataToCloud() async {
    if (!isAuthenticated || activeStoreToken.isEmpty) return false;
    isCloudPushInProgress = true;
    try {
      if (_pendingD1DeltaFuture != null) {
        try {
          await _pendingD1DeltaFuture;
        } catch (_) {}
      }

      // 0. Pre-Push Optimistic Concurrency Check: fetch & merge concurrent remote changes before uploading
      try {
        final remoteCheck = await WebSyncEngine.fetchStoreData(
          storeToken: activeStoreToken,
          username: activeUsername,
          password: activePassword,
        );
        if (remoteCheck['success'] == true) {
          final String remoteSyncedAt = (remoteCheck['syncedAt'] ?? '').toString().trim();
          final Map<String, dynamic> remoteFiles = (remoteCheck['files'] is Map)
              ? Map<String, dynamic>.from(remoteCheck['files'])
              : {};
          if (remoteSyncedAt.isNotEmpty && remoteSyncedAt != _lastRemoteSyncedAt && remoteFiles.isNotEmpty) {
            final String? remoteTopFy = remoteCheck['fy']?.toString();
            final remoteVaultMap = _extractAndSyncFyVaultFromCloud(
              remoteFiles,
              cloudTopFy: remoteTopFy,
              overwriteActiveYearInVault: false,
            );
            if (remoteVaultMap.containsKey(financialYear) && remoteVaultMap[financialYear]!.isNotEmpty) {
              final Map<String, dynamic> scopedRemote = Map<String, dynamic>.from(remoteVaultMap[financialYear]!);
              scopedRemote['_targetFy'] = financialYear;
              if (remoteFiles.containsKey('tombstones.json')) scopedRemote['tombstones.json'] = remoteFiles['tombstones.json'];
              if (remoteFiles.containsKey('tombstone_registry.json')) scopedRemote['tombstone_registry.json'] = remoteFiles['tombstone_registry.json'];
              _parseDownloadedFiles(scopedRemote);
            } else if (remoteTopFy == null || remoteTopFy.trim().isEmpty || remoteTopFy.trim() == financialYear) {
              final Map<String, dynamic> rootRemote = Map<String, dynamic>.from(remoteFiles);
              rootRemote['_targetFy'] = remoteTopFy ?? financialYear;
              _parseDownloadedFiles(rootRemote);
            }
            if (_pendingD1DeltaFuture != null) {
              try {
                await _pendingD1DeltaFuture;
              } catch (_) {}
            }
            rebuildInventory();
            _lastRemoteSyncedAt = remoteSyncedAt;
          }
        }
      } catch (_) {}

      // 1. Save current active FY state into Multi-FY Vault
      fyVault[financialYear] = _captureCurrentMemoryToFyFilesMap();

      // 2. MARG-STYLE AUTO-CASCADE: Cascade multi-FY vault forward so all years stay in sync!
      if (availableFinancialYears.length > 1) {
        _cascadeWebFyVaultFrom(availableFinancialYears.first);
      }

      final String latestFy = availableFinancialYears.isNotEmpty
          ? availableFinancialYears.last
          : financialYear;
      companyProfile['fYears'] = availableFinancialYears;

      final String primaryFy = financialYear.isNotEmpty ? financialYear : latestFy;
      final Map<String, String> topYearFiles =
          Map<String, String>.from(fyVault[primaryFy] ?? fyVault[latestFy] ?? fyVault[financialYear]!);
      final Map<String, String> filesPayload = {
        ...topYearFiles,
        'fy_vault.json': jsonEncode(fyVault),
        'registered_fyears.json': jsonEncode(availableFinancialYears),
        'tombstones.json': jsonEncode(deletedRecordIds.toList()),
        'tombstone_registry.json': jsonEncode(localTombstoneRegistry),
        'unmarked_tombstones.json': jsonEncode(unmarkedRecordIds.toList()),
      };

      final payload = {
        "action": WebCloudConfig.actionPushStore,
        "storeToken": activeStoreToken,
        "companyId": companyProfile['id'] ?? 'STORE',
        "companyName": companyName,
        "adminUser": activeUsername,
        "adminPassword": activePassword,
        "fy": primaryFy,
        "activeFy": financialYear,
        "registryProfile": companyProfile,
        "files": filesPayload,
        "syncedAt": DateTime.now().toIso8601String(),
      };

      final response = await http.post(
        Uri.parse(WebCloudConfig.cloudRelayEndpoint),
        headers: WebCloudConfig.standardHeaders,
        body: jsonEncode(payload),
      ).timeout(const Duration(seconds: 25));

      final bool ok = response.statusCode == 200 || response.body.contains("SUCCESS");
      if (ok) {
        try {
          final decoded = jsonDecode(response.body);
          if (decoded is Map && decoded['syncedAt'] != null) {
            _lastRemoteSyncedAt = decoded['syncedAt'].toString().trim();
          }
        } catch (_) {}
      }
      return ok;
    } catch (e) {
      debugPrint("Web push error: $e");
      return false;
    } finally {
      isCloudPushInProgress = false;
    }
  }

  void unmarkDeletedId(String id, {String? referenceNo, bool preserveCase = false, String? fy}) {
    final String effFy = (fy != null && fy.trim().isNotEmpty) ? fy.trim() : financialYear;
    final cleanId = id.trim();
    if (cleanId.isNotEmpty) {
      final bool keepIdCase = preserveCase || cleanId.contains('_');
      final scopedId = D1SalesLedgerService.scopeSecondaryKey(cleanId, effFy, keepIdCase);
      deletedRecordIds.remove(cleanId);
      if (!keepIdCase) deletedRecordIds.remove(cleanId.toUpperCase());
      localTombstoneRegistry.remove(cleanId);
      if (!keepIdCase) localTombstoneRegistry.remove(cleanId.toUpperCase());
      unmarkedRecordIds.add(cleanId);
      if (!keepIdCase) unmarkedRecordIds.add(cleanId.toUpperCase());
      if (scopedId.isNotEmpty) {
        deletedRecordIds.remove(scopedId);
        localTombstoneRegistry.remove(scopedId);
        unmarkedRecordIds.add(scopedId);
      }
    }
    if (referenceNo != null && referenceNo.trim().isNotEmpty) {
      final cleanRef = referenceNo.trim();
      final bool keepRefCase = preserveCase || cleanRef.contains('_');
      final scopedRef = D1SalesLedgerService.scopeSecondaryKey(cleanRef, effFy, keepRefCase);
      deletedRecordIds.remove(cleanRef);
      if (!keepRefCase) deletedRecordIds.remove(cleanRef.toUpperCase());
      localTombstoneRegistry.remove(cleanRef);
      if (!keepRefCase) localTombstoneRegistry.remove(cleanRef.toUpperCase());
      unmarkedRecordIds.add(cleanRef);
      if (!keepRefCase) unmarkedRecordIds.add(cleanRef.toUpperCase());
      if (scopedRef.isNotEmpty) {
        deletedRecordIds.remove(scopedRef);
        localTombstoneRegistry.remove(scopedRef);
        unmarkedRecordIds.add(scopedRef);
      }
    }
    _saveLocalTombstones();
  }

  void addSaleAndSync(Sale sale) {
    unmarkDeletedId(sale.id, referenceNo: sale.billNo);
    D1SalesLedgerService.unmarkPermanentlyDeleted(sale.id, sale.billNo);
    if (sale.billNo.trim().isNotEmpty) {
      D1SalesLedgerService.unmarkPermanentlyDeleted(sale.billNo.trim());
    }
    final saleLinks = ChallanLinkMatcher.extractLinks(
      linkedChallanIds: sale.linkedChallanIds,
      items: sale.items,
    );
    if (saleLinks.explicitIds.isNotEmpty || saleLinks.legacyNos.isNotEmpty) {
      for (var ch in saleChallans) {
        if (ChallanLinkMatcher.matchesSaleChallan(
          ch,
          explicitIds: saleLinks.explicitIds,
          legacyNos: saleLinks.legacyNos,
          billPartyId: sale.partyId,
          billFy: financialYear,
        )) {
          if (ch.status != "Billed" || ch.billedInvoiceNo.isEmpty) {
            final String chFy = ch.effectiveOriginalFy.isNotEmpty ? ch.effectiveOriginalFy : financialYear;
            unmarkDeletedId(ch.id, referenceNo: ch.billNo, fy: financialYear);
            if (chFy != financialYear) {
              unmarkDeletedId(ch.id, referenceNo: ch.billNo, fy: chFy);
            }
            D1SalesLedgerService.unmarkSaleChallanPermanentlyDeleted(ch.id, ch.billNo, financialYear);
            if (chFy != financialYear) {
              D1SalesLedgerService.unmarkSaleChallanPermanentlyDeleted(ch.id, ch.billNo, chFy);
            }
            final int kvCh = D1SalesLedgerService.getSaleChallanIdKnownVersion(ch.id, chFy);
            final int kvFin = chFy != financialYear ? D1SalesLedgerService.getSaleChallanIdKnownVersion(ch.id, financialYear) : 0;
            final int maxK = kvCh > kvFin ? kvCh : kvFin;
            final int baseV = ch.version > maxK ? ch.version : maxK;
            ch.markBilled(
              invoiceFy: financialYear,
              invoiceId: sale.id,
              invoiceNo: sale.billNo,
              invoiceDate: sale.date,
            );
            ch.version = (baseV < 1 ? 1 : baseV) + 1;
            ch.updatedAt = DateTime.now().millisecondsSinceEpoch;
            D1SalesLedgerService.recordKnownVersion(ch.id, ch.billNo, ch.version, chFy);
            if (chFy != financialYear) {
              D1SalesLedgerService.recordKnownVersion(ch.id, ch.billNo, ch.version, financialYear);
            }
            SaleChallanSyncModule.onSaleChallanSaved(ch, activeStoreToken);
            trackPendingD1Write(
              D1SalesLedgerService.onSaleChallanSaved(
                ch,
                activeStoreToken,
                isUpdate: true,
                clientSource: "WEB_PORTAL",
                fy: chFy,
              ),
            );
            propagateChallanStatusAcrossVault(
              challanId: ch.id,
              newStatus: "Billed",
              isPurchase: false,
              customVersion: ch.version,
              customUpdatedAt: ch.updatedAt,
              billedInFy: financialYear,
              billedInvoiceId: sale.id,
              billedInvoiceNo: sale.billNo,
              billedDate: sale.date.toIso8601String(),
            );
          }
        }
      }
    }
        ProductIntegrityService.ensureLineItemsInProductMaster(
      items: sale.items,
      medicines: medicines,
      storeToken: activeStoreToken,
      onMedicineSaved: (med) {
        MedicineSyncModule.onMedicineSaved(med, activeStoreToken);
      },
      sourceTag: "SALE",
    );
    final int existingIdx = sales.indexWhere((s) => s.id == sale.id || (sale.billNo.trim().isNotEmpty && s.billNo.trim().toUpperCase() == sale.billNo.trim().toUpperCase()));
    final bool isUpdate = existingIdx != -1;

    // 🛡️ ENTERPRISE MONOTONIC VERSIONING & OCC RECONCILER (#PH-REV-692)
    int maxVer = sale.version;
    if (isUpdate && sales[existingIdx].version >= maxVer) {
      maxVer = sales[existingIdx].version + 1;
    }
    final int d1Known = D1SalesLedgerService.getKnownVersion(sale.id, sale.billNo, "", financialYear);
    if (d1Known >= maxVer) {
      maxVer = d1Known + 1;
    }
    sale.version = maxVer;
    sale.updatedAt = DateTime.now().millisecondsSinceEpoch;
    D1SalesLedgerService.recordKnownVersion(sale.id, sale.billNo, sale.version, financialYear);

    if (!isUpdate) {
      sale.date = WebFyDateRangeHelper.ensureDateInActiveFy(sale.date, financialYear);
    }
    if (isUpdate) {
      sales[existingIdx] = sale;
    } else {
      sales.insert(0, sale);
    }
    for (var item in sale.items) {
      String resolvedKey = item.medicineID;
      try {
        final med = medicines.firstWhere((m) => m.id == item.medicineID);
        resolvedKey = med.identityKey;
      } catch (_) {}

      registerBatchActivity(
        productKey: resolvedKey,
        batchNo: item.batch,
        exp: item.exp,
        packing: item.packing,
        mrp: item.mrp,
        rate: item.rate,
        rateA: item.appliedRateType == "A" ? item.rate : 0.0,
        rateB: item.appliedRateType == "B" ? item.rate : 0.0,
        rateC: item.appliedRateType == "C" ? item.rate : 0.0,
        rateCFormula: item.rateCFormula,
        appliedRateType: item.appliedRateType,
        isPurchaseRate: false,
      );
    }
    rebuildInventory();
    _snapshotActiveFyToVault();
    notifyListeners();

    // ⚡ Transactional Outbox Batch Enqueue
    SalesSyncModule.onSaleSaved(sale, activeStoreToken);
    D1SalesLedgerService.onSaleSaved(sale, activeStoreToken, isUpdate: existingIdx != -1, clientSource: "WEB_PORTAL");

    // ⚡ Fast Non-Blocking Background Cloud Push
    _autoSyncService.triggerAutoSync(
      action: 'DATA_SAVED',
      entityId: sale.id,
      unmarkedIds: [sale.id, if (sale.billNo.isNotEmpty) sale.billNo],
    );
  }

  void deleteSale(String saleId) {
    String realId = saleId;
    String targetBillNo = "";
    final List<String> revertedUnmarkedIds = [];
    String earliestCascadeFy = financialYear;
    try {
      final s = sales.firstWhere(
        (x) => x.id == saleId || x.billNo == saleId,
        orElse: () => sales.firstWhere((x) => x.id == saleId),
      );
      realId = s.id;
      targetBillNo = s.billNo;
      D1SalesLedgerService.markPermanentlyDeleted(realId, targetBillNo, "", financialYear);
      final saleLinks = ChallanLinkMatcher.extractLinks(
        linkedChallanIds: s.linkedChallanIds,
        items: s.items,
      );
      final List<String> revertedChIds = [];
      if (saleLinks.explicitIds.isNotEmpty || saleLinks.legacyNos.isNotEmpty) {
        final int revTs = DateTime.now().millisecondsSinceEpoch;
        for (var ch in saleChallans) {
          if (ChallanLinkMatcher.matchesSaleChallan(
            ch,
            explicitIds: saleLinks.explicitIds,
            legacyNos: saleLinks.legacyNos,
            billPartyId: s.partyId,
            billFy: financialYear,
          )) {
            final String chFy = ch.effectiveOriginalFy.isNotEmpty ? ch.effectiveOriginalFy : financialYear;
            if (chFy.isNotEmpty && compareFyStrings(chFy, earliestCascadeFy) < 0) {
              earliestCascadeFy = chFy;
            }
            final int kvCh = D1SalesLedgerService.getSaleChallanIdKnownVersion(ch.id, chFy);
            final int kvFin = chFy != financialYear ? D1SalesLedgerService.getSaleChallanIdKnownVersion(ch.id, financialYear) : 0;
            final int maxK = kvCh > kvFin ? kvCh : kvFin;
            final int baseV = ch.version > maxK ? ch.version : maxK;
            unmarkDeletedId(ch.id, referenceNo: ch.billNo, fy: financialYear);
            if (chFy != financialYear) {
              unmarkDeletedId(ch.id, referenceNo: ch.billNo, fy: chFy);
            }
            D1SalesLedgerService.unmarkPermanentlyDeleted(ch.id, ch.billNo, "", financialYear);
            D1SalesLedgerService.unmarkSaleChallanPermanentlyDeleted(ch.id, ch.billNo, financialYear);
            if (chFy != financialYear) {
              D1SalesLedgerService.unmarkPermanentlyDeleted(ch.id, ch.billNo, "", chFy);
              D1SalesLedgerService.unmarkSaleChallanPermanentlyDeleted(ch.id, ch.billNo, chFy);
            }
            ch.status = "Pending";
            ch.clearBilledMeta();
            ch.version = (baseV < 1 ? 1 : baseV) + 1;
            ch.updatedAt = revTs;
            D1SalesLedgerService.recordKnownVersion(ch.id, ch.billNo, ch.version, chFy);
            if (chFy != financialYear) {
              D1SalesLedgerService.recordKnownVersion(ch.id, ch.billNo, ch.version, financialYear);
            }
            revertedChIds.add(ch.id);
            revertedUnmarkedIds.add(ch.id);
            if (ch.billNo.isNotEmpty) revertedUnmarkedIds.add(ch.billNo);
            SaleChallanSyncModule.onSaleChallanSaved(ch, activeStoreToken);
            trackPendingD1Write(
              D1SalesLedgerService.onSaleChallanSaved(
                ch,
                activeStoreToken,
                isUpdate: true,
                clientSource: "WEB_PORTAL",
                fy: chFy,
              ),
            );
            propagateChallanStatusAcrossVault(
              challanId: ch.id,
              newStatus: "Pending",
              isPurchase: false,
              customVersion: ch.version,
              customUpdatedAt: revTs,
              clearBilledMeta: true,
            );
          }
        }
      }

      SalesSyncModule.onSaleDeleted(s, activeStoreToken);
      trackPendingD1Write(
        D1SalesLedgerService.onSaleDeleted(
          realId,
          s.billNo,
          activeStoreToken,
          clientSource: "WEB_PORTAL",
          linkedChallanIds: {...s.linkedChallanIds, ...revertedChIds}.toList(),
          fy: financialYear,
        ),
      );
    } catch (_) {}

    final int delTime = DateTime.now().millisecondsSinceEpoch;
    localTombstoneRegistry[realId] = delTime;
    deletedRecordIds.add(realId);
    unmarkedRecordIds.remove(realId);
    String scopedBill = "";
    if (targetBillNo.isNotEmpty) {
      final cleanBillKey = targetBillNo.trim().toUpperCase();
      scopedBill = D1SalesLedgerService.scopeSecondaryKey(cleanBillKey, financialYear);
      localTombstoneRegistry[scopedBill] = delTime;
      deletedRecordIds.add(scopedBill);
      unmarkedRecordIds.remove(scopedBill);
      // Purge naked un-scoped bill key so it never touches another FY!
      deletedRecordIds.remove(cleanBillKey);
      localTombstoneRegistry.remove(cleanBillKey);
    }
    _saveLocalTombstones();

    sales.removeWhere((s) => s.id == realId || (targetBillNo.isNotEmpty && s.billNo.trim().toUpperCase() == targetBillNo.trim().toUpperCase()));
    rebuildInventory();
    _snapshotActiveFyToVault();
    if (revertedUnmarkedIds.isNotEmpty && availableFinancialYears.length > 1) {
      _cascadeWebFyVaultFrom(earliestCascadeFy);
    }
    notifyListeners();
    _autoSyncService.triggerAutoSync(
      action: 'RECORD_DELETED',
      entityId: realId,
      deletedIds: [realId, if (scopedBill.isNotEmpty) scopedBill],
      unmarkedIds: revertedUnmarkedIds,
      fy: financialYear,
    );
  }

  void cancelSale(String saleId) {
    int i = sales.indexWhere((x) => x.id == saleId || x.billNo == saleId);
    if (i != -1) {
      sales[i].status = "Cancelled";
      sales[i].version += 1;
      sales[i].updatedAt = DateTime.now().millisecondsSinceEpoch;
      rebuildInventory();
      _snapshotActiveFyToVault();
      notifyListeners();
      SalesSyncModule.onSaleSaved(sales[i], activeStoreToken);
      D1SalesLedgerService.onSaleCancelled(sales[i], activeStoreToken, clientSource: "WEB_PORTAL");
      _autoSyncService.triggerAutoSync(
        action: 'CANCEL_SALE',
        entityId: sales[i].id,
        fy: financialYear,
      );
    }
  }

  bool addPurchaseAndSync(Purchase purchase) {
    final cleanIntNo = purchase.internalNo.trim().toUpperCase();
    final int existingIdx = purchases.indexWhere((p) => 
      p.id == purchase.id || 
      (cleanIntNo.isNotEmpty && p.internalNo.isNotEmpty && p.internalNo.trim().toUpperCase() == cleanIntNo)
    );
    final bool isUpdate = existingIdx != -1;
    final Purchase? dupPurchase = findDuplicateSupplierPurchase(
      purchases: purchases,
      partyId: purchase.partyId,
      partyName: purchase.distributorName,
      billNo: purchase.billNo,
      excludeId: isUpdate ? purchases[existingIdx].id : purchase.id,
      excludeInternalNo: isUpdate ? purchases[existingIdx].internalNo : purchase.internalNo,
    );
    if (dupPurchase != null) return false;

    final compKey = PurchaseSyncModule.makeCompositeKey(purchase.partyId, purchase.billNo, purchase.internalNo);
    final compKey2 = (purchase.partyId.trim().isNotEmpty && purchase.billNo.trim().isNotEmpty)
        ? "${purchase.partyId.trim().toUpperCase()}_${purchase.billNo.trim()}"
        : "";
    unmarkDeletedId(purchase.id, referenceNo: purchase.internalNo);
    if (compKey.isNotEmpty) unmarkDeletedId(compKey, preserveCase: true);
    if (compKey2.isNotEmpty) unmarkDeletedId(compKey2, preserveCase: true);
    D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(purchase.id, purchase.partyId, purchase.billNo, purchase.internalNo, financialYear);
    if (purchase.internalNo.trim().isNotEmpty) D1SalesLedgerService.unmarkPermanentlyDeleted(purchase.internalNo.trim(), "", "", financialYear);
    final purLinks = ChallanLinkMatcher.extractLinks(
      linkedChallanIds: purchase.linkedChallanIds,
      items: purchase.items,
    );
    if (purLinks.explicitIds.isNotEmpty || purLinks.legacyNos.isNotEmpty) {
      for (var ch in purchaseChallans) {
        if (ChallanLinkMatcher.matchesPurchaseChallan(
          ch,
          explicitIds: purLinks.explicitIds,
          legacyNos: purLinks.legacyNos,
          billPartyId: purchase.partyId,
          billFy: financialYear,
        )) {
          if (ch.status != "Billed" || ch.billedInvoiceNo.isEmpty) {
            final String chFy = ch.effectiveOriginalFy.isNotEmpty ? ch.effectiveOriginalFy : financialYear;
            final String c2 = (ch.partyId.trim().isNotEmpty && ch.billNo.trim().isNotEmpty)
                ? "${ch.partyId.trim().toUpperCase()}_${ch.billNo.trim()}"
                : "";
            final String c3 = PurchaseChallanSyncModule.makeCompositeKey(ch.partyId, ch.billNo, ch.internalNo);
            unmarkDeletedId(ch.id, referenceNo: ch.internalNo, fy: financialYear);
            if (c2.isNotEmpty) unmarkDeletedId(c2, preserveCase: true, fy: financialYear);
            if (c3.isNotEmpty) unmarkDeletedId(c3, preserveCase: true, fy: financialYear);
            if (chFy != financialYear) {
              unmarkDeletedId(ch.id, referenceNo: ch.internalNo, fy: chFy);
              if (c2.isNotEmpty) unmarkDeletedId(c2, preserveCase: true, fy: chFy);
              if (c3.isNotEmpty) unmarkDeletedId(c3, preserveCase: true, fy: chFy);
            }
            D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(ch.id, ch.partyId, ch.billNo, ch.internalNo, financialYear);
            if (chFy != financialYear) {
              D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(ch.id, ch.partyId, ch.billNo, ch.internalNo, chFy);
            }
            final int kvCh = D1SalesLedgerService.getPurchaseIdKnownVersion(ch.id, chFy);
            final int kvFin = chFy != financialYear ? D1SalesLedgerService.getPurchaseIdKnownVersion(ch.id, financialYear) : 0;
            final int maxK = kvCh > kvFin ? kvCh : kvFin;
            final int baseV = ch.version > maxK ? ch.version : maxK;
            final String invNo = purchase.billNo.isNotEmpty ? purchase.billNo : purchase.internalNo;
            ch.markBilled(
              invoiceFy: financialYear,
              invoiceId: purchase.id,
              invoiceNo: invNo,
              invoiceDate: purchase.date,
            );
            ch.version = (baseV < 1 ? 1 : baseV) + 1;
            ch.updatedAt = DateTime.now().millisecondsSinceEpoch;
            D1SalesLedgerService.recordPurchaseKnownVersion(ch.id, ch.partyId, ch.billNo, ch.version, ch.internalNo, chFy);
            if (chFy != financialYear) {
              D1SalesLedgerService.recordPurchaseKnownVersion(ch.id, ch.partyId, ch.billNo, ch.version, ch.internalNo, financialYear);
            }
            PurchaseChallanSyncModule.onPurchaseChallanSaved(ch, activeStoreToken);
            trackPendingD1Write(
              D1SalesLedgerService.onPurchaseChallanSaved(
                ch,
                activeStoreToken,
                isUpdate: true,
                clientSource: "WEB_PORTAL",
                fy: chFy,
              ),
            );
            propagateChallanStatusAcrossVault(
              challanId: ch.id,
              newStatus: "Billed",
              isPurchase: true,
              customVersion: ch.version,
              customUpdatedAt: ch.updatedAt,
              billedInFy: financialYear,
              billedInvoiceId: purchase.id,
              billedInvoiceNo: invNo,
              billedDate: purchase.date.toIso8601String(),
            );
          }
        }
      }
    }

        ProductIntegrityService.ensurePurchaseItemsInProductMaster(
      items: purchase.items,
      medicines: medicines,
      storeToken: activeStoreToken,
      onMedicineSaved: (med) {
        MedicineSyncModule.onMedicineSaved(med, activeStoreToken);
      },
      sourceTag: "PURCHASE",
    );

    // 🛡️ ENTERPRISE MONOTONIC VERSIONING & OCC RECONCILER (#PH-REV-692)
    int maxVer = purchase.version;
    if (isUpdate && purchases[existingIdx].version >= maxVer) {
      maxVer = purchases[existingIdx].version + 1;
    }
    final int d1Known = D1SalesLedgerService.getPurchaseKnownVersion(purchase.id, purchase.partyId, purchase.billNo, purchase.internalNo, financialYear);
    if (d1Known >= maxVer && d1Known < 99999) {
      maxVer = d1Known + 1;
    }
    purchase.version = maxVer;
    purchase.updatedAt = DateTime.now().millisecondsSinceEpoch;
    D1SalesLedgerService.recordPurchaseKnownVersion(purchase.id, purchase.partyId, purchase.billNo, purchase.version, purchase.internalNo, financialYear);

    if (!isUpdate) {
      purchase.date = WebFyDateRangeHelper.ensureDateInActiveFy(purchase.date, financialYear);
    }
    if (isUpdate) {
      purchases[existingIdx] = purchase;
    } else {
      purchases.insert(0, purchase);
    }
    PurchaseSyncModule.onPurchaseSaved(purchase, activeStoreToken);
    trackPendingD1Write(
      D1SalesLedgerService.onPurchaseSaved(
        purchase,
        activeStoreToken,
        isUpdate: isUpdate,
        clientSource: "WEB_PORTAL",
        fy: financialYear,
      ),
    );
    for (var item in purchase.items) {
      String resolvedKey = item.medicineID;
      try {
        final med = medicines.firstWhere((m) => m.id == item.medicineID);
        resolvedKey = med.identityKey;
      } catch (_) {}

      registerBatchActivity(
        productKey: resolvedKey,
        batchNo: item.batch,
        exp: item.exp,
        packing: item.packing,
        mrp: item.mrp,
        rate: item.purchaseRate,
        rateA: item.rateA,
        rateB: item.rateB,
        rateC: item.rateC,
        rateCFormula: item.rateCFormula,
        appliedRateType: item.appliedRateType,
      );
    }
    rebuildInventory();
    _snapshotActiveFyToVault();
    notifyListeners();

    // ⚡ Fast Non-Blocking Background Cloud Push with Composite Key
    _autoSyncService.triggerAutoSync(
      action: 'DATA_SAVED',
      entityId: purchase.id,
      unmarkedIds: [
        purchase.id,
        if (purchase.internalNo.isNotEmpty) purchase.internalNo,
        if (compKey.isNotEmpty) compKey,
        if (compKey2.isNotEmpty) compKey2,
      ],
      fy: financialYear,
    );
    return true;
  }

  void deletePurchase(String purId) {
    String realId = purId;
    String targetIntNo = "";
    String targetBillNo = "";
    String targetPartyId = "";
    String compKey2 = "";
    String compKey3 = "";
    final List<String> revertedUnmarkedIds = [];
    String earliestCascadeFy = financialYear;
    try {
      final p = purchases.firstWhere(
        (x) => x.id == purId || x.internalNo == purId,
        orElse: () => purchases.firstWhere((x) => x.id == purId),
      );
      realId = p.id;
      targetIntNo = p.internalNo.trim().toUpperCase();
      targetBillNo = p.billNo.trim();
      targetPartyId = p.partyId.trim().toUpperCase();
      compKey2 = (targetPartyId.isNotEmpty && targetBillNo.isNotEmpty) ? "${targetPartyId}_$targetBillNo" : "";
      compKey3 = PurchaseSyncModule.makeCompositeKey(targetPartyId, targetBillNo, targetIntNo);
      D1SalesLedgerService.markPurchasePermanentlyDeleted(realId, targetPartyId, targetBillNo, targetIntNo, financialYear);
      D1SalesLedgerService.recordPurchaseKnownVersion(realId, targetPartyId, targetBillNo, 999999, targetIntNo, financialYear);

      final purLinks = ChallanLinkMatcher.extractLinks(
        linkedChallanIds: p.linkedChallanIds,
        items: p.items,
      );
      final List<String> revertedChIds = [];
      if (purLinks.explicitIds.isNotEmpty || purLinks.legacyNos.isNotEmpty) {
        final int revTs = DateTime.now().millisecondsSinceEpoch;
        for (var ch in purchaseChallans) {
          if (ChallanLinkMatcher.matchesPurchaseChallan(
            ch,
            explicitIds: purLinks.explicitIds,
            legacyNos: purLinks.legacyNos,
            billPartyId: p.partyId,
            billFy: financialYear,
          )) {
            final String chFy = ch.effectiveOriginalFy.isNotEmpty ? ch.effectiveOriginalFy : financialYear;
            if (chFy.isNotEmpty && compareFyStrings(chFy, earliestCascadeFy) < 0) {
              earliestCascadeFy = chFy;
            }
            final String c2 = (ch.partyId.trim().isNotEmpty && ch.billNo.trim().isNotEmpty)
                ? "${ch.partyId.trim().toUpperCase()}_${ch.billNo.trim()}"
                : "";
            final String c3 = PurchaseChallanSyncModule.makeCompositeKey(ch.partyId, ch.billNo, ch.internalNo);
            final int kvCh = D1SalesLedgerService.getPurchaseIdKnownVersion(ch.id, chFy);
            final int kvFin = chFy != financialYear ? D1SalesLedgerService.getPurchaseIdKnownVersion(ch.id, financialYear) : 0;
            final int maxK = kvCh > kvFin ? kvCh : kvFin;
            final int baseV = ch.version > maxK ? ch.version : maxK;
            unmarkDeletedId(ch.id, referenceNo: ch.internalNo, fy: financialYear);
            if (c2.isNotEmpty) unmarkDeletedId(c2, preserveCase: true, fy: financialYear);
            if (c3.isNotEmpty) unmarkDeletedId(c3, preserveCase: true, fy: financialYear);
            if (chFy != financialYear) {
              unmarkDeletedId(ch.id, referenceNo: ch.internalNo, fy: chFy);
              if (c2.isNotEmpty) unmarkDeletedId(c2, preserveCase: true, fy: chFy);
              if (c3.isNotEmpty) unmarkDeletedId(c3, preserveCase: true, fy: chFy);
            }
            D1SalesLedgerService.unmarkPermanentlyDeleted(ch.id, ch.billNo, ch.internalNo, financialYear);
            D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(ch.id, ch.partyId, ch.billNo, ch.internalNo, financialYear);
            if (chFy != financialYear) {
              D1SalesLedgerService.unmarkPermanentlyDeleted(ch.id, ch.billNo, ch.internalNo, chFy);
              D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(ch.id, ch.partyId, ch.billNo, ch.internalNo, chFy);
            }
            ch.status = "Pending";
            ch.clearBilledMeta();
            ch.version = (baseV < 1 ? 1 : baseV) + 1;
            ch.updatedAt = revTs;
            D1SalesLedgerService.recordPurchaseKnownVersion(ch.id, ch.partyId, ch.billNo, ch.version, ch.internalNo, chFy);
            if (chFy != financialYear) {
              D1SalesLedgerService.recordPurchaseKnownVersion(ch.id, ch.partyId, ch.billNo, ch.version, ch.internalNo, financialYear);
            }
            revertedChIds.add(ch.id);
            revertedUnmarkedIds.add(ch.id);
            if (ch.internalNo.isNotEmpty) revertedUnmarkedIds.add(ch.internalNo);
            if (c2.isNotEmpty) revertedUnmarkedIds.add(c2);
            if (c3.isNotEmpty) revertedUnmarkedIds.add(c3);
            PurchaseChallanSyncModule.onPurchaseChallanSaved(ch, activeStoreToken);
            trackPendingD1Write(
              D1SalesLedgerService.onPurchaseChallanSaved(
                ch,
                activeStoreToken,
                isUpdate: true,
                clientSource: "WEB_PORTAL",
                fy: chFy,
              ),
            );
            propagateChallanStatusAcrossVault(
              challanId: ch.id,
              newStatus: "Pending",
              isPurchase: true,
              customVersion: ch.version,
              customUpdatedAt: revTs,
              clearBilledMeta: true,
            );
          }
        }
      }
      PurchaseSyncModule.onPurchaseDeleted(p, activeStoreToken);
      trackPendingD1Write(
        D1SalesLedgerService.onPurchaseDeleted(
          realId,
          targetPartyId,
          targetBillNo,
          targetIntNo,
          activeStoreToken,
          clientSource: "WEB_PORTAL",
          linkedChallanIds: {...p.linkedChallanIds, ...revertedChIds}.toList(),
          fy: financialYear,
        ),
      );
    } catch (_) {}

    final int delTime = DateTime.now().millisecondsSinceEpoch;
    // 🛡️ COMPOSITE TOMBSTONE KEYS: NEVER naked targetBillNo alone! Case-preserving for composite keys!
    final scopedIntNo = targetIntNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(targetIntNo, financialYear) : "";
    final scopedComp2 = compKey2.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(compKey2, financialYear, true) : "";
    final scopedComp3 = compKey3.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(compKey3, financialYear, true) : "";
    final List<String> delKeys = [
      realId,
      if (scopedIntNo.isNotEmpty) scopedIntNo,
      if (scopedComp2.isNotEmpty) scopedComp2,
      if (scopedComp3.isNotEmpty) scopedComp3,
    ];

    for (var k in delKeys) {
      localTombstoneRegistry[k] = delTime;
      deletedRecordIds.add(k);
      unmarkedRecordIds.remove(k);
      if (!k.contains('_')) {
        localTombstoneRegistry[k.toUpperCase()] = delTime;
        deletedRecordIds.add(k.toUpperCase());
        unmarkedRecordIds.remove(k.toUpperCase());
      }
    }
    _saveLocalTombstones();
    purchases.removeWhere((p) => 
      p.id == realId || 
      (targetIntNo.isNotEmpty && p.internalNo.trim().toUpperCase() == targetIntNo) ||
      (targetBillNo.isNotEmpty && targetPartyId.isNotEmpty &&
       p.billNo.trim() == targetBillNo && p.partyId.trim().toUpperCase() == targetPartyId)
    );
    rebuildInventory();
    _snapshotActiveFyToVault();
    if (revertedUnmarkedIds.isNotEmpty && availableFinancialYears.length > 1) {
      _cascadeWebFyVaultFrom(earliestCascadeFy);
    }
    notifyListeners();
    _autoSyncService.triggerAutoSync(
      action: 'DELETE_PURCHASE',
      entityId: realId,
      deletedIds: delKeys,
      unmarkedIds: revertedUnmarkedIds,
      fy: financialYear,
    );
  }

  void addVoucherAndSync(Voucher v) {
    final String cleanVNo = v.voucherNo.trim().toUpperCase();
    unmarkDeletedId(v.id, referenceNo: cleanVNo);
    D1SalesLedgerService.unmarkPermanentlyDeleted(v.id, cleanVNo);

    final int existingIdx = vouchers.indexWhere((old) =>
      old.id == v.id || (cleanVNo.isNotEmpty && old.voucherNo.trim().toUpperCase() == cleanVNo)
    );
    int maxVer = v.version;
    if (existingIdx != -1 && vouchers[existingIdx].version >= maxVer) {
      maxVer = vouchers[existingIdx].version + 1;
    }
    final int knownVer = D1SalesLedgerService.getKnownVersion(v.id, cleanVNo, "", financialYear);
    if (knownVer >= maxVer) {
      maxVer = knownVer + 1;
    }
    v.version = maxVer;
    v.updatedAt = DateTime.now().millisecondsSinceEpoch;
    v.isDeleted = 0;
    D1SalesLedgerService.recordKnownVersion(v.id, cleanVNo, v.version, financialYear);

    if (existingIdx == -1) {
      v.date = WebFyDateRangeHelper.ensureDateInActiveFy(v.date, financialYear);
    }
    vouchers.removeWhere((old) =>
      old.id == v.id || (cleanVNo.isNotEmpty && old.voucherNo.trim().toUpperCase() == cleanVNo)
    );
    vouchers.add(v);
    _snapshotActiveFyToVault();
    notifyListeners();

    WebVoucherD1SyncService.onVoucherSaved(v, activeStoreToken, clientSource: "WEB_PORTAL");
    _autoSyncService.triggerAutoSync(
      action: 'VOUCHER_SAVED',
      entityId: v.id,
      unmarkedIds: [v.id, if (cleanVNo.isNotEmpty) cleanVNo],
    );
  }

  void deleteVoucher(String voucherId) {
    String realId = voucherId;
    String vNo = "";
    try {
      final targetV = vouchers.firstWhere((item) => item.id == voucherId || item.voucherNo == voucherId);
      realId = targetV.id;
      vNo = targetV.voucherNo.trim().toUpperCase();
      WebVoucherD1SyncService.onVoucherDeleted(targetV, activeStoreToken, clientSource: "WEB_PORTAL");
    } catch (_) {
      D1SalesLedgerService.markPermanentlyDeleted(voucherId);
    }
    final int delTime = DateTime.now().millisecondsSinceEpoch;
    final scopedVNo = vNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(vNo, financialYear) : "";
    final List<String> delKeys = [
      realId,
      if (voucherId != realId) voucherId,
      if (scopedVNo.isNotEmpty) scopedVNo,
    ];
    for (var k in delKeys) {
      localTombstoneRegistry[k] = delTime;
      localTombstoneRegistry[k.toUpperCase()] = delTime;
      deletedRecordIds.add(k);
      deletedRecordIds.add(k.toUpperCase());
      unmarkedRecordIds.remove(k);
      unmarkedRecordIds.remove(k.toUpperCase());
    }
    _saveLocalTombstones();
    vouchers.removeWhere((item) =>
      item.id == realId ||
      item.id == voucherId ||
      (vNo.isNotEmpty && item.voucherNo.trim().toUpperCase() == vNo)
    );
    _snapshotActiveFyToVault();
    notifyListeners();
    pushUpdatedDataToCloud();
    _autoSyncService.triggerAutoSync(
      action: 'DELETE_VOUCHER',
      entityId: realId,
      deletedIds: delKeys,
      fy: financialYear,
    );
  }

  /// 🛡️ CROSS-FY CHALLAN STATUS PROPAGATOR (Web fyVault):
  /// When a Carry-Forward challan is Billed or reverted to Pending in the active FY,
  /// this helper updates the existing copy with the same immutable UUID across all non-active FYs
  /// in fyVault without creating any new records or resurrecting deleted ones.
  void propagateChallanStatusAcrossVault({
    required String challanId,
    required String newStatus,
    required bool isPurchase,
    int? customVersion,
    int? customUpdatedAt,
    String? billedInFy,
    String? billedInvoiceId,
    String? billedInvoiceNo,
    String? billedDate,
    bool clearBilledMeta = false,
  }) {
    if (challanId.trim().isEmpty || fyVault.isEmpty) return;
    final String cleanTargetId = challanId.trim();
    final String fileName = isPurchase ? 'p_challan.json' : 's_challan.json';
    final int nowMs = customUpdatedAt ?? DateTime.now().millisecondsSinceEpoch;

    for (final vaultFy in fyVault.keys) {
      if (vaultFy == financialYear) continue; // In-memory active year is handled directly
      final targetFiles = fyVault[vaultFy];
      if (targetFiles == null || !targetFiles.containsKey(fileName)) continue;
      try {
        final raw = jsonDecode(targetFiles[fileName]!);
        if (raw is! List) continue;
        bool modified = false;
        final updatedList = raw.map((item) {
          if (item is Map && (item['id'] ?? '').toString().trim() == cleanTargetId) {
            final String itemOfy = (item['originalFy'] ?? item['original_fy'] ?? '').toString().trim();
            if (itemOfy.isNotEmpty && compareFyStrings(vaultFy, itemOfy) < 0) {
              return item; // 🛡️ Never propagate into an FY older than challan origin
            }
            if ((item['isDeleted'] ?? 0) != 1) {
              final int destVer = int.tryParse((item['version'] ?? 1).toString()) ?? 1;
              final int destTs = int.tryParse((item['updatedAt'] ?? 0).toString()) ?? 0;
              final int targetVer = customVersion ?? (destVer + 1);
              if (destVer > targetVer || (destVer == targetVer && destTs >= nowMs)) {
                return item;
              }
              item['status'] = newStatus;
              item['version'] = targetVer;
              item['updatedAt'] = nowMs;
              if (clearBilledMeta) {
                item['billedInFy'] = '';
                item['billed_in_fy'] = '';
                item['billedInvoiceId'] = '';
                item['billed_invoice_id'] = '';
                item['billedInvoiceNo'] = '';
                item['billed_invoice_no'] = '';
                item['billedDate'] = '';
                item['billed_date'] = '';
              } else {
                if (billedInFy != null && billedInFy.isNotEmpty) {
                  item['billedInFy'] = billedInFy;
                  item['billed_in_fy'] = billedInFy;
                }
                if (billedInvoiceId != null && billedInvoiceId.isNotEmpty) {
                  item['billedInvoiceId'] = billedInvoiceId;
                  item['billed_invoice_id'] = billedInvoiceId;
                }
                if (billedInvoiceNo != null && billedInvoiceNo.isNotEmpty) {
                  item['billedInvoiceNo'] = billedInvoiceNo;
                  item['billed_invoice_no'] = billedInvoiceNo;
                }
                if (billedDate != null && billedDate.isNotEmpty) {
                  item['billedDate'] = billedDate;
                  item['billed_date'] = billedDate;
                }
              }
              modified = true;
            }
          }
          return item;
        }).toList();
        if (modified) {
          targetFiles[fileName] = jsonEncode(updatedList);
          fyVault[vaultFy] = targetFiles;
          debugPrint("✅ [Web Cross-FY Vault] Propagated challan $cleanTargetId status=$newStatus in $vaultFy");
        }
      } catch (e) {
        debugPrint("⚠ Error propagating challan status in vault $vaultFy: $e");
      }
    }
  }

  /// Read-only status of a challan in FYs strictly newer than [financialYear] inside [fyVault].
  ({String? shiftedFy, String? billedFy}) getForwardChallanStatus(
    String challanId, {
    required bool isPurchase,
  }) {
    final cleanId = challanId.trim();
    if (cleanId.isEmpty || availableFinancialYears.length < 2 || financialYear.trim().isEmpty) {
      return (shiftedFy: null, billedFy: null);
    }
    final String fileName = isPurchase ? 'p_challan.json' : 's_challan.json';
    final List<String> years = WebAppDateLogic.sortFYList(availableFinancialYears);
    final String normCurr = normalizeFyString(financialYear);
    final int currIdx = years.indexWhere((y) => normalizeFyString(y) == normCurr);
    if (currIdx == -1 || currIdx >= years.length - 1) {
      return (shiftedFy: null, billedFy: null);
    }
    String? shiftedFy;
    String? billedFy;
    for (int i = currIdx + 1; i < years.length; i++) {
      final String fy = years[i];
      final files = fyVault[fy];
      if (files == null || files[fileName]?.trim().isNotEmpty != true) continue;
      try {
        final raw = jsonDecode(files[fileName]!);
        if (raw is! List) continue;
        for (final item in raw) {
          if (item is Map && (item['isDeleted'] ?? 0) != 1 && (item['id'] ?? '').toString().trim() == cleanId) {
            shiftedFy ??= fy;
            if ((item['status'] ?? 'Pending').toString().trim() == 'Billed') {
              final rawBilledFy = (item['billedInFy'] ?? item['billed_in_fy'] ?? '').toString().trim();
              final actualBilledFy = rawBilledFy.isNotEmpty ? normalizeFyString(rawBilledFy) : '';
              // 🛡️ FY-ISOLATION: Only tag billedFy if the bill was NOT generated in the current or prior FY.
              final bool billedInPriorOrCurrentFy = actualBilledFy.isNotEmpty && compareFyStrings(actualBilledFy, normCurr) <= 0;
              if (!billedInPriorOrCurrentFy) {
                billedFy = actualBilledFy.isNotEmpty ? actualBilledFy : fy;
              }
            }
          }
        }
      } catch (_) {}
    }
    return (shiftedFy: shiftedFy, billedFy: billedFy);
  }

  /// Resolves the billed invoice number for a challan, checking memory then searching vault bills
  String? getBilledInvoiceNoForChallan(
    String challanId, {
    required bool isPurchase,
    String? forwardFy,
  }) {
    final cleanId = challanId.trim();
    if (cleanId.isEmpty) return null;
    if (isPurchase) {
      for (final c in purchaseChallans) {
        if (c.id.trim() == cleanId && c.billedInvoiceNo.trim().isNotEmpty) {
          return c.billedInvoiceNo.trim();
        }
      }
    } else {
      for (final c in saleChallans) {
        if (c.id.trim() == cleanId && c.billedInvoiceNo.trim().isNotEmpty) {
          return c.billedInvoiceNo.trim();
        }
      }
    }
    final String targetFy = forwardFy ?? financialYear;
    final files = fyVault[targetFy];
    if (files != null) {
      final String fn = isPurchase ? 'purc.json' : 'sales.json';
      if (files.containsKey(fn) && files[fn] != null) {
        try {
          final raw = jsonDecode(files[fn]!);
          if (raw is List) {
            for (final b in raw) {
              if (b is Map && (b['isDeleted'] ?? 0) != 1) {
                final links = ChallanLinkMatcher.extractLinks(
                  linkedChallanIds: (b['linkedChallanIds'] is List) ? (b['linkedChallanIds'] as List) : const [],
                  items: (b['items'] is List) ? (b['items'] as List) : const [],
                );
                if (links.explicitIds.contains(cleanId.toUpperCase())) {
                  final String bNo = (b['billNo'] ?? b['internalNo'] ?? '').toString().trim();
                  if (bNo.isNotEmpty) return bNo;
                }
              }
            }
          }
        } catch (_) {}
      }
    }
    return null;
  }

  /// 🛡️ CROSS-FY PENDING CHALLAN DELETION PROPAGATOR (Web In-Memory Vault):
  /// Removes Pending carry-forward copies from `fyVault[fy]` for all `fy > sourceFy` and
  /// writes target-FY tombstones so they cannot resurrect. Never removes `"Billed"` copies.
  void propagateChallanDeletionAcrossVault({
    required String challanId,
    required String sourceFy,
    required bool isPurchase,
    List<String> extraTombstoneKeys = const [],
    int? customDeletedAt,
  }) {
    final String cleanId = challanId.trim();
    if (cleanId.isEmpty || availableFinancialYears.length < 2) return;
    final String fileName = isPurchase ? 'p_challan.json' : 's_challan.json';
    final List<String> years = WebAppDateLogic.sortFYList(availableFinancialYears);
    final String normSource = normalizeFyString(sourceFy);
    final int srcIdx = years.indexWhere((y) => normalizeFyString(y) == normSource);
    if (srcIdx == -1 || srcIdx >= years.length - 1) return;
    final int delTs = customDeletedAt ?? DateTime.now().millisecondsSinceEpoch;
    bool tombModified = false;

    for (int i = srcIdx + 1; i < years.length; i++) {
      final String targetFy = years[i];
      // Record ONLY the immutable UUID in targetFy tombstones; never re-scope series numbers
      // (e.g. SCH-1 / WSCH-1 / PCH-1 / WPCH-1) into a newer FY.
      final List<String> fyKeys = <String>[cleanId];
      for (final k in fyKeys) {
        localTombstoneRegistry[k] = delTs;
        deletedRecordIds.add(k);
        unmarkedRecordIds.remove(k);
        if (!k.contains('_')) {
          localTombstoneRegistry[k.toUpperCase()] = delTs;
          deletedRecordIds.add(k.toUpperCase());
          unmarkedRecordIds.remove(k.toUpperCase());
        }
        tombModified = true;
      }
      final targetFiles = fyVault[targetFy];
      if (targetFiles == null || !targetFiles.containsKey(fileName)) continue;
      try {
        final raw = jsonDecode(targetFiles[fileName]!);
        if (raw is! List) continue;
        bool removed = false;
        final List<dynamic> kept = [];
        for (final item in raw) {
          if (item is Map && (item['id'] ?? '').toString().trim() == cleanId) {
            final String st = (item['status'] ?? 'Pending').toString().trim();
            if (st == 'Billed') {
              kept.add(item);
              continue;
            }
            removed = true;
            continue;
          }
          kept.add(item);
        }
        if (removed) {
          targetFiles[fileName] = jsonEncode(kept);
          fyVault[targetFy] = targetFiles;
        }
      } catch (_) {}
    }
    if (tombModified) {
      _saveLocalTombstones();
    }
  }

  void addSaleChallanAndSync(SaleChallan challan) {
    unmarkDeletedId(challan.id, referenceNo: challan.billNo, fy: financialYear);
    D1SalesLedgerService.unmarkPermanentlyDeleted(challan.id, challan.billNo, "", financialYear);

    final cleanBNo = challan.billNo.trim().toUpperCase();
        ProductIntegrityService.ensureLineItemsInProductMaster(
      items: challan.items,
      medicines: medicines,
      storeToken: activeStoreToken,
      onMedicineSaved: (med) {
        MedicineSyncModule.onMedicineSaved(med, activeStoreToken);
      },
      sourceTag: "CHALLAN",
    );
    final bool hasExplicitId = challan.id.trim().isNotEmpty;
    final String normCurrFy = normalizeFyString(financialYear);
    final int existingIdx = saleChallans.indexWhere((c) {
      if (hasExplicitId && c.id.trim().isNotEmpty) {
        return c.id.trim() == challan.id.trim();
      }
      return cleanBNo.isNotEmpty && c.billNo.trim().toUpperCase() == cleanBNo && normalizeFyString(c.effectiveOriginalFy) == normCurrFy;
    });
    final bool isUpdate = existingIdx != -1;
    if (isUpdate && (saleChallans[existingIdx].status == "Billed" || saleChallans[existingIdx].status == "Cancelled")) {
      return;
    }
    if (isUpdate && saleChallans[existingIdx].version >= challan.version) {
      challan.version = saleChallans[existingIdx].version + 1;
    }
    challan.updatedAt = DateTime.now().millisecondsSinceEpoch;
    challan.originalFy = normalizeFyString((existingIdx != -1)
        ? (saleChallans[existingIdx].effectiveOriginalFy.isNotEmpty ? saleChallans[existingIdx].effectiveOriginalFy : normCurrFy)
        : (challan.originalFy.isNotEmpty ? challan.originalFy : normCurrFy));

    if (!isUpdate) {
      challan.date = WebFyDateRangeHelper.ensureDateInActiveFy(challan.date, financialYear);
    }
    if (isUpdate) {
      saleChallans[existingIdx] = challan;
    } else {
      saleChallans.insert(0, challan);
    }
    String scPrefix = "";
    for (int i = 0; i < challan.billNo.length; i++) {
      if (RegExp(r'^[0-9]').hasMatch(challan.billNo.substring(i))) {
        scPrefix = challan.billNo.substring(0, i);
        break;
      }
    }
    if (scPrefix.isNotEmpty) {
      WebPharoahNumberingEngine.recordChallanHwm(
        prefix: scPrefix,
        number: challan.billNo,
        fy: challan.effectiveOriginalFy.isNotEmpty ? challan.effectiveOriginalFy : financialYear,
        env: WebPharoahNumberingEngine.isWebChallanRecord(challan) ? "WEB" : "APP",
        config: appConfig,
        companyID: activeStoreToken,
      );
    }
    SaleChallanSyncModule.onSaleChallanSaved(challan, activeStoreToken);
    final String scEffFy = challan.effectiveOriginalFy.isNotEmpty ? challan.effectiveOriginalFy : financialYear;
    final String scEnv = WebPharoahNumberingEngine.isWebChallanRecord(challan) ? "WEB" : "APP";
    trackPendingD1Write(
      D1SalesLedgerService.onSaleChallanSaved(
        challan,
        activeStoreToken,
        isUpdate: isUpdate,
        clientSource: "WEB_PORTAL",
        fy: scEffFy,
        onServerSeq: (s) {
          if (scPrefix.isNotEmpty) {
            WebPharoahNumberingEngine.updateChallanHwmServerSeq(
              companyID: activeStoreToken,
              fy: scEffFy,
              normType: "SALE_CHALLAN",
              env: scEnv,
              prefix: scPrefix,
              serverSeq: s,
              config: appConfig,
            );
            SettingsSyncModule.onConfigSaved(appConfig, activeStoreToken, fy: scEffFy);
            _snapshotActiveFyToVault();
          }
        },
      ),
    );

    for (var item in challan.items) {
      String resolvedKey = item.medicineID;
      try {
        final med = medicines.firstWhere((m) => m.id == item.medicineID);
        resolvedKey = med.identityKey;
      } catch (_) {}

      registerBatchActivity(
        productKey: resolvedKey,
        batchNo: item.batch,
        exp: item.exp,
        packing: item.packing,
        mrp: item.mrp,
        rate: item.rate,
        rateA: item.appliedRateType == "A" ? item.rate : 0.0,
        rateB: item.appliedRateType == "B" ? item.rate : 0.0,
        rateC: item.appliedRateType == "C" ? item.rate : 0.0,
        rateCFormula: item.rateCFormula,
        appliedRateType: item.appliedRateType,
        isPurchaseRate: false,
      );
    }
    rebuildInventory();
    _snapshotActiveFyToVault();
    if (isUpdate && availableFinancialYears.length > 1) {
      final years = WebAppDateLogic.sortFYList(availableFinancialYears);
      if (years.isNotEmpty && normCurrFy != normalizeFyString(years.last)) {
        _cascadeWebFyVaultFrom(financialYear);
      }
    }
    notifyListeners();

    _autoSyncService.triggerAutoSync(
      action: 'DATA_SAVED',
      entityId: challan.id,
      unmarkedIds: [
        challan.id,
        if (challan.billNo.isNotEmpty) challan.billNo,
      ],
      fy: financialYear,
    );
  }

  bool addPurchaseChallanAndSync(PurchaseChallan challan) {
    final cleanINo = challan.internalNo.trim().toUpperCase();
    final bool hasExplicitId = challan.id.trim().isNotEmpty;
    final String normCurrFy = normalizeFyString(financialYear);
    final int existingIdx = purchaseChallans.indexWhere((c) {
      if (hasExplicitId && c.id.trim().isNotEmpty) {
        return c.id.trim() == challan.id.trim();
      }
      return cleanINo.isNotEmpty && c.internalNo.trim().toUpperCase() == cleanINo && normalizeFyString(c.effectiveOriginalFy) == normCurrFy;
    });
    final bool isUpdate = existingIdx != -1;
    if (isUpdate && (purchaseChallans[existingIdx].status == "Billed" || purchaseChallans[existingIdx].status == "Cancelled")) {
      return false;
    }
    final String existingOfy = normalizeFyString(isUpdate
        ? (purchaseChallans[existingIdx].effectiveOriginalFy.isNotEmpty ? purchaseChallans[existingIdx].effectiveOriginalFy : normCurrFy)
        : (challan.originalFy.isNotEmpty ? challan.originalFy : normCurrFy));
    final PurchaseChallan? dupChallan = findDuplicateSupplierChallan(
      challans: purchaseChallans,
      partyId: challan.partyId,
      partyName: challan.distributorName,
      billNo: challan.billNo,
      excludeId: isUpdate ? purchaseChallans[existingIdx].id : challan.id,
      excludeInternalNo: isUpdate ? purchaseChallans[existingIdx].internalNo : challan.internalNo,
      targetFy: existingOfy,
    );
    if (dupChallan != null) return false;

    final compKey = PurchaseChallanSyncModule.makeCompositeKey(challan.partyId, challan.billNo, challan.internalNo);
    final compKey2 = (challan.partyId.trim().isNotEmpty && challan.billNo.trim().isNotEmpty)
        ? "${challan.partyId.trim().toUpperCase()}_${challan.billNo.trim()}"
        : "";
    unmarkDeletedId(challan.id, referenceNo: challan.internalNo, fy: financialYear);
    if (compKey.isNotEmpty) unmarkDeletedId(compKey, preserveCase: true, fy: financialYear);
    if (compKey2.isNotEmpty) unmarkDeletedId(compKey2, preserveCase: true, fy: financialYear);
    D1SalesLedgerService.unmarkPurchaseChallanPermanentlyDeleted(challan.id, challan.partyId, challan.billNo, challan.internalNo, existingOfy);

        ProductIntegrityService.ensurePurchaseItemsInProductMaster(
      items: challan.items,
      medicines: medicines,
      storeToken: activeStoreToken,
      onMedicineSaved: (med) {
        MedicineSyncModule.onMedicineSaved(med, activeStoreToken);
      },
      sourceTag: "PURCHASE_CHALLAN",
    );
    if (isUpdate && purchaseChallans[existingIdx].version >= challan.version) {
      challan.version = purchaseChallans[existingIdx].version + 1;
    }
    challan.updatedAt = DateTime.now().millisecondsSinceEpoch;
    challan.originalFy = existingOfy;

    if (!isUpdate) {
      challan.date = WebFyDateRangeHelper.ensureDateInActiveFy(challan.date, financialYear);
    }
    if (isUpdate) {
      purchaseChallans[existingIdx] = challan;
    } else {
      purchaseChallans.insert(0, challan);
    }
    String pcPrefix = "";
    for (int i = 0; i < challan.internalNo.length; i++) {
      if (RegExp(r'^[0-9]').hasMatch(challan.internalNo.substring(i))) {
        pcPrefix = challan.internalNo.substring(0, i);
        break;
      }
    }
    if (pcPrefix.isNotEmpty) {
      WebPharoahNumberingEngine.recordChallanHwm(
        prefix: pcPrefix,
        number: challan.internalNo,
        fy: challan.effectiveOriginalFy.isNotEmpty ? challan.effectiveOriginalFy : financialYear,
        env: WebPharoahNumberingEngine.isWebChallanRecord(challan) ? "WEB" : "APP",
        config: appConfig,
        companyID: activeStoreToken,
      );
    }
    PurchaseChallanSyncModule.onPurchaseChallanSaved(challan, activeStoreToken);
    final String pcEffFy = challan.effectiveOriginalFy.isNotEmpty ? challan.effectiveOriginalFy : financialYear;
    final String pcEnv = WebPharoahNumberingEngine.isWebChallanRecord(challan) ? "WEB" : "APP";
    trackPendingD1Write(
      D1SalesLedgerService.onPurchaseChallanSaved(
        challan,
        activeStoreToken,
        isUpdate: isUpdate,
        clientSource: "WEB_PORTAL",
        fy: pcEffFy,
        onServerSeq: (s) {
          if (pcPrefix.isNotEmpty) {
            WebPharoahNumberingEngine.updateChallanHwmServerSeq(
              companyID: activeStoreToken,
              fy: pcEffFy,
              normType: "PURCHASE_CHALLAN",
              env: pcEnv,
              prefix: pcPrefix,
              serverSeq: s,
              config: appConfig,
            );
            SettingsSyncModule.onConfigSaved(appConfig, activeStoreToken, fy: pcEffFy);
            _snapshotActiveFyToVault();
          }
        },
      ),
    );

    for (var item in challan.items) {
      String resolvedKey = item.medicineID;
      try {
        final med = medicines.firstWhere((m) => m.id == item.medicineID);
        resolvedKey = med.identityKey;
        med.purRate = item.purchaseRate;
        if (item.mrp > 0) med.mrp = item.mrp;
        if (item.rateA > 0) med.rateA = item.rateA;
        if (item.rateB > 0) med.rateB = item.rateB;
        if (item.rateC > 0) med.rateC = item.rateC;
        updateMedicine(med);
      } catch (_) {}

      registerBatchActivity(
        productKey: resolvedKey,
        batchNo: item.batch,
        exp: item.exp,
        packing: item.packing,
        mrp: item.mrp,
        rate: item.purchaseRate,
        rateA: item.rateA,
        rateB: item.rateB,
        rateC: item.rateC,
        rateCFormula: item.rateCFormula,
        appliedRateType: item.appliedRateType,
      );
    }
    rebuildInventory();
    _snapshotActiveFyToVault();
    if (isUpdate && availableFinancialYears.length > 1) {
      final years = WebAppDateLogic.sortFYList(availableFinancialYears);
      if (years.isNotEmpty && normCurrFy != normalizeFyString(years.last)) {
        _cascadeWebFyVaultFrom(financialYear);
      }
    }
    notifyListeners();

    _autoSyncService.triggerAutoSync(
      action: 'DATA_SAVED',
      entityId: challan.id,
      unmarkedIds: [
        challan.id,
        if (challan.internalNo.isNotEmpty) challan.internalNo,
        if (compKey2.isNotEmpty) compKey2,
        if (compKey.isNotEmpty) compKey,
      ],
      fy: financialYear,
    );
    return true;
  }

  /// Checks whether a Sale Challan is eligible for permanent deletion (Last-Eligible-Draft / Cancelled-Tail Gate).
  /// Middle challans must be cancelled instead of deleted to protect audit trail and monotonic numbering.
  bool canDeleteSaleChallan(String challanId) {
    SaleChallan? targetC;
    try {
      targetC = saleChallans.firstWhere((item) => item.id == challanId || item.billNo == challanId);
    } catch (_) {}
    if (targetC == null) return false;
    // 🛡️ Tail Rule: Both Pending and Cancelled challans are eligible if they are the tail of the series!
    if (targetC.status != "Pending" && targetC.status != "Cancelled") return false;
    if (targetC.isSigned || targetC.sigHistory.isNotEmpty) return false;
    final fwd = getForwardChallanStatus(targetC.id, isPurchase: false);
    if (fwd.billedFy != null) return false;

    // Check active sales for links
    for (final s in sales) {
      if (s.isDeleted == 1) continue;
      if (s.linkedChallanIds.contains(targetC.id)) return false;
      for (final it in s.items) {
        if (it.sourceChallanId == targetC.id) return false;
      }
    }

    final String cFy = normalizeFyString(targetC.effectiveOriginalFy.isNotEmpty ? targetC.effectiveOriginalFy : financialYear);
    final parsed = AppConfig.parseSeriesNumber(targetC.billNo);
    if (parsed.prefix.isEmpty || parsed.number == null) return true;
    final String prefix = parsed.prefix;
    final int cNum = parsed.number!;

    final bool cIsWeb = WebPharoahNumberingEngine.isWebChallanRecord(targetC);
    final String cEnv = cIsWeb ? "WEB" : "APP";
    final int hwm = WebPharoahNumberingEngine.getCachedChallanHwm(
      prefix: prefix,
      fy: cFy,
      env: cEnv,
      configHwm: appConfig.challanHwm,
      companyID: activeStoreToken,
      normType: "SALE_CHALLAN",
    );
    if (hwm > cNum) return false;

    for (final other in saleChallans) {
      if (other.id == targetC.id || other.isDeleted == 1) continue;
      final oFy = normalizeFyString(other.effectiveOriginalFy.isNotEmpty ? other.effectiveOriginalFy : financialYear);
      if (oFy != cFy) continue;
      if (WebPharoahNumberingEngine.isWebChallanRecord(other) != cIsWeb) continue;
      final oParsed = AppConfig.parseSeriesNumber(other.billNo);
      if (oParsed.prefix.toUpperCase() == prefix.toUpperCase() && oParsed.number != null) {
        if (oParsed.number! > cNum) {
          return false; // Higher number exists in same series: Middle challan cannot be deleted
        }
      }
    }
    return true;
  }

  /// Cancels a Sale Challan preserving its UUID, visible bill number, and audit history (Middle-Challan Cancel)
  bool cancelSaleChallan(String challanId) {
    SaleChallan? targetC;
    try {
      targetC = saleChallans.firstWhere((item) => item.id == challanId || item.billNo == challanId);
    } catch (_) {}
    if (targetC == null) return false;
    if (targetC.status == "Billed") {
      debugPrint("🔒 [Web cancelSaleChallan] Blocked cancel on Billed challan ${targetC.id}");
      return false;
    }
    final fwd = getForwardChallanStatus(targetC.id, isPurchase: false);
    if (fwd.billedFy != null) {
      debugPrint("🔒 [Web cancelSaleChallan] Blocked cancel on challan ${targetC.id} already Billed in ${fwd.billedFy}");
      return false;
    }
    for (final s in sales) {
      if (s.isDeleted == 1) continue;
      if (s.linkedChallanIds.contains(targetC.id)) return false;
      for (final it in s.items) {
        if (it.sourceChallanId == targetC.id) return false;
      }
    }
    if (targetC.status == "Cancelled") return true;

    final String priorStatus = targetC.status;
    targetC.status = "Cancelled";
    targetC.version += 1;
    targetC.updatedAt = DateTime.now().millisecondsSinceEpoch;

    final cId = targetC.id.trim();
    final String cOfy = targetC.effectiveOriginalFy.isNotEmpty ? targetC.effectiveOriginalFy : financialYear;
    final String actor = activeUsername.trim().isNotEmpty ? activeUsername.trim() : "WEB_USER";
    final auditDetails = "Cancelled Sale Challan ${targetC.billNo} (UUID: $cId, priorStatus: $priorStatus) by $actor.";
    addLog("CANCEL_SALE_CHALLAN", auditDetails);

    rebuildInventory();
    SaleChallanSyncModule.onSaleChallanCancelled(targetC, activeStoreToken);
    trackPendingD1Write(
      D1SalesLedgerService.onSaleChallanCancelled(
        targetC,
        activeStoreToken,
        clientSource: "WEB_PORTAL",
        fy: cOfy,
        audit: {
          'id': 'LOG_${DateTime.now().millisecondsSinceEpoch}_$cId',
          'action': 'CANCEL_SALE_CHALLAN',
          'details': auditDetails,
          'time': DateTime.now().toIso8601String(),
        },
      ),
    );
    _snapshotActiveFyToVault();
    notifyListeners();
    _autoSyncService.triggerAutoSync(
      action: 'CANCEL_SALE_CHALLAN',
      entityId: cId,
      fy: financialYear,
    );
    return true;
  }

  /// Checks whether a Purchase Challan is eligible for permanent deletion (Last-Eligible-Draft / Cancelled-Tail Gate).
  bool canDeletePurchaseChallan(String challanId) {
    PurchaseChallan? targetC;
    try {
      targetC = purchaseChallans.firstWhere((item) => item.id == challanId || item.internalNo == challanId || item.billNo == challanId);
    } catch (_) {}
    if (targetC == null) return false;
    // 🛡️ Tail Rule: Both Pending and Cancelled purchase challans are eligible if they are the tail of the series!
    if (targetC.status != "Pending" && targetC.status != "Cancelled") return false;
    final fwd = getForwardChallanStatus(targetC.id, isPurchase: true);
    if (fwd.billedFy != null) return false;

    // Check active purchases for links
    for (final p in purchases) {
      if (p.isDeleted == 1) continue;
      if (p.linkedChallanIds.contains(targetC.id)) return false;
      for (final it in p.items) {
        if (it.sourceChallanId == targetC.id) return false;
      }
    }

    final String cFy = normalizeFyString(targetC.effectiveOriginalFy.isNotEmpty ? targetC.effectiveOriginalFy : financialYear);
    final parsed = AppConfig.parseSeriesNumber(targetC.internalNo);
    if (parsed.prefix.isEmpty || parsed.number == null) return true;
    final String prefix = parsed.prefix;
    final int cNum = parsed.number!;

    final bool cIsWeb = WebPharoahNumberingEngine.isWebChallanRecord(targetC);
    final String cEnv = cIsWeb ? "WEB" : "APP";
    final int hwm = WebPharoahNumberingEngine.getCachedChallanHwm(
      prefix: prefix,
      fy: cFy,
      env: cEnv,
      configHwm: appConfig.challanHwm,
      companyID: activeStoreToken,
      normType: "PURCHASE_CHALLAN",
    );
    if (hwm > cNum) return false;

    for (final other in purchaseChallans) {
      if (other.id == targetC.id || other.isDeleted == 1) continue;
      final oFy = normalizeFyString(other.effectiveOriginalFy.isNotEmpty ? other.effectiveOriginalFy : financialYear);
      if (oFy != cFy) continue;
      if (WebPharoahNumberingEngine.isWebChallanRecord(other) != cIsWeb) continue;
      final oParsed = AppConfig.parseSeriesNumber(other.internalNo);
      if (oParsed.prefix.toUpperCase() == prefix.toUpperCase() && oParsed.number != null) {
        if (oParsed.number! > cNum) {
          return false; // Higher number exists in same series: Middle challan cannot be deleted
        }
      }
    }
    return true;
  }

  /// Cancels a Purchase Challan preserving its UUID, internalNo and audit history
  bool cancelPurchaseChallan(String challanId) {
    PurchaseChallan? targetC;
    try {
      targetC = purchaseChallans.firstWhere((item) => item.id == challanId || item.internalNo == challanId || item.billNo == challanId);
    } catch (_) {}
    if (targetC == null) return false;
    if (targetC.status == "Billed") {
      debugPrint("🔒 [Web cancelPurchaseChallan] Blocked cancel on Billed challan ${targetC.id}");
      return false;
    }
    final fwd = getForwardChallanStatus(targetC.id, isPurchase: true);
    if (fwd.billedFy != null) {
      debugPrint("🔒 [Web cancelPurchaseChallan] Blocked cancel on challan ${targetC.id} already Billed in ${fwd.billedFy}");
      return false;
    }
    for (final p in purchases) {
      if (p.isDeleted == 1) continue;
      if (p.linkedChallanIds.contains(targetC.id)) return false;
      for (final it in p.items) {
        if (it.sourceChallanId == targetC.id) return false;
      }
    }
    if (targetC.status == "Cancelled") return true;

    final String priorStatus = targetC.status;
    targetC.status = "Cancelled";
    targetC.version += 1;
    targetC.updatedAt = DateTime.now().millisecondsSinceEpoch;

    final cId = targetC.id.trim();
    final String cOfy = targetC.effectiveOriginalFy.isNotEmpty ? targetC.effectiveOriginalFy : financialYear;
    final String actor = activeUsername.trim().isNotEmpty ? activeUsername.trim() : "WEB_USER";
    final auditDetails = "Cancelled Purchase Challan ${targetC.internalNo} (UUID: $cId, priorStatus: $priorStatus) by $actor.";
    addLog("CANCEL_PURCHASE_CHALLAN", auditDetails);

    rebuildInventory();
    PurchaseChallanSyncModule.onPurchaseChallanCancelled(targetC, activeStoreToken);
    trackPendingD1Write(
      D1SalesLedgerService.onPurchaseChallanCancelled(
        targetC,
        activeStoreToken,
        clientSource: "WEB_PORTAL",
        fy: cOfy,
        audit: {
          'id': 'LOG_${DateTime.now().millisecondsSinceEpoch}_$cId',
          'action': 'CANCEL_PURCHASE_CHALLAN',
          'details': auditDetails,
          'time': DateTime.now().toIso8601String(),
        },
      ),
    );
    _snapshotActiveFyToVault();
    notifyListeners();
    _autoSyncService.triggerAutoSync(
      action: 'CANCEL_PURCHASE_CHALLAN',
      entityId: cId,
      fy: financialYear,
    );
    return true;
  }

  bool deleteSaleChallan(String challanId) {
    SaleChallan? targetC;
    try {
      targetC = saleChallans.firstWhere((item) => item.id == challanId || item.billNo == challanId);
    } catch (_) {}
    if (targetC != null && !canDeleteSaleChallan(targetC.id)) {
      debugPrint("🔒 [Web deleteSaleChallan] Blocked delete (not last eligible draft) on ${targetC.id}");
      return false;
    }
    if (targetC != null) {
      if (targetC.status == "Billed") {
        debugPrint("🔒 [Web deleteSaleChallan] Blocked delete on Billed challan ${targetC.id}");
        return false;
      }
      final fwd = getForwardChallanStatus(targetC.id, isPurchase: false);
      if (fwd.billedFy != null) {
        debugPrint("🔒 [Web deleteSaleChallan] Blocked delete on challan ${targetC.id} already Billed in ${fwd.billedFy}");
        return false;
      }
    } else if (!saleChallans.any((item) => item.id == challanId)) {
      return false;
    }

    final String cId = (targetC?.id ?? challanId).trim();
    final String bNo = targetC != null ? targetC.billNo.trim().toUpperCase() : "";
    final String cOfy = targetC != null && targetC.effectiveOriginalFy.isNotEmpty ? targetC.effectiveOriginalFy : financialYear;
    final String delEnv = (targetC != null && !WebPharoahNumberingEngine.isWebChallanRecord(targetC)) ? "APP" : "WEB";

    final parsed = AppConfig.parseSeriesNumber(bNo);
    final String scPrefix = parsed.prefix;
    final int? cNum = parsed.number;

    // 🛡️ Compute remainingMax among other non-deleted records
    int remainingMax = 0;
    for (final other in saleChallans) {
      if (other.id == cId || other.isDeleted == 1) continue;
      final oFy = normalizeFyString(other.effectiveOriginalFy.isNotEmpty ? other.effectiveOriginalFy : financialYear);
      if (oFy != cOfy) continue;
      if (WebPharoahNumberingEngine.isWebChallanRecord(other) != (delEnv == "WEB")) continue;
      final oParsed = AppConfig.parseSeriesNumber(other.billNo);
      if (oParsed.prefix.toUpperCase() == scPrefix.toUpperCase() && oParsed.number != null) {
        if (oParsed.number! > remainingMax) remainingMax = oParsed.number!;
      }
    }

    ChallanHwmState? rolledState;
    if (scPrefix.isNotEmpty && cNum != null) {
      rolledState = WebPharoahNumberingEngine.rollbackChallanHwmToTail(
        prefix: scPrefix,
        normType: "SALE_CHALLAN",
        newTail: remainingMax,
        deletedNum: cNum,
        fy: cOfy,
        env: delEnv,
        config: appConfig,
        companyID: activeStoreToken,
        tombUuid: cId.isNotEmpty ? cId : challanId,
      );
      final String cleanComp = activeStoreToken.trim();
      final String suffix = '::${cOfy}::SALE_CHALLAN::${delEnv}::$scPrefix';
      for (final k in appConfig.challanHwm.keys.toList()) {
        if (k.endsWith(suffix)) {
          if (remainingMax > 0) {
            appConfig.challanHwm[k] = remainingMax;
          } else {
            appConfig.challanHwm.remove(k);
          }
        }
      }
      for (final k in appConfig.challanHwmMeta.keys.toList()) {
        if (k.endsWith(suffix) && rolledState != null) {
          appConfig.challanHwmMeta[k] = rolledState.copy();
        }
      }
    }

    final String actor = activeUsername.trim().isNotEmpty ? activeUsername.trim() : "WEB_USER";
    final auditDetails = "Deleted Sale Challan $bNo (UUID: ${cId.isNotEmpty ? cId : challanId}, priorStatus: ${targetC?.status}) by $actor. Series tail rolled back to $remainingMax.";
    addLog("DELETE_SALE_CHALLAN", auditDetails);

    if (targetC != null) {
      SaleChallanSyncModule.onSaleChallanDeleted(targetC, activeStoreToken);
      SettingsSyncModule.onConfigSaved(appConfig, activeStoreToken, fy: cOfy);
    }
    final int delTime = DateTime.now().millisecondsSinceEpoch;
    final scopedBNo = bNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(bNo, cOfy) : "";
    final envBNo = bNo.isNotEmpty ? "${normalizeFyString(cOfy)}::$delEnv::$bNo" : "";
    final scopedCurrBNo = (bNo.isNotEmpty && cOfy != financialYear) ? D1SalesLedgerService.scopeSecondaryKey(bNo, financialYear) : "";
    final List<String> delKeys = [
      cId.isNotEmpty ? cId : challanId,
      if (scopedBNo.isNotEmpty) scopedBNo,
      if (envBNo.isNotEmpty) envBNo,
      if (scopedCurrBNo.isNotEmpty) scopedCurrBNo,
    ];
    for (var k in delKeys) {
      localTombstoneRegistry[k] = delTime;
      localTombstoneRegistry[k.toUpperCase()] = delTime;
      deletedRecordIds.add(k);
      deletedRecordIds.add(k.toUpperCase());
      unmarkedRecordIds.remove(k);
      unmarkedRecordIds.remove(k.toUpperCase());
    }
    D1SalesLedgerService.markSaleChallanPermanentlyDeleted(cId.isNotEmpty ? cId : challanId, bNo, cOfy, delTime);

    final Map<String, dynamic>? hwmRollbackPayload = (rolledState != null && scPrefix.isNotEmpty) ? {
      'key': '${activeStoreToken.trim()}::${cOfy}::SALE_CHALLAN::${delEnv}::$scPrefix',
      ...rolledState.toMap(),
    } : null;
    final Map<String, dynamic> auditPayload = {
      'id': 'LOG_${delTime}_${cId.isNotEmpty ? cId : challanId}',
      'action': 'DELETE_SALE_CHALLAN',
      'details': auditDetails,
      'time': DateTime.now().toIso8601String(),
    };

    trackPendingD1Write(
      D1SalesLedgerService.onSaleChallanDeleted(
        targetC ?? (cId.isNotEmpty ? cId : challanId),
        activeStoreToken,
        billNo: bNo,
        clientSource: "WEB_PORTAL",
        fy: cOfy,
        deletedAtMs: delTime,
        hwmRollback: hwmRollbackPayload,
        audit: auditPayload,
        onServerSeq: (s) {
          if (rolledState != null && s > rolledState.seq) {
            rolledState.seq = s;
          }
          if (scPrefix.isNotEmpty) {
            WebPharoahNumberingEngine.updateChallanHwmServerSeq(
              companyID: activeStoreToken,
              fy: cOfy,
              normType: "SALE_CHALLAN",
              env: delEnv,
              prefix: scPrefix,
              serverSeq: s,
              config: appConfig,
            );
            SettingsSyncModule.onConfigSaved(appConfig, activeStoreToken, fy: cOfy);
            _snapshotActiveFyToVault();
          }
        },
      ),
    );
    _saveLocalTombstones();
    if (cId.isNotEmpty) {
      saleChallans.removeWhere((item) => item.id.trim() == cId);
    } else {
      saleChallans.removeWhere((item) => item.id == challanId || (bNo.isNotEmpty && item.billNo.trim().toUpperCase() == bNo && item.effectiveOriginalFy == cOfy));
    }
    rebuildInventory();
    _snapshotActiveFyToVault();
    propagateChallanDeletionAcrossVault(
      challanId: cId.isNotEmpty ? cId : challanId,
      sourceFy: financialYear,
      isPurchase: false,
      extraTombstoneKeys: [if (bNo.isNotEmpty) bNo],
      customDeletedAt: delTime,
    );
    notifyListeners();
    _autoSyncService.triggerAutoSync(
      action: 'DELETE_SALE_CHALLAN',
      entityId: cId.isNotEmpty ? cId : challanId,
      deletedIds: delKeys,
      fy: financialYear,
    );
    return true;
  }

  bool deletePurchaseChallan(String challanId) {
    PurchaseChallan? targetC;
    try {
      targetC = purchaseChallans.firstWhere((item) => item.id == challanId || item.internalNo == challanId || item.billNo == challanId);
    } catch (_) {}
    if (targetC != null && !canDeletePurchaseChallan(targetC.id)) {
      debugPrint("🔒 [Web deletePurchaseChallan] Blocked delete (not last eligible draft) on ${targetC.id}");
      return false;
    }
    if (targetC != null) {
      if (targetC.status == "Billed") {
        debugPrint("🔒 [Web deletePurchaseChallan] Blocked delete on Billed challan ${targetC.id}");
        return false;
      }
      final fwd = getForwardChallanStatus(targetC.id, isPurchase: true);
      if (fwd.billedFy != null) {
        debugPrint("🔒 [Web deletePurchaseChallan] Blocked delete on challan ${targetC.id} already Billed in ${fwd.billedFy}");
        return false;
      }
    } else if (!purchaseChallans.any((item) => item.id == challanId)) {
      return false;
    }

    final String cId = (targetC?.id ?? challanId).trim();
    final String iNo = targetC != null ? targetC.internalNo.trim().toUpperCase() : "";
    final String bNo = targetC != null ? targetC.billNo.trim() : "";
    final String pId = targetC != null ? targetC.partyId.trim().toUpperCase() : "";
    final String cOfy = targetC != null && targetC.effectiveOriginalFy.isNotEmpty ? targetC.effectiveOriginalFy : financialYear;
    final String delEnv = (targetC != null && !WebPharoahNumberingEngine.isWebChallanRecord(targetC)) ? "APP" : "WEB";
    final String compKey2 = (pId.isNotEmpty && bNo.isNotEmpty) ? "${pId}_$bNo" : "";
    final String compKey = PurchaseChallanSyncModule.makeCompositeKey(pId, bNo, iNo);

    final parsed = AppConfig.parseSeriesNumber(iNo);
    final String pcPrefix = parsed.prefix;
    final int? cNum = parsed.number;

    // 🛡️ Compute remainingMax among other non-deleted records
    int remainingMax = 0;
    for (final other in purchaseChallans) {
      if (other.id == cId || other.isDeleted == 1) continue;
      final oFy = normalizeFyString(other.effectiveOriginalFy.isNotEmpty ? other.effectiveOriginalFy : financialYear);
      if (oFy != cOfy) continue;
      if (WebPharoahNumberingEngine.isWebChallanRecord(other) != (delEnv == "WEB")) continue;
      final oParsed = AppConfig.parseSeriesNumber(other.internalNo);
      if (oParsed.prefix.toUpperCase() == pcPrefix.toUpperCase() && oParsed.number != null) {
        if (oParsed.number! > remainingMax) remainingMax = oParsed.number!;
      }
    }

    ChallanHwmState? rolledState;
    if (pcPrefix.isNotEmpty && cNum != null) {
      rolledState = WebPharoahNumberingEngine.rollbackChallanHwmToTail(
        prefix: pcPrefix,
        normType: "PURCHASE_CHALLAN",
        newTail: remainingMax,
        deletedNum: cNum,
        fy: cOfy,
        env: delEnv,
        config: appConfig,
        companyID: activeStoreToken,
        tombUuid: cId.isNotEmpty ? cId : challanId,
      );
      final String cleanComp = activeStoreToken.trim();
      final String suffix = '::${cOfy}::PURCHASE_CHALLAN::${delEnv}::$pcPrefix';
      for (final k in appConfig.challanHwm.keys.toList()) {
        if (k.endsWith(suffix)) {
          if (remainingMax > 0) {
            appConfig.challanHwm[k] = remainingMax;
          } else {
            appConfig.challanHwm.remove(k);
          }
        }
      }
      for (final k in appConfig.challanHwmMeta.keys.toList()) {
        if (k.endsWith(suffix) && rolledState != null) {
          appConfig.challanHwmMeta[k] = rolledState.copy();
        }
      }
    }

    final String actor = activeUsername.trim().isNotEmpty ? activeUsername.trim() : "WEB_USER";
    final auditDetails = "Deleted Purchase Challan $iNo (UUID: ${cId.isNotEmpty ? cId : challanId}, priorStatus: ${targetC?.status}) by $actor. Series tail rolled back to $remainingMax.";
    addLog("DELETE_PURCHASE_CHALLAN", auditDetails);

    if (targetC != null) {
      PurchaseChallanSyncModule.onPurchaseChallanDeleted(targetC, activeStoreToken);
      SettingsSyncModule.onConfigSaved(appConfig, activeStoreToken, fy: cOfy);
    }
    final int delTime = DateTime.now().millisecondsSinceEpoch;
    D1SalesLedgerService.markPurchasePermanentlyDeleted(cId.isNotEmpty ? cId : challanId, pId, bNo, iNo, cOfy, delTime);

    final Map<String, dynamic>? hwmRollbackPayload = (rolledState != null && pcPrefix.isNotEmpty) ? {
      'key': '${activeStoreToken.trim()}::${cOfy}::PURCHASE_CHALLAN::${delEnv}::$pcPrefix',
      ...rolledState.toMap(),
    } : null;
    final Map<String, dynamic> auditPayload = {
      'id': 'LOG_${delTime}_${cId.isNotEmpty ? cId : challanId}',
      'action': 'DELETE_PURCHASE_CHALLAN',
      'details': auditDetails,
      'time': DateTime.now().toIso8601String(),
    };

    trackPendingD1Write(
      D1SalesLedgerService.onPurchaseChallanDeleted(
        targetC ?? (cId.isNotEmpty ? cId : challanId),
        activeStoreToken,
        partyId: pId,
        billNo: bNo,
        internalNo: iNo,
        clientSource: "WEB_PORTAL",
        fy: cOfy,
        deletedAtMs: delTime,
        hwmRollback: hwmRollbackPayload,
        audit: auditPayload,
        onServerSeq: (s) {
          if (rolledState != null && s > rolledState.seq) {
            rolledState.seq = s;
          }
          if (pcPrefix.isNotEmpty) {
            WebPharoahNumberingEngine.updateChallanHwmServerSeq(
              companyID: activeStoreToken,
              fy: cOfy,
              normType: "PURCHASE_CHALLAN",
              env: delEnv,
              prefix: pcPrefix,
              serverSeq: s,
              config: appConfig,
            );
            SettingsSyncModule.onConfigSaved(appConfig, activeStoreToken, fy: cOfy);
            _snapshotActiveFyToVault();
          }
        },
      ),
    );
    final scopedINo = iNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(iNo, cOfy) : "";
    final envINo = iNo.isNotEmpty ? "${normalizeFyString(cOfy)}::$delEnv::$iNo" : "";
    final scopedComp2 = compKey2.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(compKey2, cOfy, true) : "";
    final scopedComp = compKey.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(compKey, cOfy, true) : "";
    final List<String> delKeys = [
      cId.isNotEmpty ? cId : challanId,
      if (scopedINo.isNotEmpty) scopedINo,
      if (envINo.isNotEmpty) envINo,
      if (scopedComp2.isNotEmpty) scopedComp2,
      if (scopedComp.isNotEmpty) scopedComp,
    ];
    for (var k in delKeys) {
      localTombstoneRegistry[k] = delTime;
      deletedRecordIds.add(k);
      unmarkedRecordIds.remove(k);
      if (!k.contains('_')) {
        localTombstoneRegistry[k.toUpperCase()] = delTime;
        deletedRecordIds.add(k.toUpperCase());
        unmarkedRecordIds.remove(k.toUpperCase());
      }
    }
    _saveLocalTombstones();
    if (cId.isNotEmpty) {
      purchaseChallans.removeWhere((item) => item.id.trim() == cId);
    } else {
      purchaseChallans.removeWhere((item) =>
        item.id == challanId ||
        (item.effectiveOriginalFy == cOfy &&
         ((iNo.isNotEmpty && item.internalNo.trim().toUpperCase() == iNo) ||
          (pId.isNotEmpty && bNo.isNotEmpty && item.partyId.trim().toUpperCase() == pId && item.billNo.trim() == bNo)))
      );
    }
    rebuildInventory();
    _snapshotActiveFyToVault();
    propagateChallanDeletionAcrossVault(
      challanId: cId.isNotEmpty ? cId : challanId,
      sourceFy: financialYear,
      isPurchase: true,
      extraTombstoneKeys: [
        if (iNo.isNotEmpty) iNo,
        if (compKey2.isNotEmpty) compKey2,
        if (compKey.isNotEmpty) compKey,
      ],
      customDeletedAt: delTime,
    );
    notifyListeners();
    _autoSyncService.triggerAutoSync(
      action: 'DELETE_PURCHASE_CHALLAN',
      entityId: cId.isNotEmpty ? cId : challanId,
      deletedIds: delKeys,
      fy: financialYear,
    );
    return true;
  }
  void addSaleReturnAndSync(SaleReturn ret) {
    unmarkDeletedId(ret.id, referenceNo: ret.billNo);
    D1SalesLedgerService.unmarkPermanentlyDeleted(ret.id, ret.billNo);

    final cleanBNo = ret.billNo.trim().toUpperCase();
    final int existingIdx = saleReturns.indexWhere((r) =>
      r.id == ret.id ||
      (cleanBNo.isNotEmpty && r.billNo.trim().toUpperCase() == cleanBNo)
    );
    final bool isUpdate = existingIdx != -1;
    if (isUpdate && saleReturns[existingIdx].version >= ret.version) {
      ret.version = saleReturns[existingIdx].version + 1;
    }
    ret.updatedAt = DateTime.now().millisecondsSinceEpoch;

    if (!isUpdate) {
      ret.date = WebFyDateRangeHelper.ensureDateInActiveFy(ret.date, financialYear);
    }
    if (isUpdate) {
      saleReturns[existingIdx] = ret;
    } else {
      saleReturns.insert(0, ret);
    }
    CreditNoteSyncModule.onCreditNoteSaved(ret, activeStoreToken);
    D1SalesLedgerService.onSaleReturnSaved(ret, activeStoreToken, isUpdate: isUpdate, clientSource: "WEB_PORTAL", fyOverride: financialYear);

    for (var item in ret.items) {
      String resolvedKey = item.medicineID;
      try {
        final med = medicines.firstWhere((m) => m.id == item.medicineID);
        resolvedKey = med.identityKey;
      } catch (_) {}

      registerBatchActivity(
        productKey: resolvedKey,
        batchNo: item.batch,
        exp: item.exp,
        packing: item.packing,
        mrp: item.mrp,
        rate: item.rate,
        rateA: item.appliedRateType == "A" ? item.rate : 0.0,
        rateB: item.appliedRateType == "B" ? item.rate : 0.0,
        rateC: item.appliedRateType == "C" ? item.rate : 0.0,
        rateCFormula: item.rateCFormula,
        appliedRateType: item.appliedRateType,
        isPurchaseRate: false,
      );
    }
    rebuildInventory();
    _snapshotActiveFyToVault();
    notifyListeners();

    _autoSyncService.triggerAutoSync(
      action: 'DATA_SAVED',
      entityId: ret.id,
      unmarkedIds: [
        ret.id,
        if (ret.billNo.isNotEmpty) ret.billNo,
      ],
    );
  }

  void addPurchaseReturnAndSync(PurchaseReturn ret) {
    unmarkDeletedId(ret.id, referenceNo: ret.billNo);
    D1SalesLedgerService.unmarkPermanentlyDeleted(ret.id, ret.billNo);

    final cleanBNo = ret.billNo.trim().toUpperCase();
    final int existingIdx = purchaseReturns.indexWhere((r) =>
      r.id == ret.id ||
      (cleanBNo.isNotEmpty && r.billNo.trim().toUpperCase() == cleanBNo)
    );
    final bool isUpdate = existingIdx != -1;
    if (isUpdate && purchaseReturns[existingIdx].version >= ret.version) {
      ret.version = purchaseReturns[existingIdx].version + 1;
    }
    ret.updatedAt = DateTime.now().millisecondsSinceEpoch;

    if (!isUpdate) {
      ret.date = WebFyDateRangeHelper.ensureDateInActiveFy(ret.date, financialYear);
    }
    if (isUpdate) {
      purchaseReturns[existingIdx] = ret;
    } else {
      purchaseReturns.insert(0, ret);
    }
    DebitNoteSyncModule.onDebitNoteSaved(ret, activeStoreToken);
    D1SalesLedgerService.onPurchaseReturnSaved(ret, activeStoreToken, isUpdate: isUpdate, clientSource: "WEB_PORTAL", fyOverride: financialYear);

    for (var item in ret.items) {
      String resolvedKey = item.medicineID;
      try {
        final med = medicines.firstWhere((m) => m.id == item.medicineID);
        resolvedKey = med.identityKey;
      } catch (_) {}

      registerBatchActivity(
        productKey: resolvedKey,
        batchNo: item.batch,
        exp: item.exp,
        packing: item.packing,
        mrp: item.mrp,
        rate: item.purchaseRate,
        rateA: item.rateA,
        rateB: item.rateB,
        rateC: item.rateC,
        rateCFormula: item.rateCFormula,
        appliedRateType: item.appliedRateType,
      );
    }
    rebuildInventory();
    _snapshotActiveFyToVault();
    notifyListeners();

    _autoSyncService.triggerAutoSync(
      action: 'DATA_SAVED',
      entityId: ret.id,
      unmarkedIds: [
        ret.id,
        if (ret.billNo.isNotEmpty) ret.billNo,
      ],
    );
  }

  void cancelReturn(String returnId, bool isSaleReturn) {
    final nowTs = DateTime.now().millisecondsSinceEpoch;
    if (isSaleReturn) {
      int i = saleReturns.indexWhere((r) => r.id == returnId || r.billNo == returnId);
      if (i == -1) return;
      final ret = saleReturns[i];
      if (ret.status == "Cancelled") return;
      ret.status = "Cancelled";
      ret.version += 1;
      ret.updatedAt = nowTs;
      rebuildInventory();
      _snapshotActiveFyToVault();
      notifyListeners();
      CreditNoteSyncModule.onCreditNoteSaved(ret, activeStoreToken);
      D1SalesLedgerService.onSaleReturnSaved(
        ret,
        activeStoreToken,
        isUpdate: true,
        clientSource: "WEB_PORTAL",
        fyOverride: financialYear,
      );
      _autoSyncService.triggerAutoSync(
        action: 'SALE_RETURN_SAVED',
        entityId: ret.id,
        fy: financialYear,
      );
    } else {
      int i = purchaseReturns.indexWhere((r) => r.id == returnId || r.billNo == returnId);
      if (i == -1) return;
      final ret = purchaseReturns[i];
      if (ret.status == "Cancelled") return;
      ret.status = "Cancelled";
      ret.version += 1;
      ret.updatedAt = nowTs;
      rebuildInventory();
      _snapshotActiveFyToVault();
      notifyListeners();
      DebitNoteSyncModule.onDebitNoteSaved(ret, activeStoreToken);
      D1SalesLedgerService.onPurchaseReturnSaved(
        ret,
        activeStoreToken,
        isUpdate: true,
        clientSource: "WEB_PORTAL",
        fyOverride: financialYear,
      );
      _autoSyncService.triggerAutoSync(
        action: 'PURCHASE_RETURN_SAVED',
        entityId: ret.id,
        fy: financialYear,
      );
    }
  }

  void deleteSaleReturn(String returnId) {
    String bNo = "";
    try {
      final targetR = saleReturns.firstWhere((item) => item.id == returnId || item.billNo == returnId);
      bNo = targetR.billNo.trim().toUpperCase();
      CreditNoteSyncModule.onCreditNoteDeleted(targetR, activeStoreToken);
      D1SalesLedgerService.onSaleReturnDeleted(targetR, activeStoreToken);
    } catch (_) {}
    D1SalesLedgerService.markPermanentlyDeleted(returnId, bNo, "", financialYear);
    final int delTime = DateTime.now().millisecondsSinceEpoch;
    final scopedBNo = bNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(bNo, financialYear) : "";
    final List<String> delKeys = [returnId, if (scopedBNo.isNotEmpty) scopedBNo];
    for (var k in delKeys) {
      localTombstoneRegistry[k] = delTime;
      localTombstoneRegistry[k.toUpperCase()] = delTime;
      deletedRecordIds.add(k);
      deletedRecordIds.add(k.toUpperCase());
      unmarkedRecordIds.remove(k);
      unmarkedRecordIds.remove(k.toUpperCase());
    }
    _saveLocalTombstones();
    saleReturns.removeWhere((item) => item.id == returnId || (bNo.isNotEmpty && item.billNo.trim().toUpperCase() == bNo));
    rebuildInventory();
    _snapshotActiveFyToVault();
    notifyListeners();
    _autoSyncService.triggerAutoSync(
      action: 'DELETE_SALE_RETURN',
      entityId: returnId,
      deletedIds: delKeys,
      fy: financialYear,
    );
  }

  void deletePurchaseReturn(String returnId) {
    String bNo = "";
    try {
      final targetR = purchaseReturns.firstWhere((item) => item.id == returnId || item.billNo == returnId);
      bNo = targetR.billNo.trim().toUpperCase();
      DebitNoteSyncModule.onDebitNoteDeleted(targetR, activeStoreToken);
      D1SalesLedgerService.onPurchaseReturnDeleted(targetR, activeStoreToken);
    } catch (_) {}
    D1SalesLedgerService.markPermanentlyDeleted(returnId, bNo, "", financialYear);
    final int delTime = DateTime.now().millisecondsSinceEpoch;
    final scopedBNo = bNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(bNo, financialYear) : "";
    final List<String> delKeys = [returnId, if (scopedBNo.isNotEmpty) scopedBNo];
    for (var k in delKeys) {
      localTombstoneRegistry[k] = delTime;
      localTombstoneRegistry[k.toUpperCase()] = delTime;
      deletedRecordIds.add(k);
      deletedRecordIds.add(k.toUpperCase());
      unmarkedRecordIds.remove(k);
      unmarkedRecordIds.remove(k.toUpperCase());
    }
    _saveLocalTombstones();
    purchaseReturns.removeWhere((item) => item.id == returnId || (bNo.isNotEmpty && item.billNo.trim().toUpperCase() == bNo));
    rebuildInventory();
    _snapshotActiveFyToVault();
    notifyListeners();
    _autoSyncService.triggerAutoSync(
      action: 'DELETE_PURCHASE_RETURN',
      entityId: returnId,
      deletedIds: delKeys,
      fy: financialYear,
    );
  }

  String resolveCompanyName(String idOrName) => MasterCascadeService.resolveCompanyName(idOrName, companies);
  String resolveSaltName(String idOrName) => MasterCascadeService.resolveSaltName(idOrName, salts);

  String getOrCreateCompany(String name) {
    final cleanTarget = CompanySyncModule.cleanString(name);
    if (cleanTarget.isEmpty) return "";
    try {
      return companies.firstWhere((c) =>
          CompanySyncModule.cleanString(c.name) == cleanTarget ||
          c.id.trim().toUpperCase() == name.trim().toUpperCase()).id;
    } catch (_) {
      final nowTs = DateTime.now().millisecondsSinceEpoch;
      String id = "CP-${1000 + companies.length + 1}-${nowTs % 10000}";
      final comp = Company(id: id, name: name.trim().toUpperCase(), updatedAt: nowTs, version: 1);
      saveOrUpdateCompany(comp);
      return id;
    }
  }

  String getOrCreateSalt(String name) {
    final cleanTarget = SaltSyncModule.cleanString(name);
    if (cleanTarget.isEmpty) return "";
    try {
      return salts.firstWhere((s) =>
          SaltSyncModule.cleanString(s.name) == cleanTarget ||
          s.id.trim().toUpperCase() == name.trim().toUpperCase()).id;
    } catch (_) {
      final nowTs = DateTime.now().millisecondsSinceEpoch;
      String id = "SL-${1000 + salts.length + 1}-${nowTs % 10000}";
      final salt = Salt(id: id, name: name.trim().toUpperCase(), type: "Mono", updatedAt: nowTs, version: 1);
      saveOrUpdateSalt(salt);
      return id;
    }
  }

  String getOrCreateRoute(String name) {
    final cleanTarget = RouteSyncModule.cleanString(name);
    if (cleanTarget.isEmpty) return "";
    try {
      return routes.firstWhere((r) =>
          RouteSyncModule.cleanString(r.name) == cleanTarget ||
          r.id.trim().toUpperCase() == name.trim().toUpperCase()).name;
    } catch (_) {
      final nowTs = DateTime.now().millisecondsSinceEpoch;
      String id = "RT-${1000 + routes.length + 1}-${nowTs % 10000}";
      final route = RouteArea(id: id, name: name.trim().toUpperCase(), updatedAt: nowTs, version: 1);
      saveOrUpdateRoute(route);
      return route.name;
    }
  }

  // ===========================================================================
  // 🏛️ ENTERPRISE COMPANY / SALT / ROUTE MASTER SYNC & CASCADE (#PH-REV-768)
  // ===========================================================================

  int saveOrUpdateCompany(Company comp, {String? previousName}) {
    final nowTs = DateTime.now().millisecondsSinceEpoch;
    final cleanName = comp.name.trim().toUpperCase();
    final cleanKey = CompanySyncModule.cleanString(cleanName);
    if (cleanKey.isEmpty) return 0;

    int idx = companies.indexWhere((c) =>
        (comp.id.isNotEmpty && c.id.trim().toUpperCase() == comp.id.trim().toUpperCase()) ||
        CompanySyncModule.cleanString(c.name) == cleanKey);

    String? oldName = previousName;
    late Company savedComp;

    if (idx != -1) {
      final existing = companies[idx];
      oldName ??= existing.name;
      savedComp = Company(
        id: existing.id,
        name: cleanName,
        version: existing.version + 1,
        updatedAt: nowTs,
      );
      companies[idx] = savedComp;
    } else {
      final newId = (comp.id.trim().isEmpty || comp.id.contains(" "))
          ? "CP-${1000 + companies.length + 1}-${nowTs % 10000}"
          : comp.id.trim();
      savedComp = Company(
        id: newId,
        name: cleanName,
        version: comp.version > 0 ? comp.version : 1,
        updatedAt: nowTs,
      );
      companies.add(savedComp);
    }

    final cTombKey = "COMP_$cleanKey";
    D1SalesLedgerService.unmarkPermanentlyDeleted(savedComp.id, cTombKey);
    unmarkDeletedId(savedComp.id, referenceNo: cTombKey);

    final List<Medicine> mutatedMeds = [];
    final int mutatedCount = MasterCascadeService.cascadeCompanyUpdate(
      updatedCompany: savedComp,
      previousName: oldName,
      medicines: medicines,
      shortages: shortages,
      onMedicineMutated: (m) => mutatedMeds.add(m),
    );

    if (activeStoreToken.isNotEmpty) {
      CompanySyncModule.onCompanySaved(savedComp, activeStoreToken, previousName: oldName);
      for (final m in mutatedMeds) {
        MedicineSyncModule.onMedicineSaved(m, activeStoreToken);
      }
    }

    _autoSyncService.triggerAutoSync(
      action: "COMPANY_SAVED",
      entityId: savedComp.id,
      unmarkedIds: [savedComp.id, cTombKey],
    );
    notifyListeners();
    pushUpdatedDataToCloud();
    return mutatedCount;
  }

  int deleteCompanyMaster(String companyId, {String? reassignToCompanyId}) {
    final idx = companies.indexWhere((c) => c.id == companyId);
    if (idx == -1) return 0;
    final target = companies[idx];
    final cleanKey = "COMP_${CompanySyncModule.cleanString(target.name)}";
    final nowTs = DateTime.now().millisecondsSinceEpoch;

    Company? targetReassign;
    if (reassignToCompanyId != null && reassignToCompanyId.isNotEmpty) {
      try {
        targetReassign = companies.firstWhere((c) => c.id == reassignToCompanyId);
      } catch (_) {}
    }

    final List<Medicine> mutatedMeds = [];
    for (var m in medicines) {
      if (MasterCascadeService.belongsToCompany(m, target)) {
        m.companyId = targetReassign?.id ?? "";
        m.version += 1;
        m.updatedAt = nowTs;
        mutatedMeds.add(m);
      }
    }
    for (var s in shortages) {
      if (s.companyName.trim().toUpperCase() == target.id.trim().toUpperCase() ||
          CompanySyncModule.cleanString(s.companyName) == CompanySyncModule.cleanString(target.name)) {
        s.companyName = targetReassign?.name ?? "N/A";
      }
    }

    companies.removeAt(idx);
    final delKeys = [target.id, cleanKey];
    D1SalesLedgerService.markPermanentlyDeleted(target.id, cleanKey);
    for (final k in delKeys) {
      deletedRecordIds.add(k);
      localTombstoneRegistry[k] = nowTs;
      localTombstoneRegistry[k.toUpperCase()] = nowTs;
    }
    _saveLocalTombstones();

    if (activeStoreToken.isNotEmpty) {
      CompanySyncModule.onCompanySaved(target, activeStoreToken, isDelete: true);
      for (final m in mutatedMeds) {
        MedicineSyncModule.onMedicineSaved(m, activeStoreToken);
      }
    }

    _autoSyncService.triggerAutoSync(
      action: "COMPANY_DELETED",
      entityId: target.id,
      deletedIds: delKeys,
    );
    notifyListeners();
    pushUpdatedDataToCloud();
    return mutatedMeds.length;
  }

  int mergeCompanies({required Company source, required Company target}) {
    if (source.id == target.id) return 0;
    return deleteCompanyMaster(source.id, reassignToCompanyId: target.id);
  }

  int saveOrUpdateSalt(Salt salt, {String? previousName}) {
    final nowTs = DateTime.now().millisecondsSinceEpoch;
    final cleanName = salt.name.trim().toUpperCase();
    final cleanKey = SaltSyncModule.cleanString(cleanName);
    if (cleanKey.isEmpty) return 0;

    int idx = salts.indexWhere((s) =>
        (salt.id.isNotEmpty && s.id.trim().toUpperCase() == salt.id.trim().toUpperCase()) ||
        SaltSyncModule.cleanString(s.name) == cleanKey);

    String? oldName = previousName;
    late Salt savedSalt;

    if (idx != -1) {
      final existing = salts[idx];
      oldName ??= existing.name;
      savedSalt = Salt(
        id: existing.id,
        name: cleanName,
        type: salt.type.isNotEmpty ? salt.type : existing.type,
        version: existing.version + 1,
        updatedAt: nowTs,
      );
      salts[idx] = savedSalt;
    } else {
      final newId = (salt.id.trim().isEmpty || salt.id.contains(" "))
          ? "SL-${1000 + salts.length + 1}-${nowTs % 10000}"
          : salt.id.trim();
      savedSalt = Salt(
        id: newId,
        name: cleanName,
        type: salt.type.isNotEmpty ? salt.type : "Mono",
        version: salt.version > 0 ? salt.version : 1,
        updatedAt: nowTs,
      );
      salts.add(savedSalt);
    }

    final sTombKey = "SALT_$cleanKey";
    D1SalesLedgerService.unmarkPermanentlyDeleted(savedSalt.id, sTombKey);
    unmarkDeletedId(savedSalt.id, referenceNo: sTombKey);

    final List<Medicine> mutatedMeds = [];
    final int mutatedCount = MasterCascadeService.cascadeSaltUpdate(
      updatedSalt: savedSalt,
      previousName: oldName,
      medicines: medicines,
      onMedicineMutated: (m) => mutatedMeds.add(m),
    );

    if (activeStoreToken.isNotEmpty) {
      SaltSyncModule.onSaltSaved(savedSalt, activeStoreToken, previousName: oldName);
      for (final m in mutatedMeds) {
        MedicineSyncModule.onMedicineSaved(m, activeStoreToken);
      }
    }

    _autoSyncService.triggerAutoSync(
      action: "SALT_SAVED",
      entityId: savedSalt.id,
      unmarkedIds: [savedSalt.id, sTombKey],
    );
    notifyListeners();
    pushUpdatedDataToCloud();
    return mutatedCount;
  }

  int deleteSaltMaster(String saltId, {String? reassignToSaltId}) {
    final idx = salts.indexWhere((s) => s.id == saltId);
    if (idx == -1) return 0;
    final target = salts[idx];
    final cleanKey = "SALT_${SaltSyncModule.cleanString(target.name)}";
    final nowTs = DateTime.now().millisecondsSinceEpoch;

    Salt? targetReassign;
    if (reassignToSaltId != null && reassignToSaltId.isNotEmpty) {
      try {
        targetReassign = salts.firstWhere((s) => s.id == reassignToSaltId);
      } catch (_) {}
    }

    final List<Medicine> mutatedMeds = [];
    for (var m in medicines) {
      if (MasterCascadeService.belongsToSalt(m, target)) {
        m.saltId = targetReassign?.id ?? "";
        m.version += 1;
        m.updatedAt = nowTs;
        mutatedMeds.add(m);
      }
    }

    salts.removeAt(idx);
    final delKeys = [target.id, cleanKey];
    D1SalesLedgerService.markPermanentlyDeleted(target.id, cleanKey);
    for (final k in delKeys) {
      deletedRecordIds.add(k);
      localTombstoneRegistry[k] = nowTs;
      localTombstoneRegistry[k.toUpperCase()] = nowTs;
    }
    _saveLocalTombstones();

    if (activeStoreToken.isNotEmpty) {
      SaltSyncModule.onSaltSaved(target, activeStoreToken, isDelete: true);
      for (final m in mutatedMeds) {
        MedicineSyncModule.onMedicineSaved(m, activeStoreToken);
      }
    }

    _autoSyncService.triggerAutoSync(
      action: "SALT_DELETED",
      entityId: target.id,
      deletedIds: delKeys,
    );
    notifyListeners();
    pushUpdatedDataToCloud();
    return mutatedMeds.length;
  }

  int mergeSalts({required Salt source, required Salt target}) {
    if (source.id == target.id) return 0;
    return deleteSaltMaster(source.id, reassignToSaltId: target.id);
  }

  int saveOrUpdateRoute(RouteArea route, {String? previousName}) {
    final nowTs = DateTime.now().millisecondsSinceEpoch;
    final cleanName = route.name.trim().toUpperCase();
    final cleanKey = RouteSyncModule.cleanString(cleanName);
    if (cleanKey.isEmpty) return 0;

    int idx = routes.indexWhere((r) =>
        (route.id.isNotEmpty && r.id.trim().toUpperCase() == route.id.trim().toUpperCase()) ||
        RouteSyncModule.cleanString(r.name) == cleanKey);

    String? oldName = previousName;
    late RouteArea savedRoute;

    if (idx != -1) {
      final existing = routes[idx];
      oldName ??= existing.name;
      savedRoute = RouteArea(
        id: existing.id,
        name: cleanName,
        version: existing.version + 1,
        updatedAt: nowTs,
      );
      routes[idx] = savedRoute;
    } else {
      final newId = (route.id.trim().isEmpty || route.id.contains(" "))
          ? "RT-${1000 + routes.length + 1}-${nowTs % 10000}"
          : route.id.trim();
      savedRoute = RouteArea(
        id: newId,
        name: cleanName,
        version: route.version > 0 ? route.version : 1,
        updatedAt: nowTs,
      );
      routes.add(savedRoute);
    }

    final rTombKey = "ROUTE_$cleanKey";
    D1SalesLedgerService.unmarkPermanentlyDeleted(savedRoute.id, rTombKey);
    unmarkDeletedId(savedRoute.id, referenceNo: rTombKey);

    final List<Party> mutatedParties = [];
    final int mutatedCount = MasterCascadeService.cascadeRouteUpdate(
      updatedRoute: savedRoute,
      previousName: oldName,
      parties: parties,
      onPartyMutated: (p) => mutatedParties.add(p),
    );

    if (activeStoreToken.isNotEmpty) {
      RouteSyncModule.onRouteSaved(savedRoute, activeStoreToken, previousName: oldName);
      for (final p in mutatedParties) {
        PartySyncModule.onPartySaved(p, activeStoreToken);
      }
    }

    _autoSyncService.triggerAutoSync(
      action: "ROUTE_SAVED",
      entityId: savedRoute.id,
      unmarkedIds: [savedRoute.id, rTombKey],
    );
    notifyListeners();
    pushUpdatedDataToCloud();
    return mutatedCount;
  }

  int deleteRouteMaster(String routeId, {String? reassignToRouteName}) {
    final idx = routes.indexWhere((r) => r.id == routeId);
    if (idx == -1) return 0;
    final target = routes[idx];
    final cleanKey = "ROUTE_${RouteSyncModule.cleanString(target.name)}";
    final nowTs = DateTime.now().millisecondsSinceEpoch;

    final List<Party> mutatedParties = [];
    for (var p in parties) {
      if (MasterCascadeService.belongsToRoute(p, target)) {
        p.route = reassignToRouteName?.trim().toUpperCase() ?? "";
        p.version += 1;
        p.updatedAt = nowTs;
        mutatedParties.add(p);
      }
    }

    routes.removeAt(idx);
    final delKeys = [target.id, cleanKey];
    D1SalesLedgerService.markPermanentlyDeleted(target.id, cleanKey);
    for (final k in delKeys) {
      deletedRecordIds.add(k);
      localTombstoneRegistry[k] = nowTs;
      localTombstoneRegistry[k.toUpperCase()] = nowTs;
    }
    _saveLocalTombstones();

    if (activeStoreToken.isNotEmpty) {
      RouteSyncModule.onRouteSaved(target, activeStoreToken, isDelete: true);
      for (final p in mutatedParties) {
        PartySyncModule.onPartySaved(p, activeStoreToken);
      }
    }

    _autoSyncService.triggerAutoSync(
      action: "ROUTE_DELETED",
      entityId: target.id,
      deletedIds: delKeys,
    );
    notifyListeners();
    pushUpdatedDataToCloud();
    return mutatedParties.length;
  }

  int mergeRoutes({required RouteArea source, required RouteArea target}) {
    if (source.id == target.id) return 0;
    return deleteRouteMaster(source.id, reassignToRouteName: target.name);
  }

  void updateParty(Party updatedParty) {
    String cleanUpdName = PartySyncModule.cleanString(updatedParty.name);
    String cleanPhone = PartySyncModule.cleanPhone(updatedParty.phone);
    String cleanGst = PartySyncModule.cleanGst(updatedParty.gst);

    int idx = parties.indexWhere((p) {
      if (updatedParty.id.isNotEmpty && p.id == updatedParty.id) return true;
      String pGst = PartySyncModule.cleanGst(p.gst);
      if (cleanGst.isNotEmpty && pGst.isNotEmpty && pGst == cleanGst) return true;
      String pPhone = PartySyncModule.cleanPhone(p.phone);
      if (cleanPhone.isNotEmpty && pPhone.isNotEmpty && pPhone == cleanPhone) return true;
      return cleanUpdName.isNotEmpty && PartySyncModule.cleanString(p.name) == cleanUpdName;
    });

    if (idx != -1) {
      updatedParty.id = parties[idx].id;
      updatedParty.updatedAt = DateTime.now().millisecondsSinceEpoch;
      updatedParty.version = parties[idx].version + 1;
      parties[idx] = updatedParty;

      D1SalesLedgerService.unmarkPermanentlyDeleted(updatedParty.id);
      deletedRecordIds.remove(updatedParty.id);
      _saveLocalTombstones();

      MasterCascadeService.cascadePartyUpdate(
        updatedParty: updatedParty,
        sales: sales,
        purchases: purchases,
        saleChallans: saleChallans,
        purchaseChallans: purchaseChallans,
        saleReturns: saleReturns,
        purchaseReturns: purchaseReturns,
        vouchers: vouchers,
      );

      notifyListeners();
      if (activeStoreToken.isNotEmpty) {
        PartySyncModule.onPartySaved(updatedParty, activeStoreToken);
      }
      _autoSyncService.triggerAutoSync(
        action: 'PARTY_UPDATED',
        entityId: updatedParty.id,
        unmarkedIds: [updatedParty.id],
      );
      pushUpdatedDataToCloud();
    } else {
      addParty(updatedParty);
    }
  }

  PartyDeleteCheckResult canDeleteParty(Party party) {
    return PartyIntegrityService.checkPartyDeletionEligibilityForLists(
      sales: sales,
      purchases: purchases,
      vouchers: vouchers,
      saleChallans: saleChallans,
      purchaseChallans: purchaseChallans,
      saleReturns: saleReturns,
      purchaseReturns: purchaseReturns,
      party: party,
    );
  }

  bool deleteParty(String partyId) {
    Party? targetP;
    try {
      targetP = parties.firstWhere((pt) => pt.id == partyId);
      final check = canDeleteParty(targetP);
      if (!check.canDelete) return false;
    } catch (_) {}
    deletedRecordIds.add(partyId);
    _saveLocalTombstones();
    parties.removeWhere((p) => p.id == partyId);
    notifyListeners();
    if (activeStoreToken.isNotEmpty && targetP != null) {
      PartySyncModule.onPartySaved(targetP, activeStoreToken, isDelete: true);
    }
    _autoSyncService.triggerAutoSync(action: 'PARTY_DELETED', entityId: partyId, deletedIds: [partyId]);
    return true;
  }

  void addParty(Party newParty) {
    String cleanNewName = PartySyncModule.cleanString(newParty.name);
    String cleanPhone = PartySyncModule.cleanPhone(newParty.phone);
    String cleanGst = PartySyncModule.cleanGst(newParty.gst);
    final int nowTs = DateTime.now().millisecondsSinceEpoch;

    int existingIdx = parties.indexWhere((p) {
      if (newParty.id.isNotEmpty && p.id == newParty.id) return true;
      String pGst = PartySyncModule.cleanGst(p.gst);
      if (cleanGst.isNotEmpty && pGst.isNotEmpty && pGst == cleanGst) return true;
      String pPhone = PartySyncModule.cleanPhone(p.phone);
      if (cleanPhone.isNotEmpty && pPhone.isNotEmpty && pPhone == cleanPhone) return true;
      return cleanNewName.isNotEmpty && PartySyncModule.cleanString(p.name) == cleanNewName;
    });

    if (existingIdx != -1) {
      // Overwrite/update existing party with original ID preserved
      newParty = Party(
        id: parties[existingIdx].id,
        name: newParty.name,
        group: newParty.group,
        phone: newParty.phone,
        email: newParty.email,
        address: newParty.address,
        city: newParty.city,
        state: newParty.state,
        route: newParty.route,
        gst: newParty.gst,
        dl: newParty.dl,
        dlExp: newParty.dlExp,
        pan: newParty.pan,
        transport: newParty.transport,
        priceLevel: newParty.priceLevel,
        defaultSeriesId: newParty.defaultSeriesId,
        hsnCode: newParty.hsnCode,
        opBal: newParty.opBal,
        creditLimit: newParty.creditLimit,
        creditDays: newParty.creditDays,
        updatedAt: nowTs,
        version: parties[existingIdx].version + 1,
      );
      parties[existingIdx] = newParty;
    } else {
      if (newParty.id.isEmpty || newParty.id == '0' || newParty.id == 'temp') {
        newParty.id = "PARTY-$nowTs";
      }
      newParty.updatedAt = nowTs;
      if (newParty.version < 1) newParty.version = 1;
      parties.add(newParty);
    }
    notifyListeners();
    if (activeStoreToken.isNotEmpty) {
      PartySyncModule.onPartySaved(newParty, activeStoreToken);
    }
    _autoSyncService.triggerAutoSync(action: 'PARTY_SAVED', entityId: newParty.id);
    pushUpdatedDataToCloud();
  }

  /// 🔄 Auto-hydrates party into Master when receiving transactions with unregistered parties (#PH-REV-734)
  void autoHydrateParty({
    required String id,
    required String name,
    String gst = "",
    String phone = "",
    String address = "",
    String city = "",
    String state = "Rajasthan",
    String group = "Sundry Debtors",
  }) {
    if (name.trim().isEmpty) return;
    String cleanNewName = PartySyncModule.cleanString(name);
    String cleanPPhone = PartySyncModule.cleanPhone(phone);
    String cleanPGst = PartySyncModule.cleanGst(gst);

    bool exists = parties.any((p) {
      if (id.isNotEmpty && p.id == id) return true;
      String pGst = PartySyncModule.cleanGst(p.gst);
      if (cleanPGst.isNotEmpty && pGst.isNotEmpty && pGst == cleanPGst) return true;
      String pPhone = PartySyncModule.cleanPhone(p.phone);
      if (cleanPPhone.isNotEmpty && pPhone.isNotEmpty && pPhone == cleanPPhone) return true;
      return cleanNewName.isNotEmpty && PartySyncModule.cleanString(p.name) == cleanNewName;
    });

    if (!exists) {
      final p = Party(
        id: (id.isNotEmpty && id != '0' && id != 'temp') ? id : "PARTY-${DateTime.now().millisecondsSinceEpoch}",
        name: name.trim().toUpperCase(),
        group: group,
        phone: phone.trim(),
        gst: gst.trim().toUpperCase().isEmpty ? "N/A" : gst.trim().toUpperCase(),
        address: address.trim(),
        city: city.trim().toUpperCase(),
        state: state,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        version: 1,
      );
      addParty(p);
    }
  }

    void addMedicine(Medicine newMed) {
    final String cleanKey = MedicineSyncModule.getCompositeKey(name: newMed.name, packing: newMed.packing, company: newMed.companyId);
    final int nowTs = DateTime.now().millisecondsSinceEpoch;

    int existingIdx = medicines.indexWhere((m) {
      if (newMed.id.isNotEmpty && m.id == newMed.id) return true;
      if (newMed.systemId.isNotEmpty && m.systemId.trim().toUpperCase() == newMed.systemId.trim().toUpperCase()) return true;
      if (cleanKey.isNotEmpty && MedicineSyncModule.getCompositeKey(name: m.name, packing: m.packing, company: m.companyId) == cleanKey) {
        return true;
      }
      return false;
    });

    if (existingIdx != -1) {
      final old = medicines[existingIdx];
      newMed = Medicine(
        id: old.id,
        systemId: old.systemId.isNotEmpty ? old.systemId : newMed.systemId,
        uniqueCode: old.uniqueCode.isNotEmpty ? old.uniqueCode : newMed.uniqueCode,
        name: newMed.name,
        packing: newMed.packing,
        companyId: newMed.companyId.isNotEmpty ? newMed.companyId : old.companyId,
        saltId: newMed.saltId.isNotEmpty ? newMed.saltId : old.saltId,
        drugTypeId: newMed.drugTypeId.isNotEmpty ? newMed.drugTypeId : old.drugTypeId,
        rackNo: newMed.rackNo.isNotEmpty ? newMed.rackNo : old.rackNo,
        hsnCode: newMed.hsnCode,
        conversion: newMed.conversion,
        reorderLevel: old.reorderLevel,
        gst: newMed.gst,
        mrp: newMed.mrp,
        purRate: newMed.purRate,
        rateA: newMed.rateA,
        rateB: newMed.rateB,
        rateC: newMed.rateC,
        stock: old.stock > 0 ? old.stock : newMed.stock,
        drugForm: newMed.drugForm,
        isNarcotic: newMed.isNarcotic,
        isScheduleH1: newMed.isScheduleH1,
        updatedAt: nowTs,
        version: old.version + 1,
      );
      medicines[existingIdx] = newMed;
    } else {
      if (newMed.id.isEmpty || newMed.id == '0' || newMed.id == 'temp') {
        newMed.id = "MED-$nowTs";
      }
      newMed.updatedAt = nowTs;
      if (newMed.version < 1) newMed.version = 1;
      medicines.add(newMed);
    }

    if (!batchHistory.containsKey(newMed.identityKey)) {
      batchHistory[newMed.identityKey] = [];
    }
    if (existingIdx == -1 && newMed.stock > 0 && batchHistory[newMed.identityKey]!.isEmpty) {
      batchHistory[newMed.identityKey]!.add(BatchInfo(
        batch: '',
        exp: '',
        packing: newMed.packing,
        mrp: newMed.mrp,
        rate: newMed.purRate,
        purRate: newMed.purRate,
        rateA: newMed.rateA > 0 ? newMed.rateA : newMed.mrp,
        rateB: newMed.rateB,
        rateC: newMed.rateC,
        openingQty: newMed.stock,
        qty: newMed.stock,
        isShell: false,
        updatedAt: nowTs,
        version: 1,
      ));
    }

    notifyListeners();
    if (activeStoreToken.isNotEmpty) {
      MedicineSyncModule.onMedicineSaved(newMed, activeStoreToken);
    }
    _autoSyncService.triggerAutoSync(action: 'MEDICINE_SAVED', entityId: newMed.id);
    pushUpdatedDataToCloud();
  }

  void updateMedicine(Medicine updatedMed) {
    int idx = medicines.indexWhere((m) => m.id == updatedMed.id || (updatedMed.systemId.isNotEmpty && m.systemId == updatedMed.systemId));
    if (idx != -1) {
      updatedMed.id = medicines[idx].id;
      if (updatedMed.systemId.isEmpty) updatedMed.systemId = medicines[idx].systemId;
      updatedMed.version = medicines[idx].version + 1;
      updatedMed.updatedAt = DateTime.now().millisecondsSinceEpoch;
      medicines[idx] = updatedMed;

      final compKey = MedicineSyncModule.getCompositeKey(name: updatedMed.name, packing: updatedMed.packing, company: updatedMed.companyId);
      D1SalesLedgerService.unmarkPermanentlyDeleted(updatedMed.id, updatedMed.systemId, compKey);
      deletedRecordIds.remove(updatedMed.id);
      if (updatedMed.systemId.isNotEmpty) deletedRecordIds.remove(updatedMed.systemId);
      deletedRecordIds.remove(compKey);
      _saveLocalTombstones();

      MasterCascadeService.cascadeProductUpdate(
        updatedMed: updatedMed,
        sales: sales,
        purchases: purchases,
        saleChallans: saleChallans,
        purchaseChallans: purchaseChallans,
        saleReturns: saleReturns,
        purchaseReturns: purchaseReturns,
      );

      notifyListeners();
      if (activeStoreToken.isNotEmpty) {
        MedicineSyncModule.onMedicineSaved(updatedMed, activeStoreToken);
      }
      _autoSyncService.triggerAutoSync(
        action: 'MEDICINE_UPDATED',
        entityId: updatedMed.id,
        unmarkedIds: [updatedMed.id, if (updatedMed.systemId.isNotEmpty) updatedMed.systemId, compKey],
      );
      pushUpdatedDataToCloud();
    }
  }

    ProductDeleteCheckResult canDeleteMedicine(Medicine med) {
    return ProductIntegrityService.checkProductDeletionEligibility(
      med: med,
      sales: sales,
      purchases: purchases,
      saleChallans: saleChallans,
      purchaseChallans: purchaseChallans,
      saleReturns: saleReturns,
      purchaseReturns: purchaseReturns,
      batchHistory: batchHistory,
    );
  }

  bool isProductInUse(String medId) {
    Medicine? target;
    try {
      target = medicines.firstWhere((m) => m.id == medId || (m.systemId.isNotEmpty && m.systemId == medId));
    } catch (_) {}
    if (target == null) return false;
    final res = canDeleteMedicine(target);
    return !res.canDelete;
  }

  void deleteMedicine(String medId) {
    Medicine? target;
    try {
      target = medicines.firstWhere((item) => item.id == medId || (item.systemId.isNotEmpty && item.systemId == medId));
    } catch (_) {}
    if (target != null) {
      final check = canDeleteMedicine(target);
      if (!check.canDelete) {
        errorMessage = check.details;
        notifyListeners();
        return;
      }
      final compKey = MedicineSyncModule.getCompositeKey(name: target.name, packing: target.packing, company: target.companyId);
      D1SalesLedgerService.markPermanentlyDeleted(medId, target.systemId, compKey);
      if (activeStoreToken.isNotEmpty) {
        TombstoneEngine.recordBatchTombstones(activeStoreToken, [medId, if (target.systemId.isNotEmpty) target.systemId]);
      }
    }
    deletedRecordIds.add(medId);
    if (target != null && target.systemId.isNotEmpty) {
      deletedRecordIds.add(target.systemId);
    }
    _saveLocalTombstones();
    medicines.removeWhere((item) => item.id == medId || (target != null && target.systemId.isNotEmpty && item.systemId == target.systemId));
    notifyListeners();
    if (activeStoreToken.isNotEmpty && target != null) {
      MedicineSyncModule.onMedicineSaved(target, activeStoreToken, isDelete: true);
    }
    _autoSyncService.triggerAutoSync(action: 'MEDICINE_DELETED', entityId: medId, deletedIds: [medId]);
    pushUpdatedDataToCloud();
  }

  String getNextBillNumber(String type, String defaultPrefix, int defaultStart) {
    NumberingSeries? s;
    try {
      s = numberingSeries.firstWhere((ser) => ser.type == type && ser.isDefault && ser.isActive);
    } catch (_) {
      try {
        s = numberingSeries.firstWhere((ser) => ser.type == type && ser.isActive);
      } catch (_) {
        s = null;
      }
    }

    String prefix = s?.prefix ?? defaultPrefix;
    int start = s?.startNumber ?? defaultStart;
    if (start < 1) start = 1;
    if (type == "SALE" && prefix.trim().toUpperCase() == "INV-") {
      prefix = "W-";
      start = 1;
    } else if (type == "PURCHASE" && prefix.trim().toUpperCase() == "PUR-") {
      prefix = "WPUR-";
      start = 1;
    } else if ((type == "PURCHASE_CHALLAN" || type == "CHALLAN_PUR") && prefix.trim().toUpperCase() == "PCH-") {
      prefix = "WPCH-";
      start = 1;
    } else if ((type == "CHALLAN" || type == "SALE_CHALLAN") && prefix.trim().toUpperCase() == "SCH-") {
      prefix = "WSCH-";
      start = 1;
    } else if ((type == "RETURN" || type == "SALE_RETURN" || type == "CREDIT_NOTE") && (prefix.trim().toUpperCase() == "CN-" || prefix.trim().toUpperCase() == "SR-")) {
      prefix = "WCN-";
      start = 1;
    } else if ((type == "PURCHASE_RETURN" || type == "DEBIT_NOTE") && (prefix.trim().toUpperCase() == "DN-" || prefix.trim().toUpperCase() == "PR-")) {
      prefix = "WDN-";
      start = 1;
    } else if ((type == "RECEIPT" || type == "RCT") && prefix.trim().toUpperCase() == "RCT-") {
      prefix = "WRCT-";
      start = 1;
    } else if ((type == "PAYMENT" || type == "PAY") && prefix.trim().toUpperCase() == "PAY-") {
      prefix = "WPAY-";
      start = 1;
    } else if ((type == "CONTRA" || type == "CNT") && prefix.trim().toUpperCase() == "CNT-") {
      prefix = "WCNT-";
      start = 1;
    } else if ((type == "EXPENSE" || type == "EXP") && prefix.trim().toUpperCase() == "EXP-") {
      prefix = "WEXP-";
      start = 1;
    }

    List<dynamic> targetList;
    if (type == "SALE") {
      targetList = sales;
    } else if (type == "PURCHASE") {
      targetList = purchases;
    } else if (type == "CHALLAN" || type == "SALE_CHALLAN") {
      targetList = saleChallans;
    } else if (type == "PURCHASE_CHALLAN" || type == "CHALLAN_PUR") {
      targetList = purchaseChallans;
    } else if (type == "COMMERCIAL_NOTE" || type == "CCN" || type == "COMMERCIAL") {
      targetList = [...saleReturns, ...purchaseReturns];
    } else if (type == "RETURN" || type == "SALE_RETURN" || type == "CREDIT_NOTE") {
      targetList = saleReturns;
    } else if (type == "PURCHASE_RETURN" || type == "DEBIT_NOTE") {
      targetList = purchaseReturns;
    } else {
      targetList = vouchers;
    }

    final bool isChallanType = type == "CHALLAN" || type == "SALE_CHALLAN" || type == "PURCHASE_CHALLAN" || type == "CHALLAN_PUR";
    final Iterable<String> scopedTombs = isChallanType
        ? deletedRecordIds.where((k) => !k.toUpperCase().contains("::APP::"))
        : deletedRecordIds;
    return WebPharoahNumberingEngine.getNextNumber(
      prefix: prefix,
      startFrom: start,
      currentList: targetList,
      targetFy: financialYear,
      env: "WEB",
      companyID: activeStoreToken,
      configHwm: appConfig.challanHwm,
      tombstones: scopedTombs,
      isChallanDoc: isChallanType,
    );
  }

  Future<void> refreshStoreData({bool isSilent = false}) async {
    if (!isAuthenticated || activeStoreToken.isEmpty || isCloudPushInProgress) return;
    if (!isSilent) {
      isLoading = true;
      notifyListeners();
    }

    final result = await WebSyncEngine.fetchStoreData(
      storeToken: activeStoreToken,
      username: activeUsername,
      password: activePassword,
    );

    if (result['success'] == true) {
      final String syncedAtStr = (result['syncedAt'] ?? '').toString().trim();
      final bool isUnchangedSilentHeartbeat = isSilent &&
          syncedAtStr.isNotEmpty &&
          syncedAtStr == _lastRemoteSyncedAt &&
          (medicines.isNotEmpty || parties.isNotEmpty || sales.isNotEmpty || purchases.isNotEmpty || saleChallans.isNotEmpty || purchaseChallans.isNotEmpty);
      if (isUnchangedSilentHeartbeat) {
        if (D1SalesLedgerService.USE_D1_EDGE_LEDGER && activeStoreToken.isNotEmpty) {
          await _harvestD1EdgeDeltas(
            expectedGen: _fyParseGeneration,
            expectedFy: financialYear,
          );
        }
        return;
      }
      if (syncedAtStr.isNotEmpty) _lastRemoteSyncedAt = syncedAtStr;
      final String prevActiveFy = financialYear;
      final Map<String, dynamic> files = (result['files'] is Map)
          ? Map<String, dynamic>.from(result['files'])
          : {};
      final String? cloudTopFy = result['fy']?.toString();
      if (result['profile'] is Map) {
        final Map<String, dynamic> incomingProf = Map<String, dynamic>.from(result['profile']);
        companyProfile = {...companyProfile, ...incomingProf};
      }
      final Map<String, Map<String, String>> cloudVaultMap =
          _extractAndSyncFyVaultFromCloud(files, cloudTopFy: cloudTopFy, overwriteActiveYearInVault: false);

      // 🛡️ Respect active FY: NEVER force jump to latest year if current FY is still valid!
      if (!availableFinancialYears.contains(financialYear)) {
        financialYear = availableFinancialYears.isNotEmpty ? availableFinancialYears.last : (cloudTopFy ?? financialYear);
        isExplicitBackYearSelected = false;
      }
      D1SalesLedgerService.activeFinancialYear = financialYear;

      // 🏛️ RE-CASCADE MULTI-YEAR OPENING BALANCES & STOCK ON WEB REFRESH:
      // If multiple financial years exist, cascade forward across fyVault so active year
      // always has exact authoritative opening balances from prior years!
      if (availableFinancialYears.length > 1) {
        _cascadeWebFyVaultFrom(availableFinancialYears.first);
      }

      // 🛡️ ZERO-MIXING ISOLATION: If active Financial Year changed during refresh, snapshot old year & clear memory first!
      if (financialYear != prevActiveFy) {
        if (prevActiveFy.trim().isNotEmpty) {
          fyVault[prevActiveFy] = _captureCurrentMemoryToFyFilesMap();
        }
        _clearYearScopedMemory();
      }

      if (fyVault.containsKey(financialYear) && fyVault[financialYear]!.isNotEmpty) {
        final Map<String, dynamic> scoped = Map<String, dynamic>.from(fyVault[financialYear]!);
        scoped['_targetFy'] = financialYear;
        if (files.containsKey('tombstones.json')) scoped['tombstones.json'] = files['tombstones.json'];
        if (files.containsKey('tombstone_registry.json')) scoped['tombstone_registry.json'] = files['tombstone_registry.json'];
        _parseDownloadedFiles(scoped);
      } else if (cloudVaultMap.containsKey(financialYear) && cloudVaultMap[financialYear]!.isNotEmpty) {
        final Map<String, dynamic> scoped = Map<String, dynamic>.from(cloudVaultMap[financialYear]!);
        scoped['_targetFy'] = financialYear;
        if (files.containsKey('tombstones.json')) scoped['tombstones.json'] = files['tombstones.json'];
        if (files.containsKey('tombstone_registry.json')) scoped['tombstone_registry.json'] = files['tombstone_registry.json'];
        _parseDownloadedFiles(scoped);
      } else if (cloudTopFy == null || cloudTopFy.trim().isEmpty || cloudTopFy.trim() == financialYear) {
        final Map<String, dynamic> rootScoped = Map<String, dynamic>.from(files);
        rootScoped['_targetFy'] = cloudTopFy ?? financialYear;
        _parseDownloadedFiles(rootScoped);
      }
      if (_pendingD1DeltaFuture != null) {
        try {
          await _pendingD1DeltaFuture;
        } catch (_) {}
      }
      fyVault[financialYear] = _captureCurrentMemoryToFyFilesMap();
      if (availableFinancialYears.length > 1) {
        _cascadeWebFyVaultFrom(availableFinancialYears.first);
      } else {
        _hotSwapActiveYearMastersFromVault();
      }
      rebuildInventory();
      fyVault[financialYear] = _captureCurrentMemoryToFyFilesMap();
      if (!isSilent) {
        successMessage = "Data refreshed live!";
      }
    } else {
      if (!isSilent) {
        errorMessage = result['message'] ?? 'Live Refresh failed.';
      }
    }

    if (!isSilent) {
      isLoading = false;
    }
    notifyListeners();
  }

  /// Switches active Financial Year on Web with full in-memory isolation & back-year auto-cascade
  Future<void> switchWebFinancialYear(String targetFy, {bool skipBackYearCascade = false}) async {
    final cleanTarget = targetFy.trim();
    if (cleanTarget.isEmpty || cleanTarget == financialYear) return;
    final bool wasInBackYear = isBackYearActive;

    // 1. Save current year snapshot & cascade across all years if leaving a back year
    fyVault[financialYear] = _captureCurrentMemoryToFyFilesMap();
    if (!skipBackYearCascade && availableFinancialYears.length > 1) {
      _cascadeWebFyVaultFrom(availableFinancialYears.first);
    }

    // 2. Completely clear all year-scoped registers & masters before loading target year
    _clearYearScopedMemory();

    financialYear = cleanTarget;
    isExplicitBackYearSelected =
        availableFinancialYears.isNotEmpty && cleanTarget != availableFinancialYears.last;
    D1SalesLedgerService.activeFinancialYear = cleanTarget;

    if (fyVault.containsKey(cleanTarget) && fyVault[cleanTarget]!.isNotEmpty) {
      final targetFiles = Map<String, dynamic>.from(fyVault[cleanTarget]!);
      targetFiles['_targetFy'] = cleanTarget;
      if (targetFiles.containsKey('config.json') && targetFiles['config.json'] != null) {
        try {
          final cMap = jsonDecode(targetFiles['config.json']);
          if (cMap is Map<String, dynamic>) {
            appConfig = AppConfig.fromMap(cMap);
          }
        } catch (_) {}
      }
      _parseDownloadedFiles(targetFiles);
    }
    rebuildInventory();
    _snapshotActiveFyToVault();
    notifyListeners();
    if (!skipBackYearCascade && wasInBackYear) {
      unawaited(pushUpdatedDataToCloud());
    }
  }

  /// Creates a new Marg-Style Financial Year directly from Web and syncs to Cloud & App
  Future<bool> startNewFinancialYearOnWeb(
    String newFy, {
    bool filterZeroStock = false,
    bool filterExpired = false,
  }) async {
    final cleanNewFy = newFy.trim();
    if (cleanNewFy.isEmpty) return false;

    try {
      fyVault[financialYear] = _captureCurrentMemoryToFyFilesMap();
      if (availableFinancialYears.length > 1) {
        _cascadeWebFyVaultFrom(availableFinancialYears.first);
      }

      final String sourceFy = availableFinancialYears.isNotEmpty
          ? availableFinancialYears.last
          : financialYear;
      final Map<String, String> sourceFiles =
          fyVault[sourceFy] ?? _captureCurrentMemoryToFyFilesMap();
      // 🛡️ PRODUCT MASTER CATALOGUE SHIELD (#PH-REV-807):
      // Master product catalogue must NEVER be lost across financial year transfers!
      if (!sourceFiles.containsKey("meds.json") || sourceFiles["meds.json"] == null || sourceFiles["meds.json"]!.trim().length <= 2) {
        if (medicines.isNotEmpty) {
          sourceFiles["meds.json"] = jsonEncode(medicines.map((e) => e.toMap()).toList());
        }
      }

      final Map<String, String> newYearFiles = FYTransferEngine.computeCarryForwardFromFiles(
        sourceFiles: sourceFiles,
        sourceFY: sourceFy,
        targetFY: cleanNewFy,
        filterZeroStock: filterZeroStock,
        filterExpired: filterExpired,
      );

      fyVault[cleanNewFy] = newYearFiles;
      availableFinancialYears = WebAppDateLogic.sortFYList([...availableFinancialYears, cleanNewFy]);
      companyProfile['fYears'] = availableFinancialYears;

      await switchWebFinancialYear(cleanNewFy, skipBackYearCascade: true);
      isExplicitBackYearSelected = false;

      await pushUpdatedDataToCloud();
      _autoSyncService.triggerInstantPush(action: 'NEW_FY_CREATED', entityId: cleanNewFy);
      return true;
    } catch (e) {
      debugPrint("startNewFinancialYearOnWeb error: $e");
      return false;
    }
  }

  /// Runs Marg-Grade File Maintenance & Multi-Year Cascade across all years on Web
  Future<List<String>> runWebFileMaintenance({
    void Function(double progress, String status)? onProgress,
  }) async {
    final List<String> report = [];
    try {
      onProgress?.call(0.10, "Snapshotting active Financial Year ($financialYear)...");
      fyVault[financialYear] = _captureCurrentMemoryToFyFilesMap();
      await Future.delayed(const Duration(milliseconds: 120));

      if (availableFinancialYears.length > 1) {
        final int steps = availableFinancialYears.length - 1;
        for (int i = 0; i < steps; i++) {
          final String prevFy = availableFinancialYears[i];
          final String targetFy = availableFinancialYears[i + 1];
          onProgress?.call(
            0.15 + ((i + 1) / steps * 0.45),
            "Cascading Balances & Batch Stock: $prevFy → $targetFy...",
          );
          final prevFiles = fyVault[prevFy];
          final targetFiles = fyVault[targetFy];
          if (prevFiles != null && targetFiles != null) {
            final res = FYTransferEngine.cascadeSingleYearStep(
              prevFiles: prevFiles,
              targetFiles: targetFiles,
              prevFY: prevFy,
              targetFY: targetFy,
            );
            fyVault[prevFy] = res.healedPrevFiles;
            fyVault[targetFy] = res.healedTargetFiles;
            report.add("• Cascaded Closing → Opening Balances & Stock: $prevFy → $targetFy");
          }
          await Future.delayed(const Duration(milliseconds: 100));
        }
      }

      onProgress?.call(0.70, "Auditing Active Year ($financialYear) Batches & Ledgers...");
      if (fyVault.containsKey(financialYear)) {
        _clearYearScopedMemory();
        final Map<String, dynamic> maintScoped = Map<String, dynamic>.from(fyVault[financialYear]!);
        maintScoped['_targetFy'] = financialYear;
        _parseDownloadedFiles(maintScoped);
      }

      final Set<String> validProductKeys = medicines.map((m) => m.identityKey).toSet();
      int removedOrphans = 0;
      batchHistory.removeWhere((key, _) {
        final isOrphan = !validProductKeys.contains(key);
        if (isOrphan) removedOrphans++;
        return isOrphan;
      });

      sales.sort((a, b) => b.date.compareTo(a.date));
      purchases.sort((a, b) => b.date.compareTo(a.date));

      rebuildInventory();
      fyVault[financialYear] = _captureCurrentMemoryToFyFilesMap();

      onProgress?.call(0.90, "Syncing Multi-FY Vault to Cloud & App...");
      await pushUpdatedDataToCloud();
      _autoSyncService.triggerInstantPush(action: 'FILE_MAINTENANCE_COMPLETE', entityId: financialYear);
      onProgress?.call(1.0, "File Maintenance Complete!");

      report.add("• Party Opening Balances (incl. Credit/Debit Notes): Verified & Synced");
      report.add("• Dynamic Batch Stock (Opening + Purc - Sales): Rebuilt (${medicines.length} Products)");
      report.add("• Orphaned Batch Records Purged: $removedOrphans");
      report.add("• Multi-FY Cloud Vault (${availableFinancialYears.join(", ")}): Synced with App");
      notifyListeners();
    } catch (e) {
      report.add("⚠ Maintenance Error: $e");
    }
    return report;
  }

  Future<void> signOut() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('web_auth_logged_in', false);
    await prefs.remove('web_auth_password');

    _autoSyncService.dispose();
    isAuthenticated = false;
    activeStoreToken = "";
    activeUsername = "";
    activePassword = "";
    companyName = "";
    companyProfile = {};
    appConfig = AppConfig();
    fyVault.clear();
    availableFinancialYears = [];
    isExplicitBackYearSelected = false;
    _clearYearScopedMemory();
    shortages.clear();
    companies.clear();
    salts.clear();
    routes.clear();
    deletedRecordIds.clear();
    unmarkedRecordIds.clear();
    localTombstoneRegistry.clear();
    WebPharoahNumberingEngine.clearActiveCompanyScopes();
    notifyListeners();
  }

  // ===========================================================================
  // 📊 LEDGER STATEMENT & BALANCE ENGINE
  // ===========================================================================
  double calculatePartyBalance(Party p) {
    return WebAccountsCalculator.calculatePartyBalance(
      party: p,
      sales: sales,
      purchases: purchases,
      saleReturns: saleReturns,
      purchaseReturns: purchaseReturns,
      vouchers: vouchers,
    );
  }

  List<Map<String, dynamic>> getPartyStatementData({
    required String partyId,
    required DateTime fromDate,
    required DateTime toDate,
  }) {
    Party? partyObj;
    try {
      partyObj = parties.firstWhere((element) => element.id == partyId || element.name.trim().toUpperCase() == partyId.trim().toUpperCase());
    } catch (e) {
      return [];
    }
    final String activeFy = WebAppDateLogic.resolveActiveFY(financialYear, availableFinancialYears);
    final DateTime fyStart = WebAppDateLogic.getFYStart(activeFy);
    final DateTime fromOnly = DateTime(fromDate.year, fromDate.month, fromDate.day);
    final DateTime fyStartOnly = DateTime(fyStart.year, fyStart.month, fyStart.day);
    final String? prevFy = !fromOnly.isAfter(fyStartOnly)
        ? WebAppDateLogic.getPreviousFYString(activeFy, availableFinancialYears)
        : null;
    return WebAccountsCalculator.getPartyStatementData(
      party: partyObj,
      fromDate: fromDate,
      toDate: toDate,
      sales: sales,
      purchases: purchases,
      saleReturns: saleReturns,
      purchaseReturns: purchaseReturns,
      vouchers: vouchers,
      sourceFY: prevFy,
    );
  }


  // ===========================================================================
  // 📈 SHORTAGE LOGIC & 1.5x AUTO-SCAN
  // ===========================================================================
  double calculateAvgMonthlySale(String mid) {
    DateTime thirtyDaysAgo = DateTime.now().subtract(const Duration(days: 30));
    double grossSaleQty = 0.0;
    double returnedQty = 0.0;

    for (var s in sales.where((s) => s.status == "Active" && s.date.isAfter(thirtyDaysAgo))) {
      for (var item in s.items.where((it) => it.medicineID == mid)) {
        grossSaleQty += (item.qty + item.freeQty);
      }
    }

    for (var r in saleReturns.where((r) => r.status == "Active" && r.date.isAfter(thirtyDaysAgo))) {
      for (var item in r.items.where((it) => it.medicineID == mid && !it.isBreakage)) {
        returnedQty += (item.qty + item.freeQty);
      }
    }

    double netMonthlySale = grossSaleQty - returnedQty;
    return netMonthlySale < 0 ? 0.0 : netMonthlySale;
  }

  void runAutoShortageScan() {
    shortages.removeWhere((s) => s.source == "Auto");
    for (var m in medicines) {
      double avg = calculateAvgMonthlySale(m.id);
      double requiredStock = avg * 1.5;
      if (m.stock < requiredStock && requiredStock > 0) {
        String cName = "N/A";
        try {
          cName = companies.firstWhere((c) => c.id == m.companyId).name;
        } catch (_) {
          cName = m.companyId.isNotEmpty ? m.companyId : "N/A";
        }

        shortages.add(ShortageItem(
          id: "auto_${m.id}",
          medicineId: m.id,
          medicineName: m.name,
          companyName: cName,
          qtyRequired: requiredStock - m.stock,
          currentStock: m.stock,
          date: DateTime.now(),
          source: "Auto",
        ));
      }
    }
    notifyListeners();
    _autoSyncService.triggerAutoSync();
  }

  void addManualShortage({required Medicine med, required double qty, String cust = ""}) {
    String cName = "N/A";
    try {
      cName = companies.firstWhere((c) => c.id == med.companyId).name;
    } catch (_) {
      cName = med.companyId.isNotEmpty ? med.companyId : "N/A";
    }

    shortages.add(ShortageItem(
      id: "MAN-${DateTime.now().millisecondsSinceEpoch}",
      medicineId: med.id,
      medicineName: med.name,
      companyName: cName,
      qtyRequired: qty,
      currentStock: med.stock,
      date: DateTime.now(),
      customerName: cust,
      source: "Manual",
    ));
    notifyListeners();
    _autoSyncService.triggerAutoSync();
  }

  void deleteShortage(String id) {
    shortages.removeWhere((s) => s.id == id);
    notifyListeners();
    _autoSyncService.triggerAutoSync();
  }


  // ===========================================================================
  // 💰 VOUCHER & ACCOUNTS HELPER ENGINE
  // ===========================================================================
  List<Map<String, dynamic>> getPendingBills(String partyId, bool isReceipt, {String? excludeVoucherId}) {
    return WebAccountsCalculator.getPendingBills(
      partyId: partyId,
      isReceipt: isReceipt,
      sales: sales,
      purchases: purchases,
      vouchers: vouchers,
      excludeVoucherId: excludeVoucherId,
      parties: parties,
      carriedPendingInvoices: carriedPendingInvoices,
    );
  }

  bool isCashLimitExceeded(String partyId, double newAmount) {
    return WebAccountsCalculator.isCashLimitExceeded(
      partyId: partyId,
      newAmount: newAmount,
      vouchers: vouchers,
    );
  }


  void cancelVoucher(String id) {
    int i = vouchers.indexWhere((v) => v.id == id || v.voucherNo == id);
    if (i != -1) {
      final targetV = vouchers[i];
      final String realId = targetV.id;
      final String cleanVNo = targetV.voucherNo.trim().toUpperCase();
      int nextVer = targetV.version + 1;
      final int knownVer = D1SalesLedgerService.getKnownVersion(realId, cleanVNo, "", financialYear);
      if (knownVer >= nextVer) {
        nextVer = knownVer + 1;
      }

      for (int idx = 0; idx < vouchers.length; idx++) {
        if (vouchers[idx].id == realId || (cleanVNo.isNotEmpty && vouchers[idx].voucherNo.trim().toUpperCase() == cleanVNo)) {
          vouchers[idx].status = "Cancelled";
          vouchers[idx].isDeleted = 0;
          if (!vouchers[idx].narration.startsWith("[CANCELLED]")) {
            vouchers[idx].narration = "[CANCELLED] ${vouchers[idx].narration}".trim();
          }
          vouchers[idx].version = nextVer;
          vouchers[idx].updatedAt = DateTime.now().millisecondsSinceEpoch;
        }
      }

      unmarkDeletedId(realId, referenceNo: cleanVNo);
      WebVoucherD1SyncService.onVoucherCancelled(vouchers[i], activeStoreToken, clientSource: "WEB_PORTAL");
      _snapshotActiveFyToVault();
      notifyListeners();
      pushUpdatedDataToCloud();
      _autoSyncService.triggerAutoSync(
        action: 'CANCEL_VOUCHER',
        entityId: realId,
        unmarkedIds: [realId, if (cleanVNo.isNotEmpty) cleanVNo],
      );
    }
  }


  // ===========================================================================
  // 🛡️ CENTRAL ENTERPRISE BATCH MASTER MANAGEMENT (#PH-REV-764)
  // ===========================================================================

  void addBatch(Medicine med, BatchInfo newBatch) {
    final medKey = med.identityKey;
    if (!batchHistory.containsKey(medKey)) {
      batchHistory[medKey] = [];
    }
    if (newBatch.openingQty == 0.0 && newBatch.adjustmentQty == 0.0 && newBatch.qty > 0) {
      newBatch.openingQty = newBatch.qty;
    }
    newBatch.version = 1;
    newBatch.updatedAt = DateTime.now().millisecondsSinceEpoch;
    batchHistory[medKey]!.add(newBatch);

    final syncId = BatchSyncModule.getBatchSyncId(medKey, newBatch.batch);
    unmarkDeletedId(syncId, referenceNo: newBatch.batch);

    if (activeStoreToken.isNotEmpty) {
      BatchSyncModule.onBatchSaved(
        batch: newBatch,
        medIdentityKey: medKey,
        storeToken: activeStoreToken,
        isDelete: false,
      );
    }
    _autoSyncService.triggerAutoSync(
      action: 'BATCH_REGISTERED',
      entityId: syncId,
      unmarkedIds: [syncId, newBatch.batch],
    );
    rebuildInventory();
    _snapshotActiveFyToVault();
    notifyListeners();
    pushUpdatedDataToCloud();
  }

  int updateBatchCascade({
    required Medicine med,
    required String oldBatchNo,
    required String newBatchNo,
    required String newExp,
    required double newMrp,
    required double newPurRate,
    double newRateA = 0.0,
    double newRateB = 0.0,
    double newRateC = 0.0,
  }) {
    final medKey = med.identityKey;
    final mutatedCount = BatchCascadeEngine.cascadeBatchUpdate(
      medicine: med,
      oldBatchNo: oldBatchNo,
      newBatchNo: newBatchNo,
      newExp: newExp,
      newMrp: newMrp,
      newPurRate: newPurRate,
      newRateA: newRateA,
      newRateB: newRateB,
      newRateC: newRateC,
      batchHistory: batchHistory,
      sales: sales,
      purchases: purchases,
      saleChallans: saleChallans,
      purchaseChallans: purchaseChallans,
      saleReturns: saleReturns,
      purchaseReturns: purchaseReturns,
      medicines: medicines,
      storeToken: activeStoreToken,
      companyId: activeStoreToken,
    );

    // Bump version and timestamp on updated batch
    if (batchHistory.containsKey(medKey)) {
      final cleanNew = newBatchNo.trim().toUpperCase();
      final idx = batchHistory[medKey]!.indexWhere((b) => b.batch.trim().toUpperCase() == cleanNew);
      if (idx != -1) {
        final b = batchHistory[medKey]![idx];
        b.version += 1;
        b.updatedAt = DateTime.now().millisecondsSinceEpoch;
        if (activeStoreToken.isNotEmpty) {
          BatchSyncModule.onBatchSaved(
            batch: b,
            medIdentityKey: medKey,
            storeToken: activeStoreToken,
            isDelete: false,
          );
        }
      }
    }

    final newSyncId = BatchSyncModule.getBatchSyncId(medKey, newBatchNo);
    _autoSyncService.triggerAutoSync(
      action: 'BATCH_UPDATED',
      entityId: newSyncId,
      unmarkedIds: [newSyncId, newBatchNo],
    );
    rebuildInventory();
    notifyListeners();
    pushUpdatedDataToCloud();
    return mutatedCount;
  }

  ({bool success, String message, List<BatchUsageAuditRecord> lockingRecords}) deleteBatchSafe({
    required Medicine med,
    required String batchNo,
    String exp = '',
    double mrp = 0.0,
    double purRate = 0.0,
    required String activeFY,
  }) {
    final result = BatchCascadeEngine.deleteBatchSafe(
      medicine: med,
      batchNo: batchNo,
      exp: exp,
      mrp: mrp,
      purRate: purRate,
      activeFY: activeFY,
      batchHistory: batchHistory,
      sales: sales,
      purchases: purchases,
      saleChallans: saleChallans,
      purchaseChallans: purchaseChallans,
      saleReturns: saleReturns,
      purchaseReturns: purchaseReturns,
      medicines: medicines,
      storeToken: activeStoreToken,
      companyId: activeStoreToken,
    );

    if (result.success) {
      final syncId = BatchSyncModule.getBatchSyncId(
        med.identityKey,
        batchNo,
        exp: exp,
        mrp: mrp,
        purRate: purRate,
      );
      final cleanBatch = batchNo.trim().toUpperCase();
      deletedRecordIds.add(syncId);
      if (cleanBatch.isNotEmpty) deletedRecordIds.add(cleanBatch);
      final nowTs = DateTime.now().millisecondsSinceEpoch;
      localTombstoneRegistry[syncId] = nowTs;
      if (cleanBatch.isNotEmpty) localTombstoneRegistry[cleanBatch] = nowTs;
      _saveLocalTombstones();

      _autoSyncService.triggerAutoSync(
        action: 'BATCH_DELETED',
        entityId: syncId,
        deletedIds: [syncId, if (cleanBatch.isNotEmpty) cleanBatch],
      );
      rebuildInventory();
      notifyListeners();
      pushUpdatedDataToCloud();
    }
    return result;
  }

  String _resolveMedBatchKey(String medId) {
    String resolvedKey = medId.trim();
    if (!batchHistory.containsKey(resolvedKey)) {
      try {
        final m = medicines.firstWhere((m) =>
            m.id == medId ||
            m.identityKey == medId ||
            m.name.trim().toUpperCase() == medId.trim().toUpperCase());
        if (batchHistory.containsKey(m.identityKey)) {
          resolvedKey = m.identityKey;
        } else if (batchHistory.containsKey(m.id)) {
          resolvedKey = m.id;
        }
      } catch (_) {}
    }
    return resolvedKey;
  }

  void adjustBatchStock({
    required String medId,
    required String batchNo,
    required double adjQty,
    required String reason,
    String adjustedBy = "User",
    String notes = "",
  }) {
    final String resolvedKey = _resolveMedBatchKey(medId);
    if (batchHistory.containsKey(resolvedKey)) {
      final idx = batchHistory[resolvedKey]!.indexWhere((b) => b.batch.trim().toUpperCase() == batchNo.trim().toUpperCase());
      if (idx != -1) {
        final b = batchHistory[resolvedKey]![idx];
        if (b.adjustmentHistory.isEmpty && b.adjustmentQty != 0) {
          b.adjustmentHistory.add(
            BatchAdjustmentRecord(
              id: "ADJ_LEGACY_${b.batch}",
              timestamp: b.updatedAt > 0 ? b.updatedAt : DateTime.now().millisecondsSinceEpoch,
              previousQty: b.qty - b.adjustmentQty,
              adjustmentQty: b.adjustmentQty,
              newQty: b.qty,
              reason: b.adjReason.isNotEmpty ? b.adjReason : "Stock Correction",
              adjustedBy: "User",
            ),
          );
        }
        double prev = b.qty;
        b.adjustmentQty += adjQty;
        b.adjReason = reason;
        b.version += 1;
        b.updatedAt = DateTime.now().millisecondsSinceEpoch;

        final rec = BatchAdjustmentRecord(
          id: "ADJ_${DateTime.now().millisecondsSinceEpoch}_${b.adjustmentHistory.length + 1}",
          timestamp: DateTime.now().millisecondsSinceEpoch,
          previousQty: prev,
          adjustmentQty: adjQty,
          newQty: prev + adjQty,
          reason: reason,
          adjustedBy: adjustedBy,
          notes: notes,
        );
        b.adjustmentHistory.add(rec);

        if (activeStoreToken.isNotEmpty) {
          BatchSyncModule.onBatchSaved(
            batch: b,
            medIdentityKey: resolvedKey,
            storeToken: activeStoreToken,
            isDelete: false,
          );
        }
        final syncId = BatchSyncModule.getBatchSyncId(resolvedKey, batchNo);
        _autoSyncService.triggerAutoSync(
          action: 'BATCH_ADJUSTED',
          entityId: syncId,
          unmarkedIds: [syncId, batchNo],
        );
        rebuildInventory();
        notifyListeners();
        pushUpdatedDataToCloud();
      }
    }
  }

  bool modifyBatchAdjustmentRecord({
    required String medId,
    required String batchNo,
    required String recordId,
    required double newAdjQty,
    required String newReason,
    String newNotes = "",
    String adjustedBy = "User",
  }) {
    if (newAdjQty == 0) {
      return deleteBatchAdjustmentRecord(
        medId: medId,
        batchNo: batchNo,
        recordId: recordId,
      );
    }
    final String resolvedKey = _resolveMedBatchKey(medId);
    if (!batchHistory.containsKey(resolvedKey)) return false;
    final idx = batchHistory[resolvedKey]!.indexWhere(
      (b) => b.batch.trim().toUpperCase() == batchNo.trim().toUpperCase(),
    );
    if (idx == -1) return false;

    final b = batchHistory[resolvedKey]![idx];
    if (b.adjustmentHistory.isEmpty && b.adjustmentQty != 0) {
      b.adjustmentHistory.add(
        BatchAdjustmentRecord(
          id: "LEGACY_${b.batch}",
          timestamp: b.updatedAt > 0 ? b.updatedAt : DateTime.now().millisecondsSinceEpoch,
          previousQty: b.qty - b.adjustmentQty,
          adjustmentQty: b.adjustmentQty,
          newQty: b.qty,
          reason: b.adjReason.isNotEmpty ? b.adjReason : "Stock Correction",
          adjustedBy: "User",
        ),
      );
    }
    int recIdx = b.adjustmentHistory.indexWhere((r) => r.id == recordId);
    if (recIdx == -1 && recordId.startsWith("LEGACY_") && b.adjustmentHistory.length == 1) {
      recIdx = 0;
    }
    if (recIdx == -1) return false;

    final oldRec = b.adjustmentHistory[recIdx];
    final double deltaDiff = newAdjQty - oldRec.adjustmentQty;

    b.adjustmentHistory[recIdx] = BatchAdjustmentRecord(
      id: oldRec.id.startsWith("LEGACY_")
          ? "ADJ_${DateTime.now().millisecondsSinceEpoch}_1"
          : oldRec.id,
      timestamp: oldRec.timestamp,
      previousQty: oldRec.previousQty,
      adjustmentQty: newAdjQty,
      newQty: oldRec.previousQty + newAdjQty,
      reason: newReason,
      adjustedBy: adjustedBy.isNotEmpty ? adjustedBy : oldRec.adjustedBy,
      notes: newNotes,
    );

    for (int i = recIdx + 1; i < b.adjustmentHistory.length; i++) {
      final cur = b.adjustmentHistory[i];
      final updatedPrev = cur.previousQty + deltaDiff;
      b.adjustmentHistory[i] = BatchAdjustmentRecord(
        id: cur.id,
        timestamp: cur.timestamp,
        previousQty: updatedPrev,
        adjustmentQty: cur.adjustmentQty,
        newQty: updatedPrev + cur.adjustmentQty,
        reason: cur.reason,
        adjustedBy: cur.adjustedBy,
        notes: cur.notes,
      );
    }

    b.adjustmentQty += deltaDiff;
    b.adjReason = b.adjustmentHistory.isNotEmpty ? b.adjustmentHistory.last.reason : "";
    b.version += 1;
    b.updatedAt = DateTime.now().millisecondsSinceEpoch;

    if (activeStoreToken.isNotEmpty) {
      BatchSyncModule.onBatchSaved(
        batch: b,
        medIdentityKey: resolvedKey,
        storeToken: activeStoreToken,
        isDelete: false,
      );
    }
    final syncId = BatchSyncModule.getBatchSyncId(resolvedKey, batchNo);
    _autoSyncService.triggerAutoSync(
      action: 'BATCH_ADJUSTMENT_MODIFIED',
      entityId: syncId,
      unmarkedIds: [syncId, batchNo],
    );
    rebuildInventory();
    notifyListeners();
    pushUpdatedDataToCloud();
    return true;
  }

  bool deleteBatchAdjustmentRecord({
    required String medId,
    required String batchNo,
    required String recordId,
  }) {
    final String resolvedKey = _resolveMedBatchKey(medId);
    if (!batchHistory.containsKey(resolvedKey)) return false;
    final idx = batchHistory[resolvedKey]!.indexWhere(
      (b) => b.batch.trim().toUpperCase() == batchNo.trim().toUpperCase(),
    );
    if (idx == -1) return false;

    final b = batchHistory[resolvedKey]![idx];
    if (b.adjustmentHistory.isEmpty && b.adjustmentQty != 0) {
      b.adjustmentHistory.add(
        BatchAdjustmentRecord(
          id: "LEGACY_${b.batch}",
          timestamp: b.updatedAt > 0 ? b.updatedAt : DateTime.now().millisecondsSinceEpoch,
          previousQty: b.qty - b.adjustmentQty,
          adjustmentQty: b.adjustmentQty,
          newQty: b.qty,
          reason: b.adjReason.isNotEmpty ? b.adjReason : "Stock Correction",
          adjustedBy: "User",
        ),
      );
    }
    int recIdx = b.adjustmentHistory.indexWhere((r) => r.id == recordId);
    if (recIdx == -1 && recordId.startsWith("LEGACY_") && b.adjustmentHistory.length == 1) {
      recIdx = 0;
    }
    if (recIdx == -1) return false;

    final removed = b.adjustmentHistory.removeAt(recIdx);
    final double removedDelta = removed.adjustmentQty;

    for (int i = recIdx; i < b.adjustmentHistory.length; i++) {
      final cur = b.adjustmentHistory[i];
      final updatedPrev = cur.previousQty - removedDelta;
      b.adjustmentHistory[i] = BatchAdjustmentRecord(
        id: cur.id,
        timestamp: cur.timestamp,
        previousQty: updatedPrev,
        adjustmentQty: cur.adjustmentQty,
        newQty: updatedPrev + cur.adjustmentQty,
        reason: cur.reason,
        adjustedBy: cur.adjustedBy,
        notes: cur.notes,
      );
    }

    if (b.adjustmentHistory.isEmpty) {
      b.adjustmentQty = 0.0;
      b.adjReason = "";
    } else {
      b.adjustmentQty -= removedDelta;
      b.adjReason = b.adjustmentHistory.last.reason;
    }
    b.version += 1;
    b.updatedAt = DateTime.now().millisecondsSinceEpoch;

    if (activeStoreToken.isNotEmpty) {
      BatchSyncModule.onBatchSaved(
        batch: b,
        medIdentityKey: resolvedKey,
        storeToken: activeStoreToken,
        isDelete: false,
      );
    }
    final syncId = BatchSyncModule.getBatchSyncId(resolvedKey, batchNo);
    _autoSyncService.triggerAutoSync(
      action: 'BATCH_ADJUSTMENT_DELETED',
      entityId: syncId,
      unmarkedIds: [syncId, batchNo],
    );
    rebuildInventory();
    notifyListeners();
    pushUpdatedDataToCloud();
    return true;
  }

  void updateAppConfig(AppConfig c) {
    c.version += 1;
    c.updatedAt = DateTime.now().millisecondsSinceEpoch;
    appConfig = c;
    if (activeStoreToken.isNotEmpty) {
      SettingsSyncModule.onConfigSaved(c, activeStoreToken, fy: financialYear);
    }
    _autoSyncService.triggerAutoSync(
      action: 'CONFIG_UPDATED',
      entityId: SettingsSyncModule.syncIdConfig,
    );
    notifyListeners();
    pushUpdatedDataToCloud();
  }

  void updateAppConfigWithoutBlockingCloud(AppConfig c) {
    appConfig = c;
    if (activeStoreToken.isNotEmpty) {
      SettingsSyncModule.onConfigSaved(c, activeStoreToken, fy: financialYear);
    }
    _autoSyncService.triggerAutoSync(
      action: 'CONFIG_UPDATED',
      entityId: SettingsSyncModule.syncIdConfig,
    );
    notifyListeners();
  }

  List<NumberingSeries> getSeriesByType(String t) =>
      numberingSeries.where((s) => s.type.toUpperCase() == t.toUpperCase()).toList();

  NumberingSeries? getDefaultSeries(String t) {
    final searchType = t.toUpperCase();
    try {
      return numberingSeries.firstWhere((s) => s.type.toUpperCase() == searchType && s.isDefault && s.isActive);
    } catch (_) {
      try {
        return numberingSeries.firstWhere((s) => s.type.toUpperCase() == searchType && s.isActive);
      } catch (_) {
        if (searchType == "COMMERCIAL_NOTE" || searchType == "CCN" || searchType == "COMMERCIAL") {
          final pref = appConfig.commercialNotePrefix.trim().isNotEmpty
              ? appConfig.commercialNotePrefix.trim()
              : "CCN-";
          return NumberingSeries(
            id: 'sys_COMMERCIAL_NOTE',
            name: 'Commercial Credit Note Default',
            type: 'COMMERCIAL_NOTE',
            prefix: pref,
            startNumber: 1,
            isDefault: true,
            isActive: true,
          );
        }
        return null;
      }
    }
  }

  void addNumberingSeries(NumberingSeries ns) {
    numberingSeries.add(ns);
    if (activeStoreToken.isNotEmpty) {
      SettingsSyncModule.onSeriesSaved(numberingSeries, activeStoreToken, fy: financialYear);
    }
    notifyListeners();
  }

  void updateNumberingSeries(NumberingSeries ns) {
    int i = numberingSeries.indexWhere((x) => x.id == ns.id);
    if (i != -1) {
      numberingSeries[i] = ns;
      if (activeStoreToken.isNotEmpty) {
        SettingsSyncModule.onSeriesSaved(numberingSeries, activeStoreToken, fy: financialYear);
      }
      notifyListeners();
    }
  }

  void deleteNumberingSeries(String id) {
    numberingSeries.removeWhere((x) => x.id == id);
    if (activeStoreToken.isNotEmpty) {
      SettingsSyncModule.onSeriesSaved(numberingSeries, activeStoreToken, fy: financialYear);
    }
    notifyListeners();
  }

  void changeBatchStatus({
    required String medId,
    required String batchNo,
    required String status,
  }) {
    if (batchHistory.containsKey(medId)) {
      final idx = batchHistory[medId]!.indexWhere((b) => b.batch.trim().toUpperCase() == batchNo.trim().toUpperCase());
      if (idx != -1) {
        final b = batchHistory[medId]![idx];
        b.status = status;
        b.version += 1;
        b.updatedAt = DateTime.now().millisecondsSinceEpoch;

        if (activeStoreToken.isNotEmpty) {
          BatchSyncModule.onBatchSaved(
            batch: b,
            medIdentityKey: medId,
            storeToken: activeStoreToken,
            isDelete: false,
          );
        }
        final syncId = BatchSyncModule.getBatchSyncId(medId, batchNo);
        _autoSyncService.triggerAutoSync(
          action: 'BATCH_STATUS_CHANGED',
          entityId: syncId,
          unmarkedIds: [syncId, batchNo],
        );
        rebuildInventory();
        notifyListeners();
        pushUpdatedDataToCloud();
      }
    }
  }


  void createGstDiarySession(GstDiarySession s) {
    final int now = DateTime.now().millisecondsSinceEpoch;
    s.version = s.version <= 0 ? 1 : s.version;
    s.updatedAt = now;
    s.isDeleted = 0;
    unmarkDeletedId(s.id);
    gstDiarySessions.removeWhere((x) => x.id == s.id);
    gstDiarySessions.insert(0, s);
    if (activeStoreToken.isNotEmpty) {
      GstDiaryD1SyncService.onSessionSaved(s, activeStoreToken, clientSource: "WEB_PORTAL");
    }
    _autoSyncService.triggerAutoSync(
      action: 'GST_SESSION_SAVED',
      entityId: s.id,
      unmarkedIds: [s.id],
    );
    notifyListeners();
    pushUpdatedDataToCloud();
  }

  void updateGstDiarySession(GstDiarySession s) {
    int i = gstDiarySessions.indexWhere((x) => x.id == s.id);
    if (i != -1) {
      s.version = gstDiarySessions[i].version + 1;
      s.updatedAt = DateTime.now().millisecondsSinceEpoch;
      s.isDeleted = 0;
      unmarkDeletedId(s.id);
      gstDiarySessions[i] = s;
      if (activeStoreToken.isNotEmpty) {
        GstDiaryD1SyncService.onSessionSaved(s, activeStoreToken, clientSource: "WEB_PORTAL");
      }
      _autoSyncService.triggerAutoSync(
        action: 'GST_SESSION_UPDATED',
        entityId: s.id,
        unmarkedIds: [s.id],
      );
      notifyListeners();
      pushUpdatedDataToCloud();
    }
  }

  void deleteGstDiarySession(String id) {
    String title = "";
    try {
      title = gstDiarySessions.firstWhere((x) => x.id == id).title;
    } catch (_) {}
    gstDiarySessions.removeWhere((x) => x.id == id);
    final int delTime = DateTime.now().millisecondsSinceEpoch;
    localTombstoneRegistry[id] = delTime;
    localTombstoneRegistry[id.toUpperCase()] = delTime;
    deletedRecordIds.add(id);
    deletedRecordIds.add(id.toUpperCase());
    unmarkedRecordIds.remove(id);
    unmarkedRecordIds.remove(id.toUpperCase());
    _saveLocalTombstones();
    if (activeStoreToken.isNotEmpty) {
      GstDiaryD1SyncService.onSessionDeleted(id, activeStoreToken, sessionTitle: title, clientSource: "WEB_PORTAL");
    }
    _autoSyncService.triggerAutoSync(
      action: 'DELETE_GST_SESSION',
      entityId: id,
      deletedIds: [id],
    );
    notifyListeners();
    pushUpdatedDataToCloud();
  }
}
