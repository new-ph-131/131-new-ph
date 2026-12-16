import 'gst/gst_diary/services/gst_diary_d1_sync_service.dart';
import "web_live_sync/sub_views/web_accounts/services/web_voucher_d1_sync_service.dart";
import 'logic/app_accounts_calculator.dart';
import 'logic/master_cascade_service.dart';
import 'logic/product_integrity_service.dart';
import 'logic/party_integrity_service.dart';
import 'sync_core/modules/party_sync_module.dart';
import 'sync_core/modules/company_sync_module.dart';
import 'sync_core/modules/salt_sync_module.dart';
import 'sync_core/modules/route_sync_module.dart';
import 'sync_core/modules/medicine_sync_module.dart';
import "sync_core/d1_sales_ledger_service.dart";
import "sync_core/outbox/sync_queue_manager.dart";
import 'sync_core/modules/sales_sync_module.dart';
import 'sync_core/modules/purchase_sync_module.dart';
import 'sync_core/modules/sale_challan_sync_module.dart';
import 'sync_core/modules/purchase_challan_sync_module.dart';
import 'sync_core/modules/challan_sync_module.dart';
import 'sync_core/modules/settings_sync_module.dart';
import 'sync_core/modules/voucher_sync_module.dart';
import 'sync_core/modules/returns_sync_module.dart';
import 'sync_core/modules/credit_note_sync_module.dart';
import 'sync_core/modules/debit_note_sync_module.dart';
import 'sync_core/modules/batch_sync_module.dart';
import 'sync_core/modules/batch_delta_merge_module.dart';
import 'event_sync_lab/workflow/lab_sync_orchestrator.dart';
// FILE: lib/pharoah_manager.dart (FULLY INTEGRATED, COMPILE-SAFE VERSION)

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:async'; 
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:local_auth/local_auth.dart'; 
import 'package:flutter_secure_storage/flutter_secure_storage.dart'; 
import 'package:shared_preferences/shared_preferences.dart'; // REQUIRED IMPORT

import 'models.dart';
import 'gst/gst_diary/gst_diary_models.dart';
import 'administration/system_user_model.dart';
import 'finance/bank_transaction_model.dart';
import 'demo_data.dart';
import 'inventory_logic_center.dart';
import 'web_live_sync/services/web_batch_resolver.dart';
import 'fy_transfer_engine.dart';
import 'sync_core/multi_fy_cloud_vault.dart';
import 'gateway/company_registry_model.dart';
import 'logic/app_settings_model.dart';
import 'logic/pharoah_numbering_engine.dart';
import 'master_data_library.dart';
import 'batch_sync_engine.dart';
import 'web_live_sync/web_sync_engine.dart';
import 'web_live_sync/weblivetoken.dart';
import 'app_date_logic.dart';
import 'sync_bridge/engines/app_auto_sync_daemon.dart';
import 'realtime_signaling/coordinators/app_realtime_coordinator.dart';
import 'realtime_signaling/engines/fast_pull_engine.dart';
import 'web_live_sync/sync_protocol/tombstone_engine.dart';
import 'sync_bridge/core/sync_tombstone_hub.dart';
import 'web_live_sync/sync_protocol/snapshot_watcher.dart';
import 'sync_core/models/sync_envelope.dart';

class PharoahManager with ChangeNotifier {
  // ===========================================================================
  // 1. GLOBAL STATE & SECURITY VARIABLES (CLASS LEVEL)
  // ===========================================================================
  
  String activeModule = "HOME";
  final Map<String, ({String? shiftedFy, String? billedFy})> _forwardChallanStatusCache = {};

  /// Read-only status of a challan in FYs strictly newer than [currentFY].
  /// Returns `(shiftedFy, billedFy)` for displaying Old-FY `[SHIFTED → ...]` / `[BILLED IN ...]` badges
  /// and enforcing forward Billed delete locks.
  ({String? shiftedFy, String? billedFy}) getForwardChallanStatus(
    String challanId, {
    required bool isPurchase,
  }) {
    final cleanId = challanId.trim();
    if (cleanId.isEmpty) return (shiftedFy: null, billedFy: null);
    final key = '${isPurchase ? 'P' : 'S'}:$cleanId';
    return _forwardChallanStatusCache[key] ?? (shiftedFy: null, billedFy: null);
  }

  /// Resolves the billed invoice number for a challan from active memory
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
      for (final p in purchases) {
        if (p.isDeleted == 1) continue;
        if (p.linkedChallanIds.contains(cleanId) || p.items.any((it) => it.sourceChallanId == cleanId)) {
          final bNo = p.billNo.trim();
          if (bNo.isNotEmpty) return bNo;
        }
      }
    } else {
      for (final c in saleChallans) {
        if (c.id.trim() == cleanId && c.billedInvoiceNo.trim().isNotEmpty) {
          return c.billedInvoiceNo.trim();
        }
      }
      for (final s in sales) {
        if (s.isDeleted == 1) continue;
        if (s.linkedChallanIds.contains(cleanId) || s.items.any((it) => it.sourceChallanId == cleanId)) {
          final bNo = s.billNo.trim();
          if (bNo.isNotEmpty) return bNo;
        }
      }
    }
    return null;
  }

  Future<void> _refreshForwardChallanStatusCache() async {
    _forwardChallanStatusCache.clear();
    if (activeCompany == null || activeCompany!.fYears.length < 2 || currentFY.trim().isEmpty) {
      return;
    }
    try {
      final root = await getApplicationDocumentsDirectory();
      final basePath = '${root.path}/Pharoah_Data/${activeCompany!.id}/${activeCompany!.businessType}';
      final List<String> years = AppDateLogic.sortFYList(activeCompany!.fYears);
      final String normCurr = normalizeFyString(currentFY);
      final int currIdx = years.indexWhere((y) => normalizeFyString(y) == normCurr);
      if (currIdx == -1 || currIdx >= years.length - 1) return;

      for (int i = currIdx + 1; i < years.length; i++) {
        final String fy = years[i];
        for (final isPur in const [false, true]) {
          final String fn = isPur ? 'p_challan.json' : 's_challan.json';
          final File f = File('$basePath/$fy/$fn');
          if (!await f.exists()) continue;
          try {
            final raw = jsonDecode(await f.readAsString());
            if (raw is! List) continue;
            for (final item in raw) {
              if (item is! Map) continue;
              if ((item['isDeleted'] ?? 0) == 1) continue;
              final String cid = (item['id'] ?? '').toString().trim();
              if (cid.isEmpty) continue;
              final String st = (item['status'] ?? 'Pending').toString().trim();
              final String rawBilledFy = (item['billedInFy'] ?? item['billed_in_fy'] ?? '').toString().trim();
              final String actualBilledFy = rawBilledFy.isNotEmpty ? normalizeFyString(rawBilledFy) : '';
              final String key = '${isPur ? 'P' : 'S'}:$cid';
              final prev = _forwardChallanStatusCache[key] ?? (shiftedFy: null, billedFy: null);
              if (st == 'Billed') {
                // 🛡️ FY-ISOLATION: Only tag billedFy if the bill was NOT generated in the current or prior FY.
                final bool billedInPriorOrCurrentFy = actualBilledFy.isNotEmpty && compareFyStrings(actualBilledFy, normCurr) <= 0;
                _forwardChallanStatusCache[key] = (
                  shiftedFy: prev.shiftedFy ?? fy,
                  billedFy: !billedInPriorOrCurrentFy
                      ? (actualBilledFy.isNotEmpty ? actualBilledFy : fy)
                      : prev.billedFy,
                );
              } else {
                _forwardChallanStatusCache[key] = (
                  shiftedFy: prev.shiftedFy ?? fy,
                  billedFy: prev.billedFy,
                );
              }
            }
          } catch (_) {}
        }
      }
    } catch (_) {}
  } 
  // --- CONDITIONAL BATCH FILTER WATCHDOG (NEW) ---
  // Yeh tabhi true dega jab company ke paas 1 se zyada Financial Years honge
  bool get showBatchFilter => activeCompany != null && activeCompany!.fYears.length > 1;
  
  // --- 🛡️ NEW SECURITY & AUTO-LOCK STATE ---
  bool isAppLocked = false;           
  Timer? _inactivityTimer; 
  Timer? _backgroundLockTimer;
  final _auth = LocalAuthentication(); 
  final _secureStorage = const FlutterSecureStorage(); 

  // --- DATA LISTS ---
  List<Medicine> medicines = [];
  List<Salesman> salesmen = []; 
  List<SystemUser> systemUsers = []; 
  SystemUser? loggedInStaff;
  List<Party> parties = []; 
  List<RouteArea> routes = []; 
  List<Company> companies = [];
  List<Salt> salts = []; 
  List<DrugType> drugTypes = []; 
  List<Bank> banks = [];
  List<ChequeEntry> cheques = []; 
  List<ShortageItem> shortages = [];
  List<NumberingSeries> numberingSeries = []; 
  List<Sale> sales = [];
  List<GstDiarySession> gstDiarySessions = []; 
  List<Purchase> purchases = [];
  List<SaleChallan> saleChallans = []; 
  List<PurchaseChallan> purchaseChallans = [];
  List<SaleReturn> saleReturns = []; 
  List<PurchaseReturn> purchaseReturns = [];
  List<Voucher> vouchers = []; 
  List<Map<String, dynamic>> carriedPendingInvoices = [];
  List<LogEntry> logs = []; 
  Map<String, List<BatchInfo>> batchHistory = {};
  AppConfig config = AppConfig(); 
  List<CompanyProfile> companiesRegistry = [];
  CompanyProfile? activeCompany; 
  String currentFY = ""; 
  bool isAdminAuthenticated = false;

  PharoahManager() { initRegistry(); }

  // ===========================================================================
  // 2. NAVIGATION & DYNAMIC MENU GETTERS
  // ===========================================================================

  
  List<BatchInfo> getBatchesForMedicine(Medicine med) {
    return WebBatchResolver.resolveBatchesForMedicine(med, batchHistory);
  }

  void rebuildInventory() {
    InventoryLogicCenter.rebuildAllInventory(
      medicines: medicines,
      batchHistory: batchHistory,
      purchases: purchases,
      sales: sales,
      saleReturns: saleReturns,
      purchaseReturns: purchaseReturns,
      saleChallans: saleChallans,
      purchaseChallans: purchaseChallans,
    );
    notifyListeners();
  }

  void updateModule(String newModule) {
    activeModule = newModule;
    notifyListeners();
  }

  List<ModuleAction> get mainMenuActions => [
    ModuleAction(title: "BILLING", icon: Icons.receipt_long, color: Colors.blue, navModule: "BILLING"),
    ModuleAction(title: "CHALLANS", icon: Icons.local_shipping, color: Colors.teal, navModule: "CHALLANS"),
    ModuleAction(title: "RETURNS", icon: Icons.assignment_return, color: Colors.red, navModule: "RETURNS"),
    ModuleAction(title: "INVENTORY", icon: Icons.inventory, color: Colors.purple, navModule: "INVENTORY"),
    ModuleAction(title: "ACCOUNTS", icon: Icons.account_balance_wallet, color: Colors.indigo, navModule: "ACCOUNTS"),
    ModuleAction(title: "MASTERS", icon: Icons.stars, color: Colors.orange, navModule: "MASTERS"),
    ModuleAction(title: "MODIFICATIONS", icon: Icons.edit_note_rounded, color: Colors.blueGrey, navModule: "GO_MODIFICATION"),
    ModuleAction(title: "GST", icon: Icons.verified, color: Colors.green, navModule: "GST"),
    ModuleAction(title: "DATA HUB", icon: Icons.cloud_sync, color: Colors.teal, navModule: "GO_DATA_HUB"),
  ];

  List<ModuleAction> get billingActions => [
    ModuleAction(title: "New Sale", icon: Icons.add_shopping_cart, color: Colors.blue, navModule: "GO_SALE"),
    ModuleAction(title: "Purchase", icon: Icons.downloading, color: Colors.orange, navModule: "GO_PURCHASE"),
    ModuleAction(title: "STITCHER", icon: Icons.auto_fix_high, color: Colors.teal, navModule: "GO_STITCHER_WIZARD"),
    ModuleAction(title: "Sale Reg", icon: Icons.description, color: Colors.blue, navModule: "GO_SALE_REG"),
    ModuleAction(title: "Pur Reg", icon: Icons.history, color: Colors.brown, navModule: "GO_PUR_REG"),
  ];

  List<ModuleAction> get challanActions => [
    ModuleAction(title: "Sale Challan", icon: Icons.local_shipping, color: Colors.teal, navModule: "GO_CHALLAN_SALE"),
    ModuleAction(title: "Pur Challan", icon: Icons.inventory_2, color: Colors.orange, navModule: "GO_CHALLAN_PUR"),
    ModuleAction(title: "Sale Reg", icon: Icons.list, color: Colors.indigo, navModule: "GO_CHALLAN_SALE_REG"),
    ModuleAction(title: "Pur Reg", icon: Icons.history_edu, color: Colors.amber, navModule: "GO_CHALLAN_PUR_REG"),
  ];

  List<ModuleAction> get returnActions => [
    ModuleAction(title: "Credit Note", icon: Icons.assignment_return, color: Colors.red, navModule: "GO_RETURN_SALE"),
    ModuleAction(title: "Debit Note", icon: Icons.remove_shopping_cart, color: Colors.brown, navModule: "GO_RETURN_PUR"),
    ModuleAction(title: "Return Reg", icon: Icons.format_list_bulleted, color: Colors.red.shade900, navModule: "GO_RETURN_SALE_REG"),
  ];

  List<ModuleAction> get inventoryActions => [
    ModuleAction(title: "Stock", icon: Icons.view_in_ar, color: Colors.purple, navModule: "GO_STOCK"),
    ModuleAction(title: "Shortage", icon: Icons.trending_down, color: Colors.red, navModule: "GO_SHORTAGE"),
    ModuleAction(title: "Ledger", icon: Icons.menu_book, color: Colors.blueGrey, navModule: "GO_ITEM_LEDGER"),
  ];

  List<ModuleAction> get accountsActions => [
    ModuleAction(title: "Daybook", icon: Icons.event_note, color: Colors.blueGrey, navModule: "GO_DAYBOOK"),
    ModuleAction(title: "Ledgers", icon: Icons.people, color: Colors.indigo, navModule: "GO_LEDGERS"),
    ModuleAction(title: "Receipts", icon: Icons.add_chart, color: Colors.green, navModule: "GO_RECEIPT"),
    ModuleAction(title: "Payments", icon: Icons.analytics, color: Colors.red, navModule: "GO_PAYMENT"),
    ModuleAction(title: "Audit History", icon: Icons.history_edu_rounded, color: Colors.orange.shade900, navModule: "GO_HISTORY"),
    ModuleAction(title: "STATEMENTS", icon: Icons.analytics_rounded, color: Colors.indigo.shade900, navModule: "GO_STATEMENT_HUB"),
  ];

  List<ModuleAction> get mastersActions => [
    ModuleAction(title: "Parties", icon: Icons.group_add, color: Colors.indigo, navModule: "GO_M_PARTY"),
    ModuleAction(title: "Items", icon: Icons.medication, color: Colors.purple, navModule: "GO_M_ITEM"),
    ModuleAction(title: "Series", icon: Icons.format_list_numbered, color: Colors.blue, navModule: "GO_M_SERIES"),
    ModuleAction(title: "Staff", icon: Icons.admin_panel_settings, color: Colors.red, navModule: "GO_M_STAFF"),
    ModuleAction(title: "User Control", icon: Icons.security_rounded, color: Colors.red.shade900, navModule: "GO_USER_CONTROL"),
    ModuleAction(title: "Batches", icon: Icons.layers, color: Colors.blueGrey, navModule: "GO_M_BATCH"),
    ModuleAction(title: "CA Profile", icon: Icons.assignment_ind_rounded, color: Colors.orange.shade900, navModule: "GO_CA_PROFILE"),
    ModuleAction(title: "Routes", icon: Icons.map, color: Colors.teal, navModule: "GO_M_ROUTE"),
    ModuleAction(title: "Company", icon: Icons.business, color: Colors.brown, navModule: "GO_M_COMP"),
    ModuleAction(title: "Salt Master", icon: Icons.science, color: Colors.deepOrange, navModule: "GO_M_SALT"),
  ];

  List<ModuleAction> get gstActions => [
    ModuleAction(title: "GSTR-1", icon: Icons.assignment, color: Colors.green, navModule: "GO_GST_1"),
    ModuleAction(title: "GSTR-3B", icon: Icons.summarize, color: Colors.blue, navModule: "GO_GST_3B"),
    ModuleAction(title: "GSTR-2", icon: Icons.shopping_cart_checkout_rounded, color: const Color(0xFFD97706), navModule: "GO_GST_2"),
    ModuleAction(title: "Portal", icon: Icons.fact_check, color: Colors.teal, navModule: "GO_GST_RECON"),
    ModuleAction(title: "E-Way Bill", icon: Icons.local_shipping_outlined, color: const Color(0xFF6366F1), navModule: "GO_EWAY"),
    if (config.developerAllowGstDiaryToUser && config.userEnableGstDiary)
      ModuleAction(title: "GST Diary", icon: Icons.menu_book_rounded, color: const Color(0xFF8B5CF6), navModule: "GO_GST_DIARY"),
  ];

  // ===========================================================================
  // 3. SECURITY & AUTH LOGIC
  // ===========================================================================

  void authenticateAdmin(bool status) { 
    isAdminAuthenticated = status; 
    if (status) {
      isAppLocked = false;
      resetInactivityTimer();
    }
    notifyListeners(); 
  }

  void resetInactivityTimer() {
    if (activeCompany == null || activeCompany!.autoLockMinutes == 0) return;
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(Duration(minutes: activeCompany!.autoLockMinutes), () {
      lockApp(); 
    });
  }

  void lockApp() {
    if (isAppLocked || activeCompany == null) return;
    isAppLocked = true;
    notifyListeners();
  }

  Future<bool> authenticateBiometric() async {
    try {
      bool canCheck = await _auth.canCheckBiometrics || await _auth.isDeviceSupported();
      if (!canCheck) return false;
      bool didAuthenticate = await _auth.authenticate(
        localizedReason: 'Scan fingerprint to unlock ERP',
        options: const AuthenticationOptions(stickyAuth: true, biometricOnly: true),
      );
      if (didAuthenticate) {
        isAppLocked = false;
        resetInactivityTimer();
        notifyListeners();
      }
      return didAuthenticate;
    } catch (e) { return false; }
  }

  Future<void> saveSecureToken(String password) async {
    if (activeCompany == null) return;
    await _secureStorage.write(key: 'auth_${activeCompany!.id}', value: password);
  }

  Future<String?> getSecureToken() async {
    if (activeCompany == null) return null;
    return await _secureStorage.read(key: 'auth_${activeCompany!.id}');
  }

  void handleAppLifecycle(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      if (activeCompany != null && activeCompany!.autoLockMinutes > 0) {
        _backgroundLockTimer?.cancel();
        _backgroundLockTimer = Timer(const Duration(seconds: 60), () {
          lockApp(); 
        });
      }
    } 
    else if (state == AppLifecycleState.resumed) {
      _backgroundLockTimer?.cancel(); 
      debugPrint("🛡️ System: Welcome back! Lock cancelled via Grace Period.");
    }
  }

  // ===========================================================================
  // 4. REGISTRY & PERSISTENCE
  // ===========================================================================

  Future<void> initRegistry() async {
    try {
      final root = await getApplicationDocumentsDirectory(); 
      final file = File('${root.path}/pharoah_registry.json');
      if (await file.exists()) { 
        try { 
          List l = jsonDecode(await file.readAsString()); 
          companiesRegistry = l.map((e) => CompanyProfile.fromMap(e)).toList(); 
        } catch (e) { debugPrint("Registry error: $e"); } 
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> saveRegistry() async {
    final root = await getApplicationDocumentsDirectory();
    await File('${root.path}/pharoah_registry.json').writeAsString(jsonEncode(companiesRegistry.map((e) => e.toMap()).toList()));
    notifyListeners();
  }

  
  bool _isSwitchingYear = false;

  Future<void> switchYear(String year) async {
    if (_isSwitchingYear) return;
    _isSwitchingYear = true;
    try {
      // 🛡️ STRICT ORDERING: Flush and await any pending old-FY disk saves / delete-recovery tasks
      // BEFORE changing currentFY or reading prevFY files for carry-forward!
      await flushPendingMutations();
      await AppRealtimeCoordinator.instance.flushPendingPushBeforeSwitch(this);
      AppRealtimeCoordinator.instance.stop(ph: this);
      FastPullEngine.invalidateInFlightPulls();
      currentFY = year.trim();
      activeModule = "HOME";
      D1SalesLedgerService.activeFinancialYear = currentFY;
      notifyListeners();
      if (activeCompany != null) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('active_fy_${activeCompany!.id}', currentFY);
        await prefs.setString('last_active_fy_for_${activeCompany!.id}', currentFY);
      }
      await syncPendingChallansFromPreviousYears(targetYear: currentFY);
      await loadAllData();
    } finally {
      _isSwitchingYear = false;
    }
  }

  Future<void> loginToCompany(CompanyProfile c, String fy) async { 
    AppRealtimeCoordinator.instance.stop();
    FastPullEngine.invalidateInFlightPulls();
    final Set<String> mergedFys = {
      ...c.fYears.map((e) => e.trim()).where((e) => e.isNotEmpty),
      if (activeCompany != null && activeCompany!.id == c.id)
        ...activeCompany!.fYears.map((e) => e.trim()).where((e) => e.isNotEmpty),
      for (final regComp in companiesRegistry.where((rc) => rc.id == c.id))
        ...regComp.fYears.map((e) => e.trim()).where((e) => e.isNotEmpty),
      if (fy.trim().isNotEmpty) fy.trim(),
    };
    final List<String> sortedFys = AppDateLogic.sortFYList(mergedFys);
    final map = c.toMap();
    map['fYears'] = sortedFys;
    activeCompany = CompanyProfile.fromMap(map);
    final int regIdx = companiesRegistry.indexWhere((rc) => rc.id == c.id);
    if (regIdx != -1) {
      companiesRegistry[regIdx] = activeCompany!;
    }
    currentFY = fy.trim(); 
    activeModule = "HOME";
    D1SalesLedgerService.activeFinancialYear = currentFY;
    
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('active_fy_${c.id}', currentFY); 
    await prefs.setString('last_active_fy_for_${c.id}', currentFY); 
    
    // 🛡️ Data fully loaded from disk before notifying listeners to prevent freeze and empty screen flashes
    await loadAllData(); 
  }

  /// Exits the active Financial Year back to CompanyControlPanelView (LOGIN TO WORK / MAINTENANCE / NEW YEAR)
  /// without forcing the user to re-enter username/password.
  void exitYearToControlPanel() {
    AppAutoSyncDaemon.instance.stop();
    FastPullEngine.invalidateInFlightPulls();
    currentFY = "";
    activeModule = "HOME";
    if (activeCompany != null) {
      AppRealtimeCoordinator.instance.start(this);
    } else {
      AppRealtimeCoordinator.instance.stop(ph: this);
    }
    notifyListeners();
  }

  void clearSession() { 
    FastPullEngine.invalidateInFlightPulls();
    activeCompany = null; 
    currentFY = ""; 
    activeModule = "HOME";
    isAdminAuthenticated = false; 
    isAppLocked = false;
    _inactivityTimer?.cancel();
    loggedInStaff = null; 
    config = AppConfig();
    sales.clear();
    purchases.clear();
    vouchers.clear();
    saleChallans.clear();
    purchaseChallans.clear();
    saleReturns.clear();
    purchaseReturns.clear();
    cheques.clear();
    logs.clear();
    batchHistory.clear();
    PharoahNumberingEngine.clearActiveCompanyScopes();
    AppRealtimeCoordinator.instance.stop();
    AppAutoSyncDaemon.instance.stop();
    notifyListeners(); 
  }

  Future<String> getWorkingPath() async {
    if (activeCompany == null || currentFY.isEmpty) return "";
    final root = await getApplicationDocumentsDirectory();
    final dir = Directory('${root.path}/Pharoah_Data/${activeCompany!.id}/${activeCompany!.businessType}/$currentFY');
    if (!await dir.exists()) await dir.create(recursive: true); 
    return dir.path;
  }

  Future<void> _saveQueue = Future.value();
  Future<void> get pendingSaveFuture => _saveQueue;
  final Set<Future<void>> _pendingDiskMutationTasks = <Future<void>>{};

  Future<void> _trackDiskMutationTask(Future<void> task) {
    late final Future<void> tracked;
    tracked = task.catchError((_) {}).whenComplete(() {
      _pendingDiskMutationTasks.remove(tracked);
    });
    _pendingDiskMutationTasks.add(tracked);
    return tracked;
  }

  /// Awaits any in-flight [save] queue and tracked background delete/challan propagation tasks.
  Future<void> flushPendingMutations() async {
    while (true) {
      final Future<void> saveSnapshot = _saveQueue;
      final List<Future<void>> taskSnapshot = List<Future<void>>.from(_pendingDiskMutationTasks);
      await saveSnapshot;
      if (taskSnapshot.isNotEmpty) {
        await Future.wait(taskSnapshot);
      }
      if (identical(_saveQueue, saveSnapshot) && _pendingDiskMutationTasks.isEmpty) {
        break;
      }
    }
  }

  Future<void> save({bool triggerCloudSync = true}) {
    final next = _saveQueue.then((_) => _performSave(triggerCloudSync: triggerCloudSync));
    _saveQueue = next.catchError((_) {});
    return next;
  }

  Future<void> _performSave({bool triggerCloudSync = true}) async {
    final dir = await getWorkingPath(); 
    if (dir.isEmpty) return;
    Future _w(String n, List data) async => await File('$dir/$n').writeAsString(jsonEncode(data.map((e) => e.toMap()).toList()));
    
    await _w('meds.json', medicines); 
    await _w('parts.json', parties); 
    await _w('sales.json', sales);
    await _w('purc.json', purchases); 
    await _w('vouc.json', vouchers); 
    await _w('sys_users.json', systemUsers);
    await _w('series.json', numberingSeries); 
    await _w('s_challan.json', saleChallans); 
    await _w('p_challan.json', purchaseChallans);
    await _w('s_return.json', saleReturns); 
    await _w('p_return.json', purchaseReturns); 
    await _w('cheques.json', cheques);
    await _w('shortage.json', shortages); 
    await _w('logs.json', logs); 
    await _w('routs.json', routes);
    await _w('comps.json', companies); 
    await _w('salts.json', salts); 
    await _w('dtypes.json', drugTypes); 
    await _w('banks.json', banks);
    await _w('gst_sessions.json', gstDiarySessions);
    
    await File('$dir/bats.json').writeAsString(jsonEncode(batchHistory.map((k, v) => MapEntry(k, v.map((b) => b.toMap()).toList()))));
    await File('$dir/config.json').writeAsString(jsonEncode(config.toMap()));
    D1SalesLedgerService.activeFinancialYear = currentFY;

    // 🏛️ MARG-STYLE AUTO-CASCADE ON BACK-YEAR EDIT:
    // If user is editing a historical/back Financial Year (e.g. 2025-26), automatically cascade
    // the updated closing balances & batch stocks forward to 2026-27 (and any newer years)!
    if (activeCompany != null &&
        activeCompany!.fYears.length > 1 &&
        currentFY.isNotEmpty) {
      final sortedFys = AppDateLogic.sortFYList(activeCompany!.fYears);
      if (sortedFys.isNotEmpty && currentFY != sortedFys.last) {
        await syncOpeningBalancesFromPreviousYear(
          startYear: currentFY,
          onStepProgress: (_, __) {},
          reloadActiveYearAtEnd: false,
        );
      }
    }

    notifyListeners();
    if (triggerCloudSync) {
      // ⚡ 1000-IQ ZERO-LAG SILENT AUTO-SYNC (Single Unified Debounced Push via AppRealtimeCoordinator)
      AppRealtimeCoordinator.instance.notifyAppMutation(this);
      LabSyncOrchestrator.instance.addLog("📤 [APP] Queued unified cloud sync push (#PH-REV-787)");
    }
  }

  Future<void> loadAllData() async {
    final dir = await getWorkingPath(); 
    if (dir.isEmpty) {
      notifyListeners();
      return;
    }
    D1SalesLedgerService.activeFinancialYear = currentFY;
    await D1SalesLedgerService.loadPersistedGravestones();
    await PharoahNumberingEngine.loadFromPrefs();
    SharedPreferences.getInstance().then((prefs) {
      final bool pausedByUser = prefs.getBool('is_cloud_sync_paused_by_user') ?? false;
      if (!pausedByUser) {
        prefs.setBool('is_live_web_active', true);
      }
    });

    try {
      // Self-heal Old FY directory if meds.json is missing but another FY folder has fy_vault.json or master files
      final medsFile = File('$dir/meds.json');
      if (!medsFile.existsSync() && activeCompany != null && activeCompany!.fYears.length > 1) {
        try {
          final root = await getApplicationDocumentsDirectory();
          final basePath = '${root.path}/Pharoah_Data/${activeCompany!.id}/${activeCompany!.businessType}';
          bool hydratedFromVault = false;
          for (final otherFy in activeCompany!.fYears.reversed) {
            if (otherFy == currentFY) continue;
            final vaultFile = File('$basePath/$otherFy/fy_vault.json');
            if (vaultFile.existsSync()) {
              final vaultMap = MultiFyCloudVault.parseFyVault({'fy_vault.json': vaultFile.readAsStringSync()});
              if (vaultMap.containsKey(currentFY) && vaultMap[currentFY]!.isNotEmpty) {
                for (final entry in vaultMap[currentFY]!.entries) {
                  if (entry.key == 'fy_vault.json') continue;
                  await File('$dir/${entry.key}').writeAsString(entry.value);
                }
                hydratedFromVault = true;
                break;
              }
            }
          }
          if (!hydratedFromVault) {
            for (final otherFy in activeCompany!.fYears.reversed) {
              if (otherFy == currentFY) continue;
              final otherMeds = File('$basePath/$otherFy/meds.json');
              if (otherMeds.existsSync()) {
                for (final masterName in const ['meds.json', 'parts.json', 'comps.json', 'salts.json', 'routs.json', 'dtypes.json', 'banks.json', 'config.json', 'sys_users.json']) {
                  final src = File('$basePath/$otherFy/$masterName');
                  final dst = File('$dir/$masterName');
                  if (src.existsSync() && !dst.existsSync()) {
                    await dst.writeAsString(await src.readAsString());
                  }
                }
                break;
              }
            }
          }
        } catch (e) {
          debugPrint("⚠ [loadAllData] Self-heal FY folder notice: $e");
        }
      }

      dynamic load(String n) {
        try {
          final f = File('$dir/$n');
          if (!f.existsSync()) return null;
          final raw = f.readAsStringSync().trim();
          if (raw.isEmpty) return null;
          return jsonDecode(raw);
        } catch (e) {
          debugPrint("⚠ [loadAllData] Failed to parse $n in $currentFY: $e");
          return null;
        }
      }

      List<T> loadList<T>(String n, T Function(Map<String, dynamic>) fromMap, [List<T>? fallback]) {
        final raw = load(n);
        if (raw is! List) return fallback ?? <T>[];
        final List<T> result = <T>[];
        for (final item in raw) {
          try {
            if (item is Map) {
              result.add(fromMap(Map<String, dynamic>.from(item)));
            }
          } catch (_) {}
        }
        return result;
      }

      var cData = load('config.json');
      if (cData is Map) {
        try {
          config = AppConfig.fromMap(Map<String, dynamic>.from(cData));
        } catch (_) {
          config = AppConfig();
        }
      } else {
        config = AppConfig();
      }

      medicines = loadList<Medicine>('meds.json', (e) => Medicine.fromMap(e), DemoData.getMedicines());
      parties = loadList<Party>('parts.json', (e) => Party.fromMap(e), [DemoData.getDemoParty(), Party(id: 'cash', name: "CASH", group: "Cash in Hand")]);
      companies = loadList<Company>('comps.json', (e) => Company.fromMap(e), MasterDataLibrary.getTopCompanies());
      salts = loadList<Salt>('salts.json', (e) => Salt.fromMap(e), MasterDataLibrary.getTopSalts());
      drugTypes = loadList<DrugType>('dtypes.json', (e) => DrugType.fromMap(e), MasterDataLibrary.getDrugTypes());

      sales = loadList<Sale>('sales.json', (e) => Sale.fromMap(e))
          .where((s) =>
              s.isDeleted != 1 &&
              !s.id.startsWith('SESS_') &&
              s.id != 'APP_CONFIG_MASTER' &&
              s.billNo.trim().isNotEmpty &&
              !(s.items.isEmpty && s.totalAmount <= 0) &&
              !D1SalesLedgerService.isBillDeleted(s.id, s.billNo, "", currentFY))
          .toList();
      purchases = loadList<Purchase>('purc.json', (e) => Purchase.fromMap(e))
          .where((p) => p.isDeleted != 1 && !D1SalesLedgerService.isPurchaseDeleted(p.id, p.partyId, p.billNo, p.internalNo, currentFY, p.updatedAt))
          .toList();
      vouchers = loadList<Voucher>('vouc.json', (e) => Voucher.fromMap(e))
          .where((v) => v.isDeleted != 1 && !D1SalesLedgerService.isBillDeleted(v.id, v.voucherNo, "", currentFY))
          .toList();
      saleChallans = loadList<SaleChallan>('s_challan.json', (e) => SaleChallan.fromMap(e)).where((c) {
        if (c.isDeleted == 1) return false;
        if (isFutureFyRecord(c.effectiveOriginalFy, currentFY)) return false;
        final String cFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : currentFY;
        if (c.status == "Pending" || c.status == "Active" || c.status == "Billed" || c.status == "Cancelled") {
          return !D1SalesLedgerService.isSaleChallanIdDeleted(c.id, cFy);
        }
        return !D1SalesLedgerService.isSaleChallanDeleted(c.id, c.billNo, cFy, c.updatedAt);
      }).toList();
      purchaseChallans = loadList<PurchaseChallan>('p_challan.json', (e) => PurchaseChallan.fromMap(e)).where((c) {
        if (c.isDeleted == 1) return false;
        if (isFutureFyRecord(c.effectiveOriginalFy, currentFY)) return false;
        final String cFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : currentFY;
        if (c.status == "Pending" || c.status == "Active" || c.status == "Billed" || c.status == "Cancelled") {
          return !D1SalesLedgerService.isPurchaseIdDeleted(c.id, cFy);
        }
        return !D1SalesLedgerService.isPurchaseChallanDeleted(c.id, c.partyId, c.billNo, c.internalNo, cFy, c.updatedAt);
      }).toList();
      final String? activeLiveToken = activeCompany != null
          ? await WebLiveToken.getToken(activeCompany!.id)
          : null;
      final List<String> activeScopes = [
        if (activeCompany != null && activeCompany!.id.trim().isNotEmpty) activeCompany!.id.trim(),
        if (activeLiveToken != null && activeLiveToken.trim().isNotEmpty) activeLiveToken.trim(),
      ];
      PharoahNumberingEngine.setActiveCompanyScopes(activeScopes);
      PharoahNumberingEngine.absorbChallanHwmState(
        hwm: config.challanHwm,
        meta: config.challanHwmMeta,
        companyScopes: activeScopes,
      );
      if (activeCompany != null && currentFY.isNotEmpty) {
        final bool healed = await PharoahNumberingEngine.reconcileLegacyHwmOnLoad(
          companyID: activeCompany!.id,
          fy: currentFY,
          config: config,
          saleChallans: saleChallans,
          purchaseChallans: purchaseChallans,
        );
        if (healed) {
          await File('$dir/config.json').writeAsString(jsonEncode(config.toMap()));
        }
      }
      if (activeCompany != null) {
        for (final sc in saleChallans) {
          final String scFy = normalizeFyString(sc.effectiveOriginalFy.isNotEmpty ? sc.effectiveOriginalFy : currentFY);
          if (scFy == normalizeFyString(currentFY)) {
            final String scPrefix = _extractAlphaPrefix(sc.billNo);
            if (scPrefix.isNotEmpty) {
              await PharoahNumberingEngine.recordChallanHwm(
                companyID: activeCompany!.id,
                type: "SALE_CHALLAN",
                prefix: scPrefix,
                number: sc.billNo,
                fy: scFy,
                env: PharoahNumberingEngine.isWebChallanRecord(sc) ? "WEB" : "APP",
                config: config,
              );
            }
          }
        }
        for (final pc in purchaseChallans) {
          final String pcFy = normalizeFyString(pc.effectiveOriginalFy.isNotEmpty ? pc.effectiveOriginalFy : currentFY);
          if (pcFy == normalizeFyString(currentFY)) {
            final String pcPrefix = _extractAlphaPrefix(pc.internalNo);
            if (pcPrefix.isNotEmpty) {
              await PharoahNumberingEngine.recordChallanHwm(
                companyID: activeCompany!.id,
                type: "PURCHASE_CHALLAN",
                prefix: pcPrefix,
                number: pc.internalNo,
                fy: pcFy,
                env: PharoahNumberingEngine.isWebChallanRecord(pc) ? "WEB" : "APP",
                config: config,
              );
            }
          }
        }
      }
      saleReturns = loadList<SaleReturn>('s_return.json', (e) => SaleReturn.fromMap(e))
          .where((r) => r.isDeleted != 1 && !D1SalesLedgerService.isBillDeleted(r.id, r.billNo, "", currentFY))
          .toList();
      purchaseReturns = loadList<PurchaseReturn>('p_return.json', (e) => PurchaseReturn.fromMap(e))
          .where((r) => r.isDeleted != 1 && !D1SalesLedgerService.isBillDeleted(r.id, r.billNo, "", currentFY))
          .toList();
      cheques = loadList<ChequeEntry>('cheques.json', (e) => ChequeEntry.fromMap(e));
      shortages = loadList<ShortageItem>('shortage.json', (e) => ShortageItem.fromMap(e));
      logs = loadList<LogEntry>('logs.json', (e) => LogEntry.fromMap(e));
      routes = loadList<RouteArea>('routs.json', (e) => RouteArea.fromMap(e));
      banks = loadList<Bank>('banks.json', (e) => Bank.fromMap(e));
      gstDiarySessions = loadList<GstDiarySession>('gst_sessions.json', (e) => GstDiarySession.fromMap(e));

      numberingSeries = loadList<NumberingSeries>('series.json', (e) => NumberingSeries.fromMap(e));
      final loadedUsers = loadList<SystemUser>('sys_users.json', (e) => SystemUser.fromMap(e));
      if (loadedUsers.isNotEmpty) {
        systemUsers = loadedUsers;
      }

      carriedPendingInvoices = (load('pending_invoices.json') as List?)
              ?.whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList() ??
          [];
      batchHistory.clear();
      var bD = load('bats.json');
      if (bD is Map) {
        bD.forEach((k, v) {
          if (v is List) {
            final List<BatchInfo> bList = <BatchInfo>[];
            for (final b in v) {
              try {
                if (b is Map) bList.add(BatchInfo.fromMap(Map<String, dynamic>.from(b)));
              } catch (_) {}
            }
            batchHistory[k.toString()] = bList;
          }
        });
      }

      InventoryLogicCenter.rebuildAllInventory(
        medicines: medicines, 
        batchHistory: batchHistory, 
        purchases: purchases, 
        sales: sales,
        saleReturns: saleReturns,      
        purchaseReturns: purchaseReturns,
        saleChallans: saleChallans,
        purchaseChallans: purchaseChallans,
      );
      await _refreshForwardChallanStatusCache();
    } catch (e) {
      debugPrint("⚠ [loadAllData] Unexpected error in $currentFY: $e");
    } finally {
      notifyListeners();
    }
    // ⚡ Live Event Bus Listener Active for App (Single Unified Listener)
    AppRealtimeCoordinator.instance.start(this);
  }

  // ===========================================================================
  // 6. BUSINESS LOGIC (SALES, PURCHASES, STITCHER)
  // ===========================================================================

Future<void> finalizeSale({
    required String billNo, 
    required DateTime date, 
    required Party party, 
    required List<BillItem> items, 
    required double total, 
    required String mode, 
    List<String>? linkedIds, 
    double extraDiscount = 0.0, 
    double roundOff = 0.0, 
    String sourceTag = "",
    String? existingId
  }) async { 
    final p = parties.firstWhere((pt) => pt.id == party.id, orElse: () => party);
    if (!parties.any((pt) => pt.id == p.id)) {
      saveOrUpdateParty(p);
    }
    final String sId = (existingId != null && existingId.isNotEmpty) ? existingId : DateTime.now().toString();
    int currentVer = 1;
    final int existingIdx = sales.indexWhere((s) => s.id == sId || s.billNo == billNo);
    if (existingIdx != -1) {
      currentVer = sales[existingIdx].version + 1;
    }
    if (activeCompany != null) {
      await TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: sId, secondaryKey: billNo, fy: currentFY);
      SyncTombstoneHub.unmarkDeleted(
        companyId: activeCompany!.id,
        id: sId,
        referenceNo: billNo,
        fy: currentFY,
      );
    }
    D1SalesLedgerService.unmarkPermanentlyDeleted(sId, billNo, "", currentFY);
    sales.removeWhere((s) => s.id == sId || s.billNo == billNo);
    ProductIntegrityService.ensureLineItemsInProductMaster(
      items: items,
      medicines: medicines,
      storeToken: activeCompany != null ? activeCompany!.id : "",
      onMedicineSaved: (m) => saveOrUpdateMedicine(m),
      sourceTag: "SALE",
    );
    final DateTime safeDate = AppDateLogic.ensureDateInActiveFy(date, currentFY);
    final newFinalSale = Sale(
      id: sId, 
      billNo: billNo, 
      partyId: p.id, 
      date: safeDate, 
      partyName: p.name, 
      partyGstin: p.gst, 
      partyState: p.state, 
      items: items, 
      totalAmount: total, 
      paymentMode: mode, 
      linkedChallanIds: linkedIds ?? [], 
      extraDiscount: extraDiscount, 
      roundOff: roundOff, 
      partyAddress: p.address, 
      partyPhone: p.phone, 
      partyEmail: p.email, 
      partyDl: p.dl, 
      partyPan: p.pan, 
      partyCity: p.city, 
      sourceTag: sourceTag,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      version: currentVer,
    );
    sales.add(newFinalSale);
    final String activeToken = activeCompany != null
        ? await WebLiveToken.getOrCreateToken(activeCompany!.id)
        : '';
    if (activeToken.isNotEmpty) {
      SalesSyncModule.onSaleSaved(newFinalSale, activeToken);
      D1SalesLedgerService.onSaleSaved(
        newFinalSale,
        activeToken,
        isUpdate: existingIdx != -1,
        clientSource: "APP_MOBILE",
      );
    }

    final saleLinks = ChallanLinkMatcher.extractLinks(
      linkedChallanIds: linkedIds ?? const [],
      items: items,
    );
    if (saleLinks.explicitIds.isNotEmpty || saleLinks.legacyNos.isNotEmpty) {
      for (int i = 0; i < saleChallans.length; i++) {
        final c = saleChallans[i];
        if (ChallanLinkMatcher.matchesSaleChallan(
          c,
          explicitIds: saleLinks.explicitIds,
          legacyNos: saleLinks.legacyNos,
          billPartyId: p.id,
          billFy: currentFY,
        )) {
          if (c.status != "Billed" || c.billedInvoiceNo.isEmpty) {
            final String chFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : currentFY;
            if (activeCompany != null) {
              await TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: c.id, secondaryKey: c.billNo, fy: currentFY);
              if (chFy != currentFY) {
                await TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: c.id, secondaryKey: c.billNo, fy: chFy);
              }
            }
            D1SalesLedgerService.unmarkSaleChallanPermanentlyDeleted(c.id, c.billNo, currentFY);
            if (chFy != currentFY) {
              D1SalesLedgerService.unmarkSaleChallanPermanentlyDeleted(c.id, c.billNo, chFy);
            }
            final int kvCh = D1SalesLedgerService.getSaleChallanIdKnownVersion(c.id, chFy);
            final int kvCur = chFy != currentFY ? D1SalesLedgerService.getSaleChallanIdKnownVersion(c.id, currentFY) : 0;
            final int maxK = kvCh > kvCur ? kvCh : kvCur;
            final int baseV = c.version > maxK ? c.version : maxK;
            c.markBilled(
              invoiceFy: currentFY,
              invoiceId: newFinalSale.id,
              invoiceNo: newFinalSale.billNo,
              invoiceDate: newFinalSale.date,
            );
            c.version = (baseV < 1 ? 1 : baseV) + 1;
            c.updatedAt = DateTime.now().millisecondsSinceEpoch;
            D1SalesLedgerService.recordKnownVersion(c.id, c.billNo, c.version, chFy);
            if (chFy != currentFY) {
              D1SalesLedgerService.recordKnownVersion(c.id, c.billNo, c.version, currentFY);
            }
            if (activeToken.isNotEmpty) {
              SaleChallanSyncModule.onSaleChallanSaved(c, activeToken);
              D1SalesLedgerService.onSaleChallanSaved(
                c,
                activeToken,
                isUpdate: true,
                clientSource: "APP_MOBILE",
                fy: chFy,
              );
            }
            await propagateChallanStatusAcrossDiskFolders(
              challanId: c.id,
              newStatus: "Billed",
              isPurchase: false,
              customVersion: c.version,
              customUpdatedAt: c.updatedAt,
              billedInFy: currentFY,
              billedInvoiceId: newFinalSale.id,
              billedInvoiceNo: newFinalSale.billNo,
              billedDate: newFinalSale.date.toIso8601String(),
            );
          }
        }
      }
    }

    if (sourceTag.isEmpty && activeCompany != null) { 
      String pfx = billNo.split(RegExp(r'\d')).first; 
      await PharoahNumberingEngine.updateSeriesCounter(type: "SALE", companyID: activeCompany!.id, usedNumber: billNo, prefix: pfx); 
    }

    // 🆕 STRICT TWO-WAY SYNC: Billing items ko business key (systemId) ke sath Master me register karein
    for (var item in items) {
      String resolvedKey = item.medicineID;
      try {
        final med = medicines.firstWhere((m) => m.id == item.medicineID);
        resolvedKey = med.identityKey; // "PH-10001" resolved!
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
        persist: false,
      );
    }
    
    // Rebuild first, then Save
    InventoryLogicCenter.rebuildAllInventory(medicines: medicines, batchHistory: batchHistory, purchases: purchases, sales: sales, saleReturns: saleReturns, purchaseReturns: purchaseReturns, saleChallans: saleChallans, purchaseChallans: purchaseChallans); 
    await save(); 
    AppRealtimeCoordinator.instance.notifyAppMutation(
      this,
      action: existingIdx != -1 ? 'SALE_UPDATED' : 'SALE_ADDED',
      entityId: sId,
      unmarkedIds: [sId, if (billNo.trim().isNotEmpty) billNo.trim().toUpperCase()],
    );
    notifyListeners();
  }

Future<bool> finalizePurchase({
    required String internalNo, 
    required String billNo, 
    required DateTime date, 
    DateTime? entryDate, 
    required Party party, 
    required List<PurchaseItem> items, 
    required double total, 
    required String mode, 
    List<String>? linkedChallanIds, 
    String sourceTag = "",
    double extraDiscount = 0.0, // 🆕 Mapped
    double roundOff = 0.0,      // 🆕 Mapped
    String? existingId
  }) async { 
    final String pId = (existingId != null && existingId.isNotEmpty) ? existingId : DateTime.now().toString();
    int currentVer = 1;
    final cleanIntNo = internalNo.trim().toUpperCase();
    final cleanBillNo = billNo.trim();
    final int existingIdx = purchases.indexWhere((p) => 
      p.id == pId || 
      (cleanIntNo.isNotEmpty && p.internalNo.trim().toUpperCase() == cleanIntNo)
    );
    final Purchase? dupPurchase = findDuplicateSupplierPurchase(
      purchases: purchases,
      partyId: party.id,
      partyName: party.name,
      billNo: billNo,
      excludeId: existingIdx != -1 ? purchases[existingIdx].id : pId,
      excludeInternalNo: existingIdx != -1 ? purchases[existingIdx].internalNo : internalNo,
    );
    if (dupPurchase != null) return false;
    if (!parties.any((pt) => pt.id == party.id)) {
      saveOrUpdateParty(party);
    }
    final cleanPartyId = party.id.trim().toUpperCase();
    final compKey2 = (cleanPartyId.isNotEmpty && cleanBillNo.isNotEmpty) ? "${cleanPartyId}_$cleanBillNo" : "";
    final compKey = PurchaseSyncModule.makeCompositeKey(party.id, billNo, internalNo);
    if (activeCompany != null) {
      await TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: pId, secondaryKey: compKey, fy: currentFY);
      if (compKey2.isNotEmpty) await TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: compKey2, fy: currentFY);
      if (cleanIntNo.isNotEmpty) await TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: cleanIntNo, fy: currentFY);
      SyncTombstoneHub.unmarkDeleted(
        companyId: activeCompany!.id,
        id: pId,
        referenceNo: compKey,
        fy: currentFY,
      );
      if (compKey2.isNotEmpty) {
        SyncTombstoneHub.unmarkDeleted(
          companyId: activeCompany!.id,
          id: compKey2,
          fy: currentFY,
        );
      }
    }
    D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(pId, party.id, billNo, internalNo, currentFY);
    if (existingIdx != -1) {
      currentVer = purchases[existingIdx].version + 1;
    }
    final int d1Known = D1SalesLedgerService.getPurchaseIdKnownVersion(pId, currentFY);
    if (d1Known >= currentVer && d1Known < 99999) currentVer = d1Known + 1;
    D1SalesLedgerService.recordPurchaseKnownVersion(pId, party.id, billNo, currentVer, internalNo, currentFY);

    purchases.removeWhere((p) => 
      p.id == pId || 
      (cleanIntNo.isNotEmpty && p.internalNo.trim().toUpperCase() == cleanIntNo)
    );
    ProductIntegrityService.ensurePurchaseItemsInProductMaster(
      items: items,
      medicines: medicines,
      storeToken: activeCompany != null ? activeCompany!.id : "",
      onMedicineSaved: (m) => saveOrUpdateMedicine(m),
      sourceTag: "PURCHASE",
    );
    final DateTime safeDate = AppDateLogic.ensureDateInActiveFy(date, currentFY);
    final newFinalPurchase = Purchase(
      id: pId, 
      internalNo: internalNo, 
      billNo: billNo, 
      partyId: party.id, 
      date: safeDate, 
      entryDate: entryDate ?? DateTime.now(), 
      distributorName: party.name, 
      items: items, 
      totalAmount: total, 
      paymentMode: mode, 
      linkedChallanIds: linkedChallanIds ?? [], 
      sourceTag: sourceTag, 
      extraDiscount: extraDiscount, 
      roundOff: roundOff,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      version: currentVer,
    );
    purchases.add(newFinalPurchase);
    final bool isModify = existingIdx != -1;
    final String activeToken = activeCompany != null
        ? await WebLiveToken.getOrCreateToken(activeCompany!.id)
        : '';
    if (activeToken.isNotEmpty) {
      PurchaseSyncModule.onPurchaseSaved(newFinalPurchase, activeToken);
      D1SalesLedgerService.onPurchaseSaved(newFinalPurchase, activeToken, isUpdate: isModify, clientSource: "APP_MOBILE", fy: currentFY);
    }

    final purLinks = ChallanLinkMatcher.extractLinks(
      linkedChallanIds: linkedChallanIds ?? const [],
      items: items,
    );
    if (purLinks.explicitIds.isNotEmpty || purLinks.legacyNos.isNotEmpty) {
      for (int i = 0; i < purchaseChallans.length; i++) {
        final c = purchaseChallans[i];
        if (ChallanLinkMatcher.matchesPurchaseChallan(
          c,
          explicitIds: purLinks.explicitIds,
          legacyNos: purLinks.legacyNos,
          billPartyId: party.id,
          billFy: currentFY,
        )) {
          if (c.status != "Billed" || c.billedInvoiceNo.isEmpty) {
            final String chFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : currentFY;
            if (activeCompany != null) {
              await TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: c.id, secondaryKey: c.internalNo, fy: currentFY);
              if (chFy != currentFY) {
                await TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: c.id, secondaryKey: c.internalNo, fy: chFy);
              }
            }
            D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(c.id, c.partyId, c.billNo, c.internalNo, currentFY);
            if (chFy != currentFY) {
              D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(c.id, c.partyId, c.billNo, c.internalNo, chFy);
            }
            final int kvCh = D1SalesLedgerService.getPurchaseIdKnownVersion(c.id, chFy);
            final int kvCur = chFy != currentFY ? D1SalesLedgerService.getPurchaseIdKnownVersion(c.id, currentFY) : 0;
            final int maxK = kvCh > kvCur ? kvCh : kvCur;
            final int baseV = c.version > maxK ? c.version : maxK;
            final String invNo = newFinalPurchase.billNo.isNotEmpty ? newFinalPurchase.billNo : newFinalPurchase.internalNo;
            c.markBilled(
              invoiceFy: currentFY,
              invoiceId: newFinalPurchase.id,
              invoiceNo: invNo,
              invoiceDate: newFinalPurchase.date,
            );
            c.version = (baseV < 1 ? 1 : baseV) + 1;
            c.updatedAt = DateTime.now().millisecondsSinceEpoch;
            D1SalesLedgerService.recordPurchaseKnownVersion(c.id, c.partyId, c.billNo, c.version, c.internalNo, chFy);
            if (chFy != currentFY) {
              D1SalesLedgerService.recordPurchaseKnownVersion(c.id, c.partyId, c.billNo, c.version, c.internalNo, currentFY);
            }
            if (activeToken.isNotEmpty) {
              PurchaseChallanSyncModule.onPurchaseChallanSaved(c, activeToken);
              D1SalesLedgerService.onPurchaseChallanSaved(
                c,
                activeToken,
                isUpdate: true,
                clientSource: "APP_MOBILE",
                fy: chFy,
              );
            }
            await propagateChallanStatusAcrossDiskFolders(
              challanId: c.id,
              newStatus: "Billed",
              isPurchase: true,
              customVersion: c.version,
              customUpdatedAt: c.updatedAt,
              billedInFy: currentFY,
              billedInvoiceId: newFinalPurchase.id,
              billedInvoiceNo: invNo,
              billedDate: newFinalPurchase.date.toIso8601String(),
            );
          }
        }
      }
    }

    if (sourceTag.isEmpty && activeCompany != null) { 
      await PharoahNumberingEngine.updateSeriesCounter(type: "PURCHASE", companyID: activeCompany!.id, usedNumber: internalNo, prefix: "PUR-"); 
    }

    // 🆕 STRICT TWO-WAY SYNC: Purchase items ko business key (systemId) ke sath Master me register karein
    for (var item in items) {
      String resolvedKey = item.medicineID;
      try {
        final med = medicines.firstWhere((m) => m.id == item.medicineID);
        resolvedKey = med.identityKey; // "PH-10001" resolved!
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
        persist: false,
      );
    }
    
    // Rebuild first, then Save
    InventoryLogicCenter.rebuildAllInventory(medicines: medicines, batchHistory: batchHistory, purchases: purchases, sales: sales, saleReturns: saleReturns, purchaseReturns: purchaseReturns, saleChallans: saleChallans, purchaseChallans: purchaseChallans); 
    await save();
    AppRealtimeCoordinator.instance.notifyAppMutation(
      this,
      action: isModify ? 'PURCHASE_UPDATED' : 'PURCHASE_ADDED',
      entityId: pId,
      unmarkedIds: [
        pId,
        if (cleanIntNo.isNotEmpty) cleanIntNo,
        if (compKey2.isNotEmpty) compKey2,
        if (compKey.isNotEmpty) compKey,
      ],
    );
    notifyListeners();
    return true;
  }

  Future<bool> updatePurchase({
    required String id, 
    required String internalNo, 
    required String billNo, 
    required DateTime date, 
    DateTime? entryDate, 
    required Party party, 
    required List<PurchaseItem> items, 
    required double total, 
    required String mode, 
    required List<String> linkedChallanIds,
    double extraDiscount = 0.0, // 🆕 Mapped
    double roundOff = 0.0,      // 🆕 Mapped
  }) async { 
    int idx = purchases.indexWhere((p) => p.id == id || (internalNo.isNotEmpty && p.internalNo.trim().toUpperCase() == internalNo.trim().toUpperCase())); 
    if (idx == -1) return false;
    final Purchase? dupPurchase = findDuplicateSupplierPurchase(
      purchases: purchases,
      partyId: party.id,
      partyName: party.name,
      billNo: billNo,
      excludeId: purchases[idx].id,
      excludeInternalNo: purchases[idx].internalNo,
    );
    if (dupPurchase != null) return false;
    String t = purchases[idx].sourceTag; 
    final cleanIntNo = internalNo.trim().toUpperCase();
    final cleanBillNo = billNo.trim();
    final cleanPartyId = party.id.trim().toUpperCase();
    final compKey2 = (cleanPartyId.isNotEmpty && cleanBillNo.isNotEmpty) ? "${cleanPartyId}_$cleanBillNo" : "";
    final compKey = PurchaseSyncModule.makeCompositeKey(party.id, billNo, internalNo);
    if (activeCompany != null) {
      await TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: id, secondaryKey: compKey, fy: currentFY);
      if (compKey2.isNotEmpty) await TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: compKey2, fy: currentFY);
      if (cleanIntNo.isNotEmpty) await TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: cleanIntNo, fy: currentFY);
    }
    D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(id, party.id, billNo, internalNo);
    int maxKnown = D1SalesLedgerService.getPurchaseKnownVersion(id, party.id, billNo, internalNo);
    int nextVer = (purchases[idx].version >= maxKnown ? purchases[idx].version : maxKnown) + 1;
    D1SalesLedgerService.recordPurchaseKnownVersion(id, party.id, billNo, nextVer, internalNo);
    int nowTs = DateTime.now().millisecondsSinceEpoch;

    final updatedPurchase = Purchase(
      id: id, 
      internalNo: internalNo, 
      billNo: billNo, 
      partyId: party.id, 
      date: date, 
      entryDate: entryDate ?? DateTime.now(), 
      distributorName: party.name, 
      items: items, 
      totalAmount: total, 
      paymentMode: mode, 
      linkedChallanIds: linkedChallanIds, 
      sourceTag: t, 
      extraDiscount: extraDiscount, 
      roundOff: roundOff,
      version: nextVer,
      updatedAt: nowTs,
    );
    purchases[idx] = updatedPurchase; 

    // ⚡ Outbox Queue & D1 Edge Dispatch
    if (activeCompany != null) {
      WebLiveToken.getOrCreateToken(activeCompany!.id).then((token) {
        if (token.isNotEmpty) {
          PurchaseSyncModule.onPurchaseSaved(updatedPurchase, token);
          D1SalesLedgerService.onPurchaseSaved(updatedPurchase, token, isUpdate: true, clientSource: "APP_MOBILE");
        }
      });
    }

    // Register batch activity for all updated items
    for (var item in items) {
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
        persist: false,
      );
    }
    
    // Rebuild first, then Save & Silent Push
    InventoryLogicCenter.rebuildAllInventory(medicines: medicines, batchHistory: batchHistory, purchases: purchases, sales: sales, saleReturns: saleReturns, purchaseReturns: purchaseReturns, saleChallans: saleChallans, purchaseChallans: purchaseChallans); 
    await save();
    AppRealtimeCoordinator.instance.notifyAppMutation(
      this,
      action: 'PURCHASE_UPDATED',
      entityId: id,
      unmarkedIds: [
        id,
        if (cleanIntNo.isNotEmpty) cleanIntNo,
        if (compKey2.isNotEmpty) compKey2,
        if (compKey.isNotEmpty) compKey,
      ],
    );
    notifyListeners();
    return true;
  }

  Future<void> finalizeBatchSales(List<Sale> batch) async {
    if (currentFY.isNotEmpty) {
      D1SalesLedgerService.activeFinancialYear = currentFY;
    }
    for (final s in batch) {
      s.date = AppDateLogic.ensureDateInActiveFy(s.date, currentFY);
      s.updatedAt = DateTime.now().millisecondsSinceEpoch;
    }
    sales.addAll(batch);
    final String activeToken = activeCompany != null
        ? await WebLiveToken.getOrCreateToken(activeCompany!.id)
        : '';
    final List<String> unmarkedIds = [];
    for (var s in batch) {
      unmarkedIds.add(s.id);
      if (s.billNo.trim().isNotEmpty) unmarkedIds.add(s.billNo.trim().toUpperCase());
      final links = ChallanLinkMatcher.extractLinks(
        linkedChallanIds: s.linkedChallanIds,
        items: s.items,
      );
      if (links.explicitIds.isNotEmpty || links.legacyNos.isNotEmpty) {
        for (int i = 0; i < saleChallans.length; i++) {
          final c = saleChallans[i];
          if (ChallanLinkMatcher.matchesSaleChallan(
            c,
            explicitIds: links.explicitIds,
            legacyNos: links.legacyNos,
            billPartyId: s.partyId,
            billFy: currentFY,
          )) {
            if (c.status != "Billed" || c.billedInvoiceNo.isEmpty) {
              final String chFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : currentFY;
              D1SalesLedgerService.unmarkSaleChallanPermanentlyDeleted(c.id, c.billNo, currentFY);
              if (chFy != currentFY) {
                D1SalesLedgerService.unmarkSaleChallanPermanentlyDeleted(c.id, c.billNo, chFy);
              }
              final int kvCh = D1SalesLedgerService.getSaleChallanIdKnownVersion(c.id, chFy);
              final int kvCur = chFy != currentFY ? D1SalesLedgerService.getSaleChallanIdKnownVersion(c.id, currentFY) : 0;
              final int maxK = kvCh > kvCur ? kvCh : kvCur;
              final int baseV = c.version > maxK ? c.version : maxK;
              c.markBilled(
                invoiceFy: currentFY,
                invoiceId: s.id,
                invoiceNo: s.billNo,
                invoiceDate: s.date,
              );
              c.version = (baseV < 1 ? 1 : baseV) + 1;
              c.updatedAt = DateTime.now().millisecondsSinceEpoch;
              D1SalesLedgerService.recordKnownVersion(c.id, c.billNo, c.version, chFy);
              if (chFy != currentFY) {
                D1SalesLedgerService.recordKnownVersion(c.id, c.billNo, c.version, currentFY);
              }
              if (activeToken.isNotEmpty) {
                SaleChallanSyncModule.onSaleChallanSaved(c, activeToken);
                D1SalesLedgerService.onSaleChallanSaved(
                  c,
                  activeToken,
                  isUpdate: true,
                  clientSource: "APP_MOBILE",
                  fy: chFy,
                );
              }
              await propagateChallanStatusAcrossDiskFolders(
                challanId: c.id,
                newStatus: "Billed",
                isPurchase: false,
                customVersion: c.version,
                customUpdatedAt: c.updatedAt,
                billedInFy: currentFY,
                billedInvoiceId: s.id,
                billedInvoiceNo: s.billNo,
                billedDate: s.date.toIso8601String(),
              );
            }
          }
        }
      }
      if (activeToken.isNotEmpty) {
        SalesSyncModule.onSaleSaved(s, activeToken);
        D1SalesLedgerService.onSaleSaved(s, activeToken, clientSource: "APP_MOBILE");
      }
    }
    if (batch.isNotEmpty && activeCompany != null) { 
      String l = batch.last.billNo; 
      String p = l.split(RegExp(r'\d')).first; 
      await PharoahNumberingEngine.updateSeriesCounter(type: "SALE", companyID: activeCompany!.id, usedNumber: l, prefix: p); 
    } 
    InventoryLogicCenter.rebuildAllInventory(medicines: medicines, batchHistory: batchHistory, purchases: purchases, sales: sales, saleReturns: saleReturns, purchaseReturns: purchaseReturns, saleChallans: saleChallans, purchaseChallans: purchaseChallans); 
    await save();
    if (batch.isNotEmpty) {
      AppRealtimeCoordinator.instance.notifyAppMutation(
        this,
        action: 'SALE_ADDED',
        entityId: batch.last.id,
        unmarkedIds: unmarkedIds,
      );
    }
    notifyListeners(); 
  }

  Future<void> finalizeBatchPurchases(List<Purchase> batch) async {
    if (currentFY.isNotEmpty) {
      D1SalesLedgerService.activeFinancialYear = currentFY;
    }
    for (final p in batch) {
      p.date = AppDateLogic.ensureDateInActiveFy(p.date, currentFY);
      p.updatedAt = DateTime.now().millisecondsSinceEpoch;
    }
    purchases.addAll(batch);
    final String activeToken = activeCompany != null
        ? await WebLiveToken.getOrCreateToken(activeCompany!.id)
        : '';
    final List<String> unmarkedIds = [];
    for (var p in batch) {
      unmarkedIds.add(p.id);
      if (p.internalNo.trim().isNotEmpty) unmarkedIds.add(p.internalNo.trim().toUpperCase());
      final links = ChallanLinkMatcher.extractLinks(
        linkedChallanIds: p.linkedChallanIds,
        items: p.items,
      );
      if (links.explicitIds.isNotEmpty || links.legacyNos.isNotEmpty) {
        for (int i = 0; i < purchaseChallans.length; i++) {
          final c = purchaseChallans[i];
          if (ChallanLinkMatcher.matchesPurchaseChallan(
            c,
            explicitIds: links.explicitIds,
            legacyNos: links.legacyNos,
            billPartyId: p.partyId,
            billFy: currentFY,
          )) {
            if (c.status != "Billed" || c.billedInvoiceNo.isEmpty) {
              final String chFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : currentFY;
              D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(c.id, c.partyId, c.billNo, c.internalNo, currentFY);
              if (chFy != currentFY) {
                D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(c.id, c.partyId, c.billNo, c.internalNo, chFy);
              }
              final int kvCh = D1SalesLedgerService.getPurchaseIdKnownVersion(c.id, chFy);
              final int kvCur = chFy != currentFY ? D1SalesLedgerService.getPurchaseIdKnownVersion(c.id, currentFY) : 0;
              final int maxK = kvCh > kvCur ? kvCh : kvCur;
              final int baseV = c.version > maxK ? c.version : maxK;
              final String invNo = p.billNo.isNotEmpty ? p.billNo : p.internalNo;
              c.markBilled(
                invoiceFy: currentFY,
                invoiceId: p.id,
                invoiceNo: invNo,
                invoiceDate: p.date,
              );
              c.version = (baseV < 1 ? 1 : baseV) + 1;
              c.updatedAt = DateTime.now().millisecondsSinceEpoch;
              D1SalesLedgerService.recordPurchaseKnownVersion(c.id, c.partyId, c.billNo, c.version, c.internalNo, chFy);
              if (chFy != currentFY) {
                D1SalesLedgerService.recordPurchaseKnownVersion(c.id, c.partyId, c.billNo, c.version, c.internalNo, currentFY);
              }
              if (activeToken.isNotEmpty) {
                PurchaseChallanSyncModule.onPurchaseChallanSaved(c, activeToken);
                D1SalesLedgerService.onPurchaseChallanSaved(
                  c,
                  activeToken,
                  isUpdate: true,
                  clientSource: "APP_MOBILE",
                  fy: chFy,
                );
              }
              await propagateChallanStatusAcrossDiskFolders(
                challanId: c.id,
                newStatus: "Billed",
                isPurchase: true,
                customVersion: c.version,
                customUpdatedAt: c.updatedAt,
                billedInFy: currentFY,
                billedInvoiceId: p.id,
                billedInvoiceNo: invNo,
                billedDate: p.date.toIso8601String(),
              );
            }
          }
        }
      }
      if (activeToken.isNotEmpty) {
        PurchaseSyncModule.onPurchaseSaved(p, activeToken);
        D1SalesLedgerService.onPurchaseSaved(p, activeToken, clientSource: "APP_MOBILE", fy: currentFY);
      }
    }
    if (batch.isNotEmpty && activeCompany != null) {
      final String lastIntNo = batch.last.internalNo;
      final String pfx = lastIntNo.split(RegExp(r'\d')).first;
      if (pfx.isNotEmpty) {
        await PharoahNumberingEngine.updateSeriesCounter(
          type: "PURCHASE",
          companyID: activeCompany!.id,
          usedNumber: lastIntNo,
          prefix: pfx,
          targetFy: currentFY,
        );
      }
    }
    InventoryLogicCenter.rebuildAllInventory(medicines: medicines, batchHistory: batchHistory, purchases: purchases, sales: sales, saleReturns: saleReturns, purchaseReturns: purchaseReturns, saleChallans: saleChallans, purchaseChallans: purchaseChallans); 
    await save();
    if (batch.isNotEmpty) {
      AppRealtimeCoordinator.instance.notifyAppMutation(
        this,
        action: 'PURCHASE_ADDED',
        entityId: batch.last.id,
        unmarkedIds: unmarkedIds,
      );
    }
    notifyListeners(); 
  }

// --- CHALLANS & RETURNS ---
  /// 🛡️ CROSS-FY CHALLAN STATUS PROPAGATOR (App Local Files):
  /// When a Carry-Forward challan is Billed or reverted to Pending in the active FY,
  /// this helper updates the existing copy with the same immutable UUID in the original FY
  /// (and any intermediate FYs) on disk without creating any new records or resurrecting deleted ones.
  Future<void> propagateChallanStatusAcrossDiskFolders({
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
  }) async {
    if (activeCompany == null || challanId.trim().isEmpty) return;
    try {
      final root = await getApplicationDocumentsDirectory();
      final basePath = '${root.path}/Pharoah_Data/${activeCompany!.id}/${activeCompany!.businessType}';
      final fileName = isPurchase ? 'p_challan.json' : 's_challan.json';
      final nowMs = customUpdatedAt ?? DateTime.now().millisecondsSinceEpoch;
      final cleanTargetId = challanId.trim();

      for (final fy in activeCompany!.fYears) {
        if (fy == currentFY) continue;
        final file = File('$basePath/$fy/$fileName');
        if (!file.existsSync()) continue;
        final raw = jsonDecode(file.readAsStringSync());
        if (raw is! List) continue;
        bool modified = false;
        final updatedList = raw.map((item) {
          if (item is Map && (item['id'] ?? '').toString().trim() == cleanTargetId) {
            final String itemOfy = (item['originalFy'] ?? item['original_fy'] ?? '').toString().trim();
            if (itemOfy.isNotEmpty && compareFyStrings(fy, itemOfy) < 0) {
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
          await file.writeAsString(jsonEncode(updatedList));
          debugPrint("✅ [App Cross-FY] Propagated challan $cleanTargetId status=$newStatus in $fy");
        }
      }
      await _refreshForwardChallanStatusCache();
    } catch (e) {
      debugPrint("⚠ [propagateChallanStatusAcrossDiskFolders] Error: $e");
    }
  }

  /// 🛡️ CROSS-FY PENDING CHALLAN DELETION PROPAGATOR (App Local Files):
  /// When a Pending challan is deleted in [sourceFy], removes its Pending carried-forward
  /// copies in newer FYs (`> sourceFy`) and records target-FY tombstones so it never resurrects.
  /// Never deletes any copy that has already been marked `"Billed"` in a newer FY.
  Future<void> propagateChallanDeletionAcrossDiskFolders({
    required String challanId,
    required String sourceFy,
    required bool isPurchase,
    List<String> extraTombstoneKeys = const [],
    int? customDeletedAt,
  }) async {
    if (activeCompany == null || challanId.trim().isEmpty) return;
    try {
      final root = await getApplicationDocumentsDirectory();
      final basePath = '${root.path}/Pharoah_Data/${activeCompany!.id}/${activeCompany!.businessType}';
      final fileName = isPurchase ? 'p_challan.json' : 's_challan.json';
      final String cleanTargetId = challanId.trim();
      final int delTs = customDeletedAt ?? DateTime.now().millisecondsSinceEpoch;
      final List<String> years = AppDateLogic.sortFYList(activeCompany!.fYears);
      final String normSource = normalizeFyString(sourceFy);
      final int srcIdx = years.indexWhere((y) => normalizeFyString(y) == normSource);
      if (srcIdx == -1 || srcIdx >= years.length - 1) {
        await _refreshForwardChallanStatusCache();
        return;
      }
      for (int i = srcIdx + 1; i < years.length; i++) {
        final String targetFy = years[i];
        final File file = File('$basePath/$targetFy/$fileName');
        if (!await file.exists()) continue;
        final raw = jsonDecode(await file.readAsString());
        if (raw is! List) continue;
        bool removedAny = false;
        final List<dynamic> kept = [];
        for (final item in raw) {
          if (item is Map && (item['id'] ?? '').toString().trim() == cleanTargetId) {
            final String st = (item['status'] ?? 'Pending').toString().trim();
            if (st == 'Billed') {
              kept.add(item);
              continue;
            }
            removedAny = true;
            continue;
          }
          kept.add(item);
        }
        // Record ONLY the immutable UUID in targetFy tombstones; never re-scope series numbers
        // (e.g. SCH-1 / PCH-1) into a newer FY where a fresh challan may reuse that number.
        final List<String> fyKeys = <String>[cleanTargetId];
        await TombstoneEngine.recordBatchTombstones(activeCompany!.id, fyKeys, timestamp: delTs, fy: targetFy);
        if (removedAny) {
          await file.writeAsString(jsonEncode(kept));
          debugPrint("🗑️ [App Cross-FY] Removed Pending carry-forward challan $cleanTargetId in $targetFy");
        }
      }
      await _refreshForwardChallanStatusCache();
    } catch (e) {
      debugPrint("⚠ [propagateChallanDeletionAcrossDiskFolders] Error: $e");
    }
  }

  /// 🛡️ CROSS-FY APP REALTIME DISK DISPATCHER:
  /// Handles incoming envelopes (bill delete / challan save or delete) belonging to an inactive [eventFy]
  /// directly inside that FY's disk folder and cascades Pending challans forward.
  Future<bool> applyCrossFyChallanOrBillDeleteToDisk({
    required String eventFy,
    required String docType,
    required SyncEnvelope envelope,
  }) async {
    if (activeCompany == null) return false;
    final String cleanFy = normalizeFyString(eventFy);
    if (cleanFy.isEmpty) return false;
    bool mutated = false;
    try {
      final root = await getApplicationDocumentsDirectory();
      final String dirPath = '${root.path}/Pharoah_Data/${activeCompany!.id}/${activeCompany!.businessType}/$cleanFy';
      final Directory dir = Directory(dirPath);
      if (!await dir.exists()) return false;
      final bool isDelete = envelope.isDeleted == 1 || envelope.action.toUpperCase() == 'DELETE';
      final String cid = activeCompany!.id;

      if (docType == 'SALE' && isDelete) {
        final File salesFile = File('$dirPath/sales.json');
        final File scFile = File('$dirPath/s_challan.json');
        List<Sale> fSales = [];
        if (await salesFile.exists()) {
          final raw = jsonDecode(await salesFile.readAsString());
          if (raw is List) fSales = raw.map((e) => Sale.fromMap(Map<String, dynamic>.from(e as Map))).toList();
        }
        List<SaleChallan> fSc = [];
        if (await scFile.exists()) {
          final raw = jsonDecode(await scFile.readAsString());
          if (raw is List) fSc = raw.map((e) => SaleChallan.fromMap(Map<String, dynamic>.from(e as Map))).toList();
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
          existingSalesBeforeDelete: fSales,
          saleChallans: fSc,
          onSaleChallanReverted: (ch) {
            TombstoneEngine.unmarkTombstoneWithTimestamp(cid, id: ch.id, secondaryKey: ch.billNo, fy: cleanFy);
          },
        );
        final int beforeLen = fSales.length;
        fSales.removeWhere((s) => (s.id == envelope.syncId || (sBNo.isNotEmpty && s.billNo.trim().toUpperCase() == sBNo)) && (envelope.updatedAt <= 0 || s.updatedAt <= envelope.updatedAt));
        if (fSales.length != beforeLen) {
          await salesFile.writeAsString(jsonEncode(fSales.map((e) => e.toMap()).toList()));
          mutated = true;
        }
        if (rev.saleChallansMutated) {
          await scFile.writeAsString(jsonEncode(fSc.map((e) => e.toMap()).toList()));
          mutated = true;
        }
      } else if (docType == 'PURCHASE' && isDelete) {
        final File purcFile = File('$dirPath/purc.json');
        final File pcFile = File('$dirPath/p_challan.json');
        List<Purchase> fPurc = [];
        if (await purcFile.exists()) {
          final raw = jsonDecode(await purcFile.readAsString());
          if (raw is List) fPurc = raw.map((e) => Purchase.fromMap(Map<String, dynamic>.from(e as Map))).toList();
        }
        List<PurchaseChallan> fPc = [];
        if (await pcFile.exists()) {
          final raw = jsonDecode(await pcFile.readAsString());
          if (raw is List) fPc = raw.map((e) => PurchaseChallan.fromMap(Map<String, dynamic>.from(e as Map))).toList();
        }
        final String pId = (envelope.billData['partyId'] ?? '').toString().trim().toUpperCase();
        final String bNo = (envelope.billData['billNo'] ?? '').toString().trim();
        final String iNo = (envelope.billData['internalNo'] ?? '').toString().trim().toUpperCase();
        D1SalesLedgerService.markPurchasePermanentlyDeleted(
          envelope.syncId, pId, bNo, iNo, cleanFy,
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
          existingPurchasesBeforeDelete: fPurc,
          purchaseChallans: fPc,
          onPurchaseChallanReverted: (ch) {
            TombstoneEngine.unmarkTombstoneWithTimestamp(cid, id: ch.id, secondaryKey: ch.internalNo, fy: cleanFy);
          },
        );
        final int beforeLen = fPurc.length;
        fPurc.removeWhere((p) =>
          (p.id == envelope.syncId ||
           (iNo.isNotEmpty && p.internalNo.trim().toUpperCase() == iNo) ||
           (pId.isNotEmpty && bNo.isNotEmpty && p.partyId.trim().toUpperCase() == pId && p.billNo.trim() == bNo)) &&
          (envelope.updatedAt <= 0 || p.updatedAt <= envelope.updatedAt));
        if (fPurc.length != beforeLen) {
          await purcFile.writeAsString(jsonEncode(fPurc.map((e) => e.toMap()).toList()));
          mutated = true;
        }
        if (rev.purchaseChallansMutated) {
          await pcFile.writeAsString(jsonEncode(fPc.map((e) => e.toMap()).toList()));
          mutated = true;
        }
      } else if (docType == 'CHALLAN' || docType == 'SALE_CHALLAN') {
        final File scFile = File('$dirPath/s_challan.json');
        List<SaleChallan> fSc = [];
        if (await scFile.exists()) {
          final raw = jsonDecode(await scFile.readAsString());
          if (raw is List) fSc = raw.map((e) => SaleChallan.fromMap(Map<String, dynamic>.from(e as Map))).toList();
        }
        final String bNo = (envelope.billData['billNo'] ?? '').toString().trim().toUpperCase();
        if (isDelete) {
          D1SalesLedgerService.markPermanentlyDeleted(envelope.syncId, bNo, "", cleanFy);
          await TombstoneEngine.recordBatchTombstones(cid, [envelope.syncId, if (bNo.isNotEmpty) D1SalesLedgerService.scopeSecondaryKey(bNo, cleanFy)], fy: cleanFy);
        } else {
          D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, bNo, "", cleanFy);
          await TombstoneEngine.unmarkTombstoneWithTimestamp(cid, id: envelope.syncId, secondaryKey: bNo, fy: cleanFy);
        }
        if (SaleChallanSyncModule.mergeIncomingSaleChallanEnvelope(fSc, envelope)) {
          await scFile.writeAsString(jsonEncode(fSc.map((e) => e.toMap()).toList()));
          mutated = true;
        }
      } else if (docType == 'PURCHASE_CHALLAN') {
        final File pcFile = File('$dirPath/p_challan.json');
        List<PurchaseChallan> fPc = [];
        if (await pcFile.exists()) {
          final raw = jsonDecode(await pcFile.readAsString());
          if (raw is List) fPc = raw.map((e) => PurchaseChallan.fromMap(Map<String, dynamic>.from(e as Map))).toList();
        }
        final String bNo = (envelope.billData['billNo'] ?? '').toString().trim();
        final String pId = (envelope.billData['partyId'] ?? '').toString().trim().toUpperCase();
        final String iNo = (envelope.billData['internalNo'] ?? '').toString().trim().toUpperCase();
        if (isDelete) {
          D1SalesLedgerService.markPurchasePermanentlyDeleted(envelope.syncId, pId, bNo, iNo, cleanFy, envelope.updatedAt > 0 ? envelope.updatedAt : null);
        } else {
          D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(envelope.syncId, pId, bNo, iNo, cleanFy);
        }
        if (PurchaseChallanSyncModule.mergeIncomingPurchaseChallanEnvelope(fPc, envelope)) {
          await pcFile.writeAsString(jsonEncode(fPc.map((e) => e.toMap()).toList()));
          mutated = true;
        }
      }

      if (mutated) {
        await syncPendingChallansFromPreviousYears(
          startYear: cleanFy,
          reloadActiveIfMutated: true,
        );
      }
    } catch (e) {
      debugPrint("⚠ [applyCrossFyChallanOrBillDeleteToDisk] Error: $e");
    }
    return mutated;
  }

  Future<SaleChallan?> finalizeSaleChallan({
    required String billNo, 
    required DateTime date, 
    required Party party, 
    required List<BillItem> items, 
    required double total, 
    String remarks = "", 
    required String partyId,
    String? existingId,
  }) async { 
    final String cId = (existingId != null && existingId.isNotEmpty) ? existingId : DateTime.now().toString();
    int currentVer = 1;
    final String normCurrFy = normalizeFyString(currentFY);
    final int existingIdx = saleChallans.indexWhere((c) => c.id == cId);
    final SaleChallan? existingCh = existingIdx != -1 ? saleChallans[existingIdx] : null;
    if (existingCh != null && (existingCh.status == "Billed" || existingCh.status == "Cancelled")) {
      return existingCh;
    }
    if (existingCh != null) {
      currentVer = existingCh.version + 1;
    }
    final String targetOfy = normalizeFyString(existingCh != null
        ? (existingCh.effectiveOriginalFy.isNotEmpty ? existingCh.effectiveOriginalFy : normCurrFy)
        : normCurrFy);
    final String effFy = targetOfy.isNotEmpty ? targetOfy : normCurrFy;
    if (activeCompany != null) {
      D1SalesLedgerService.unmarkSaleChallanPermanentlyDeleted(cId, billNo, effFy);
    }
    saleChallans.removeWhere((c) => c.id == cId);
    final newChallan = SaleChallan(
      id: cId, 
      billNo: billNo, 
      partyId: partyId, 
      date: date, 
      partyName: party.name, 
      partyGstin: party.gst, 
      partyState: party.state, 
      items: items, 
      totalAmount: total, 
      remarks: remarks,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      version: currentVer,
      originalFy: targetOfy,
    );
    saleChallans.add(newChallan);
    if (activeCompany != null) {
      final extractedScPrefix = _extractAlphaPrefix(billNo);
      await PharoahNumberingEngine.recordChallanHwm(
        companyID: activeCompany!.id,
        type: "SALE_CHALLAN",
        prefix: extractedScPrefix.isNotEmpty ? extractedScPrefix : config.saleChallanPrefix,
        number: billNo,
        fy: effFy,
        env: "APP",
        config: config,
      );
    }

    // 🆕 STRICT TWO-WAY SYNC: Sale Challan items ko correct systemId ke sath Batch Master me register karein
    for (var item in items) {
      String resolvedKey = item.medicineID;
      try {
        final med = medicines.firstWhere((m) => m.id == item.medicineID);
        resolvedKey = med.identityKey; // Mapped to e.g. "PH-10001"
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
        persist: false,
      );
    }
    rebuildInventory();

    if (activeCompany != null) {
      final String compId = activeCompany!.id;
      final scPref = _extractAlphaPrefix(billNo).isNotEmpty ? _extractAlphaPrefix(billNo) : config.saleChallanPrefix;
      await TombstoneEngine.unmarkTombstoneWithTimestamp(compId, id: cId, secondaryKey: billNo, fy: effFy);
      final t = await WebLiveToken.getOrCreateToken(compId);
      if (t.isNotEmpty) {
        SaleChallanSyncModule.onSaleChallanSaved(newChallan, t);
        bool seqUpdated = false;
        await D1SalesLedgerService.onSaleChallanSaved(
          newChallan,
          t,
          isUpdate: existingCh != null,
          clientSource: "APP_MOBILE",
          fy: effFy,
          onServerSeq: (s) {
            PharoahNumberingEngine.updateChallanHwmServerSeq(
              companyID: compId,
              fy: effFy,
              normType: "SALE_CHALLAN",
              env: "APP",
              prefix: scPref,
              serverSeq: s,
              config: config,
            );
            seqUpdated = true;
          },
        );
        if (seqUpdated) {
          SettingsSyncModule.onConfigSaved(config, t, fy: effFy);
        }
        await PharoahNumberingEngine.lastPersistFuture;
        await SyncQueueManager.flushOutboxAsJSONBatch();
      }
    } 
    await save();
    if (activeCompany != null && activeCompany!.fYears.length > 1) {
      final sortedYears = AppDateLogic.sortFYList(activeCompany!.fYears);
      if (sortedYears.isNotEmpty && normCurrFy != normalizeFyString(sortedYears.last)) {
        await cascadePendingChallansOnlyFromBackYear(currentFY);
      } else {
        await _refreshForwardChallanStatusCache();
      }
    }
    AppRealtimeCoordinator.instance.notifyAppMutation(
      this,
      action: 'SALE_CHALLAN_SAVED',
      entityId: cId,
      unmarkedIds: [cId, if (billNo.isNotEmpty) billNo],
      fy: currentFY,
    );
    return newChallan;
  }

  Future<bool> finalizePurchaseChallan({
    required String billNo, 
    required String internalNo, 
    required DateTime date, 
    required Party party, 
    required List<PurchaseItem> items, 
    required double total, 
    String remarks = "", 
    required String partyId,
    String? existingId,
  }) async { 
    final String cId = (existingId != null && existingId.isNotEmpty) ? existingId : DateTime.now().toString();
    int currentVer = 1;
    final cleanINo = internalNo.trim().toUpperCase();
    final String normCurrFy = normalizeFyString(currentFY);
    final int existingIdx = purchaseChallans.indexWhere((c) => c.id == cId);
    final PurchaseChallan? existingCh = existingIdx != -1 ? purchaseChallans[existingIdx] : null;
    if (existingCh != null && (existingCh.status == "Billed" || existingCh.status == "Cancelled")) {
      return false;
    }
    final String targetOfy = normalizeFyString(existingCh != null
        ? (existingCh.effectiveOriginalFy.isNotEmpty ? existingCh.effectiveOriginalFy : normCurrFy)
        : normCurrFy);
    final PurchaseChallan? dupChallan = findDuplicateSupplierChallan(
      challans: purchaseChallans,
      partyId: partyId,
      partyName: party.name,
      billNo: billNo,
      excludeId: existingCh != null ? existingCh.id : cId,
      excludeInternalNo: existingCh != null ? existingCh.internalNo : internalNo,
      targetFy: targetOfy,
    );
    if (dupChallan != null) return false;
    if (existingCh != null) {
      currentVer = existingCh.version + 1;
    }
    final String effFy = targetOfy.isNotEmpty ? targetOfy : normCurrFy;
    final cleanBNo = billNo.trim();
    final cleanPId = partyId.trim().toUpperCase();
    final compKey2 = (cleanPId.isNotEmpty && cleanBNo.isNotEmpty) ? "${cleanPId}_$cleanBNo" : "";
    final compKey3 = PurchaseChallanSyncModule.makeCompositeKey(cleanPId, cleanBNo, cleanINo);
    if (activeCompany != null) {
      D1SalesLedgerService.unmarkPurchaseChallanPermanentlyDeleted(cId, partyId, billNo, internalNo, effFy);
    }
    purchaseChallans.removeWhere((c) => c.id == cId);
    final newPChallan = PurchaseChallan(
      id: cId, 
      internalNo: internalNo, 
      billNo: billNo, 
      partyId: partyId, 
      date: date, 
      distributorName: party.name, 
      items: items, 
      totalAmount: total, 
      remarks: remarks,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      version: currentVer,
      originalFy: targetOfy,
    );
    purchaseChallans.add(newPChallan);
    if (activeCompany != null) {
      final extractedPcPrefix = _extractAlphaPrefix(internalNo);
      await PharoahNumberingEngine.recordChallanHwm(
        companyID: activeCompany!.id,
        type: "PURCHASE_CHALLAN",
        prefix: extractedPcPrefix.isNotEmpty ? extractedPcPrefix : "PCH-",
        number: internalNo,
        fy: effFy,
        env: "APP",
        config: config,
      );
    }

    // 🆕 STRICT TWO-WAY SYNC: Purchase Challan items ko correct systemId ke sath Batch Master me register karein
    for (var item in items) {
      String resolvedKey = item.medicineID;
      try {
        final med = medicines.firstWhere((m) => m.id == item.medicineID);
        resolvedKey = med.identityKey; // Mapped to e.g. "PH-10001"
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
        persist: false,
      );
    }
    rebuildInventory();

    if (activeCompany != null) {
      final String compId = activeCompany!.id;
      final pcPref = _extractAlphaPrefix(internalNo).isNotEmpty ? _extractAlphaPrefix(internalNo) : "PCH-";
      await TombstoneEngine.unmarkTombstoneWithTimestamp(compId, id: cId, secondaryKey: internalNo, fy: effFy);
      if (compKey2.isNotEmpty) await TombstoneEngine.unmarkTombstoneWithTimestamp(compId, id: compKey2, fy: effFy);
      if (compKey3.isNotEmpty) await TombstoneEngine.unmarkTombstoneWithTimestamp(compId, id: compKey3, fy: effFy);
      final t = await WebLiveToken.getOrCreateToken(compId);
      if (t.isNotEmpty) {
        PurchaseChallanSyncModule.onPurchaseChallanSaved(newPChallan, t);
        bool seqUpdated = false;
        await D1SalesLedgerService.onPurchaseChallanSaved(
          newPChallan,
          t,
          isUpdate: existingCh != null,
          clientSource: "APP_MOBILE",
          fy: effFy,
          onServerSeq: (s) {
            PharoahNumberingEngine.updateChallanHwmServerSeq(
              companyID: compId,
              fy: effFy,
              normType: "PURCHASE_CHALLAN",
              env: "APP",
              prefix: pcPref,
              serverSeq: s,
              config: config,
            );
            seqUpdated = true;
          },
        );
        if (seqUpdated) {
          SettingsSyncModule.onConfigSaved(config, t, fy: effFy);
        }
        await PharoahNumberingEngine.lastPersistFuture;
        await SyncQueueManager.flushOutboxAsJSONBatch();
      }
    } 
    await save();
    if (activeCompany != null && activeCompany!.fYears.length > 1) {
      final sortedYears = AppDateLogic.sortFYList(activeCompany!.fYears);
      if (sortedYears.isNotEmpty && normCurrFy != normalizeFyString(sortedYears.last)) {
        await cascadePendingChallansOnlyFromBackYear(currentFY);
      } else {
        await _refreshForwardChallanStatusCache();
      }
    }
    AppRealtimeCoordinator.instance.notifyAppMutation(
      this,
      action: 'PURCHASE_CHALLAN_SAVED',
      entityId: cId,
      unmarkedIds: [
        cId,
        if (internalNo.isNotEmpty) internalNo,
        if (compKey2.isNotEmpty) compKey2,
        if (compKey3.isNotEmpty) compKey3,
      ],
      fy: currentFY,
    );
    return true;
  }
  
  // --- NEW CODE ---
// --- NEW CODE ---
  Future<void> finalizeSaleReturn({
    required String billNo, 
    required DateTime date, 
    required Party party, 
    required List<BillItem> items, 
    required double total, 
    double extraDiscount = 0.0, 
    double roundOff = 0.0, 
    String type = "Mixed",
    String paymentMode = "CREDIT",
    String origBillNo = "",
    DateTime? origBillDate,
    String reason = "",
    bool isCommercial = false,
    String? existingId,
  }) async { 
    final String rId = (existingId != null && existingId.isNotEmpty) ? existingId : DateTime.now().toString();
    int currentVer = 1;
    final cleanBNo = billNo.trim().toUpperCase();
    final int existingIdx = saleReturns.indexWhere((r) => r.id == rId || (cleanBNo.isNotEmpty && r.billNo.trim().toUpperCase() == cleanBNo));
    if (existingIdx != -1) {
      currentVer = saleReturns[existingIdx].version + 1;
    }
    if (activeCompany != null) {
      await TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: rId, secondaryKey: billNo);
      D1SalesLedgerService.unmarkPermanentlyDeleted(rId, billNo);
    }
    saleReturns.removeWhere((r) => r.id == rId || (cleanBNo.isNotEmpty && r.billNo.trim().toUpperCase() == cleanBNo));
    final newSReturn = SaleReturn(
      id: rId, 
      billNo: billNo, 
      date: date, 
      partyId: party.id,
      partyName: party.name, 
      partyGstin: party.gst,
      partyState: party.state, 
      items: items, 
      totalAmount: total, 
      returnType: type, 
      paymentMode: paymentMode,
      origBillNo: origBillNo,
      origBillDate: origBillDate,
      reason: reason,
      isCommercial: isCommercial,
      extraDiscount: extraDiscount, 
      roundOff: roundOff, 
      status: "Active",
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      version: currentVer,
    );
    saleReturns.add(newSReturn);
    if (activeCompany != null) {
      WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
        if (t.isNotEmpty) {
          CreditNoteSyncModule.onCreditNoteSaved(newSReturn, t);
          D1SalesLedgerService.onSaleReturnSaved(newSReturn, t, clientSource: "APP_MOBILE", fyOverride: currentFY);
        }
      });
    } 
    
    // 🆕 STRICT TWO-WAY SYNC: Sale Return (Credit Note) items ko correct systemId ke sath Batch Master me register karein
    for (var item in items) {
      String resolvedKey = item.medicineID;
      try {
        final med = medicines.firstWhere((m) => m.id == item.medicineID);
        resolvedKey = med.identityKey; // Resolved to "PH-10001"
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
        persist: false,
      );
    }

    // Rebuild first, then Save
    InventoryLogicCenter.rebuildAllInventory(medicines: medicines, batchHistory: batchHistory, purchases: purchases, sales: sales, saleReturns: saleReturns, purchaseReturns: purchaseReturns, saleChallans: saleChallans, purchaseChallans: purchaseChallans); 
    await save();
    AppRealtimeCoordinator.instance.notifyAppMutation(
      this,
      action: 'SALE_RETURN_SAVED',
      entityId: rId,
      unmarkedIds: [rId, if (billNo.isNotEmpty) billNo],
    );
    notifyListeners();
  }

  Future<void> finalizePurchaseReturn({
    required String billNo, 
    required DateTime date, 
    required Party party, 
    required List<PurchaseItem> items, 
    required double total, 
    double extraDiscount = 0.0, 
    double roundOff = 0.0, 
    String type = "Mixed",
    String paymentMode = "CREDIT",
    String origBillNo = "",
    DateTime? origBillDate,
    String reason = "",
    bool isCommercial = false,
    String? existingId,
  }) async { 
    final String rId = (existingId != null && existingId.isNotEmpty) ? existingId : DateTime.now().toString();
    int currentVer = 1;
    final cleanBNo = billNo.trim().toUpperCase();
    final int existingIdx = purchaseReturns.indexWhere((r) => r.id == rId || (cleanBNo.isNotEmpty && r.billNo.trim().toUpperCase() == cleanBNo));
    if (existingIdx != -1) {
      currentVer = purchaseReturns[existingIdx].version + 1;
    }
    if (activeCompany != null) {
      await TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: rId, secondaryKey: billNo);
      D1SalesLedgerService.unmarkPermanentlyDeleted(rId, billNo);
    }
    purchaseReturns.removeWhere((r) => r.id == rId || (cleanBNo.isNotEmpty && r.billNo.trim().toUpperCase() == cleanBNo));
    final newPReturn = PurchaseReturn(
      id: rId, 
      billNo: billNo, 
      partyId: party.id,
      distributorName: party.name, 
      partyGstin: party.gst,
      partyState: party.state,
      date: date, 
      items: items, 
      totalAmount: total, 
      status: "Active", 
      returnType: type, 
      paymentMode: paymentMode,
      origBillNo: origBillNo,
      origBillDate: origBillDate,
      reason: reason,
      isCommercial: isCommercial,
      extraDiscount: extraDiscount, 
      roundOff: roundOff, 
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      version: currentVer,
    );
    purchaseReturns.add(newPReturn);
    if (activeCompany != null) {
      WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
        if (t.isNotEmpty) {
          DebitNoteSyncModule.onDebitNoteSaved(newPReturn, t);
          D1SalesLedgerService.onPurchaseReturnSaved(newPReturn, t, clientSource: "APP_MOBILE", fyOverride: currentFY);
        }
      });
    } 
    
    // 🆕 STRICT TWO-WAY SYNC: Purchase Return (Debit Note) items ko correct systemId ke sath Batch Master me register karein
    for (var item in items) {
      String resolvedKey = item.medicineID;
      try {
        final med = medicines.firstWhere((m) => m.id == item.medicineID);
        resolvedKey = med.identityKey; // Resolved to "PH-10001"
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
        persist: false,
      );
    }

    // Rebuild first, then Save
    InventoryLogicCenter.rebuildAllInventory(medicines: medicines, batchHistory: batchHistory, purchases: purchases, sales: sales, saleReturns: saleReturns, purchaseReturns: purchaseReturns, saleChallans: saleChallans, purchaseChallans: purchaseChallans); 
    await save();
    AppRealtimeCoordinator.instance.notifyAppMutation(
      this,
      action: 'PURCHASE_RETURN_SAVED',
      entityId: rId,
      unmarkedIds: [rId, if (billNo.isNotEmpty) billNo],
    );
    notifyListeners();
  }
  // ===========================================================================
  // 7. BATCH TOOLS & INVENTORY INTEL
  // ===========================================================================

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
    bool persist = true,
    bool syncToCloud = true,
  }) {
    // Direct delegation to BatchSyncEngine (Centralized safe sync)
    return BatchSyncEngine.registerBatchActivity(
      ph: this,
      productKey: productKey,
      batchNo: batchNo,
      exp: exp,
      packing: packing,
      mrp: mrp,
      rate: rate,
      rateA: rateA,
      rateB: rateB,
      rateC: rateC,
      rateCFormula: rateCFormula,
      appliedRateType: appliedRateType,
      qtyChange: qtyChange,
      status: status,
      isPurchaseRate: isPurchaseRate,
      persist: persist,
      syncToCloud: syncToCloud,
    );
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
          persist: false,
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
          persist: false,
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
      save(triggerCloudSync: false);
      notifyListeners();
    }
  }

  void runAutoShortageScan() { shortages.removeWhere((s) => s.source == "Auto"); for (var m in medicines) { double a = calculateAvgMonthlySale(m.id); double r = a * 1.5; if (m.stock < r && r > 0) { shortages.add(ShortageItem(id: "auto_${m.id}", medicineId: m.id, medicineName: m.name, companyName: m.companyId, qtyRequired: r - m.stock, currentStock: m.stock, date: DateTime.now(), source: "Auto")); } } save(); }
 // ===========================================================================
  // 📈 INTELLIGENT SHORTAGE ENGINE (NET-SALE FORMULA)
  // ===========================================================================
  double calculateAvgMonthlySale(String mid) {
    DateTime thirtyDaysAgo = DateTime.now().subtract(const Duration(days: 30));
    double grossSaleQty = 0;
    double returnedQty = 0;

    for (var s in sales.where((s) => s.status == "Active" && s.date.isAfter(thirtyDaysAgo))) {
      for (var item in s.items.where((it) => it.medicineID == mid)) {
        grossSaleQty += (item.qty + item.freeQty);
      }
    }

    for (var r in saleReturns.where((r) => r.status == "Active" && r.date.isAfter(thirtyDaysAgo))) {
      for (var item in r.items.where((it) => it.medicineID == mid && it.isBreakage == false)) {
        returnedQty += (item.qty + item.freeQty);
      }
    }

    double netMonthlySale = grossSaleQty - returnedQty;
    return netMonthlySale < 0 ? 0 : netMonthlySale;
  }
  void adjustBatchStock({
    required String medId,
    required String batchNo,
    required double adjQty,
    required String reason,
    String adjustedBy = "User",
    String notes = "",
  }) {
    if (batchHistory.containsKey(medId)) {
      try {
        var b = batchHistory[medId]!.firstWhere((x) => x.batch.trim().toUpperCase() == batchNo.trim().toUpperCase());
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

        if (activeCompany != null && activeCompany!.id.isNotEmpty) {
          BatchSyncModule.onBatchSaved(
            batch: b,
            medIdentityKey: medId,
            storeToken: activeCompany!.id,
            isDelete: false,
          );
        }
        rebuildInventory();
        save().then((_) => loadAllData());
      } catch (e) {}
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
    if (!batchHistory.containsKey(medId)) return false;
    try {
      var b = batchHistory[medId]!.firstWhere(
        (x) => x.batch.trim().toUpperCase() == batchNo.trim().toUpperCase(),
      );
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

      if (activeCompany != null && activeCompany!.id.isNotEmpty) {
        BatchSyncModule.onBatchSaved(
          batch: b,
          medIdentityKey: medId,
          storeToken: activeCompany!.id,
          isDelete: false,
        );
      }
      rebuildInventory();
      save().then((_) => loadAllData());
      return true;
    } catch (_) {
      return false;
    }
  }

  bool deleteBatchAdjustmentRecord({
    required String medId,
    required String batchNo,
    required String recordId,
  }) {
    if (!batchHistory.containsKey(medId)) return false;
    try {
      var b = batchHistory[medId]!.firstWhere(
        (x) => x.batch.trim().toUpperCase() == batchNo.trim().toUpperCase(),
      );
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

      if (activeCompany != null && activeCompany!.id.isNotEmpty) {
        BatchSyncModule.onBatchSaved(
          batch: b,
          medIdentityKey: medId,
          storeToken: activeCompany!.id,
          isDelete: false,
        );
      }
      rebuildInventory();
      save().then((_) => loadAllData());
      return true;
    } catch (_) {
      return false;
    }
  }

  void updateBatchMetadata({required String medId, required String batchNo, required String newExp, required double newMrp, required double newRate}) {
    if (batchHistory.containsKey(medId)) {
      try {
        var b = batchHistory[medId]!.firstWhere((x) => x.batch == batchNo);
        b.exp = newExp;
        b.mrp = newMrp;
        b.rate = newRate;
        b.version += 1;
        b.updatedAt = DateTime.now().millisecondsSinceEpoch;
        if (activeCompany != null && activeCompany!.id.isNotEmpty) {
          BatchSyncModule.onBatchSaved(
            batch: b,
            medIdentityKey: medId,
            storeToken: activeCompany!.id,
            isDelete: false,
          );
        }
        rebuildInventory();
        save().then((_) => loadAllData());
      } catch (e) {}
    }
  }
  
  // ===========================================================================
  // 💹 ADVANCED ACCOUNTING & VOUCHER ENGINE
  // ===========================================================================

  List<Map<String, dynamic>> getPendingBills(String partyId, bool isReceipt, {String? excludeVoucherId}) {
    return AppAccountsCalculator.getPendingBills(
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
  
  List<BankTransaction> getBankStatement(String bankName, DateTime from, DateTime to) {
    return AppAccountsCalculator.getBankBookStatement(
      bankName: bankName,
      fromDate: from,
      toDate: to,
      sales: sales,
      purchases: purchases,
      vouchers: vouchers,
    );
  }

  List<Party> getInternalAccounts() {
    return parties.where((p) => 
      p.group == "Bank Accounts" || p.group == "Cash in Hand"
    ).toList();
  }

  String getLastUsedBank(String partyId) {
    try {
      final lastVoucher = vouchers.lastWhere((v) => v.partyId == partyId && v.bankName.isNotEmpty);
      return lastVoucher.bankName;
    } catch (e) { return ""; }
  }

  Future<String> finalizeVoucher(Voucher v) async {
    final String cleanVNo = v.voucherNo.trim().toUpperCase();
    int currentVer = v.version;
    final int existingIdx = vouchers.indexWhere((x) =>
      x.id == v.id || (cleanVNo.isNotEmpty && x.voucherNo.trim().toUpperCase() == cleanVNo)
    );
    if (existingIdx != -1) {
      final oldVer = vouchers[existingIdx].version;
      if (oldVer >= currentVer) {
        currentVer = oldVer + 1;
      }
    }
    final int knownVer = D1SalesLedgerService.getKnownVersion(v.id, cleanVNo);
    if (knownVer >= currentVer) {
      currentVer = knownVer + 1;
    }
    v.updatedAt = DateTime.now().millisecondsSinceEpoch;
    v.version = currentVer;
    v.isDeleted = 0;
    D1SalesLedgerService.unmarkPermanentlyDeleted(v.id, cleanVNo);
    D1SalesLedgerService.recordKnownVersion(v.id, cleanVNo, v.version);

    vouchers.removeWhere((x) =>
      x.id == v.id || (cleanVNo.isNotEmpty && x.voucherNo.trim().toUpperCase() == cleanVNo)
    );
    vouchers.add(v);
    notifyListeners();
    await save();

    if (activeCompany != null) {
      await TombstoneEngine.unmarkTombstoneWithTimestamp(
        activeCompany!.id,
        id: v.id,
        secondaryKey: cleanVNo,
      );
      final String t = await WebLiveToken.getOrCreateToken(activeCompany!.id);
      if (t.isNotEmpty) {
        WebVoucherD1SyncService.onVoucherSaved(v, t, clientSource: "MOBILE_APP");
      }
      String seriesType = v.type.toUpperCase();
      String prefix = v.voucherNo.split(RegExp(r'\d')).first;
      await PharoahNumberingEngine.updateSeriesCounter(
        type: seriesType,
        companyID: activeCompany!.id,
        usedNumber: v.voucherNo,
        prefix: prefix,
      );
      AppRealtimeCoordinator.instance.notifyAppMutation(
        this,
        action: 'VOUCHER_SAVED',
        entityId: v.id,
        unmarkedIds: [v.id, if (cleanVNo.isNotEmpty) cleanVNo],
      );
    }
    return v.id;
  }

  bool isCashLimitExceeded(String partyId, double newAmount) {
    DateTime today = DateTime.now();
    double todayTotal = vouchers
        .where((v) => v.partyId == partyId && v.paymentMode == "Cash" && 
                v.date.day == today.day && v.date.month == today.month)
        .fold(0, (sum, v) => sum + v.amount);
    return (todayTotal + newAmount) > 200000;
  }

  // ===========================================================================
  // 8. MASTERS CRUD (ADD/UPDATE/DELETE)
  // ===========================================================================

  String resolveCompanyName(String idOrName) => MasterCascadeService.resolveCompanyName(idOrName, companies);
  String resolveSaltName(String idOrName) => MasterCascadeService.resolveSaltName(idOrName, salts);

  String getOrCreateCompany(String n) {
    final cleanTarget = CompanySyncModule.cleanString(n);
    if (cleanTarget.isEmpty) return "";
    try {
      return companies.firstWhere((c) => CompanySyncModule.cleanString(c.name) == cleanTarget || c.id.trim().toUpperCase() == n.trim().toUpperCase()).id;
    } catch (_) {
      final nowTs = DateTime.now().millisecondsSinceEpoch;
      String id = "CP-${1000 + companies.length + 1}-${nowTs % 10000}";
      final newComp = Company(id: id, name: n.trim().toUpperCase(), updatedAt: nowTs, version: 1);
      saveOrUpdateCompany(newComp);
      return id;
    }
  }

  String getOrCreateSalt(String n) {
    final cleanTarget = SaltSyncModule.cleanString(n);
    if (cleanTarget.isEmpty) return "";
    try {
      return salts.firstWhere((s) => SaltSyncModule.cleanString(s.name) == cleanTarget || s.id.trim().toUpperCase() == n.trim().toUpperCase()).id;
    } catch (_) {
      final nowTs = DateTime.now().millisecondsSinceEpoch;
      String id = "SL-${1000 + salts.length + 1}-${nowTs % 10000}";
      final newSalt = Salt(id: id, name: n.trim().toUpperCase(), type: "Mono", updatedAt: nowTs, version: 1);
      saveOrUpdateSalt(newSalt);
      return id;
    }
  }

  String getOrCreateRoute(String n) {
    final cleanTarget = RouteSyncModule.cleanString(n);
    if (cleanTarget.isEmpty) return "";
    try {
      return routes.firstWhere((r) => RouteSyncModule.cleanString(r.name) == cleanTarget || r.id.trim().toUpperCase() == n.trim().toUpperCase()).name;
    } catch (_) {
      final nowTs = DateTime.now().millisecondsSinceEpoch;
      String id = "RT-${1000 + routes.length + 1}-${nowTs % 10000}";
      final newRoute = RouteArea(id: id, name: n.trim().toUpperCase(), updatedAt: nowTs, version: 1);
      saveOrUpdateRoute(newRoute);
      return newRoute.name;
    }
  }

  
  void addSalesman(Salesman s) { salesmen.add(s); save(); notifyListeners(); }
  void deleteSalesman(String id) { salesmen.removeWhere((s) => s.id == id); save(); notifyListeners(); }

  void addMedicine(Medicine m, {bool doSave = true}) {
    saveOrUpdateMedicine(m);
  }

  void saveOrUpdateMedicine(Medicine med, {bool triggerCloudSync = true}) {
    final String cleanKey = MedicineSyncModule.getCompositeKey(name: med.name, packing: med.packing, company: med.companyId);
    final int nowTs = DateTime.now().millisecondsSinceEpoch;

    int existingIdx = medicines.indexWhere((m) {
      if (med.id.isNotEmpty && m.id == med.id) return true;
      if (med.systemId.isNotEmpty && m.systemId.trim().toUpperCase() == med.systemId.trim().toUpperCase()) return true;
      if (cleanKey.isNotEmpty && MedicineSyncModule.getCompositeKey(name: m.name, packing: m.packing, company: m.companyId) == cleanKey) {
        return true;
      }
      return false;
    });

    if (existingIdx != -1) {
      final old = medicines[existingIdx];
      med.id = old.id;
      if (med.systemId.isEmpty) med.systemId = old.systemId;
      med.version = old.version + 1;
      med.updatedAt = nowTs;
      medicines[existingIdx] = med;
    } else {
      if (med.id.isEmpty || med.id == '0' || med.id == 'temp') {
        med.id = "MED-$nowTs";
      }
      med.updatedAt = nowTs;
      if (med.version < 1) med.version = 1;
      medicines.add(med);
    }

    if (!batchHistory.containsKey(med.identityKey)) {
      batchHistory[med.identityKey] = [];
    }
    if (existingIdx == -1 && med.stock > 0 && batchHistory[med.identityKey]!.isEmpty) {
      batchHistory[med.identityKey]!.add(BatchInfo(
        batch: "",
        exp: "",
        packing: med.packing,
        mrp: med.mrp,
        rate: med.purRate,
        purRate: med.purRate,
        rateA: med.rateA > 0 ? med.rateA : med.mrp,
        rateB: med.rateB,
        rateC: med.rateC,
        openingQty: med.stock,
        qty: med.stock,
        isShell: false,
        updatedAt: nowTs,
        version: 1,
      ));
    }

    save(triggerCloudSync: triggerCloudSync);
    notifyListeners();

    if (triggerCloudSync && activeCompany != null) {
      WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
        if (t.isNotEmpty) {
          MedicineSyncModule.onMedicineSaved(med, t);
        }
      });
      AppRealtimeCoordinator.instance.notifyAppMutation(
        this,
        action: 'MEDICINE_SAVED',
        entityId: med.id,
      );
    }
  }

  bool deleteMedicine(String medId) {
    Medicine? target;
    try {
      target = medicines.firstWhere((m) => m.id == medId || (m.systemId.isNotEmpty && m.systemId == medId));
    } catch (_) {}

    if (target != null) {
      final check = canDeleteMedicine(target);
      if (!check.canDelete) {
        return false;
      }
      final compKey = MedicineSyncModule.getCompositeKey(name: target.name, packing: target.packing, company: target.companyId);
      D1SalesLedgerService.markPermanentlyDeleted(medId, target.systemId, compKey);
      if (activeCompany != null) {
        TombstoneEngine.recordBatchTombstones(activeCompany!.id, [medId, if (target.systemId.isNotEmpty) target.systemId]);
      }
      medicines.removeWhere((m) => m.id == medId);
      save();
      notifyListeners();

      if (activeCompany != null) {
        WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
          if (t.isNotEmpty) {
            MedicineSyncModule.onMedicineSaved(target!, t, isDelete: true);
          }
        });
        AppRealtimeCoordinator.instance.notifyAppMutation(
          this,
          action: 'MEDICINE_DELETED',
          entityId: medId,
          deletedIds: [medId],
        );
      }
      return true;
    }
    return false;
  }
  void addRoute(RouteArea r) => saveOrUpdateRoute(r);
  void addCompany(Company c) => saveOrUpdateCompany(c);
  void addSalt(Salt s) => saveOrUpdateSalt(s);

  void saveOrUpdateCompany(Company comp, {String? previousName}) {
    final nowTs = DateTime.now().millisecondsSinceEpoch;
    final cleanName = comp.name.trim().toUpperCase();
    final cleanKey = CompanySyncModule.cleanString(cleanName);
    if (cleanKey.isEmpty) return;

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
    if (activeCompany != null) {
      TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: savedComp.id, secondaryKey: cTombKey);
    }

    final List<Medicine> mutatedMeds = [];
    MasterCascadeService.cascadeCompanyUpdate(
      updatedCompany: savedComp,
      previousName: oldName,
      medicines: medicines,
      shortages: shortages,
      onMedicineMutated: (m) => mutatedMeds.add(m),
    );

    save();
    notifyListeners();

    if (activeCompany != null) {
      WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
        if (t.isNotEmpty) {
          CompanySyncModule.onCompanySaved(savedComp, t, previousName: oldName);
          for (final m in mutatedMeds) {
            MedicineSyncModule.onMedicineSaved(m, t);
          }
        }
      });
      AppRealtimeCoordinator.instance.notifyAppMutation(
        this,
        action: "COMPANY_SAVED",
        entityId: savedComp.id,
        unmarkedIds: [savedComp.id, cTombKey],
      );
    }
  }

  bool deleteCompany(String id, {String? reassignToCompanyId}) {
    final idx = companies.indexWhere((c) => c.id == id);
    if (idx == -1) return false;
    final target = companies[idx];
    final cleanKey = "COMP_${CompanySyncModule.cleanString(target.name)}";
    final nowTs = DateTime.now().millisecondsSinceEpoch;

    final List<Medicine> mutatedMeds = [];
    for (var m in medicines) {
      if (MasterCascadeService.belongsToCompany(m, target)) {
        m.companyId = reassignToCompanyId ?? "";
        m.version += 1;
        m.updatedAt = nowTs;
        mutatedMeds.add(m);
      }
    }

    companies.removeAt(idx);
    D1SalesLedgerService.markPermanentlyDeleted(target.id, cleanKey);
    if (activeCompany != null) {
      TombstoneEngine.recordBatchTombstones(activeCompany!.id, [target.id, cleanKey]);
    }
    save();
    notifyListeners();

    if (activeCompany != null) {
      WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
        if (t.isNotEmpty) {
          CompanySyncModule.onCompanySaved(target, t, isDelete: true);
          for (final m in mutatedMeds) {
            MedicineSyncModule.onMedicineSaved(m, t);
          }
        }
      });
      AppRealtimeCoordinator.instance.notifyAppMutation(
        this,
        action: "COMPANY_DELETED",
        entityId: target.id,
        deletedIds: [target.id, cleanKey],
      );
    }
    return true;
  }

  void saveOrUpdateSalt(Salt salt, {String? previousName}) {
    final nowTs = DateTime.now().millisecondsSinceEpoch;
    final cleanName = salt.name.trim().toUpperCase();
    final cleanKey = SaltSyncModule.cleanString(cleanName);
    if (cleanKey.isEmpty) return;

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
    if (activeCompany != null) {
      TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: savedSalt.id, secondaryKey: sTombKey);
    }

    final List<Medicine> mutatedMeds = [];
    MasterCascadeService.cascadeSaltUpdate(
      updatedSalt: savedSalt,
      previousName: oldName,
      medicines: medicines,
      onMedicineMutated: (m) => mutatedMeds.add(m),
    );

    save();
    notifyListeners();

    if (activeCompany != null) {
      WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
        if (t.isNotEmpty) {
          SaltSyncModule.onSaltSaved(savedSalt, t, previousName: oldName);
          for (final m in mutatedMeds) {
            MedicineSyncModule.onMedicineSaved(m, t);
          }
        }
      });
      AppRealtimeCoordinator.instance.notifyAppMutation(
        this,
        action: "SALT_SAVED",
        entityId: savedSalt.id,
        unmarkedIds: [savedSalt.id, sTombKey],
      );
    }
  }

  bool deleteSalt(String id, {String? reassignToSaltId}) {
    final idx = salts.indexWhere((s) => s.id == id);
    if (idx == -1) return false;
    final target = salts[idx];
    final cleanKey = "SALT_${SaltSyncModule.cleanString(target.name)}";
    final nowTs = DateTime.now().millisecondsSinceEpoch;

    final List<Medicine> mutatedMeds = [];
    for (var m in medicines) {
      if (MasterCascadeService.belongsToSalt(m, target)) {
        m.saltId = reassignToSaltId ?? "";
        m.version += 1;
        m.updatedAt = nowTs;
        mutatedMeds.add(m);
      }
    }

    salts.removeAt(idx);
    D1SalesLedgerService.markPermanentlyDeleted(target.id, cleanKey);
    if (activeCompany != null) {
      TombstoneEngine.recordBatchTombstones(activeCompany!.id, [target.id, cleanKey]);
    }
    save();
    notifyListeners();

    if (activeCompany != null) {
      WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
        if (t.isNotEmpty) {
          SaltSyncModule.onSaltSaved(target, t, isDelete: true);
          for (final m in mutatedMeds) {
            MedicineSyncModule.onMedicineSaved(m, t);
          }
        }
      });
      AppRealtimeCoordinator.instance.notifyAppMutation(
        this,
        action: "SALT_DELETED",
        entityId: target.id,
        deletedIds: [target.id, cleanKey],
      );
    }
    return true;
  }

  void saveOrUpdateRoute(RouteArea route, {String? previousName}) {
    final nowTs = DateTime.now().millisecondsSinceEpoch;
    final cleanName = route.name.trim().toUpperCase();
    final cleanKey = RouteSyncModule.cleanString(cleanName);
    if (cleanKey.isEmpty) return;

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
    if (activeCompany != null) {
      TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: savedRoute.id, secondaryKey: rTombKey);
    }

    final List<Party> mutatedParties = [];
    MasterCascadeService.cascadeRouteUpdate(
      updatedRoute: savedRoute,
      previousName: oldName,
      parties: parties,
      onPartyMutated: (p) => mutatedParties.add(p),
    );

    save();
    notifyListeners();

    if (activeCompany != null) {
      WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
        if (t.isNotEmpty) {
          RouteSyncModule.onRouteSaved(savedRoute, t, previousName: oldName);
          for (final p in mutatedParties) {
            PartySyncModule.onPartySaved(p, t);
          }
        }
      });
      AppRealtimeCoordinator.instance.notifyAppMutation(
        this,
        action: "ROUTE_SAVED",
        entityId: savedRoute.id,
        unmarkedIds: [savedRoute.id, rTombKey],
      );
    }
  }
  
  void createGstDiarySession(GstDiarySession s) {
    final int now = DateTime.now().millisecondsSinceEpoch;
    s.version = s.version <= 0 ? 1 : s.version;
    s.updatedAt = now;
    s.isDeleted = 0;
    gstDiarySessions.removeWhere((x) => x.id == s.id);
    gstDiarySessions.insert(0, s);
    save();
    notifyListeners();
    if (activeCompany != null) {
      WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
        if (t.isNotEmpty) {
          GstDiaryD1SyncService.onSessionSaved(s, t, clientSource: "MOBILE_APP");
        }
      });
      AppRealtimeCoordinator.instance.notifyAppMutation(
        this,
        action: "GST_SESSION_SAVED",
        entityId: s.id,
        unmarkedIds: [s.id],
      );
    }
  }

  void updateGstDiarySession(GstDiarySession s) {
    int i = gstDiarySessions.indexWhere((x) => x.id == s.id);
    if (i != -1) {
      s.version = gstDiarySessions[i].version + 1;
      s.updatedAt = DateTime.now().millisecondsSinceEpoch;
      s.isDeleted = 0;
      gstDiarySessions[i] = s;
      save();
      notifyListeners();
      if (activeCompany != null) {
        WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
          if (t.isNotEmpty) {
            GstDiaryD1SyncService.onSessionSaved(s, t, clientSource: "MOBILE_APP");
          }
        });
        AppRealtimeCoordinator.instance.notifyAppMutation(
          this,
          action: "GST_SESSION_UPDATED",
          entityId: s.id,
          unmarkedIds: [s.id],
        );
      }
    }
  }

  void deleteGstDiarySession(String id) {
    String title = "";
    try {
      title = gstDiarySessions.firstWhere((x) => x.id == id).title;
    } catch (_) {}
    gstDiarySessions.removeWhere((x) => x.id == id);
    D1SalesLedgerService.markPermanentlyDeleted(id, title);
    if (activeCompany != null) {
      TombstoneEngine.recordBatchTombstones(activeCompany!.id, [id]);
    }
    save();
    notifyListeners();
    if (activeCompany != null) {
      WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
        if (t.isNotEmpty) {
          GstDiaryD1SyncService.onSessionDeleted(id, t, sessionTitle: title, clientSource: "MOBILE_APP");
        }
      });
      AppRealtimeCoordinator.instance.notifyAppMutation(
        this,
        action: "DELETE_GST_SESSION",
        entityId: id,
        deletedIds: [id],
      );
    }
  }

  void addDrugType(DrugType d) { drugTypes.add(d); save(); }
  void addSystemUser(SystemUser u) { systemUsers.add(u); save(); }
  void addNumberingSeries(NumberingSeries ns) { numberingSeries.add(ns); save(); }
  void addBank(Bank b) { banks.add(b); save(); }
  void addCheque(ChequeEntry c) { cheques.add(c); save(); }
  void addLog(String a, String d, {bool persist = true}) { logs.add(LogEntry(id: DateTime.now().toString(), action: a, details: d, time: DateTime.now())); if (persist) save(); }
  void addManualShortage({required Medicine med, required double qty, String cust = ""}) { shortages.add(ShortageItem(id: DateTime.now().toString(), medicineId: med.id, medicineName: med.name, companyName: med.companyId, qtyRequired: qty, currentStock: med.stock, date: DateTime.now(), customerName: cust)); save(); }
  
  void _reverseVoucherImpact(Voucher v) {
    addLog("ACCOUNTS", "Reversed Impact of ${v.voucherNo} for ${v.partyName}");
  }

  Future<void> cancelVoucher(String id) async {
    int i = vouchers.indexWhere((v) => v.id == id || v.voucherNo == id);
    if (i != -1) {
      final v = vouchers[i];
      final String cleanVNo = v.voucherNo.trim().toUpperCase();
      _reverseVoucherImpact(v);

      int nextVer = v.version + 1;
      final int knownVer = D1SalesLedgerService.getKnownVersion(v.id, cleanVNo);
      if (knownVer >= nextVer) {
        nextVer = knownVer + 1;
      }

      for (int idx = 0; idx < vouchers.length; idx++) {
        if (vouchers[idx].id == v.id || (cleanVNo.isNotEmpty && vouchers[idx].voucherNo.trim().toUpperCase() == cleanVNo)) {
          vouchers[idx].status = "Cancelled";
          vouchers[idx].isDeleted = 0;
          if (!vouchers[idx].narration.startsWith("[CANCELLED]")) {
            vouchers[idx].narration = "[CANCELLED] ${vouchers[idx].narration}".trim();
          }
          vouchers[idx].version = nextVer;
          vouchers[idx].updatedAt = DateTime.now().millisecondsSinceEpoch;
        }
      }

      D1SalesLedgerService.unmarkPermanentlyDeleted(v.id, cleanVNo);
      D1SalesLedgerService.recordKnownVersion(v.id, cleanVNo, v.version);

      // Immediate 0ms UI update on first tap
      notifyListeners();
      await save();

      if (activeCompany != null) {
        await TombstoneEngine.unmarkTombstoneWithTimestamp(
          activeCompany!.id,
          id: v.id,
          secondaryKey: cleanVNo,
        );
        final String t = await WebLiveToken.getOrCreateToken(activeCompany!.id);
        if (t.isNotEmpty) {
          WebVoucherD1SyncService.onVoucherCancelled(v, t, clientSource: "MOBILE_APP");
        }
        AppRealtimeCoordinator.instance.notifyAppMutation(
          this,
          action: 'CANCEL_VOUCHER',
          entityId: v.id,
          unmarkedIds: [v.id, if (cleanVNo.isNotEmpty) cleanVNo],
        );
      }
    }
  }

  Future<void> deleteVoucher(String id) async {
    int i = vouchers.indexWhere((v) => v.id == id || v.voucherNo == id);
    if (i != -1) {
      final v = vouchers[i];
      final String realId = v.id;
      final String vNo = v.voucherNo.trim().toUpperCase();
      _reverseVoucherImpact(v);

      // 1. Synchronous memory & D1 gravestone lock + immediate 0ms UI removal on 1st tap
      final scopedVNo = vNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(vNo, currentFY) : "";
      D1SalesLedgerService.markPermanentlyDeleted(realId, vNo, "", currentFY);
      D1SalesLedgerService.recordKnownVersion(realId, vNo, 999999, currentFY);
      vouchers.removeWhere((x) =>
        x.id == realId ||
        x.id == id ||
        (vNo.isNotEmpty && x.voucherNo.trim().toUpperCase() == vNo)
      );
      notifyListeners();

      // 2. Persist disk & SharedPreferences tombstones BEFORE triggering cloud sync so it can NEVER resurrect
      final List<String> delKeys = [
        realId,
        if (id != realId) id,
        if (scopedVNo.isNotEmpty) scopedVNo,
      ];
      if (activeCompany != null) {
        await TombstoneEngine.recordBatchTombstones(activeCompany!.id, delKeys, fy: currentFY);
      }
      await save();

      if (activeCompany != null) {
        final String t = await WebLiveToken.getOrCreateToken(activeCompany!.id);
        if (t.isNotEmpty) {
          WebVoucherD1SyncService.onVoucherDeleted(v, t, clientSource: "MOBILE_APP");
        }
        AppRealtimeCoordinator.instance.notifyAppMutation(
          this,
          action: 'DELETE_VOUCHER',
          entityId: realId,
          deletedIds: delKeys,
        );
      }
    }
  }

  // ===========================================================================
  // ⚡ ADVANCED STOCK-SAFE MODIFICATION ENGINE
  // ===========================================================================

  Future<void> updateSaleReturn({required String id, required String billNo, required DateTime date, required Party party, required List<BillItem> items, required double total, double extraDiscount = 0.0, double roundOff = 0.0, String paymentMode = "CREDIT", String origBillNo = "", DateTime? origBillDate, String reason = "", bool isCommercial = false}) async {
    int i = saleReturns.indexWhere((r) => r.id == id);
    if (i != -1) {
      final oldVer = saleReturns[i].version;
      final String retType = items.isNotEmpty && items.every((it) => it.isBreakage)
          ? "Breakage"
          : (items.any((it) => it.isBreakage) ? "Mixed" : "Sellable");
      if (activeCompany != null) {
        await TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: id, secondaryKey: billNo, fy: currentFY);
        D1SalesLedgerService.unmarkPermanentlyDeleted(id, billNo, "", currentFY);
      }
      final updatedReturn = SaleReturn(
        id: id, billNo: billNo, date: date,
        partyId: party.id, partyName: party.name, partyGstin: party.gst, partyState: party.state,
        items: items, totalAmount: total, extraDiscount: extraDiscount, 
        roundOff: roundOff, status: "Active", returnType: retType,
        paymentMode: paymentMode, origBillNo: origBillNo, origBillDate: origBillDate,
        reason: reason, isCommercial: isCommercial,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        version: oldVer + 1,
      );
      saleReturns[i] = updatedReturn;
      if (activeCompany != null) {
        WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
          if (t.isNotEmpty) {
            CreditNoteSyncModule.onCreditNoteSaved(updatedReturn, t);
            D1SalesLedgerService.onSaleReturnSaved(updatedReturn, t, clientSource: "APP_MOBILE", fyOverride: currentFY);
          }
        });
      }

      for (var item in items) {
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
          persist: false,
        );
      }

      InventoryLogicCenter.rebuildAllInventory(
        medicines: medicines, batchHistory: batchHistory, 
        purchases: purchases, sales: sales, 
        saleReturns: saleReturns, purchaseReturns: purchaseReturns,
        saleChallans: saleChallans,
        purchaseChallans: purchaseChallans,
      );
      await save();
      AppRealtimeCoordinator.instance.notifyAppMutation(
        this,
        action: 'SALE_RETURN_SAVED',
        entityId: id,
        unmarkedIds: [id, if (billNo.isNotEmpty) billNo],
      );
      notifyListeners();
    }
  }

  Future<void> updatePurchaseReturn({required String id, required String billNo, required DateTime date, required Party party, required List<PurchaseItem> items, required double total, double extraDiscount = 0.0, double roundOff = 0.0, String paymentMode = "CREDIT", String origBillNo = "", DateTime? origBillDate, String reason = "", bool isCommercial = false}) async {
    int i = purchaseReturns.indexWhere((r) => r.id == id);
    if (i != -1) {
      final oldVer = purchaseReturns[i].version;
      final String retType = items.isNotEmpty && items.every((it) => it.isBreakage)
          ? "Breakage"
          : (items.any((it) => it.isBreakage) ? "Mixed" : "Sellable");
      if (activeCompany != null) {
        await TombstoneEngine.unmarkTombstoneWithTimestamp(activeCompany!.id, id: id, secondaryKey: billNo, fy: currentFY);
        D1SalesLedgerService.unmarkPermanentlyDeleted(id, billNo, "", currentFY);
      }
      final updatedPReturn = PurchaseReturn(
        id: id, billNo: billNo, partyId: party.id, distributorName: party.name,
        partyGstin: party.gst, partyState: party.state,
        date: date, items: items, totalAmount: total, 
        extraDiscount: extraDiscount, roundOff: roundOff, status: "Active", returnType: retType,
        paymentMode: paymentMode, origBillNo: origBillNo, origBillDate: origBillDate,
        reason: reason, isCommercial: isCommercial,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        version: oldVer + 1,
      );
      purchaseReturns[i] = updatedPReturn;
      if (activeCompany != null) {
        WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
          if (t.isNotEmpty) {
            DebitNoteSyncModule.onDebitNoteSaved(updatedPReturn, t);
            D1SalesLedgerService.onPurchaseReturnSaved(updatedPReturn, t, clientSource: "APP_MOBILE", fyOverride: currentFY);
          }
        });
      }

      for (var item in items) {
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
          persist: false,
        );
      }

      InventoryLogicCenter.rebuildAllInventory(
        medicines: medicines, batchHistory: batchHistory, 
        purchases: purchases, sales: sales, 
        saleReturns: saleReturns, purchaseReturns: purchaseReturns,
        saleChallans: saleChallans,
        purchaseChallans: purchaseChallans,
      );
      await save();
      AppRealtimeCoordinator.instance.notifyAppMutation(
        this,
        action: 'PURCHASE_RETURN_SAVED',
        entityId: id,
        unmarkedIds: [id, if (billNo.isNotEmpty) billNo],
      );
      notifyListeners();
    }
  }

  void updateSystemUser(SystemUser u) { int i = systemUsers.indexWhere((x) => x.id == u.id); if(i != -1) { systemUsers[i] = u; save(); } }
  void updateNumberingSeries(NumberingSeries ns) { int i = numberingSeries.indexWhere((x) => x.id == ns.id); if(i != -1) { numberingSeries[i] = ns; save(); } }
  void updateAppConfig(AppConfig c) {
    c.version += 1;
    c.updatedAt = DateTime.now().millisecondsSinceEpoch;
    config = c;
    save();
    notifyListeners();
    if (activeCompany != null && activeCompany!.id.isNotEmpty) {
      WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
        if (t.isNotEmpty) {
          SyncQueueManager.enqueueMutation(
            syncId: 'APP_CONFIG_MASTER',
            storeToken: t.trim().toUpperCase(),
            docType: 'CONFIG',
            currentVersion: c.version,
            isDelete: false,
            rawPayload: c.toMap(),
          );
          GstDiaryD1SyncService.onAppConfigSaved(c, t, clientSource: "MOBILE_APP");
        }
      });
    }
    AppRealtimeCoordinator.instance.notifyAppMutation(
      this,
      action: 'CONFIG_UPDATED',
      entityId: 'APP_CONFIG_MASTER',
    );
  }
  void updateChequeStatus(String id, String s, String r) { int i = cheques.indexWhere((c) => c.id == id); if(i != -1) { cheques[i].status = s; cheques[i].remark = r; save(); } }
  
  void cancelReturn(String id, bool isSaleReturn) {
    final nowTs = DateTime.now().millisecondsSinceEpoch;
    if (isSaleReturn) {
      int i = saleReturns.indexWhere((r) => r.id == id);
      if (i != -1) {
        saleReturns[i].status = "Cancelled";
        saleReturns[i].version += 1;
        saleReturns[i].updatedAt = nowTs;
        if (activeCompany != null) {
          final ret = saleReturns[i];
          WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
            if (t.isNotEmpty) {
              CreditNoteSyncModule.onCreditNoteSaved(ret, t);
              D1SalesLedgerService.onSaleReturnSaved(ret, t, clientSource: "APP_MOBILE", fyOverride: currentFY);
            }
          });
        }
      }
    } else {
      int i = purchaseReturns.indexWhere((r) => r.id == id);
      if (i != -1) {
        purchaseReturns[i].status = "Cancelled";
        purchaseReturns[i].version += 1;
        purchaseReturns[i].updatedAt = nowTs;
        if (activeCompany != null) {
          final ret = purchaseReturns[i];
          WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
            if (t.isNotEmpty) {
              DebitNoteSyncModule.onDebitNoteSaved(ret, t);
              D1SalesLedgerService.onPurchaseReturnSaved(ret, t, clientSource: "APP_MOBILE", fyOverride: currentFY);
            }
          });
        }
      }
    }
    InventoryLogicCenter.rebuildAllInventory(
      medicines: medicines,
      batchHistory: batchHistory,
      purchases: purchases,
      sales: sales,
      saleReturns: saleReturns,
      purchaseReturns: purchaseReturns,
      saleChallans: saleChallans,
      purchaseChallans: purchaseChallans,
    );
    AppRealtimeCoordinator.instance.notifyAppMutation(
      this,
      action: isSaleReturn ? 'SALE_RETURN_SAVED' : 'PURCHASE_RETURN_SAVED',
      entityId: id,
    );
    notifyListeners();
    save().then((_) => loadAllData());
  }

  void cancelBill(String id) {
    int i = sales.indexWhere((x) => x.id == id);
    if (i != -1) {
      sales[i].status = "Cancelled";
      sales[i].version += 1;
      sales[i].updatedAt = DateTime.now().millisecondsSinceEpoch;
      InventoryLogicCenter.rebuildAllInventory(
        medicines: medicines,
        batchHistory: batchHistory,
        purchases: purchases,
        sales: sales,
        saleReturns: saleReturns,
        purchaseReturns: purchaseReturns,
        saleChallans: saleChallans,
        purchaseChallans: purchaseChallans,
      );
      if (activeCompany != null) {
        final s = sales[i];
        WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
          if (t.isNotEmpty) {
            SalesSyncModule.onSaleSaved(s, t);
            D1SalesLedgerService.onSaleCancelled(s, t, clientSource: "APP_MOBILE");
          }
        });
      }
      notifyListeners();
      save().then((_) => loadAllData());
    }
  }

  void deleteBill(String id) {
    try {
      final s = sales.firstWhere((x) => x.id == id || x.billNo == id);
      final String delFy = currentFY;
      final saleLinks = ChallanLinkMatcher.extractLinks(
        linkedChallanIds: s.linkedChallanIds,
        items: s.items,
      );
      final List<SaleChallan> revertedChallans = [];
      final List<String> revertedChallanIds = [];
      final List<String> revertedChallanBillNos = [];
      String earliestCascadeFy = delFy;

      if (saleLinks.explicitIds.isNotEmpty || saleLinks.legacyNos.isNotEmpty) {
        final int revTs = DateTime.now().millisecondsSinceEpoch;
        for (int i = 0; i < saleChallans.length; i++) {
          final c = saleChallans[i];
          if (ChallanLinkMatcher.matchesSaleChallan(
            c,
            explicitIds: saleLinks.explicitIds,
            legacyNos: saleLinks.legacyNos,
            billPartyId: s.partyId,
            billFy: delFy,
          )) {
            final String chFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : delFy;
            if (chFy.isNotEmpty && compareFyStrings(chFy, earliestCascadeFy) < 0) {
              earliestCascadeFy = chFy;
            }
            final int kvCh = D1SalesLedgerService.getSaleChallanIdKnownVersion(c.id, chFy);
            final int kvDel = chFy != delFy ? D1SalesLedgerService.getSaleChallanIdKnownVersion(c.id, delFy) : 0;
            final int maxK = kvCh > kvDel ? kvCh : kvDel;
            final int baseV = c.version > maxK ? c.version : maxK;
            D1SalesLedgerService.unmarkPermanentlyDeleted(c.id, c.billNo, "", delFy);
            D1SalesLedgerService.unmarkSaleChallanPermanentlyDeleted(c.id, c.billNo, delFy);
            if (chFy != delFy) {
              D1SalesLedgerService.unmarkPermanentlyDeleted(c.id, c.billNo, "", chFy);
              D1SalesLedgerService.unmarkSaleChallanPermanentlyDeleted(c.id, c.billNo, chFy);
            }
            c.status = "Pending";
            c.clearBilledMeta();
            c.version = (baseV < 1 ? 1 : baseV) + 1;
            c.updatedAt = revTs;
            D1SalesLedgerService.recordKnownVersion(c.id, c.billNo, c.version, chFy);
            if (chFy != delFy) {
              D1SalesLedgerService.recordKnownVersion(c.id, c.billNo, c.version, delFy);
            }
            revertedChallans.add(c);
            revertedChallanIds.add(c.id);
            if (c.billNo.isNotEmpty) {
              revertedChallanBillNos.add(c.billNo);
            }
          }
        }
      }
      final String realId = s.id;
      sales.removeWhere((x) => x.id == realId || (s.billNo.isNotEmpty && x.billNo.trim().toUpperCase() == s.billNo.trim().toUpperCase()));
      D1SalesLedgerService.markPermanentlyDeleted(realId, s.billNo, "", delFy);
      final List<String> allUnmarked = [...revertedChallanIds, ...revertedChallanBillNos];
      final String scopedBillNo = (s.billNo.isNotEmpty && delFy.isNotEmpty && !s.billNo.toUpperCase().startsWith("${delFy.toUpperCase()}_"))
          ? "${delFy}_${s.billNo}"
          : s.billNo;
      final List<String> allLinkedForCloud = {...s.linkedChallanIds, ...revertedChallanIds}.toList();
      final List<Sale> salesSnapshot = List<Sale>.from(sales);
      final List<SaleChallan> saleChallansSnapshot = List<SaleChallan>.from(saleChallans);

      InventoryLogicCenter.rebuildAllInventory(
        medicines: medicines,
        batchHistory: batchHistory,
        purchases: purchases,
        sales: sales,
        saleReturns: saleReturns,
        purchaseReturns: purchaseReturns,
        saleChallans: saleChallans,
        purchaseChallans: purchaseChallans,
      );
      final Future<void> saveDone = save();

      if (activeCompany != null) {
        final String compId = activeCompany!.id;
        final String bizType = activeCompany!.businessType;
        _trackDiskMutationTask(Future<void>(() async {
          for (final ch in revertedChallans) {
            final String chFy = ch.effectiveOriginalFy.isNotEmpty ? ch.effectiveOriginalFy : delFy;
            await TombstoneEngine.unmarkTombstoneWithTimestamp(compId, id: ch.id, secondaryKey: ch.billNo, fy: delFy);
            SyncTombstoneHub.unmarkDeleted(companyId: compId, id: ch.id, referenceNo: ch.billNo, fy: delFy);
            if (chFy != delFy) {
              await TombstoneEngine.unmarkTombstoneWithTimestamp(compId, id: ch.id, secondaryKey: ch.billNo, fy: chFy);
              SyncTombstoneHub.unmarkDeleted(companyId: compId, id: ch.id, referenceNo: ch.billNo, fy: chFy);
            }
          }
          await TombstoneEngine.recordTombstoneWithTimestamp(compId, id: realId, secondaryKey: s.billNo, fy: delFy);
          final t = await WebLiveToken.getOrCreateToken(compId);
          if (t.isNotEmpty) {
            SalesSyncModule.onSaleDeleted(s, t);
            for (final ch in revertedChallans) {
              SaleChallanSyncModule.onSaleChallanSaved(ch, t);
            }
            await Future.wait([
              D1SalesLedgerService.onSaleDeleted(
                realId,
                s.billNo,
                t,
                clientSource: "APP_MOBILE",
                linkedChallanIds: allLinkedForCloud,
                fy: delFy,
              ),
              for (final ch in revertedChallans)
                D1SalesLedgerService.onSaleChallanSaved(
                  ch,
                  t,
                  isUpdate: true,
                  clientSource: "APP_MOBILE",
                  fy: ch.effectiveOriginalFy.isNotEmpty ? ch.effectiveOriginalFy : delFy,
                ),
              SyncQueueManager.flushOutboxAsJSONBatch(),
            ]);
          }
          await saveDone;
          if (currentFY != delFy) {
            try {
              final root = await getApplicationDocumentsDirectory();
              final String dir = (delFy.isNotEmpty)
                  ? '${root.path}/Pharoah_Data/$compId/$bizType/$delFy'
                  : await getWorkingPath();
              if (dir.isNotEmpty) {
                final d = Directory(dir);
                if (!await d.exists()) await d.create(recursive: true);
                await File('$dir/sales.json').writeAsString(jsonEncode(salesSnapshot.map((e) => e.toMap()).toList()));
                if (revertedChallans.isNotEmpty) {
                  await File('$dir/s_challan.json').writeAsString(jsonEncode(saleChallansSnapshot.map((e) => e.toMap()).toList()));
                }
              }
            } catch (_) {}
          }
          for (final ch in revertedChallans) {
            await propagateChallanStatusAcrossDiskFolders(
              challanId: ch.id,
              newStatus: "Pending",
              isPurchase: false,
              customVersion: ch.version,
              customUpdatedAt: ch.updatedAt,
              clearBilledMeta: true,
            );
          }
          if (revertedChallans.isNotEmpty && earliestCascadeFy.isNotEmpty) {
            await cascadePendingChallansOnlyFromBackYear(earliestCascadeFy);
          }
          AppRealtimeCoordinator.instance.notifyAppMutation(
            this,
            action: 'DELETE_SALE',
            entityId: realId,
            deletedIds: [realId, if (scopedBillNo.isNotEmpty) scopedBillNo],
            unmarkedIds: allUnmarked,
            fy: delFy,
          );
        }));
      }
      notifyListeners();
    } catch (e) {}
  }
  void deletePurchase(String id) {
    try {
      final p = purchases.firstWhere((x) => x.id == id || x.internalNo == id || x.billNo == id);
      final String delFy = currentFY;
      final purLinks = ChallanLinkMatcher.extractLinks(
        linkedChallanIds: p.linkedChallanIds,
        items: p.items,
      );
      final List<PurchaseChallan> revertedPChallans = [];
      final List<String> revertedPChallanIds = [];
      final List<String> revertedPChallanNos = [];
      String earliestCascadeFy = delFy;

      if (purLinks.explicitIds.isNotEmpty || purLinks.legacyNos.isNotEmpty) {
        final int revTs = DateTime.now().millisecondsSinceEpoch;
        for (int i = 0; i < purchaseChallans.length; i++) {
          final c = purchaseChallans[i];
          if (ChallanLinkMatcher.matchesPurchaseChallan(
            c,
            explicitIds: purLinks.explicitIds,
            legacyNos: purLinks.legacyNos,
            billPartyId: p.partyId,
            billFy: delFy,
          )) {
            final String chFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : delFy;
            if (chFy.isNotEmpty && compareFyStrings(chFy, earliestCascadeFy) < 0) {
              earliestCascadeFy = chFy;
            }
            final String c2 = (c.partyId.trim().isNotEmpty && c.billNo.trim().isNotEmpty)
                ? "${c.partyId.trim().toUpperCase()}_${c.billNo.trim()}"
                : "";
            final String c3 = PurchaseChallanSyncModule.makeCompositeKey(c.partyId, c.billNo, c.internalNo);
            final int kvCh = D1SalesLedgerService.getPurchaseIdKnownVersion(c.id, chFy);
            final int kvDel = chFy != delFy ? D1SalesLedgerService.getPurchaseIdKnownVersion(c.id, delFy) : 0;
            final int maxK = kvCh > kvDel ? kvCh : kvDel;
            final int baseV = c.version > maxK ? c.version : maxK;
            D1SalesLedgerService.unmarkPermanentlyDeleted(c.id, c.billNo, c.internalNo, delFy);
            D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(c.id, c.partyId, c.billNo, c.internalNo, delFy);
            if (chFy != delFy) {
              D1SalesLedgerService.unmarkPermanentlyDeleted(c.id, c.billNo, c.internalNo, chFy);
              D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(c.id, c.partyId, c.billNo, c.internalNo, chFy);
            }
            c.status = "Pending";
            c.clearBilledMeta();
            c.version = (baseV < 1 ? 1 : baseV) + 1;
            c.updatedAt = revTs;
            D1SalesLedgerService.recordPurchaseKnownVersion(c.id, c.partyId, c.billNo, c.version, c.internalNo, chFy);
            if (chFy != delFy) {
              D1SalesLedgerService.recordPurchaseKnownVersion(c.id, c.partyId, c.billNo, c.version, c.internalNo, delFy);
            }
            revertedPChallans.add(c);
            revertedPChallanIds.add(c.id);
            if (c.internalNo.isNotEmpty) revertedPChallanNos.add(c.internalNo);
            if (c.billNo.isNotEmpty) revertedPChallanNos.add(c.billNo);
            if (c2.isNotEmpty) revertedPChallanNos.add(c2);
            if (c3.isNotEmpty) revertedPChallanNos.add(c3);
          }
        }
      }
      final String pId = p.id;
      final String intNo = p.internalNo.trim().toUpperCase();
      final String bNo = p.billNo.trim();
      final String partyId = p.partyId.trim().toUpperCase();
      final String compKey2 = (partyId.isNotEmpty && bNo.isNotEmpty) ? "${partyId}_$bNo" : "";
      final String compKey3 = PurchaseSyncModule.makeCompositeKey(partyId, bNo, intNo);
      purchases.removeWhere((x) =>
        x.id == pId ||
        (intNo.isNotEmpty && x.internalNo.trim().toUpperCase() == intNo) ||
        (bNo.isNotEmpty && partyId.isNotEmpty &&
         x.billNo.trim() == bNo && x.partyId.trim().toUpperCase() == partyId)
      );
      D1SalesLedgerService.markPurchasePermanentlyDeleted(pId, partyId, bNo, intNo, delFy);
      final List<String> delKeys = [
        pId,
        if (intNo.isNotEmpty) intNo,
        if (compKey2.isNotEmpty) compKey2,
        if (compKey3.isNotEmpty) compKey3,
      ];
      final List<String> allUnmarked = [...revertedPChallanIds, ...revertedPChallanNos];
      final List<String> allLinkedForCloud = {...p.linkedChallanIds, ...revertedPChallanIds}.toList();
      final List<Purchase> purchasesSnapshot = List<Purchase>.from(purchases);
      final List<PurchaseChallan> purchaseChallansSnapshot = List<PurchaseChallan>.from(purchaseChallans);
      InventoryLogicCenter.rebuildAllInventory(medicines: medicines, batchHistory: batchHistory, purchases: purchases, sales: sales, saleReturns: saleReturns, purchaseReturns: purchaseReturns, saleChallans: saleChallans, purchaseChallans: purchaseChallans);
      final Future<void> saveDone = save();
      if (activeCompany != null) {
        final String compId = activeCompany!.id;
        final String bizType = activeCompany!.businessType;
        D1SalesLedgerService.recordPurchaseKnownVersion(pId, partyId, bNo, 999999, intNo, delFy);
        _trackDiskMutationTask(Future<void>(() async {
          for (final ch in revertedPChallans) {
            final String chFy = ch.effectiveOriginalFy.isNotEmpty ? ch.effectiveOriginalFy : delFy;
            final String c2 = (ch.partyId.trim().isNotEmpty && ch.billNo.trim().isNotEmpty)
                ? "${ch.partyId.trim().toUpperCase()}_${ch.billNo.trim()}"
                : "";
            final String c3 = PurchaseChallanSyncModule.makeCompositeKey(ch.partyId, ch.billNo, ch.internalNo);
            await TombstoneEngine.unmarkTombstoneWithTimestamp(compId, id: ch.id, secondaryKey: ch.internalNo, fy: delFy);
            if (c2.isNotEmpty) await TombstoneEngine.unmarkTombstoneWithTimestamp(compId, id: c2, fy: delFy);
            if (c3.isNotEmpty) await TombstoneEngine.unmarkTombstoneWithTimestamp(compId, id: c3, fy: delFy);
            SyncTombstoneHub.unmarkDeleted(companyId: compId, id: ch.id, referenceNo: ch.internalNo, fy: delFy);
            if (chFy != delFy) {
              await TombstoneEngine.unmarkTombstoneWithTimestamp(compId, id: ch.id, secondaryKey: ch.internalNo, fy: chFy);
              if (c2.isNotEmpty) await TombstoneEngine.unmarkTombstoneWithTimestamp(compId, id: c2, fy: chFy);
              if (c3.isNotEmpty) await TombstoneEngine.unmarkTombstoneWithTimestamp(compId, id: c3, fy: chFy);
              SyncTombstoneHub.unmarkDeleted(companyId: compId, id: ch.id, referenceNo: ch.internalNo, fy: chFy);
            }
          }
          await TombstoneEngine.recordBatchTombstones(compId, delKeys, fy: delFy);
          final t = await WebLiveToken.getOrCreateToken(compId);
          if (t.isNotEmpty) {
            PurchaseSyncModule.onPurchaseDeleted(p, t);
            for (final ch in revertedPChallans) {
              PurchaseChallanSyncModule.onPurchaseChallanSaved(ch, t);
            }
            await Future.wait([
              D1SalesLedgerService.onPurchaseDeleted(
                pId,
                partyId,
                bNo,
                intNo,
                t,
                clientSource: "APP_MOBILE",
                linkedChallanIds: allLinkedForCloud,
                fy: delFy,
              ),
              for (final ch in revertedPChallans)
                D1SalesLedgerService.onPurchaseChallanSaved(
                  ch,
                  t,
                  isUpdate: true,
                  clientSource: "APP_MOBILE",
                  fy: ch.effectiveOriginalFy.isNotEmpty ? ch.effectiveOriginalFy : delFy,
                ),
              SyncQueueManager.flushOutboxAsJSONBatch(),
            ]);
          }
          await saveDone;
          if (currentFY != delFy) {
            try {
              final root = await getApplicationDocumentsDirectory();
              final String dir = (delFy.isNotEmpty)
                  ? '${root.path}/Pharoah_Data/$compId/$bizType/$delFy'
                  : await getWorkingPath();
              if (dir.isNotEmpty) {
                final d = Directory(dir);
                if (!await d.exists()) await d.create(recursive: true);
                await File('$dir/purc.json').writeAsString(jsonEncode(purchasesSnapshot.map((e) => e.toMap()).toList()));
                if (revertedPChallans.isNotEmpty) {
                  await File('$dir/p_challan.json').writeAsString(jsonEncode(purchaseChallansSnapshot.map((e) => e.toMap()).toList()));
                }
              }
            } catch (_) {}
          }
          for (final ch in revertedPChallans) {
            await propagateChallanStatusAcrossDiskFolders(
              challanId: ch.id,
              newStatus: "Pending",
              isPurchase: true,
              customVersion: ch.version,
              customUpdatedAt: ch.updatedAt,
              clearBilledMeta: true,
            );
          }
          if (revertedPChallans.isNotEmpty && earliestCascadeFy.isNotEmpty) {
            await cascadePendingChallansOnlyFromBackYear(earliestCascadeFy);
          }
          AppRealtimeCoordinator.instance.notifyAppMutation(
            this,
            action: 'DELETE_PURCHASE',
            entityId: pId,
            deletedIds: delKeys,
            unmarkedIds: allUnmarked,
            fy: delFy,
          );
        }));
      }
      notifyListeners();
    } catch (e) {}
  }

  static String _extractAlphaPrefix(String raw) {
    final clean = raw.trim().toUpperCase();
    for (int i = 0; i < clean.length; i++) {
      if (RegExp(r'^[0-9]').hasMatch(clean.substring(i))) {
        return clean.substring(0, i);
      }
    }
    return "";
  }

  /// Checks whether a Sale Challan is eligible for permanent deletion (Last-Eligible-Draft / Cancelled-Tail Gate).
  /// Middle challans, signed challans, billed challans, or numbers below persisted HWM must be cancelled instead of deleted.
  bool canDeleteSaleChallan(String id) {
    SaleChallan? c;
    try {
      c = saleChallans.firstWhere((x) => x.id == id || x.billNo == id);
    } catch (_) {
      return false;
    }
    // 🛡️ Tail Rule: Both Pending and Cancelled challans are eligible if they are the tail of the series!
    if (c.status != "Pending" && c.status != "Cancelled") return false;
    if (c.isSigned || c.sigHistory.isNotEmpty) return false;
    final fwd = getForwardChallanStatus(c.id, isPurchase: false);
    if (fwd.billedFy != null) return false;

    // Check active sales for links
    for (final s in sales) {
      if (s.isDeleted == 1) continue;
      if (s.linkedChallanIds.contains(c.id)) return false;
      for (final it in s.items) {
        if (it.sourceChallanId == c.id) return false;
      }
    }

    final String cFy = normalizeFyString(c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : currentFY);
    final parsed = AppConfig.parseSeriesNumber(c.billNo);
    if (parsed.prefix.isEmpty || parsed.number == null) return true;
    final String prefix = parsed.prefix;
    final int cNum = parsed.number!;

    final bool cIsWeb = PharoahNumberingEngine.isWebChallanRecord(c);
    final String cEnv = cIsWeb ? "WEB" : "APP";
    final int hwm = PharoahNumberingEngine.getCachedChallanHwm(
      companyID: activeCompany?.id ?? "",
      type: "SALE_CHALLAN",
      prefix: prefix,
      fy: cFy,
      env: cEnv,
      configHwm: config.challanHwm,
    );
    if (hwm > cNum) return false;

    for (final other in saleChallans) {
      if (other.id == c.id) continue;
      if (other.isDeleted == 1) continue;
      final String oFy = normalizeFyString(other.effectiveOriginalFy.isNotEmpty ? other.effectiveOriginalFy : currentFY);
      if (oFy != cFy) continue;
      if (PharoahNumberingEngine.isWebChallanRecord(other) != cIsWeb) continue;
      final oParsed = AppConfig.parseSeriesNumber(other.billNo);
      if (oParsed.prefix.toUpperCase() == prefix.toUpperCase() && oParsed.number != null) {
        if (oParsed.number! > cNum) {
          return false; // Higher number exists in same series: Middle challan cannot be deleted
        }
      }
    }
    return true;
  }

  /// Cancels a Sale Challan preserving its UUID, number and audit history (Middle-Challan Cancel)
  Future<bool> cancelSaleChallan(String id) async {
    try {
      final c = saleChallans.firstWhere((x) => x.id == id || x.billNo == id);
      if (c.status == "Billed") {
        debugPrint("🔒 [cancelSaleChallan] Blocked cancel on Billed challan ${c.id}");
        return false;
      }
      final fwd = getForwardChallanStatus(c.id, isPurchase: false);
      if (fwd.billedFy != null) {
        debugPrint("🔒 [cancelSaleChallan] Blocked cancel on challan ${c.id} already Billed in ${fwd.billedFy}");
        return false;
      }
      for (final s in sales) {
        if (s.isDeleted == 1) continue;
        if (s.linkedChallanIds.contains(c.id)) return false;
        for (final it in s.items) {
          if (it.sourceChallanId == c.id) return false;
        }
      }
      if (c.status == "Cancelled") return true;

      final String priorStatus = c.status;
      c.status = "Cancelled";
      c.version += 1;
      c.updatedAt = DateTime.now().millisecondsSinceEpoch;

      final cId = c.id.trim();
      final String effFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : currentFY;
      final String actor = (loggedInStaff?.name ?? "").trim().isNotEmpty ? loggedInStaff!.name.trim() : (activeCompany?.adminUser ?? "APP_USER");
      final auditDetails = "Cancelled Sale Challan ${c.billNo} (UUID: $cId, priorStatus: $priorStatus) by $actor.";
      addLog("CANCEL_SALE_CHALLAN", auditDetails, persist: false);
      rebuildInventory();

      if (activeCompany != null) {
        final t = await WebLiveToken.getOrCreateToken(activeCompany!.id);
        if (t.isNotEmpty) {
          SaleChallanSyncModule.onSaleChallanCancelled(c, t);
          await Future.wait([
            D1SalesLedgerService.onSaleChallanCancelled(
              c,
              t,
              clientSource: "APP_MOBILE",
              fy: effFy,
              audit: {
                'id': 'LOG_${DateTime.now().millisecondsSinceEpoch}_$cId',
                'action': 'CANCEL_SALE_CHALLAN',
                'details': auditDetails,
                'time': DateTime.now().toIso8601String(),
              },
            ),
            SyncQueueManager.flushOutboxAsJSONBatch(),
          ]);
        }
        AppRealtimeCoordinator.instance.notifyAppMutation(
          this,
          action: 'CANCEL_SALE_CHALLAN',
          entityId: cId,
          fy: effFy,
        );
      }
      await save();
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint("❌ [cancelSaleChallan] Error: $e");
      return false;
    }
  }

  /// Checks whether a Purchase Challan is eligible for permanent deletion (Last-Eligible-Draft / Cancelled-Tail Gate).
  bool canDeletePurchaseChallan(String id) {
    PurchaseChallan? c;
    try {
      c = purchaseChallans.firstWhere((x) => x.id == id || x.internalNo == id || x.billNo == id);
    } catch (_) {
      return false;
    }
    // 🛡️ Tail Rule: Both Pending and Cancelled purchase challans are eligible if they are the tail of the series!
    if (c.status != "Pending" && c.status != "Cancelled") return false;
    final fwd = getForwardChallanStatus(c.id, isPurchase: true);
    if (fwd.billedFy != null) return false;

    // Check active purchases for links
    for (final p in purchases) {
      if (p.isDeleted == 1) continue;
      if (p.linkedChallanIds.contains(c.id)) return false;
      for (final it in p.items) {
        if (it.sourceChallanId == c.id) return false;
      }
    }

    final String cFy = normalizeFyString(c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : currentFY);
    final parsed = AppConfig.parseSeriesNumber(c.internalNo);
    if (parsed.prefix.isEmpty || parsed.number == null) return true;
    final String prefix = parsed.prefix;
    final int cNum = parsed.number!;

    final bool cIsWeb = PharoahNumberingEngine.isWebChallanRecord(c);
    final String cEnv = cIsWeb ? "WEB" : "APP";
    final int hwm = PharoahNumberingEngine.getCachedChallanHwm(
      companyID: activeCompany?.id ?? "",
      type: "PURCHASE_CHALLAN",
      prefix: prefix,
      fy: cFy,
      env: cEnv,
      configHwm: config.challanHwm,
    );
    if (hwm > cNum) return false;

    for (final other in purchaseChallans) {
      if (other.id == c.id) continue;
      if (other.isDeleted == 1) continue;
      final String oFy = normalizeFyString(other.effectiveOriginalFy.isNotEmpty ? other.effectiveOriginalFy : currentFY);
      if (oFy != cFy) continue;
      if (PharoahNumberingEngine.isWebChallanRecord(other) != cIsWeb) continue;
      final oParsed = AppConfig.parseSeriesNumber(other.internalNo);
      if (oParsed.prefix.toUpperCase() == prefix.toUpperCase() && oParsed.number != null) {
        if (oParsed.number! > cNum) {
          return false; // Higher number exists: Middle challan cannot be deleted
        }
      }
    }
    return true;
  }

  /// Cancels a Purchase Challan preserving its UUID, internalNo and audit history
  Future<bool> cancelPurchaseChallan(String id) async {
    try {
      final c = purchaseChallans.firstWhere((x) => x.id == id || x.internalNo == id || x.billNo == id);
      if (c.status == "Billed") {
        debugPrint("🔒 [cancelPurchaseChallan] Blocked cancel on Billed challan ${c.id}");
        return false;
      }
      final fwd = getForwardChallanStatus(c.id, isPurchase: true);
      if (fwd.billedFy != null) {
        debugPrint("🔒 [cancelPurchaseChallan] Blocked cancel on challan ${c.id} already Billed in ${fwd.billedFy}");
        return false;
      }
      for (final p in purchases) {
        if (p.isDeleted == 1) continue;
        if (p.linkedChallanIds.contains(c.id)) return false;
        for (final it in p.items) {
          if (it.sourceChallanId == c.id) return false;
        }
      }
      if (c.status == "Cancelled") return true;

      final String priorStatus = c.status;
      c.status = "Cancelled";
      c.version += 1;
      c.updatedAt = DateTime.now().millisecondsSinceEpoch;

      final cId = c.id.trim();
      final String effFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : currentFY;
      final String actor = (loggedInStaff?.name ?? "").trim().isNotEmpty ? loggedInStaff!.name.trim() : (activeCompany?.adminUser ?? "APP_USER");
      final auditDetails = "Cancelled Purchase Challan ${c.internalNo} (UUID: $cId, priorStatus: $priorStatus) by $actor.";
      addLog("CANCEL_PURCHASE_CHALLAN", auditDetails, persist: false);
      rebuildInventory();

      if (activeCompany != null) {
        final t = await WebLiveToken.getOrCreateToken(activeCompany!.id);
        if (t.isNotEmpty) {
          PurchaseChallanSyncModule.onPurchaseChallanCancelled(c, t);
          await Future.wait([
            D1SalesLedgerService.onPurchaseChallanCancelled(
              c,
              t,
              clientSource: "APP_MOBILE",
              fy: effFy,
              audit: {
                'id': 'LOG_${DateTime.now().millisecondsSinceEpoch}_$cId',
                'action': 'CANCEL_PURCHASE_CHALLAN',
                'details': auditDetails,
                'time': DateTime.now().toIso8601String(),
              },
            ),
            SyncQueueManager.flushOutboxAsJSONBatch(),
          ]);
        }
        AppRealtimeCoordinator.instance.notifyAppMutation(
          this,
          action: 'CANCEL_PURCHASE_CHALLAN',
          entityId: cId,
          fy: effFy,
        );
      }
      await save();
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint("❌ [cancelPurchaseChallan] Error: $e");
      return false;
    }
  }

  Future<void>? _pendingChallanSyncFuture;

  /// Waits for any in-flight challan D1/tombstone sync, HWM prefs persistence, and local save queue.
  Future<void> awaitPendingChallanSync() async {
    while (true) {
      final Future<void>? pending = _pendingChallanSyncFuture;
      final Future<void>? prefsPending = PharoahNumberingEngine.lastPersistFuture;
      final Future<void> saveSnapshot = _saveQueue;
      if (pending != null) {
        try {
          await pending;
        } catch (_) {}
      }
      if (prefsPending != null) {
        try {
          await prefsPending;
        } catch (_) {}
      }
      try {
        await saveSnapshot;
      } catch (_) {}
      if (identical(_pendingChallanSyncFuture, pending) &&
          identical(PharoahNumberingEngine.lastPersistFuture, prefsPending) &&
          identical(_saveQueue, saveSnapshot)) {
        break;
      }
    }
  }

  Future<bool> deleteSaleChallanAsync(String id) async {
    final ok = deleteSaleChallan(id);
    if (!ok) return false;
    final prefsPending = PharoahNumberingEngine.lastPersistFuture;
    if (prefsPending != null) {
      await prefsPending;
    }
    final pending = _pendingChallanSyncFuture;
    if (pending != null) {
      await pending;
    }
    await _saveQueue;
    return true;
  }

  Future<bool> deletePurchaseChallanAsync(String id) async {
    final ok = deletePurchaseChallan(id);
    if (!ok) return false;
    final prefsPending = PharoahNumberingEngine.lastPersistFuture;
    if (prefsPending != null) {
      await prefsPending;
    }
    final pending = _pendingChallanSyncFuture;
    if (pending != null) {
      await pending;
    }
    await _saveQueue;
    return true;
  }

  bool deleteSaleChallan(String id) {
    try {
      final c = saleChallans.firstWhere((x) => x.id == id || x.billNo == id);
      if (!canDeleteSaleChallan(c.id)) {
        debugPrint("🔒 [deleteSaleChallan] Blocked delete (not last eligible draft) on ${c.id}");
        return false;
      }
      if (c.status == "Billed") {
        debugPrint("🔒 [deleteSaleChallan] Blocked delete on Billed challan ${c.id}");
        return false;
      }
      final fwd = getForwardChallanStatus(c.id, isPurchase: false);
      if (fwd.billedFy != null) {
        debugPrint("🔒 [deleteSaleChallan] Blocked delete on challan ${c.id} already Billed in ${fwd.billedFy}");
        return false;
      }
      for (final s in sales) {
        if (s.isDeleted == 1) continue;
        if (s.linkedChallanIds.contains(c.id)) return false;
        for (final it in s.items) {
          if (it.sourceChallanId == c.id) return false;
        }
      }
      final cId = c.id.trim();
      final bNo = c.billNo.trim().toUpperCase();
      final String delFy = currentFY;
      final String cOfy = c.effectiveOriginalFy;
      final String effDelFy = cOfy.isNotEmpty ? cOfy : delFy;
      final scopedBNo = bNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(bNo, effDelFy) : "";
      final String delEnv = PharoahNumberingEngine.isWebChallanRecord(c) ? "WEB" : "APP";
      final String envBNo = bNo.isNotEmpty ? "${normalizeFyString(effDelFy)}::$delEnv::$bNo" : "";
      final List<String> delKeys = [if (cId.isNotEmpty) cId else id, if (scopedBNo.isNotEmpty) scopedBNo, if (envBNo.isNotEmpty) envBNo];
      final int delTs = DateTime.now().millisecondsSinceEpoch;

      final parsed = AppConfig.parseSeriesNumber(bNo);
      final String scPrefix = parsed.prefix;
      final int? cNum = parsed.number;

      // 🛡️ Compute remainingMax among other non-deleted records
      int remainingMax = 0;
      for (final other in saleChallans) {
        if (other.id == c.id || other.isDeleted == 1) continue;
        final oFy = normalizeFyString(other.effectiveOriginalFy.isNotEmpty ? other.effectiveOriginalFy : currentFY);
        if (oFy != effDelFy) continue;
        if (PharoahNumberingEngine.isWebChallanRecord(other) != (delEnv == "WEB")) continue;
        final oParsed = AppConfig.parseSeriesNumber(other.billNo);
        if (oParsed.prefix.toUpperCase() == scPrefix.toUpperCase() && oParsed.number != null) {
          if (oParsed.number! > remainingMax) remainingMax = oParsed.number!;
        }
      }

      ChallanHwmState? rolledState;
      if (activeCompany != null && scPrefix.isNotEmpty && cNum != null) {
        rolledState = PharoahNumberingEngine.rollbackChallanHwmToTail(
          prefix: scPrefix,
          type: "SALE_CHALLAN",
          newTail: remainingMax,
          deletedNum: cNum,
          fy: effDelFy,
          env: delEnv,
          config: config,
          companyID: activeCompany!.id,
          tombUuid: cId.isNotEmpty ? cId : id,
        );
        final String cleanComp = activeCompany!.id.trim();
        final String suffix = '::${effDelFy}::SALE_CHALLAN::${delEnv}::$scPrefix';
        for (final k in config.challanHwm.keys.toList()) {
          if (k.endsWith(suffix)) {
            if (remainingMax > 0) {
              config.challanHwm[k] = remainingMax;
            } else {
              config.challanHwm.remove(k);
            }
          }
        }
        for (final k in config.challanHwmMeta.keys.toList()) {
          if (k.endsWith(suffix) && rolledState != null) {
            config.challanHwmMeta[k] = rolledState.copy();
          }
        }
      }

      final String actor = (loggedInStaff?.name ?? "").trim().isNotEmpty ? loggedInStaff!.name.trim() : (activeCompany?.adminUser ?? "APP_USER");
      final auditDetails = "Deleted Sale Challan $bNo (UUID: ${cId.isNotEmpty ? cId : id}, priorStatus: ${c.status}) by $actor. Series tail rolled back to $remainingMax.";
      addLog("DELETE_SALE_CHALLAN", auditDetails, persist: false);

      D1SalesLedgerService.markSaleChallanPermanentlyDeleted(cId.isNotEmpty ? cId : id, bNo, effDelFy, delTs);
      if (delFy != effDelFy) {
        D1SalesLedgerService.markSaleChallanPermanentlyDeleted(cId.isNotEmpty ? cId : id, bNo, delFy, delTs);
      }
      if (activeCompany != null) {
        final String compId = activeCompany!.id;
        final Map<String, dynamic>? hwmRollbackPayload = (rolledState != null && scPrefix.isNotEmpty) ? {
          'key': '${compId.trim()}::${effDelFy}::SALE_CHALLAN::${delEnv}::$scPrefix',
          ...rolledState.toMap(),
        } : null;
        final Map<String, dynamic> auditPayload = {
          'id': 'LOG_${delTs}_${cId.isNotEmpty ? cId : id}',
          'action': 'DELETE_SALE_CHALLAN',
          'details': auditDetails,
          'time': DateTime.now().toIso8601String(),
        };

        _pendingChallanSyncFuture = Future<void>(() async {
          await TombstoneEngine.recordBatchTombstones(compId, delKeys, timestamp: delTs, fy: effDelFy);
          if (delFy != effDelFy) {
            await TombstoneEngine.recordBatchTombstones(compId, delKeys, timestamp: delTs, fy: delFy);
          }
          await propagateChallanDeletionAcrossDiskFolders(
            challanId: cId.isNotEmpty ? cId : id,
            sourceFy: effDelFy,
            isPurchase: false,
            extraTombstoneKeys: [if (bNo.isNotEmpty) bNo],
            customDeletedAt: delTs,
          );
          final t = await WebLiveToken.getOrCreateToken(compId);
          if (t.isNotEmpty) {
            SaleChallanSyncModule.onSaleChallanDeleted(c, t);
            await D1SalesLedgerService.onSaleChallanDeleted(
              c,
              t,
              billNo: bNo,
              clientSource: "APP_MOBILE",
              fy: effDelFy,
              deletedAtMs: delTs,
              hwmRollback: hwmRollbackPayload,
              audit: auditPayload,
              onServerSeq: (s) {
                if (rolledState != null && s > rolledState.seq) {
                  rolledState.seq = s;
                }
                if (scPrefix.isNotEmpty) {
                  PharoahNumberingEngine.updateChallanHwmServerSeq(
                    companyID: compId,
                    fy: effDelFy,
                    normType: 'SALE_CHALLAN',
                    env: delEnv,
                    prefix: scPrefix,
                    serverSeq: s,
                    config: config,
                  );
                }
              },
            );
            SettingsSyncModule.onConfigSaved(config, t, fy: effDelFy);
            await PharoahNumberingEngine.lastPersistFuture;
            await SyncQueueManager.flushOutboxAsJSONBatch();
            await save(triggerCloudSync: false);
          }
          AppRealtimeCoordinator.instance.notifyAppMutation(
            this,
            action: 'DELETE_SALE_CHALLAN',
            entityId: cId.isNotEmpty ? cId : id,
            deletedIds: delKeys,
            fy: effDelFy,
          );
        });
      }
      if (cId.isNotEmpty) {
        saleChallans.removeWhere((x) => x.id.trim() == cId);
      } else {
        saleChallans.removeWhere((x) => x.id == id || (bNo.isNotEmpty && x.billNo.trim().toUpperCase() == bNo && x.effectiveOriginalFy == cOfy));
      }
      rebuildInventory();
      save();
      return true;
    } catch (_) {
      final int before = saleChallans.length;
      saleChallans.removeWhere((c) => c.id == id && c.status != "Billed");
      if (saleChallans.length != before) {
        rebuildInventory();
        save();
        return true;
      }
      return false;
    }
  }

  bool deletePurchaseChallan(String id) {
    try {
      final c = purchaseChallans.firstWhere((x) => x.id == id || x.internalNo == id || x.billNo == id);
      if (!canDeletePurchaseChallan(c.id)) {
        debugPrint("🔒 [deletePurchaseChallan] Blocked delete (not last eligible draft) on ${c.id}");
        return false;
      }
      if (c.status == "Billed") {
        debugPrint("🔒 [deletePurchaseChallan] Blocked delete on Billed challan ${c.id}");
        return false;
      }
      final fwd = getForwardChallanStatus(c.id, isPurchase: true);
      if (fwd.billedFy != null) {
        debugPrint("🔒 [deletePurchaseChallan] Blocked delete on challan ${c.id} already Billed in ${fwd.billedFy}");
        return false;
      }
      for (final p in purchases) {
        if (p.isDeleted == 1) continue;
        if (p.linkedChallanIds.contains(c.id)) return false;
        for (final it in p.items) {
          if (it.sourceChallanId == c.id) return false;
        }
      }
      final cId = c.id.trim();
      final iNo = c.internalNo.trim().toUpperCase();
      final bNo = c.billNo.trim();
      final pId = c.partyId.trim().toUpperCase();
      final String delFy = currentFY;
      final String cOfy = c.effectiveOriginalFy;
      final String effDelFy = cOfy.isNotEmpty ? cOfy : delFy;
      final compKey2 = (pId.isNotEmpty && bNo.isNotEmpty) ? "${pId}_$bNo" : "";
      final compKey3 = PurchaseChallanSyncModule.makeCompositeKey(pId, bNo, iNo);
      final String delEnv = PharoahNumberingEngine.isWebChallanRecord(c) ? "WEB" : "APP";
      final String scopedINo = iNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(iNo, effDelFy) : "";
      final String envINo = iNo.isNotEmpty ? "${normalizeFyString(effDelFy)}::$delEnv::$iNo" : "";
      final String scopedComp2 = compKey2.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(compKey2, effDelFy, true) : "";
      final String scopedComp3 = compKey3.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(compKey3, effDelFy, true) : "";
      final List<String> delKeys = [
        if (cId.isNotEmpty) cId else id,
        if (scopedINo.isNotEmpty) scopedINo,
        if (envINo.isNotEmpty) envINo,
        if (scopedComp2.isNotEmpty) scopedComp2,
        if (scopedComp3.isNotEmpty) scopedComp3,
      ];
      final int delTs = DateTime.now().millisecondsSinceEpoch;

      final parsed = AppConfig.parseSeriesNumber(iNo);
      final String pcPrefix = parsed.prefix;
      final int? cNum = parsed.number;

      // 🛡️ Compute remainingMax among other non-deleted records
      int remainingMax = 0;
      for (final other in purchaseChallans) {
        if (other.id == c.id || other.isDeleted == 1) continue;
        final oFy = normalizeFyString(other.effectiveOriginalFy.isNotEmpty ? other.effectiveOriginalFy : currentFY);
        if (oFy != effDelFy) continue;
        if (PharoahNumberingEngine.isWebChallanRecord(other) != (delEnv == "WEB")) continue;
        final oParsed = AppConfig.parseSeriesNumber(other.internalNo);
        if (oParsed.prefix.toUpperCase() == pcPrefix.toUpperCase() && oParsed.number != null) {
          if (oParsed.number! > remainingMax) remainingMax = oParsed.number!;
        }
      }

      ChallanHwmState? rolledState;
      if (activeCompany != null && pcPrefix.isNotEmpty && cNum != null) {
        rolledState = PharoahNumberingEngine.rollbackChallanHwmToTail(
          prefix: pcPrefix,
          type: "PURCHASE_CHALLAN",
          newTail: remainingMax,
          deletedNum: cNum,
          fy: effDelFy,
          env: delEnv,
          config: config,
          companyID: activeCompany!.id,
          tombUuid: cId.isNotEmpty ? cId : id,
        );
        final String cleanComp = activeCompany!.id.trim();
        final String suffix = '::${effDelFy}::PURCHASE_CHALLAN::${delEnv}::$pcPrefix';
        for (final k in config.challanHwm.keys.toList()) {
          if (k.endsWith(suffix)) {
            if (remainingMax > 0) {
              config.challanHwm[k] = remainingMax;
            } else {
              config.challanHwm.remove(k);
            }
          }
        }
        for (final k in config.challanHwmMeta.keys.toList()) {
          if (k.endsWith(suffix) && rolledState != null) {
            config.challanHwmMeta[k] = rolledState.copy();
          }
        }
      }

      final String actor = (loggedInStaff?.name ?? "").trim().isNotEmpty ? loggedInStaff!.name.trim() : (activeCompany?.adminUser ?? "APP_USER");
      final auditDetails = "Deleted Purchase Challan $iNo (UUID: ${cId.isNotEmpty ? cId : id}, priorStatus: ${c.status}) by $actor. Series tail rolled back to $remainingMax.";
      addLog("DELETE_PURCHASE_CHALLAN", auditDetails, persist: false);

      D1SalesLedgerService.markPurchasePermanentlyDeleted(cId.isNotEmpty ? cId : id, pId, bNo, iNo, effDelFy, delTs);
      if (delFy != effDelFy) {
        D1SalesLedgerService.markPurchasePermanentlyDeleted(cId.isNotEmpty ? cId : id, pId, bNo, iNo, delFy, delTs);
      }

      if (activeCompany != null) {
        final String compId = activeCompany!.id;
        final Map<String, dynamic>? hwmRollbackPayload = (rolledState != null && pcPrefix.isNotEmpty) ? {
          'key': '${compId.trim()}::${effDelFy}::PURCHASE_CHALLAN::${delEnv}::$pcPrefix',
          ...rolledState.toMap(),
        } : null;
        final Map<String, dynamic> auditPayload = {
          'id': 'LOG_${delTs}_${cId.isNotEmpty ? cId : id}',
          'action': 'DELETE_PURCHASE_CHALLAN',
          'details': auditDetails,
          'time': DateTime.now().toIso8601String(),
        };

        _pendingChallanSyncFuture = Future<void>(() async {
          await TombstoneEngine.recordBatchTombstones(compId, delKeys, timestamp: delTs, fy: effDelFy);
          if (delFy != effDelFy) {
            await TombstoneEngine.recordBatchTombstones(compId, delKeys, timestamp: delTs, fy: delFy);
          }
          await propagateChallanDeletionAcrossDiskFolders(
            challanId: cId.isNotEmpty ? cId : id,
            sourceFy: effDelFy,
            isPurchase: true,
            extraTombstoneKeys: [
              if (iNo.isNotEmpty) iNo,
              if (compKey2.isNotEmpty) compKey2,
              if (compKey3.isNotEmpty) compKey3,
            ],
            customDeletedAt: delTs,
          );
          final t = await WebLiveToken.getOrCreateToken(compId);
          if (t.isNotEmpty) {
            PurchaseChallanSyncModule.onPurchaseChallanDeleted(c, t);
            await D1SalesLedgerService.onPurchaseChallanDeleted(
              c,
              t,
              partyId: pId,
              billNo: bNo,
              internalNo: iNo,
              clientSource: "APP_MOBILE",
              fy: effDelFy,
              deletedAtMs: delTs,
              hwmRollback: hwmRollbackPayload,
              audit: auditPayload,
              onServerSeq: (s) {
                if (rolledState != null && s > rolledState.seq) {
                  rolledState.seq = s;
                }
                if (pcPrefix.isNotEmpty) {
                  PharoahNumberingEngine.updateChallanHwmServerSeq(
                    companyID: compId,
                    fy: effDelFy,
                    normType: 'PURCHASE_CHALLAN',
                    env: delEnv,
                    prefix: pcPrefix,
                    serverSeq: s,
                    config: config,
                  );
                }
              },
            );
            SettingsSyncModule.onConfigSaved(config, t, fy: effDelFy);
            await PharoahNumberingEngine.lastPersistFuture;
            await SyncQueueManager.flushOutboxAsJSONBatch();
            await save(triggerCloudSync: false);
          }
          AppRealtimeCoordinator.instance.notifyAppMutation(
            this,
            action: 'DELETE_PURCHASE_CHALLAN',
            entityId: cId.isNotEmpty ? cId : id,
            deletedIds: delKeys,
            fy: effDelFy,
          );
        });
      }
      if (cId.isNotEmpty) {
        purchaseChallans.removeWhere((x) => x.id.trim() == cId);
      } else {
        purchaseChallans.removeWhere((x) =>
          x.id == id ||
          (x.effectiveOriginalFy == cOfy && ((iNo.isNotEmpty && x.internalNo.trim().toUpperCase() == iNo) ||
          (pId.isNotEmpty && bNo.isNotEmpty && x.partyId.trim().toUpperCase() == pId && x.billNo.trim() == bNo))));
      }
      rebuildInventory();
      save();
      return true;
    } catch (_) {
      final int before = purchaseChallans.length;
      purchaseChallans.removeWhere((c) => c.id == id && c.status != "Billed");
      if (purchaseChallans.length != before) {
        rebuildInventory();
        save();
        return true;
      }
      return false;
    }
  }
  void deleteSaleReturn(String id) {
    try {
      final r = saleReturns.firstWhere((x) => x.id == id || x.billNo == id);
      final rId = r.id;
      final bNo = r.billNo.trim().toUpperCase();
      final scopedBNo = bNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(bNo, currentFY) : "";
      final List<String> delKeys = [rId, if (scopedBNo.isNotEmpty) scopedBNo];
      D1SalesLedgerService.markPermanentlyDeleted(rId, bNo, "", currentFY);
      if (activeCompany != null) {
        WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
          if (t.isNotEmpty) {
            CreditNoteSyncModule.onCreditNoteDeleted(r, t);
            D1SalesLedgerService.onSaleReturnDeleted(r, t);
          }
        });
        TombstoneEngine.recordBatchTombstones(activeCompany!.id, delKeys, fy: currentFY);
        AppRealtimeCoordinator.instance.notifyAppMutation(
          this,
          action: 'DELETE_SALE_RETURN',
          entityId: rId,
          deletedIds: delKeys,
        );
      }
      saleReturns.removeWhere((x) => x.id == rId || (bNo.isNotEmpty && x.billNo.trim().toUpperCase() == bNo));
      InventoryLogicCenter.rebuildAllInventory(medicines: medicines, batchHistory: batchHistory, purchases: purchases, sales: sales, saleReturns: saleReturns, purchaseReturns: purchaseReturns, saleChallans: saleChallans, purchaseChallans: purchaseChallans);
      notifyListeners();
      save().then((_) => loadAllData());
    } catch (_) {
      saleReturns.removeWhere((r) => r.id == id);
      InventoryLogicCenter.rebuildAllInventory(medicines: medicines, batchHistory: batchHistory, purchases: purchases, sales: sales, saleReturns: saleReturns, purchaseReturns: purchaseReturns, saleChallans: saleChallans, purchaseChallans: purchaseChallans);
      notifyListeners();
      save().then((_) => loadAllData());
    }
  }
  void deletePurchaseReturn(String id) {
    try {
      final r = purchaseReturns.firstWhere((x) => x.id == id || x.billNo == id);
      final rId = r.id;
      final bNo = r.billNo.trim().toUpperCase();
      final scopedBNo = bNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(bNo, currentFY) : "";
      final List<String> delKeys = [rId, if (scopedBNo.isNotEmpty) scopedBNo];
      D1SalesLedgerService.markPermanentlyDeleted(rId, bNo, "", currentFY);
      if (activeCompany != null) {
        WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
          if (t.isNotEmpty) {
            DebitNoteSyncModule.onDebitNoteDeleted(r, t);
            D1SalesLedgerService.onPurchaseReturnDeleted(r, t);
          }
        });
        TombstoneEngine.recordBatchTombstones(activeCompany!.id, delKeys, fy: currentFY);
        AppRealtimeCoordinator.instance.notifyAppMutation(
          this,
          action: 'DELETE_PURCHASE_RETURN',
          entityId: rId,
          deletedIds: delKeys,
        );
      }
      purchaseReturns.removeWhere((x) => x.id == rId || (bNo.isNotEmpty && x.billNo.trim().toUpperCase() == bNo));
      InventoryLogicCenter.rebuildAllInventory(medicines: medicines, batchHistory: batchHistory, purchases: purchases, sales: sales, saleReturns: saleReturns, purchaseReturns: purchaseReturns, saleChallans: saleChallans, purchaseChallans: purchaseChallans);
      notifyListeners();
      save().then((_) => loadAllData());
    } catch (_) {
      purchaseReturns.removeWhere((r) => r.id == id);
      InventoryLogicCenter.rebuildAllInventory(medicines: medicines, batchHistory: batchHistory, purchases: purchases, sales: sales, saleReturns: saleReturns, purchaseReturns: purchaseReturns, saleChallans: saleChallans, purchaseChallans: purchaseChallans);
      notifyListeners();
      save().then((_) => loadAllData());
    }
  }

  PartyDeleteCheckResult canDeleteParty(Party party) {
    return PartyIntegrityService.checkPartyDeletionEligibility(
      ph: this,
      party: party,
    );
  }

  bool deleteParty(String id) {
    try {
      final p = parties.firstWhere((pt) => pt.id == id);
      final check = canDeleteParty(p);
      if (check.canDelete) {
        parties.removeWhere((pt) => pt.id == id);
        D1SalesLedgerService.markPermanentlyDeleted(id, p.phone);
        save();
        notifyListeners();
        if (activeCompany != null) {
          WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
            if (t.isNotEmpty) {
              PartySyncModule.onPartySaved(p, t, isDelete: true);
            }
          });
          AppRealtimeCoordinator.instance.notifyAppMutation(
            this,
            action: 'PARTY_DELETED',
            entityId: id,
            deletedIds: [id],
          );
        }
        return true;
      }
    } catch (_) {}
    return false;
  }

  void saveOrUpdateParty(Party party) {
    PartySyncModule.registerPartyActivity(ph: this, updatedParty: party);
    MasterCascadeService.cascadePartyUpdate(
      updatedParty: party,
      sales: sales,
      purchases: purchases,
      saleChallans: saleChallans,
      purchaseChallans: purchaseChallans,
      saleReturns: saleReturns,
      purchaseReturns: purchaseReturns,
      vouchers: vouchers,
    );
    if (activeCompany != null) {
      WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
        if (t.isNotEmpty) {
          PartySyncModule.onPartySaved(party, t);
        }
      });
      AppRealtimeCoordinator.instance.notifyAppMutation(
        this,
        action: 'PARTY_SAVED',
        entityId: party.id,
      );
    }
  }
  void deleteRoute(String id, {String? reassignToRouteName}) {
    final idx = routes.indexWhere((r) => r.id == id);
    if (idx == -1) return;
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
    D1SalesLedgerService.markPermanentlyDeleted(target.id, cleanKey);
    if (activeCompany != null) {
      TombstoneEngine.recordBatchTombstones(activeCompany!.id, [target.id, cleanKey]);
    }
    save();
    notifyListeners();

    if (activeCompany != null) {
      WebLiveToken.getOrCreateToken(activeCompany!.id).then((t) {
        if (t.isNotEmpty) {
          RouteSyncModule.onRouteSaved(target, t, isDelete: true);
          for (final p in mutatedParties) {
            PartySyncModule.onPartySaved(p, t);
          }
        }
      });
      AppRealtimeCoordinator.instance.notifyAppMutation(
        this,
        action: "ROUTE_DELETED",
        entityId: target.id,
        deletedIds: [target.id, cleanKey],
      );
    }
  }
  void deleteSystemUser(String id) { systemUsers.removeWhere((x) => x.id == id); save(); }
  void deleteShortage(String id) { shortages.removeWhere((s) => s.id == id); save(); }
  void deleteBank(String id) { banks.removeWhere((b) => b.id == id); save(); }

  void resetCounter(String t) { if (activeCompany != null) { String pfx = (t == "SALE_BILL") ? "INV-" : (t == "PUR_BILL" ? "PUR-" : "SCH-"); PharoahNumberingEngine.resetSeries(type: t.contains("SALE") ? "SALE" : "PURCHASE", companyID: activeCompany!.id, prefix: pfx); } notifyListeners(); }

  // ===========================================================================
  // 9. DATA REGISTRY & YEAR-END
  // ===========================================================================

  Future<void> setupNewCompanyEnvironment(CompanyProfile p, String f) async {
    activeCompany = p;
    currentFY = f;
    config = AppConfig();
    sales.clear();
    purchases.clear();
    vouchers.clear();
    saleChallans.clear();
    purchaseChallans.clear();
    saleReturns.clear();
    purchaseReturns.clear();
    cheques.clear();
    logs.clear();
    batchHistory.clear();
    PharoahNumberingEngine.setActiveCompanyScopes([p.id]);
    numberingSeries = [
      NumberingSeries(id: 's1', name: "Standard Retail", type: "SALE", prefix: "INV-", isDefault: true),
      NumberingSeries(id: 's_ret', name: "Standard Credit Note", type: "RETURN", prefix: "TXN-", isDefault: true, startNumber: 1),
    ]; medicines = DemoData.getMedicines(); companies = MasterDataLibrary.getTopCompanies(); salts = MasterDataLibrary.getTopSalts(); drugTypes = MasterDataLibrary.getDrugTypes(); parties = [DemoData.getDemoParty(), Party(id: 'cash', name: "CASH", group: "Cash in Hand")]; await save(); if (!companiesRegistry.any((c) => c.id == p.id)) { companiesRegistry.add(p); await saveRegistry(); } notifyListeners(); }

  Future<Map<String, dynamic>> restoreCompanyFromCloud({
    required String storeToken,
    required String username,
    required String password,
  }) async {
    try {
      final res = await WebSyncEngine.fetchStoreData(
        storeToken: storeToken,
        username: username,
        password: password,
      );

      if (res["success"] != true) {
        return {
          "success": false,
          "message": res["message"] ?? "Failed to connect to Cloud Store.",
        };
      }

      final profileData = (res["profile"] is Map) ? (res["profile"] as Map<String, dynamic>) : <String, dynamic>{};
      final cleanToken = storeToken.trim().toUpperCase();
      final String compId = profileData["id"]?.toString() ?? "COMP-${cleanToken.replaceAll(RegExp(r"[^A-Za-z0-9]"), "")}";
      final String compName = profileData["name"]?.toString() ?? res["companyName"]?.toString() ?? "CLOUD STORE";
      final String bType = profileData["businessType"]?.toString() ?? "WHOLESALE";
      final Map<String, dynamic> rawCloudFilesForVault =
          (res["files"] is Map) ? Map<String, dynamic>.from(res["files"]) : {};
      final Map<String, Map<String, String>> cloudFyVault =
          MultiFyCloudVault.parseFyVault(rawCloudFilesForVault);

      final Set<String> discoveredFys = {};
      if (profileData["fYears"] is List) {
        for (final y in (profileData["fYears"] as List)) {
          final cy = y.toString().trim();
          if (cy.isNotEmpty) discoveredFys.add(cy);
        }
      }
      for (final vy in cloudFyVault.keys) {
        if (vy.trim().isNotEmpty) discoveredFys.add(vy.trim());
      }
      final String cloudTopFy = (res["fy"] != null && res["fy"].toString().trim().isNotEmpty)
          ? res["fy"].toString().trim()
          : AppDateLogic.getCurrentFYString();
      discoveredFys.add(cloudTopFy);

      final List<String> allFys = AppDateLogic.sortFYList(discoveredFys);
      final String fy = allFys.isNotEmpty ? allFys.last : cloudTopFy;

      final CompanyProfile restoredProfile = CompanyProfile(
        id: compId,
        name: compName,
        businessType: bType,
        createdAt: profileData["createdAt"] != null
            ? DateTime.tryParse(profileData["createdAt"].toString()) ?? DateTime.now()
            : DateTime.now(),
        address: profileData["address"]?.toString() ?? "",
        state: profileData["state"]?.toString() ?? "Rajasthan",
        gstin: profileData["gstin"]?.toString() ?? "N/A",
        dlNo: profileData["dlNo"]?.toString() ?? "N/A",
        phone: profileData["phone"]?.toString() ?? "",
        email: profileData["email"]?.toString() ?? "",
        adminUser: username.trim().toLowerCase(),
        password: password.trim(),
        isBiometricEnabled: profileData["isBiometricEnabled"] == true,
        recoveryKey: profileData["recoveryKey"]?.toString() ?? "",
        autoLockMinutes: (profileData["autoLockMinutes"] is int) ? profileData["autoLockMinutes"] : 5,
        fYears: allFys,
      );

      int existIdx = companiesRegistry.indexWhere((c) => c.id == restoredProfile.id);
      if (existIdx != -1) {
        companiesRegistry[existIdx] = restoredProfile;
      } else {
        companiesRegistry.add(restoredProfile);
      }
      await saveRegistry();

      await WebLiveToken.saveToken(cleanToken, companyId: restoredProfile.id);
      PharoahNumberingEngine.setActiveCompanyScopes([restoredProfile.id, cleanToken]);

      activeCompany = restoredProfile;
      currentFY = fy;
      isAdminAuthenticated = true;

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('active_fy_${restoredProfile.id}', fy);
      await prefs.setString('last_active_fy_for_${restoredProfile.id}', fy);
      // Automatically activate Live Cloud & Web Sync upon Cloud Restore (no manual toggle required!)
      await prefs.setBool('is_live_web_active', true);
      await prefs.setBool('is_cloud_sync_paused_by_user', false);

      final rootDir = await getApplicationDocumentsDirectory();
      // 1. Unpack EVERY Financial Year from Multi-FY Cloud Vault onto local disk
      for (final vaultEntry in cloudFyVault.entries) {
        final String vFy = vaultEntry.key;
        final Directory fyDir = Directory("${rootDir.path}/Pharoah_Data/${restoredProfile.id}/${restoredProfile.businessType}/$vFy");
        if (!await fyDir.exists()) {
          await fyDir.create(recursive: true);
        }
        for (final fEntry in vaultEntry.value.entries) {
          if (fEntry.key == 'fy_vault.json') continue;
          await File("${fyDir.path}/${fEntry.key}").writeAsString(fEntry.value);
        }
      }

      // 2. Write active year downloaded files directly to canonical getWorkingPath() directory
      final workingDirPath = await getWorkingPath();
      final workingDir = Directory(workingDirPath);
      if (!await workingDir.exists()) {
        await workingDir.create(recursive: true);
      }

      final Map<String, dynamic> files = (res["files"] is Map) ? (res["files"] as Map<String, dynamic>) : {};
      final Map<String, String>? activeVaultFiles = cloudFyVault[fy];
      if (activeVaultFiles != null && activeVaultFiles.isNotEmpty) {
        for (final entry in activeVaultFiles.entries) {
          await File("${workingDir.path}/${entry.key}").writeAsString(entry.value);
        }
      } else {
        for (var entry in files.entries) {
          final filename = entry.key;
          if (filename == 'fy_vault.json') continue;
          final fileContent = entry.value;
          if (fileContent == null) continue;
          final file = File("${workingDir.path}/$filename");
          if (fileContent is String) {
            await file.writeAsString(fileContent);
          } else {
            await file.writeAsString(jsonEncode(fileContent));
          }
        }
      }

      // Restore tombstone registry with original deletion timestamps (never DateTime.now())
      if (files.containsKey('tombstone_registry.json') && files['tombstone_registry.json'] != null) {
        try {
          final rawReg = files['tombstone_registry.json'] is String
              ? jsonDecode(files['tombstone_registry.json'])
              : files['tombstone_registry.json'];
          if (rawReg is Map) {
            final Map<String, int> regMap = {};
            rawReg.forEach((k, v) {
              final cleanK = k.toString().trim();
              final ts = int.tryParse(v.toString()) ?? 0;
              if (cleanK.isNotEmpty && ts > 0) {
                regMap[cleanK] = ts;
                regMap[cleanK.toUpperCase()] = ts;
              }
            });
            await TombstoneEngine.saveTombstoneRegistry(restoredProfile.id, regMap);
          }
        } catch (_) {}
      }

      await loadAllData();
      await FastPullEngine.pullAndMerge(this);
      await SnapshotWatcher.takeSnapshot(this);
      AppRealtimeCoordinator.instance.start(this);
      notifyListeners();

      return {
        "success": true,
        "message": "Cloud Store '" + compName + "' connected & restored successfully!",
        "companyName": compName,
      };
    } catch (e) {
      debugPrint("restoreCompanyFromCloud Error: $e");
      return {
        "success": false,
        "message": "Restore Error: $e",
      };
    }
  }
  
  Future<bool> startNewFinancialYear(String n, {bool filterZeroStock = false, bool filterExpired = false}) async { 
    await save(); 
    if (activeCompany != null && activeCompany!.fYears.length > 1) {
      final sortedExisting = AppDateLogic.sortFYList(activeCompany!.fYears);
      await syncOpeningBalancesFromPreviousYear(
        startYear: sortedExisting.first,
        onStepProgress: (_, __) {},
        reloadActiveYearAtEnd: currentFY.isNotEmpty,
      );
    }
    // --- 🛡️ PATH COLLISION FIX (NEW) ---
    // Gateway screen par currentFY khali ("") hoti hai, jisse path mismatch ho jata hai.
    // Isliye hum strictly pichle saal ka active folder (fYears.last) use karenge.
    final sortedFysForSource = AppDateLogic.sortFYList(activeCompany!.fYears);
    String actualSourceYear = sortedFysForSource.isNotEmpty
        ? sortedFysForSource.last
        : (currentFY.isNotEmpty ? currentFY : activeCompany!.fYears.last);

    bool ok = await FYTransferEngine.transferData(
      companyID: activeCompany!.id, 
      businessType: activeCompany!.businessType, 
      sourceFY: actualSourceYear, // Smart Sync Source Year
      targetFY: n,
      filterZeroStock: filterZeroStock, 
      filterExpired: filterExpired,     
    ); 

    if(ok) {
      int idx = companiesRegistry.indexWhere((c) => c.id == activeCompany!.id);
      if (idx != -1) {
        List<String> updatedYears = AppDateLogic.sortFYList([...companiesRegistry[idx].fYears, n]);
        if (true) {
          companiesRegistry[idx] = CompanyProfile(
            id: activeCompany!.id,
            name: activeCompany!.name,
            businessType: activeCompany!.businessType,
            createdAt: activeCompany!.createdAt,
            password: activeCompany!.password,
            adminUser: activeCompany!.adminUser,
            address: activeCompany!.address,
            state: activeCompany!.state,
            gstin: activeCompany!.gstin,
            dlNo: activeCompany!.dlNo,
            phone: activeCompany!.phone,
            email: activeCompany!.email,
            isBiometricEnabled: activeCompany!.isBiometricEnabled,
            recoveryKey: activeCompany!.recoveryKey,
            autoLockMinutes: activeCompany!.autoLockMinutes,
            fYears: updatedYears,
          );
          activeCompany = companiesRegistry[idx];
          await saveRegistry();
        }
      }
      final bool wasInGateway = currentFY.isEmpty;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('last_active_fy_for_${activeCompany!.id}', n);
      
      if (!wasInGateway) {
        // Active in-session FY switch
        currentFY = n;
        await prefs.setString('active_fy_${activeCompany!.id}', n);
        D1SalesLedgerService.activeFinancialYear = n;
        await loadAllData();
      } else {
        // User was on Gateway/Control Panel. Keep currentFY = "" so user remains on Control Panel
        // and can deliberately click 'LOGIN TO WORK' to enter the year of their choice!
        notifyListeners();
      }
      AppRealtimeCoordinator.instance.notifyAppMutation(this, action: 'NEW_FY_CREATED', entityId: n);
    } 
    return ok; 
  }

  Future<void> masterReset() async { final p = await getWorkingPath(); if(p.isNotEmpty) { final d = Directory(p); if(d.existsSync()) d.deleteSync(recursive: true); } await loadAllData(); }
  
  // --- INTEGRITY CHECKERS ---
  
  bool isPartyInUse(String partyId, String partyName) {
    bool inSales = sales.any((s) => s.partyId == partyId || s.partyName == partyName);
    bool inPurchases = purchases.any((p) => p.partyId == partyId || p.distributorName == partyName);
    bool inVouchers = vouchers.any((v) => v.partyId == partyId || v.partyName == partyName);
    bool inChallans = saleChallans.any((c) => c.partyId == partyId) || purchaseChallans.any((c) => c.partyId == partyId);
    
    return inSales || inPurchases || inVouchers || inChallans;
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


  // ===========================================================================
  // 10. GETTERS & RECOVERY
  // ===========================================================================

  NumberingSeries getDefaultSeries(String t) {
    final searchType = t.toUpperCase();
    try {
      var s = numberingSeries.firstWhere((s) => (s.type == searchType || (searchType == "RETURN" && (s.type == "SALE_RETURN" || s.type == "CREDIT_NOTE")) || ((searchType == "DEBIT_NOTE" || searchType == "PURCHASE_RETURN") && (s.type == "DEBIT_NOTE" || s.type == "PURCHASE_RETURN" || s.type == "DN"))) && s.isDefault && s.isActive);
      if (searchType == "RETURN" && (s.prefix == "SR-" || s.prefix == "CN-")) {
        s = NumberingSeries(
          id: s.id,
          name: s.name.isNotEmpty ? s.name : 'Standard Credit Note',
          type: "RETURN",
          prefix: "TXN-",
          startNumber: s.startNumber > 0 ? s.startNumber : 1,
          isDefault: true,
          isActive: true,
        );
        int idx = numberingSeries.indexWhere((x) => x.id == s.id);
        if (idx != -1) {
          numberingSeries[idx] = s;
          save();
        }
      }
      return s;
    } catch (e) {
      try {
        var s = numberingSeries.firstWhere((s) => (s.type == searchType || (searchType == "RETURN" && (s.type == "SALE_RETURN" || s.type == "CREDIT_NOTE")) || ((searchType == "DEBIT_NOTE" || searchType == "PURCHASE_RETURN") && (s.type == "DEBIT_NOTE" || s.type == "PURCHASE_RETURN" || s.type == "DN"))) && s.isActive);
        if (searchType == "RETURN" && (s.prefix == "SR-" || s.prefix == "CN-")) {
          s = NumberingSeries(
            id: s.id,
            name: s.name.isNotEmpty ? s.name : 'Standard Credit Note',
            type: "RETURN",
            prefix: "TXN-",
            startNumber: s.startNumber > 0 ? s.startNumber : 1,
            isDefault: s.isDefault,
            isActive: true,
          );
          int idx = numberingSeries.indexWhere((x) => x.id == s.id);
          if (idx != -1) {
            numberingSeries[idx] = s;
            save();
          }
        }
        return s;
      } catch (e) {
        String prefix;
        if (searchType == "RECEIPT") {
          prefix = "RCT-";
        } else if (searchType == "PAYMENT") {
          prefix = "PAY-";
        } else if (searchType == "CHALLAN" || searchType == "SALE_CHALLAN") {
          prefix = "SCH-";
        } else if (searchType == "PURCHASE_CHALLAN" || searchType == "CHALLAN_PUR") {
          prefix = "PCH-";
        } else if (searchType == "PURCHASE") {
          prefix = "PUR-";
        } else if (searchType == "SALE") {
          prefix = "INV-";
        } else if (searchType == "RETURN" || searchType == "SALE_RETURN" || searchType == "CREDIT_NOTE" || searchType == "CN") {
          prefix = "TXN-";
        } else if (searchType == "PURCHASE_RETURN" || searchType == "DEBIT_NOTE" || searchType == "DN") {
          prefix = "DN-";
        } else if (searchType == "COMMERCIAL_NOTE" || searchType == "CCN" || searchType == "COMMERCIAL") {
          prefix = config.commercialNotePrefix.trim().isNotEmpty ? config.commercialNotePrefix.trim() : "CCN-";
        } else {
          prefix = "TXN-";
        }
        final String defaultName = (searchType == "PURCHASE_RETURN" || searchType == "DEBIT_NOTE" || searchType == "DN")
            ? 'Debit Note Default'
            : ((searchType == "COMMERCIAL_NOTE" || searchType == "CCN" || searchType == "COMMERCIAL")
                ? 'Commercial Credit Note Default'
                : 'Credit Note Default');
        return NumberingSeries(id: 'sys_$searchType', name: defaultName, type: searchType, prefix: prefix, isDefault: true, startNumber: 1);
      }
    }
  }

  List<NumberingSeries> getSeriesByType(String t) => numberingSeries.where((s) => s.type == t).toList();

  List<String> getSortedStates() {
    final all = ["Andhra Pradesh", "Assam", "Bihar", "Chhattisgarh", "Goa", "Gujarat", "Haryana", "Himachal Pradesh", "Jharkhand", "Karnataka", "Kerala", "Madhya Pradesh", "Maharashtra", "Manipur", "Meghalaya", "Mizoram", "Nagaland", "Odisha", "Punjab", "Rajasthan", "Sikkim", "Tamil Nadu", "Telangana", "Tripura", "Uttar Pradesh", "Uttarakhand", "West Bengal", "Delhi", "Jammu and Kashmir", "Ladakh", "Puducherry", "Chandigarh"];
    Map<String, int> counts = {};
    for (var p in parties) {
      counts[p.state] = (counts[p.state] ?? 0) + 1;
    }
    List<String> sorted = List.from(all);
    sorted.sort((a, b) => (counts[b] ?? 0).compareTo(counts[a] ?? 0));
    return sorted;
  }

  // ===========================================================================
  // 📊 ADVANCED STATEMENT ENGINE (FOR PARTY LEDGER & AUDIT)
  // ===========================================================================

  
  // ===========================================================================
  // 🏛️ ENTERPRISE DOUBLE-ENTRY ACCOUNTS & DUAL-LEG ENGINE (#PH-REV-744)
  // ===========================================================================
  double calculatePartyBalance(Party p) {
    return AppAccountsCalculator.calculatePartyBalance(
      party: p,
      sales: sales,
      purchases: purchases,
      saleReturns: saleReturns,
      purchaseReturns: purchaseReturns,
      vouchers: vouchers,
    );
  }

  double calculateCashInHandBalance() {
    return AppAccountsCalculator.calculateCashInHandBalance(
      sales: sales,
      purchases: purchases,
      vouchers: vouchers,
      saleReturns: saleReturns,
      purchaseReturns: purchaseReturns,
      openingCash: 0.0,
    );
  }

  List<Map<String, dynamic>> getCashBookStatement(DateTime from, DateTime to) {
    return AppAccountsCalculator.getCashBookStatement(
      fromDate: from,
      toDate: to,
      sales: sales,
      purchases: purchases,
      vouchers: vouchers,
      saleReturns: saleReturns,
      purchaseReturns: purchaseReturns,
      openingCash: 0.0,
    );
  }

  List<Map<String, dynamic>> getPartyStatementData({
    required String partyId,
    required DateTime fromDate,
    required DateTime toDate,
  }) {
    try {
      final p = parties.firstWhere(
        (element) => element.id == partyId || element.name.trim().toUpperCase() == partyId.trim().toUpperCase(),
      );
      final String activeFy = AppDateLogic.resolveActiveFY(currentFY, activeCompany?.fYears);
      final DateTime fyStart = AppDateLogic.getFYStart(activeFy);
      final DateTime fromOnly = DateTime(fromDate.year, fromDate.month, fromDate.day);
      final DateTime fyStartOnly = DateTime(fyStart.year, fyStart.month, fyStart.day);
      final String? prevFy = !fromOnly.isAfter(fyStartOnly)
          ? AppDateLogic.getPreviousFYString(activeFy, activeCompany?.fYears)
          : null;
      return AppAccountsCalculator.getPartyStatementData(
        party: p,
        fromDate: fromDate,
        toDate: toDate,
        sales: sales,
        purchases: purchases,
        saleReturns: saleReturns,
        purchaseReturns: purchaseReturns,
        vouchers: vouchers,
        sourceFY: prevFy,
      );
    } catch (_) {
      return [];
    }
  }
  // --- 🛡️ SILENT MAINTENANCE LOADERS (NEW) ---
  // Yeh system ko bina notify kiye (bina screen flash kiye) memory reload karne ki permission dete hain.
  Future<void> loadDataForMaintenanceSilently(String year) async {
    currentFY = year.trim();
    D1SalesLedgerService.activeFinancialYear = currentFY;
    await D1SalesLedgerService.loadPersistedGravestones();
    await PharoahNumberingEngine.loadFromPrefs();
    final dir = await getWorkingPath(); 
    if (dir.isEmpty) return;
    dynamic load(String n) {
      try {
        final f = File('$dir/$n');
        if (!f.existsSync()) return null;
        final raw = f.readAsStringSync().trim();
        if (raw.isEmpty) return null;
        return jsonDecode(raw);
      } catch (_) {
        return null;
      }
    }
    
    medicines = (load('meds.json') as List?)?.map((e) => Medicine.fromMap(e)).toList() ?? DemoData.getMedicines();
    parties = (load('parts.json') as List?)?.map((e) => Party.fromMap(e)).toList() ?? [Party(id:'cash',name:"CASH",group:"Cash in Hand")];
    companies = (load('comps.json') as List?)?.map((e) => Company.fromMap(e)).toList() ?? MasterDataLibrary.getTopCompanies();
    salts = (load('salts.json') as List?)?.map((e) => Salt.fromMap(e)).toList() ?? MasterDataLibrary.getTopSalts();
    drugTypes = (load('dtypes.json') as List?)?.map((e) => DrugType.fromMap(e)).toList() ?? MasterDataLibrary.getDrugTypes();
    sales = (load('sales.json') as List?)?.map((e) => Sale.fromMap(e)).where((s) => !D1SalesLedgerService.isBillDeleted(s.id, s.billNo)).toList() ?? [];
    purchases = (load('purc.json') as List?)
        ?.map((e) => Purchase.fromMap(e))
        .where((p) => !D1SalesLedgerService.isPurchaseDeleted(p.id, p.partyId, p.billNo, p.internalNo, currentFY, p.updatedAt))
        .toList() ?? [];
    vouchers = (load('vouc.json') as List?)?.map((e) => Voucher.fromMap(e)).where((v) => v.isDeleted != 1 && !D1SalesLedgerService.isBillDeleted(v.id, v.voucherNo)).toList() ?? [];
    saleChallans = (load('s_challan.json') as List?)
        ?.map((e) => SaleChallan.fromMap(e))
        .where((c) {
          if (c.isDeleted == 1) return false;
          final String cFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : currentFY;
          if (c.status == "Pending" || c.status == "Active" || c.status == "Billed" || c.status == "Cancelled") {
            return !D1SalesLedgerService.isSaleChallanIdDeleted(c.id, cFy);
          }
          return !D1SalesLedgerService.isSaleChallanDeleted(c.id, c.billNo, cFy, c.updatedAt);
        })
        .toList() ?? [];
    purchaseChallans = (load('p_challan.json') as List?)
        ?.map((e) => PurchaseChallan.fromMap(e))
        .where((c) {
          if (c.isDeleted == 1) return false;
          final String cFy = c.effectiveOriginalFy.isNotEmpty ? c.effectiveOriginalFy : currentFY;
          if (c.status == "Pending" || c.status == "Active" || c.status == "Billed" || c.status == "Cancelled") {
            return !D1SalesLedgerService.isPurchaseIdDeleted(c.id, cFy);
          }
          return !D1SalesLedgerService.isPurchaseChallanDeleted(c.id, c.partyId, c.billNo, c.internalNo, cFy, c.updatedAt);
        })
        .toList() ?? [];
    saleReturns = (load('s_return.json') as List?)
        ?.map((e) => SaleReturn.fromMap(e))
        .where((r) => !D1SalesLedgerService.isBillDeleted(r.id, r.billNo))
        .toList() ?? [];
    purchaseReturns = (load('p_return.json') as List?)
        ?.map((e) => PurchaseReturn.fromMap(e))
        .where((r) => !D1SalesLedgerService.isBillDeleted(r.id, r.billNo))
        .toList() ?? [];
    cheques = (load('cheques.json') as List?)?.map((e) => ChequeEntry.fromMap(e)).toList() ?? [];
    shortages = (load('shortage.json') as List?)?.map((e) => ShortageItem.fromMap(e)).toList() ?? [];
    logs = (load('logs.json') as List?)?.map((e) => LogEntry.fromMap(e)).toList() ?? [];
    routes = (load('routs.json') as List?)?.map((e) => RouteArea.fromMap(e)).toList() ?? [];
    banks = (load('banks.json') as List?)?.map((e) => Bank.fromMap(e)).toList() ?? [];
    
    var sD = load('series.json'); if (sD!=null) numberingSeries = (sD as List).map((e)=>NumberingSeries.fromMap(e)).toList();
    var uD = load('sys_users.json'); if (uD!=null) systemUsers = (uD as List).map((e)=>SystemUser.fromMap(e)).toList();
    var bD = load('bats.json'); if (bD!=null) { batchHistory.clear(); (bD as Map).forEach((k,v)=>batchHistory[k]=(v as List).map((b)=>BatchInfo.fromMap(b)).toList()); }
  }

  void resetYearSilently() {
    currentFY = ""; // Clear silently without notifyListeners
  }

// ===========================================================================
  // 🏛️ NAYA: CASCADE PROVISIONAL BALANCE SYNC (CASCADE LOOP - NO NESTING)
  // ===========================================================================
  Future<bool> syncOpeningBalancesFromPreviousYear({
    required String startYear,
    required Function(double progress, String status) onStepProgress,
    bool reloadActiveYearAtEnd = true,
  }) async {
    if (activeCompany == null) return false;

    try {
      final root = await getApplicationDocumentsDirectory();
      final List<String> years = AppDateLogic.sortFYList(activeCompany!.fYears);
      int startIndex = years.indexOf(startYear);
      if (startIndex == -1) startIndex = 0;

      if (years.length < 2 || startIndex >= years.length - 1) {
        return true;
      }

      final Set<String> cascadeTombstones = await TombstoneEngine.getLocalTombstones(activeCompany!.id);
      final Map<String, int> cascadeTombReg = await TombstoneEngine.getTombstoneRegistry(activeCompany!.id);
      final int totalSteps = (years.length - 1) - startIndex;
      int completedSteps = 0;

      for (int i = startIndex; i < years.length - 1; i++) {
        final String prevFY = years[i];
        final String targetFY = years[i + 1];
        completedSteps++;

        final double stepProgress = completedSteps / totalSteps;
        onStepProgress(stepProgress, "Cascading Balances & Stock: $prevFY → $targetFY");

        final String prevPath = '${root.path}/Pharoah_Data/${activeCompany!.id}/${activeCompany!.businessType}/$prevFY';
        final String targetPath = '${root.path}/Pharoah_Data/${activeCompany!.id}/${activeCompany!.businessType}/$targetFY';

        final Directory prevDir = Directory(prevPath);
        final Directory targetDir = Directory(targetPath);

        if (!await prevDir.exists() || !await targetDir.exists()) {
          debugPrint("Sync Notice: directories missing on step $prevFY -> $targetFY");
          continue;
        }

        final Map<String, String> prevFiles = {};
        final Map<String, String> targetFiles = {};

        for (final fName in FYTransferEngine.allFyFileNames) {
          final fp = File('$prevPath/$fName');
          if (fp.existsSync()) prevFiles[fName] = await fp.readAsString();
          final ft = File('$targetPath/$fName');
          if (ft.existsSync()) targetFiles[fName] = await ft.readAsString();
        }

        bool isScCascadeBlocked(SaleChallan sc) {
          if (sc.status == "Billed") return false;
          final String scFy = sc.effectiveOriginalFy.isNotEmpty ? sc.effectiveOriginalFy : targetFY;
          final String cleanId = sc.id.trim();
          if (cleanId.isNotEmpty &&
              (cascadeTombstones.contains(cleanId) || cascadeTombstones.contains(cleanId.toUpperCase()))) {
            final ts = cascadeTombReg[cleanId] ?? cascadeTombReg[cleanId.toUpperCase()] ?? 0;
            if (ts == 0 || ts >= sc.updatedAt) return true;
          }
          if (D1SalesLedgerService.isSaleChallanDeleted(sc.id, sc.billNo, scFy, sc.updatedAt)) {
            return true;
          }
          final cleanB = sc.billNo.trim().toUpperCase();
          if (cleanId.isEmpty && cleanB.isNotEmpty) {
            final scopedB = D1SalesLedgerService.scopeSecondaryKey(cleanB, scFy);
            final ts = cascadeTombReg[scopedB] ?? cascadeTombReg[cleanB] ?? 0;
            if (ts > 0 && ts >= sc.updatedAt) return true;
          }
          return false;
        }

        bool isPcCascadeBlocked(PurchaseChallan pc) {
          if (pc.status == "Billed") return false;
          final String pcFy = pc.effectiveOriginalFy.isNotEmpty ? pc.effectiveOriginalFy : targetFY;
          final String cleanId = pc.id.trim();
          if (cleanId.isNotEmpty &&
              (cascadeTombstones.contains(cleanId) || cascadeTombstones.contains(cleanId.toUpperCase()))) {
            final ts = cascadeTombReg[cleanId] ?? cascadeTombReg[cleanId.toUpperCase()] ?? 0;
            if (ts == 0 || ts >= pc.updatedAt) return true;
          }
          if (D1SalesLedgerService.isPurchaseChallanDeleted(pc.id, pc.partyId, pc.billNo, pc.internalNo, pcFy, pc.updatedAt)) {
            return true;
          }
          final cleanI = pc.internalNo.trim().toUpperCase();
          if (cleanId.isEmpty && cleanI.isNotEmpty) {
            final scopedI = D1SalesLedgerService.scopeSecondaryKey(cleanI, pcFy);
            final ts = cascadeTombReg[scopedI] ?? 0;
            if (ts > 0 && ts >= pc.updatedAt) return true;
          }
          return false;
        }

        final cascaded = FYTransferEngine.cascadeSingleYearStep(
          prevFiles: prevFiles,
          targetFiles: targetFiles,
          prevFY: prevFY,
          targetFY: targetFY,
          isSaleChallanDeletedInTarget: isScCascadeBlocked,
          isPurchaseChallanDeletedInTarget: isPcCascadeBlocked,
        );

        for (final entry in cascaded.healedPrevFiles.entries) {
          await File('$prevPath/${entry.key}').writeAsString(entry.value);
        }
        for (final entry in cascaded.healedTargetFiles.entries) {
          await File('$targetPath/${entry.key}').writeAsString(entry.value);
        }
      }

      if (reloadActiveYearAtEnd && currentFY.isNotEmpty) {
        await loadAllData();
      }
      logs.add(LogEntry(
        id: DateTime.now().toString(),
        action: "SYSTEM",
        details: "Marg-Grade Multi-Year Cascade: synced opening balances & rebuilt live stock from $startYear.",
        time: DateTime.now(),
      ));
      return true;
    } catch (e) {
      debugPrint("Provisional Cascade Sync Failed: $e");
      return false;
    }
  }

  /// 🏛️ REAL-TIME SILENT MULTI-YEAR AUTO-CASCADE FOR APP (#PH-REV-809):
  /// Automatically re-cascades closing balances & stock from startYear forward into newer years
  /// and silently reloads active FY data with ZERO screen flicker and without requiring manual year switches!
  /// Dedicated Pending-Challan Carry-Forward & Recovery across FYs.
  /// Strictly isolated from Opening Balance Sync, Stock, Party opBal, and Accounting!
  /// Respects target-FY tombstones (`D1SalesLedgerService` + `TombstoneEngine`) so deleted challans never resurrect.
  Future<bool> syncPendingChallansFromPreviousYears({
    String? startYear,
    String? targetYear,
    bool reloadActiveIfMutated = false,
  }) async {
    if (activeCompany == null || activeCompany!.fYears.length < 2) return false;
    try {
      final root = await getApplicationDocumentsDirectory();
      final List<String> years = AppDateLogic.sortFYList(activeCompany!.fYears);
      if (years.length < 2) return false;

      int startIdx = 0;
      if (startYear != null && startYear.trim().isNotEmpty) {
        final idx = years.indexOf(startYear.trim());
        if (idx != -1) startIdx = idx;
      }
      int endIdx = years.length - 1;
      if (targetYear != null && targetYear.trim().isNotEmpty) {
        final tIdx = years.indexOf(targetYear.trim());
        if (tIdx != -1) endIdx = tIdx;
      }
      if (startIdx >= endIdx) return false;

      final Set<String> tombstones = await TombstoneEngine.getLocalTombstones(activeCompany!.id);
      final Map<String, int> tombReg = await TombstoneEngine.getTombstoneRegistry(activeCompany!.id);

      bool anyMutated = false;
      bool activeFyMutated = false;

      for (int i = startIdx; i < endIdx; i++) {
        final String prevFY = years[i];
        final String nextFY = years[i + 1];
        final String prevPath = '${root.path}/Pharoah_Data/${activeCompany!.id}/${activeCompany!.businessType}/$prevFY';
        final String nextPath = '${root.path}/Pharoah_Data/${activeCompany!.id}/${activeCompany!.businessType}/$nextFY';
        final Directory prevDir = Directory(prevPath);
        final Directory nextDir = Directory(nextPath);
        if (!await prevDir.exists() || !await nextDir.exists()) continue;

        final Map<String, String> prevFiles = {};
        final Map<String, String> nextFiles = {};
        for (final fn in const ['s_challan.json', 'p_challan.json']) {
          final fp = File('$prevPath/$fn');
          if (await fp.exists()) prevFiles[fn] = await fp.readAsString();
          final ft = File('$nextPath/$fn');
          if (await ft.exists()) nextFiles[fn] = await ft.readAsString();
        }

        bool isScBlocked(SaleChallan sc) {
          if (sc.status == "Billed") return false;
          final String scFy = sc.effectiveOriginalFy.isNotEmpty ? sc.effectiveOriginalFy : nextFY;
          final String cleanId = sc.id.trim();
          if (cleanId.isNotEmpty &&
              (tombstones.contains(cleanId) || tombstones.contains(cleanId.toUpperCase()))) {
            final ts = tombReg[cleanId] ?? tombReg[cleanId.toUpperCase()] ?? 0;
            if (ts == 0 || ts >= sc.updatedAt) return true;
          }
          if (D1SalesLedgerService.isSaleChallanDeleted(sc.id, sc.billNo, scFy, sc.updatedAt)) {
            return true;
          }
          final cleanB = sc.billNo.trim().toUpperCase();
          if (cleanId.isEmpty && cleanB.isNotEmpty) {
            final scopedB = D1SalesLedgerService.scopeSecondaryKey(cleanB, scFy);
            final ts = tombReg[scopedB] ?? tombReg[cleanB] ?? 0;
            if (ts > 0 && ts >= sc.updatedAt) return true;
          }
          return false;
        }

        bool isPcBlocked(PurchaseChallan pc) {
          if (pc.status == "Billed") return false;
          final String pcFy = pc.effectiveOriginalFy.isNotEmpty ? pc.effectiveOriginalFy : nextFY;
          final String cleanId = pc.id.trim();
          if (cleanId.isNotEmpty &&
              (tombstones.contains(cleanId) || tombstones.contains(cleanId.toUpperCase()))) {
            final ts = tombReg[cleanId] ?? tombReg[cleanId.toUpperCase()] ?? 0;
            if (ts == 0 || ts >= pc.updatedAt) return true;
          }
          if (D1SalesLedgerService.isPurchaseChallanDeleted(pc.id, pc.partyId, pc.billNo, pc.internalNo, pcFy, pc.updatedAt)) {
            return true;
          }
          final cleanI = pc.internalNo.trim().toUpperCase();
          if (cleanId.isEmpty && cleanI.isNotEmpty) {
            final scopedI = D1SalesLedgerService.scopeSecondaryKey(cleanI, pcFy);
            final ts = tombReg[scopedI] ?? 0;
            if (ts > 0 && ts >= pc.updatedAt) return true;
          }
          return false;
        }

        final res = FYTransferEngine.cascadePendingChallansOnlyStep(
          prevFiles: prevFiles,
          targetFiles: nextFiles,
          prevFY: prevFY,
          isSaleChallanDeletedInTarget: isScBlocked,
          isPurchaseChallanDeletedInTarget: isPcBlocked,
        );

        if (res.sChanged) {
          await File('$nextPath/s_challan.json').writeAsString(res.sChallanJson);
          anyMutated = true;
          if (nextFY == currentFY) activeFyMutated = true;
        }
        if (res.pChanged) {
          await File('$nextPath/p_challan.json').writeAsString(res.pChallanJson);
          anyMutated = true;
          if (nextFY == currentFY) activeFyMutated = true;
        }
      }

      if (reloadActiveIfMutated && activeFyMutated && currentFY.isNotEmpty) {
        await loadAllData();
      } else {
        await _refreshForwardChallanStatusCache();
      }
      return anyMutated;
    } catch (e) {
      debugPrint("⚠ syncPendingChallansFromPreviousYears error: $e");
      return false;
    }
  }

  Future<bool> cascadePendingChallansOnlyFromBackYear(String startYear) async {
    return syncPendingChallansFromPreviousYears(
      startYear: startYear,
      reloadActiveIfMutated: false,
    );
  }

  Future<bool> silentAutoCascadeFromBackYear(String startYear) async {
    if (activeCompany == null || activeCompany!.fYears.length < 2) return false;
    final String start = startYear.trim().isNotEmpty
        ? startYear.trim()
        : AppDateLogic.sortFYList(activeCompany!.fYears).first;
    final res = await syncOpeningBalancesFromPreviousYear(
      startYear: start,
      onStepProgress: (_, __) {},
      reloadActiveYearAtEnd: currentFY.isNotEmpty,
    );
    notifyListeners();
    return res;
  }

  // ===========================================================================
  // ✍️ SIGNATURES & CHALLAN SECURITY (RESTORED & RESOLVED)
  // ===========================================================================
  
  Future<void> addSignatureToChallan({
    required String challanId, 
    required String imagePath, 
    required String code, 
    required double amount, 
    required double qty, 
    required double x, 
    required double y
  }) async { 
    int idx = saleChallans.indexWhere((c) => c.id == challanId); 
    if (idx != -1) { 
      final s = ChallanSignature(
        id: DateTime.now().toString(), 
        imagePath: imagePath, 
        verificationCode: code, 
        signedAmount: amount, 
        signedQty: qty, 
        signDate: DateTime.now(), 
        signX: x, 
        signY: y
      ); 
      List<ChallanSignature> h = List.from(saleChallans[idx].sigHistory); 
      h.add(s); 
      saleChallans[idx].sigHistory = h; 
      saleChallans[idx].isSigned = true; 
      await save(); 
    } 
  }

  Future<String> saveSignatureFile(String cNo, Uint8List b) async { 
    final r = await getApplicationDocumentsDirectory(); 
    final d = Directory('${r.path}/Pharoah_Data/${activeCompany!.id}/Signatures'); 
    if (!await d.exists()) await d.create(recursive: true); 
    final f = File('${d.path}/Sign_${cNo}_${DateTime.now().millisecondsSinceEpoch}.png'); 
    await f.writeAsBytes(b); 
    return f.path; 
  }

  // ===========================================================================
  // 📜 MEDICINE HISTORY ENGINE (RESTORED & RESOLVED)
  // ===========================================================================

  List<Map<String, dynamic>> getMedicineHistory({
    required String partyId, 
    required String medicineId, 
    String partyName = "",
    String medicineName = "",
    required bool isSale
  }) {
    final cleanPartyId = partyId.trim();
    final cleanPartyName = partyName.trim().toLowerCase();
    final cleanMedId = medicineId.trim();
    final cleanMedName = medicineName.trim().toLowerCase();
    List<Map<String, dynamic>> history = [];
    if (isSale) {
      for (var s in sales) {
        if (s.isDeleted == 1 || s.status != "Active") continue;
        final matchesParty = (cleanPartyId.isNotEmpty && s.partyId.trim() == cleanPartyId) ||
            (cleanPartyName.isNotEmpty && s.partyName.trim().toLowerCase() == cleanPartyName);
        if (!matchesParty) continue;
        for (var it in s.items) {
          final matchesMed = (cleanMedId.isNotEmpty && it.medicineID.trim() == cleanMedId) ||
              (cleanMedName.isNotEmpty && it.name.trim().toLowerCase() == cleanMedName);
          if (!matchesMed) continue;
          history.add({
            'date': s.date,
            'billNo': s.billNo,
            'batch': it.batch,
            'exp': it.exp,
            'packing': it.packing,
            'hsn': it.hsn,
            'qty': it.qty,
            'free': it.freeQty,
            'rate': it.rate,
            'mrp': it.mrp,
            'gst': it.gstRate,
            'discountPer': it.discountPer,
            'discountRupees': it.discountRupees,
            'appliedRateType': it.appliedRateType,
            'rateCFormula': it.rateCFormula,
          });
        }
      }
    } else {
      for (var p in purchases) {
        if (p.isDeleted == 1 || p.gstStatus == "Cancelled" || p.gstStatus == "Deleted") continue;
        final matchesParty = (cleanPartyId.isNotEmpty && p.partyId.trim() == cleanPartyId) ||
            (cleanPartyName.isNotEmpty && p.distributorName.trim().toLowerCase() == cleanPartyName);
        if (!matchesParty) continue;
        for (var it in p.items) {
          final matchesMed = (cleanMedId.isNotEmpty && it.medicineID.trim() == cleanMedId) ||
              (cleanMedName.isNotEmpty && it.name.trim().toLowerCase() == cleanMedName);
          if (!matchesMed) continue;
          history.add({
            'date': p.date,
            'billNo': p.billNo,
            'batch': it.batch,
            'exp': it.exp,
            'packing': it.packing,
            'hsn': it.hsn,
            'qty': it.qty,
            'free': it.freeQty,
            'rate': it.purchaseRate,
            'mrp': it.mrp,
            'gst': it.gstRate,
            'discountPer': it.discountPer,
            'discountRupees': it.discountRupees,
            'rateA': it.rateA,
            'rateB': it.rateB,
            'rateC': it.rateC,
            'appliedRateType': it.appliedRateType,
            'rateCFormula': it.rateCFormula,
          });
        }
      }
    }
    history.sort((a, b) => (b['date'] as DateTime).compareTo(a['date'] as DateTime));
    return history;
  }
} // <--- THE DEFINITIVE CLOSING BRACE FOR PHAROAHMANAGER CLASS
