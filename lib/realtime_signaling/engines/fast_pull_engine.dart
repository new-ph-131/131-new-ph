import '../../sync_core/modules/settings_sync_module.dart';
import "../../web_live_sync/sub_views/web_accounts/services/web_voucher_d1_sync_service.dart";
import "../../gst/gst_diary/services/gst_diary_d1_sync_service.dart";
import "../../logic/master_cascade_service.dart";
import "../../logic/product_integrity_service.dart";
import "../../sync_core/d1_sales_ledger_service.dart";
// FILE: lib/realtime_signaling/engines/fast_pull_engine.dart
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../../models.dart';
import '../../pharoah_manager.dart';
import '../../inventory_logic_center.dart';
import '../../web_live_sync/weblivetoken.dart';
import '../../web_live_sync/web_cloud_config.dart';
import '../../web_live_sync/sync_protocol/snapshot_watcher.dart';
import '../../web_live_sync/sync_protocol/tombstone_engine.dart';
import '../../web_live_sync/sync_protocol/delta_merge_engine.dart';
import '../../sync_core/multi_fy_cloud_vault.dart';
import '../../logic/app_settings_model.dart';
import '../../logic/pharoah_numbering_engine.dart';

/// FastPullEngine: Dedicated high-speed pull & merge engine.
/// Pulls cloud changes from Web and immediately updates App memory,
/// disk storage, and UI listeners in < 300ms without circular re-push.
/// Strict mandate: Evaluates immutable sync_id/UUID only, never purges by human-readable billNo.
class FastPullEngine {
  static bool _isPulling = false;
  static bool _hasPendingPull = false;
  static int _pullEpoch = 0;

  /// Immediately invalidates any in-flight pull when user logs out or switches Financial Year.
  static void invalidateInFlightPulls() {
    _pullEpoch++;
    _isPulling = false;
    _hasPendingPull = false;
  }

  static int _countCoreRecords(PharoahManager ph) =>
      ph.sales.length +
      ph.purchases.length +
      ph.vouchers.length +
      ph.saleChallans.length +
      ph.purchaseChallans.length +
      ph.saleReturns.length +
      ph.purchaseReturns.length +
      ph.medicines.length +
      ph.parties.length;

  static Future<bool> pullAndMerge(PharoahManager ph) async {
    if (ph.activeCompany == null) return false;
    if (_isPulling) {
      _hasPendingPull = true;
      return false;
    }
    _isPulling = true;
    final int myEpoch = ++_pullEpoch;
    bool anyMutated = false;
    try {
      do {
        _hasPendingPull = false;
        final bool stepMutated = await _pullOnce(ph, myEpoch);
        if (stepMutated) anyMutated = true;
      } while (_hasPendingPull && myEpoch == _pullEpoch && ph.activeCompany != null);
    } finally {
      if (myEpoch == _pullEpoch) {
        _isPulling = false;
      }
    }
    return anyMutated;
  }

  static Future<bool> _pullOnce(PharoahManager ph, int myEpoch) async {
    if (ph.activeCompany == null) return false;
    final String targetFyAtStart = ph.currentFY;
    final String companyId = ph.activeCompany!.id;

    bool isStale() =>
        myEpoch != _pullEpoch ||
        ph.activeCompany == null ||
        ph.activeCompany!.id != companyId ||
        ph.currentFY != targetFyAtStart;

    try {
      final storeToken = await WebLiveToken.getOrCreateToken(companyId);
      if (isStale()) return false;

      // Gateway / Control Panel mode (no active FY selected yet):
      // Discover new Financial Years created on Web and sync vault years to local disk.
      if (targetFyAtStart.isEmpty) {
        final pullUri = Uri.parse(
          "${WebCloudConfig.cloudRelayEndpoint}?action=PULL_STORE_DATA"
          "&storeToken=${Uri.encodeComponent(storeToken)}"
          "&username=${Uri.encodeComponent(ph.activeCompany!.adminUser.toLowerCase())}"
          "&password=${Uri.encodeComponent(ph.activeCompany!.password)}"
        );
        final response = await http.get(pullUri).timeout(const Duration(seconds: 15));
        if (isStale() || response.statusCode != 200 || response.body.contains("ERROR")) {
          return false;
        }
        final Map<String, dynamic> cloudData = jsonDecode(response.body);
        if (cloudData['status'] != 'SUCCESS' || cloudData['files'] == null) {
          return false;
        }
        final Map<String, int> localRegistry = await TombstoneEngine.getTombstoneRegistry(companyId);
        final Set<String> localTombstones = await TombstoneEngine.getLocalTombstones(companyId);
        final bool registryUpdated = await MultiFyCloudVault.syncVaultYearsToLocalDisk(
          ph: ph,
          cloudData: cloudData,
          localTombstones: localTombstones,
          localRegistry: localRegistry,
        );
        if (registryUpdated) {
          ph.notifyListeners();
        }
        return registryUpdated;
      }

      final workingDir = await ph.getWorkingPath();
      if (workingDir.isEmpty || isStale()) return false;
      D1SalesLedgerService.activeFinancialYear = targetFyAtStart;

      // 1. Fetch Local Tombstone Registry & Hashes (Strictly Scoped to targetFyAtStart)
      Map<String, int> localRegistry = await TombstoneEngine.getTombstoneRegistry(companyId);
      Set<String> localTombstones = await TombstoneEngine.getLocalTombstones(companyId);
      Map<String, String> localHashes = await SnapshotWatcher.getLocalHashes(companyId, targetFyAtStart);

      // 🚀 STEP 1.5: REAL-TIME D1 EDGE HARVEST (<30ms) & IMMEDIATE TOMBSTONE LOCK (SALES + PURCHASES + RETURNS + VOUCHERS)
      List<Map<String, dynamic>> fetchedEdgeEvents = [];
      bool d1AnyMutated = false;
      int pendingD1MaxSeq = 0;
      if (D1SalesLedgerService.USE_D1_EDGE_LEDGER) {
        try {
          final deltaRes = await D1SalesLedgerService.fetchSaleDeltasWithCursor(storeToken);
          final edgeEvents = deltaRes.events;
          pendingD1MaxSeq = deltaRes.maxSeq;
          if (isStale()) return false;
          fetchedEdgeEvents = edgeEvents;
          D1SalesLedgerService.activeFinancialYear = targetFyAtStart;
          if (edgeEvents.isNotEmpty) {
            final List<Sale> salesBeforeD1 = List<Sale>.from(ph.sales);
            final List<Purchase> purcBeforeD1 = List<Purchase>.from(ph.purchases);
            final List<SaleChallan> bilScList = [];
            final List<PurchaseChallan> bilPcList = [];
            final d1ChBill = D1SalesLedgerService.billLinkedChallansFromSaveEvents(
              events: edgeEvents,
              targetFy: targetFyAtStart,
              saleChallans: ph.saleChallans,
              purchaseChallans: ph.purchaseChallans,
              onSaleChallanBilled: (ch) => bilScList.add(ch),
              onPurchaseChallanBilled: (ch) => bilPcList.add(ch),
            );
            final List<SaleChallan> revScList = [];
            final List<PurchaseChallan> revPcList = [];
            final d1ChRev = D1SalesLedgerService.revertLinkedChallansFromDeleteEvents(
              events: edgeEvents,
              targetFy: targetFyAtStart,
              existingSalesBeforeDelete: salesBeforeD1,
              existingPurchasesBeforeDelete: purcBeforeD1,
              saleChallans: ph.saleChallans,
              purchaseChallans: ph.purchaseChallans,
              onSaleChallanReverted: (ch) => revScList.add(ch),
              onPurchaseChallanReverted: (ch) => revPcList.add(ch),
            );
            final bool d1ScReverted = d1ChRev.saleChallansMutated;
            final bool d1PcReverted = d1ChRev.purchaseChallansMutated;
            final bool d1ScBilled = d1ChBill.saleChallansMutated;
            final bool d1PcBilled = d1ChBill.purchaseChallansMutated;
            final bool d1ScDirectMutated = D1SalesLedgerService.applyEventsToLocalSaleChallans(ph.saleChallans, edgeEvents, targetFyAtStart);
            final bool d1PcDirectMutated = D1SalesLedgerService.applyEventsToLocalPurchaseChallans(ph.purchaseChallans, edgeEvents, targetFyAtStart);
            bool d1SalesMutated = D1SalesLedgerService.applyEventsToLocalSales(ph.sales, edgeEvents, targetFyAtStart);
            bool d1PurcMutated = D1SalesLedgerService.applyEventsToLocalPurchases(ph.purchases, edgeEvents, targetFyAtStart);
            bool d1VoucMutated = WebVoucherD1SyncService.applyEdgeEventsToLocalVouchers(ph.vouchers, edgeEvents, targetFyAtStart);
            bool d1SrMutated = D1SalesLedgerService.applyEventsToLocalSaleReturns(ph.saleReturns, edgeEvents, targetFyAtStart);
            bool d1PrMutated = D1SalesLedgerService.applyEventsToLocalPurchaseReturns(ph.purchaseReturns, edgeEvents, targetFyAtStart);
            bool d1GstMutated = GstDiaryD1SyncService.applyEdgeEventsToLocalSessions(ph.gstDiarySessions, edgeEvents);
            final appHarvestFloor = AppConfig.computeChallanRecordFloor(
              companyID: ph.activeCompany?.id ?? '',
              saleChallans: ph.saleChallans,
              purchaseChallans: ph.purchaseChallans,
              targetFy: targetFyAtStart,
            );
            final bool d1HwmAuditMut = D1SalesLedgerService.applyEdgeHwmAndAuditFromEvents(
              currentConfig: ph.config,
              edgeEvents: edgeEvents,
              companyID: ph.activeCompany?.id ?? '',
              recordFloor: appHarvestFloor,
              targetLogs: ph.logs,
            );
            bool d1CfgMutated = SettingsSyncModule.applyEdgeEventsToLocalConfig(
              currentConfig: ph.config,
              edgeEvents: edgeEvents,
              onConfigMutated: (cfg) => ph.config = cfg,
              recordFloor: appHarvestFloor,
            );
            if (!d1CfgMutated) {
              d1CfgMutated = GstDiaryD1SyncService.applyEdgeEventsToLocalConfig(
                currentConfig: ph.config,
                edgeEvents: edgeEvents,
                onConfigMutated: (cfg) => ph.config = cfg,
              );
            }
            if (d1HwmAuditMut || d1CfgMutated) {
              d1CfgMutated = true;
              PharoahNumberingEngine.absorbChallanHwmState(
                hwm: ph.config.challanHwm,
                meta: ph.config.challanHwmMeta,
                recordFloor: appHarvestFloor,
                companyScopes: [companyId, storeToken],
              );
            }
            bool d1SeriesMutated = SettingsSyncModule.applyEdgeEventsToLocalSeries(
              currentSeries: ph.numberingSeries,
              edgeEvents: edgeEvents,
              onSeriesMutated: (updated) => ph.numberingSeries = updated,
            );
            final List<String> newTombKeys = [];
            final List<String> newUnmarkKeys = [];
            for (final ev in edgeEvents) {
              final String action = (ev["action"] ?? "").toString().toUpperCase();
              final String bId = (ev["bill_id"] ?? "").toString().trim();
              final String bNo = (ev["bill_no"] ?? "").toString().trim().toUpperCase();
              final dynamic rawPayload = ev["sale_data"];
              final String evFy = (ev["fy"] ?? (rawPayload is Map ? rawPayload["fy"] : "") ?? "").toString().trim();
              if (evFy.isNotEmpty && evFy != targetFyAtStart) {
                continue;
              }
              if (rawPayload is Map && (rawPayload["fy"] != null || rawPayload["date"] != null)) {
                final DateTime? evDate = rawPayload["date"] != null
                    ? DateTime.tryParse(rawPayload["date"].toString())
                    : null;
                if (!D1SalesLedgerService.doesEventBelongToActiveFY(rawPayload, evDate, targetFyAtStart)) {
                  continue;
                }
              }
              final String docType = rawPayload is Map ? (rawPayload["doc_type"] ?? "").toString().trim().toUpperCase() : "";
              final bool isPurchaseChallanEvt = docType == "PURCHASE_CHALLAN" ||
                  (rawPayload is Map && rawPayload.containsKey("internalNo") && !rawPayload.containsKey("distributorName") && !rawPayload.containsKey("supplierName"));
              final bool isPurcEvt = !isPurchaseChallanEvt && rawPayload is Map &&
                  (docType == "PURCHASE" ||
                   rawPayload.containsKey("distributorName") ||
                   rawPayload.containsKey("supplierName") ||
                   rawPayload.containsKey("internalNo"));
              final bool payloadDel = rawPayload is Map &&
                  ((int.tryParse(rawPayload["is_deleted"]?.toString() ?? rawPayload["isDeleted"]?.toString() ?? "0") ?? 0) == 1 ||
                   rawPayload["status"] == "Deleted");
              final String scopedBNo = D1SalesLedgerService.scopeSecondaryKey(bNo, targetFyAtStart);
              if (action == "DELETE" || action.startsWith("DELETE_") || payloadDel) {
                if (bId.isNotEmpty) {
                  newTombKeys.add(bId);
                  newUnmarkKeys.remove(bId);
                  newUnmarkKeys.remove(bId.toUpperCase());
                }
                if (!isPurcEvt && scopedBNo.isNotEmpty) {
                  final cleanBNo = bNo.trim().toUpperCase();
                  final bool hasActiveSale = ph.sales.any((s) => s.id != bId && s.billNo.trim().toUpperCase() == cleanBNo && s.isDeleted != 1);
                  if (!hasActiveSale) {
                    newTombKeys.add(scopedBNo);
                    newUnmarkKeys.remove(scopedBNo);
                  }
                }
                if (rawPayload is Map) {
                  final String pId = (rawPayload["partyId"] ?? "").toString().trim().toUpperCase();
                  final String pBill = (rawPayload["billNo"] ?? "").toString().trim();
                  final String iNo = (rawPayload["internalNo"] ?? "").toString().trim().toUpperCase();
                  final String scopedINo = D1SalesLedgerService.scopeSecondaryKey(iNo, targetFyAtStart);
                  if (scopedINo.isNotEmpty) {
                    final bool hasActivePur = isPurchaseChallanEvt
                        ? ph.purchaseChallans.any((c) => c.id != bId && c.internalNo.trim().toUpperCase() == iNo && c.isDeleted != 1 && (targetFyAtStart.isEmpty || c.effectiveOriginalFy == targetFyAtStart))
                        : ph.purchases.any((p) => p.id != bId && p.internalNo.trim().toUpperCase() == iNo && p.isDeleted != 1);
                    if (!hasActivePur) {
                      newTombKeys.add(scopedINo);
                      newUnmarkKeys.remove(scopedINo);
                    }
                  }
                  if (pId.isNotEmpty && pBill.isNotEmpty) {
                    final c2 = D1SalesLedgerService.scopeSecondaryKey("${pId}_$pBill", targetFyAtStart, true);
                    newTombKeys.add(c2);
                    newUnmarkKeys.remove(c2);
                    if (iNo.isNotEmpty) {
                      final c3 = D1SalesLedgerService.scopeSecondaryKey("${pId}_${pBill}_$iNo", targetFyAtStart, true);
                      newTombKeys.add(c3);
                      newUnmarkKeys.remove(c3);
                    }
                  }
                }
              } else {
                final String rawEvOfy = (rawPayload is Map)
                    ? (rawPayload["originalFy"] ?? rawPayload["original_fy"] ?? "").toString().trim()
                    : "";
                final String effEvtFy = rawEvOfy.isNotEmpty ? rawEvOfy : targetFyAtStart;
                // Skip unmarking if already marked deleted in D1/tombstones (e.g. from later deleted copy)
                final bool blockedByTomb = (bId.isNotEmpty &&
                    (localTombstones.contains(bId) ||
                     localTombstones.contains(bId.toUpperCase()) ||
                     D1SalesLedgerService.isBillDeleted(bId, "", "", effEvtFy)));
                if (blockedByTomb) continue;
                if (bId.isNotEmpty) {
                  newUnmarkKeys.add(bId);
                  newTombKeys.remove(bId);
                  newTombKeys.remove(bId.toUpperCase());
                }
                if (!isPurcEvt && scopedBNo.isNotEmpty) {
                  newUnmarkKeys.add(scopedBNo);
                  newTombKeys.remove(scopedBNo);
                }
                if (rawPayload is Map) {
                  final String pId = (rawPayload["partyId"] ?? "").toString().trim().toUpperCase();
                  final String pBill = (rawPayload["billNo"] ?? "").toString().trim();
                  final String iNo = (rawPayload["internalNo"] ?? "").toString().trim().toUpperCase();
                  if (isPurchaseChallanEvt) {
                    final bool idBlocked = bId.isNotEmpty
                        ? D1SalesLedgerService.isPurchaseIdDeleted(bId, targetFyAtStart)
                        : D1SalesLedgerService.isPurchaseChallanDeleted(bId, pId, pBill, iNo, targetFyAtStart);
                    if (idBlocked) continue;
                    D1SalesLedgerService.unmarkPurchaseChallanPermanentlyDeleted(bId, pId, pBill, iNo, targetFyAtStart);
                  } else if (isPurcEvt) {
                    final bool idBlocked = bId.isNotEmpty
                        ? D1SalesLedgerService.isPurchaseIdDeleted(bId, targetFyAtStart)
                        : D1SalesLedgerService.isPurchaseDeleted(bId, pId, pBill, iNo, targetFyAtStart);
                    if (idBlocked) continue;
                    D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(bId, pId, pBill, iNo, targetFyAtStart);
                  }
                  final String scopedINo = D1SalesLedgerService.scopeSecondaryKey(iNo, targetFyAtStart);
                  final String scopedPBill = D1SalesLedgerService.scopeSecondaryKey(pBill, targetFyAtStart);
                  if (scopedINo.isNotEmpty) {
                    newUnmarkKeys.add(scopedINo);
                    newTombKeys.remove(scopedINo);
                  }
                  if (!isPurcEvt && scopedPBill.isNotEmpty) {
                    newUnmarkKeys.add(scopedPBill);
                    newTombKeys.remove(scopedPBill);
                  }
                  if (pId.isNotEmpty && pBill.isNotEmpty) {
                    final c2 = D1SalesLedgerService.scopeSecondaryKey("${pId}_$pBill", targetFyAtStart, true);
                    newUnmarkKeys.add(c2);
                    newTombKeys.remove(c2);
                    if (iNo.isNotEmpty) {
                      final c3 = D1SalesLedgerService.scopeSecondaryKey("${pId}_${pBill}_$iNo", targetFyAtStart, true);
                      newUnmarkKeys.add(c3);
                      newTombKeys.remove(c3);
                    }
                  }
                }
              }
            }
            if (newUnmarkKeys.isNotEmpty) {
              for (final uk in newUnmarkKeys.toSet()) {
                localRegistry.remove(uk);
                localTombstones.remove(uk);
                if (!uk.contains('_')) {
                  localRegistry.remove(uk.toUpperCase());
                  localTombstones.remove(uk.toUpperCase());
                }
                await TombstoneEngine.unmarkTombstoneWithTimestamp(companyId, id: uk, fy: targetFyAtStart);
              }
            }
            if (newTombKeys.isNotEmpty) {
              final nowTs = DateTime.now().millisecondsSinceEpoch;
              for (final tk in newTombKeys) {
                localRegistry[tk] = nowTs;
                localTombstones.add(tk);
                if (!tk.contains('_')) {
                  localRegistry[tk.toUpperCase()] = nowTs;
                  localTombstones.add(tk.toUpperCase());
                }
              }
              await TombstoneEngine.recordBatchTombstones(companyId, newTombKeys, timestamp: nowTs, fy: targetFyAtStart);
            }
            for (final ch in revScList) {
              newUnmarkKeys.add(ch.id);
              if (ch.billNo.trim().isNotEmpty) {
                newUnmarkKeys.add(D1SalesLedgerService.scopeSecondaryKey(ch.billNo, targetFyAtStart));
              }
            }
            for (final ch in revPcList) {
              newUnmarkKeys.add(ch.id);
              if (ch.internalNo.trim().isNotEmpty) {
                newUnmarkKeys.add(D1SalesLedgerService.scopeSecondaryKey(ch.internalNo, targetFyAtStart));
              }
            }
            if (d1SalesMutated || d1PurcMutated || d1VoucMutated || d1SrMutated || d1PrMutated || d1GstMutated || d1CfgMutated || d1SeriesMutated || d1ScReverted || d1PcReverted || d1ScBilled || d1PcBilled || d1ScDirectMutated || d1PcDirectMutated) {
              d1AnyMutated = true;
              if (d1SalesMutated || d1PurcMutated || d1SrMutated || d1PrMutated || d1ScReverted || d1PcReverted || d1ScBilled || d1PcBilled || d1ScDirectMutated || d1PcDirectMutated) {
                InventoryLogicCenter.rebuildAllInventory(
                  medicines: ph.medicines,
                  batchHistory: ph.batchHistory,
                  purchases: ph.purchases,
                  sales: ph.sales,
                  saleReturns: ph.saleReturns,
                  purchaseReturns: ph.purchaseReturns,
                  saleChallans: ph.saleChallans,
                  purchaseChallans: ph.purchaseChallans,
                );
                await File('$workingDir/meds.json').writeAsString(
                  jsonEncode(ph.medicines.map((e) => e.toMap()).toList()),
                );
                await File('$workingDir/bats.json').writeAsString(
                  jsonEncode(ph.batchHistory.map((k, v) => MapEntry(k, v.map((b) => b.toMap()).toList()))),
                );
              }
              if (d1SalesMutated) {
                await File('$workingDir/sales.json').writeAsString(
                  jsonEncode(ph.sales.map((e) => e.toMap()).toList()),
                );
              }
              if (d1PurcMutated) {
                await File('$workingDir/purc.json').writeAsString(
                  jsonEncode(ph.purchases.map((e) => e.toMap()).toList()),
                );
              }
              if (d1ScReverted || d1ScBilled || d1ScDirectMutated) {
                await File('$workingDir/s_challan.json').writeAsString(
                  jsonEncode(ph.saleChallans.map((e) => e.toMap()).toList()),
                );
                for (final ch in revScList) {
                  await ph.propagateChallanStatusAcrossDiskFolders(
                    challanId: ch.id,
                    newStatus: 'Pending',
                    isPurchase: false,
                    customVersion: ch.version,
                    customUpdatedAt: ch.updatedAt,
                  );
                }
                for (final ch in bilScList) {
                  await ph.propagateChallanStatusAcrossDiskFolders(
                    challanId: ch.id,
                    newStatus: 'Billed',
                    isPurchase: false,
                    customVersion: ch.version,
                    customUpdatedAt: ch.updatedAt,
                  );
                }
              }
              if (d1PcReverted || d1PcBilled || d1PcDirectMutated) {
                await File('$workingDir/p_challan.json').writeAsString(
                  jsonEncode(ph.purchaseChallans.map((e) => e.toMap()).toList()),
                );
                for (final ch in revPcList) {
                  await ph.propagateChallanStatusAcrossDiskFolders(
                    challanId: ch.id,
                    newStatus: 'Pending',
                    isPurchase: true,
                    customVersion: ch.version,
                    customUpdatedAt: ch.updatedAt,
                  );
                }
                for (final ch in bilPcList) {
                  await ph.propagateChallanStatusAcrossDiskFolders(
                    challanId: ch.id,
                    newStatus: 'Billed',
                    isPurchase: true,
                    customVersion: ch.version,
                    customUpdatedAt: ch.updatedAt,
                  );
                }
              }
              if ((revScList.isNotEmpty || revPcList.isNotEmpty) && targetFyAtStart.isNotEmpty) {
                await ph.cascadePendingChallansOnlyFromBackYear(targetFyAtStart);
              }
              if (d1VoucMutated) {
                await File('$workingDir/vouc.json').writeAsString(
                  jsonEncode(ph.vouchers.map((e) => e.toMap()).toList()),
                );
              }
              if (d1SrMutated) {
                await File('$workingDir/s_return.json').writeAsString(
                  jsonEncode(ph.saleReturns.map((e) => e.toMap()).toList()),
                );
              }
              if (d1PrMutated) {
                await File('$workingDir/p_return.json').writeAsString(
                  jsonEncode(ph.purchaseReturns.map((e) => e.toMap()).toList()),
                );
              }
              if (d1GstMutated) {
                await File('$workingDir/gst_sessions.json').writeAsString(
                  jsonEncode(ph.gstDiarySessions.map((e) => e.toMap()).toList()),
                );
              }
              if (d1CfgMutated) {
                await File('$workingDir/config.json').writeAsString(
                  jsonEncode(ph.config.toMap()),
                );
              }
              if (d1SeriesMutated) {
                await File('$workingDir/series.json').writeAsString(
                  jsonEncode(ph.numberingSeries.map((e) => e.toMap()).toList()),
                );
              }
              ph.notifyListeners();
            }
            if (pendingD1MaxSeq > 0) {
              await D1SalesLedgerService.commitSaleDeltaSeq(storeToken, pendingD1MaxSeq);
            }
          }
        } catch (d1Err) {
          debugPrint("⚠ [FastPullEngine] D1 Delta Sync Notice: $d1Err");
        }
      }

      // 2. Ultra-Fast Pull from Cloud Relay
      final pullUri = Uri.parse(
        "${WebCloudConfig.cloudRelayEndpoint}?action=PULL_STORE_DATA"
        "&storeToken=${Uri.encodeComponent(storeToken)}"
        "&username=${Uri.encodeComponent(ph.activeCompany!.adminUser.toLowerCase())}"
        "&password=${Uri.encodeComponent(ph.activeCompany!.password)}"
      );

      final response = await http.get(pullUri).timeout(const Duration(seconds: 15));
      if (isStale()) return false;
      if (response.statusCode != 200 || response.body.contains("ERROR")) {
        return false;
      }

      final Map<String, dynamic> cloudData = jsonDecode(response.body);
      if (cloudData['status'] != 'SUCCESS' || cloudData['files'] == null) {
        if (fetchedEdgeEvents.isNotEmpty) {
          await MultiFyCloudVault.applyCrossFyEdgeEventsToLocalDisk(
            ph: ph,
            edgeEvents: fetchedEdgeEvents,
          );
        }
        return false;
      }
      final Map<String, dynamic>? extractedFyFiles = MultiFyCloudVault.extractFyFilesForTargetYear(
        cloudData: cloudData,
        targetFy: ph.currentFY,
      );
      if (extractedFyFiles == null) {
        final bool registryUpdated = await MultiFyCloudVault.syncVaultYearsToLocalDisk(
          ph: ph,
          cloudData: cloudData,
          localTombstones: localTombstones,
          localRegistry: localRegistry,
        );
        if (fetchedEdgeEvents.isNotEmpty) {
          await MultiFyCloudVault.applyCrossFyEdgeEventsToLocalDisk(
            ph: ph,
            edgeEvents: fetchedEdgeEvents,
          );
        }
        if (registryUpdated) ph.notifyListeners();
        return registryUpdated;
      }
      final Map<String, dynamic> cloudFiles = extractedFyFiles;

      // 3. Process Cloud Tombstones & Monotonic Registry (Chronological unmark vs tombstone resolution)
      final Map<String, int> unmarkedRegistry = await TombstoneEngine.getUnmarkedRegistry(companyId);
      final unmarkedKeys = await TombstoneEngine.getUnmarkedKeys(companyId);
      final List<String> cloudOverridesUnmark = [];
      if (cloudFiles.containsKey('tombstone_registry.json') && cloudFiles['tombstone_registry.json'] != null) {
        try {
          dynamic rawReg = jsonDecode(cloudFiles['tombstone_registry.json']);
          if (rawReg is Map) {
            rawReg.forEach((k, v) {
              final cleanK = k.toString().trim();
              if (cleanK.isEmpty || D1SalesLedgerService.isUnscopedSeriesKey(cleanK)) return;
              final bool keepCase = cleanK.contains('_');
              final cTs = int.tryParse(v.toString()) ?? 0;
              final bool isUnmarked = unmarkedKeys.contains(cleanK) || (!keepCase && unmarkedKeys.contains(cleanK.toUpperCase()));
              final int uTs = unmarkedRegistry[cleanK] ?? (!keepCase ? (unmarkedRegistry[cleanK.toUpperCase()] ?? 0) : 0);
              if (!isUnmarked || (cTs > 0 && cTs >= uTs)) {
                final lTs = localRegistry[cleanK] ?? 0;
                if (cTs > lTs) {
                  localRegistry[cleanK] = cTs;
                  if (!keepCase) localRegistry[cleanK.toUpperCase()] = cTs;
                }
                localTombstones.add(cleanK);
                if (!keepCase) localTombstones.add(cleanK.toUpperCase());
                if (isUnmarked) cloudOverridesUnmark.add(cleanK);
              }
            });
          }
        } catch (_) {}
      }
      if (cloudOverridesUnmark.isNotEmpty) {
        await TombstoneEngine.clearUnmarkedForDeletedKeys(companyId, cloudOverridesUnmark);
      }
      if (cloudFiles.containsKey('tombstones.json') && cloudFiles['tombstones.json'] != null) {
        try {
          List<dynamic> cloudT = jsonDecode(cloudFiles['tombstones.json']);
          final sanitizedCloudT = await TombstoneEngine.sanitizeCloudTombstones(
            companyId,
            cloudT.map((e) => e.toString()),
            cloudRegistry: localRegistry,
          );
          localTombstones.addAll(sanitizedCloudT);
        } catch (_) {}
      }
      localTombstones = await TombstoneEngine.sanitizeCloudTombstones(
        companyId,
        localTombstones,
        cloudRegistry: localRegistry,
      );

      // 4. Chronological Anti-Zombie Purge with Registry (Timestamp & ID ONLY)
      final int prePurgeCount = _countCoreRecords(ph);
      TombstoneEngine.purgeDeletedRecordsWithRegistry(ph, localRegistry);
      TombstoneEngine.purgeDeletedRecords(ph, localTombstones, localRegistry);
      final bool preMergePurged = _countCoreRecords(ph) != prePurgeCount;

      // 🛡️ UNIVERSAL PRE-MERGE SHIELD FOR ALL CLOUD SNAPSHOT FILES
      void sanitizeCloudFile(String fileName, List<String> Function(Map) keyExtractor) {
        if (!cloudFiles.containsKey(fileName) || cloudFiles[fileName] == null) return;
        try {
          final List<dynamic> rawList = jsonDecode(cloudFiles[fileName]);
          final List<dynamic> filtered = [];
          for (final item in rawList) {
            if (item is Map) {
              final int isDel = int.tryParse(item["is_deleted"]?.toString() ?? item["isDeleted"]?.toString() ?? (item["status"] == "Deleted" ? "1" : "0")) ?? 0;
              if (isDel == 1) continue;
              final int itemUpdatedAt = int.tryParse(item["updated_at"]?.toString() ?? item["updatedAt"]?.toString() ?? "0") ?? 0;
              final bool isChallanFile = fileName == "s_challan.json" || fileName == "p_challan.json";
              if (isChallanFile && (item["status"] ?? "").toString().trim() == "Billed") {
                filtered.add(item);
                continue;
              }
              final keys = keyExtractor(item);
              final bool hasPrimaryUuid = keys.isNotEmpty && keys[0].trim().isNotEmpty;
              bool isBlocked = false;
              for (int ki = 0; ki < keys.length; ki++) {
                if (isChallanFile && hasPrimaryUuid && ki > 0) continue;
                final k = keys[ki].trim();
                final clean = k.toUpperCase();
                if (clean.isEmpty) continue;
                if (ki == 0) {
                  // Primary immutable ID check
                  final bool inTombs = localTombstones.contains(clean) || localTombstones.contains(k);
                  final int regTs = localRegistry[clean] ?? localRegistry[k] ?? 0;
                  if (inTombs && (regTs == 0 || itemUpdatedAt == 0 || regTs >= itemUpdatedAt)) {
                    isBlocked = true;
                    break;
                  }
                  if (regTs > 0 && (itemUpdatedAt == 0 || regTs >= itemUpdatedAt)) {
                    isBlocked = true;
                    break;
                  }
                } else {
                  // Secondary / Series key check: Strictly FY-scoped! Preserve case for composite keys containing '_'
                  final bool keepCase = k.contains('_');
                  final String scopedExact = D1SalesLedgerService.scopeSecondaryKey(k, targetFyAtStart, keepCase);
                  final String scopedUpper = D1SalesLedgerService.scopeSecondaryKey(clean, targetFyAtStart, true);
                  final bool inTombs = localTombstones.contains(scopedExact) || localTombstones.contains(scopedUpper);
                  final int regTs = localRegistry[scopedExact] ?? localRegistry[scopedUpper] ?? 0;
                  if (regTs > 0 && (itemUpdatedAt == 0 || regTs >= itemUpdatedAt)) {
                    isBlocked = true;
                    break;
                  } else if (regTs == 0 && inTombs && itemUpdatedAt == 0) {
                    isBlocked = true;
                    break;
                  }
                }
              }
              if (!isBlocked) filtered.add(item);
            }
          }
          cloudFiles[fileName] = jsonEncode(filtered);
        } catch (_) {}
      }

      // 🛡️ UNIVERSAL D1 PRE-MERGE SHIELD: Sales, Purchases, Challans, Returns, Vouchers (Strictly Scoped to targetFyAtStart)
      void applyUniversalD1Shield(String fileName, String docType, List<String> Function(Map) keyExtractor) {
        if (!cloudFiles.containsKey(fileName) || cloudFiles[fileName] == null) return;
        try {
          final List<dynamic> rawList = jsonDecode(cloudFiles[fileName]);
          final List<dynamic> filtered = [];
          for (final item in rawList) {
            if (item is Map) {
              if (docType == "PURCHASE" || docType == "PURCHASE_CHALLAN") {
                final pId = (item["id"] ?? "").toString();
                final partyId = (item["partyId"] ?? "").toString();
                final billNo = (item["billNo"] ?? "").toString();
                final intNo = (item["internalNo"] ?? "").toString();
                final int itemUpd = int.tryParse((item["updatedAt"] ?? item["updated_at"] ?? "0").toString()) ?? 0;
                final String cFy = docType == "PURCHASE_CHALLAN"
                    ? ((item["originalFy"] ?? item["original_fy"] ?? item["fy"] ?? targetFyAtStart).toString().trim())
                    : targetFyAtStart;
                final String effFy = cFy.isNotEmpty ? cFy : targetFyAtStart;
                if (docType == "PURCHASE_CHALLAN") {
                  if ((item["status"] ?? "").toString().trim() == "Billed") {
                    filtered.add(item);
                    continue;
                  }
                  if (D1SalesLedgerService.isPurchaseChallanDeleted(pId, partyId, billNo, intNo, effFy, itemUpd)) continue;
                } else {
                  if (D1SalesLedgerService.isPurchaseDeleted(pId, partyId, billNo, intNo, effFy, itemUpd)) continue;
                }
                final int itemVer = int.tryParse(item["version"]?.toString() ?? "1") ?? 1;
                final int knownV = pId.trim().isNotEmpty
                    ? D1SalesLedgerService.getPurchaseIdKnownVersion(pId, effFy)
                    : D1SalesLedgerService.getPurchaseKnownVersion(pId, partyId, billNo, intNo, effFy);
                if (knownV > itemVer) continue;
                filtered.add(item);
                continue;
              }
              if (docType == "CHALLAN" || docType == "SALE_CHALLAN") {
                final scId = (item["id"] ?? "").toString().trim();
                final scBill = (item["billNo"] ?? "").toString().trim();
                final int itemUpd = int.tryParse((item["updatedAt"] ?? item["updated_at"] ?? "0").toString()) ?? 0;
                final String cFy = (item["originalFy"] ?? item["original_fy"] ?? item["fy"] ?? targetFyAtStart).toString().trim();
                final String effFy = cFy.isNotEmpty ? cFy : targetFyAtStart;
                if ((item["status"] ?? "").toString().trim() == "Billed") {
                  filtered.add(item);
                  continue;
                }
                if (D1SalesLedgerService.isSaleChallanDeleted(scId, scBill, effFy, itemUpd)) continue;
                final int itemVer = int.tryParse(item["version"]?.toString() ?? "1") ?? 1;
                final int knownV = scId.isNotEmpty
                    ? D1SalesLedgerService.getSaleChallanIdKnownVersion(scId, effFy)
                    : 0;
                if (knownV > itemVer) continue;
                filtered.add(item);
                continue;
              }
              final keys = keyExtractor(item);
              final String k1 = keys.isNotEmpty ? keys[0].trim() : "";
              final String k2 = keys.length > 1 ? keys[1].trim() : "";
              final String k3 = keys.length > 2 ? keys[2].trim() : "";
              if (D1SalesLedgerService.isBillDeleted(k1, k2, k3, targetFyAtStart)) continue;
              final int itemVer = int.tryParse(item["version"]?.toString() ?? "1") ?? 1;
              if (D1SalesLedgerService.getKnownVersion(k1, k2, k3, targetFyAtStart) > itemVer) continue;
              filtered.add(item);
            }
          }
          cloudFiles[fileName] = jsonEncode(filtered);
        } catch (_) {}
      }

      applyUniversalD1Shield("sales.json", "SALE", (m) => [(m["id"] ?? "").toString(), (m["billNo"] ?? "").toString()]);
      applyUniversalD1Shield("purc.json", "PURCHASE", (m) => [(m["id"] ?? "").toString()]);
      applyUniversalD1Shield("vouc.json", "VOUCHER", (m) => [(m["id"] ?? "").toString(), (m["voucherNo"] ?? "").toString()]);
      applyUniversalD1Shield("s_challan.json", "CHALLAN", (m) => [(m["id"] ?? "").toString(), (m["billNo"] ?? "").toString()]);
      applyUniversalD1Shield("p_challan.json", "PURCHASE_CHALLAN", (m) => [(m["id"] ?? "").toString(), (m["billNo"] ?? "").toString(), (m["internalNo"] ?? "").toString()]);
      applyUniversalD1Shield("s_return.json", "SALE_RETURN", (m) => [(m["id"] ?? "").toString(), (m["billNo"] ?? "").toString()]);
      applyUniversalD1Shield("p_return.json", "PURCHASE_RETURN", (m) => [(m["id"] ?? "").toString(), (m["billNo"] ?? "").toString()]);
      sanitizeCloudFile("sales.json", (m) => [(m["id"] ?? "").toString(), (m["billNo"] ?? "").toString()]);
      sanitizeCloudFile("purc.json", (m) {
        final pId = (m["partyId"] ?? "").toString().trim().toUpperCase();
        final bNo = (m["billNo"] ?? "").toString().trim();
        final iNo = (m["internalNo"] ?? "").toString().trim().toUpperCase();
        final comp2 = (pId.isNotEmpty && bNo.isNotEmpty) ? "${pId}_$bNo" : "";
        final comp3 = (pId.isNotEmpty && bNo.isNotEmpty && iNo.isNotEmpty) ? "${pId}_${bNo}_$iNo" : "";
        return [(m["id"] ?? "").toString(), iNo, comp2, comp3];
      });
      sanitizeCloudFile("vouc.json", (m) => [(m["id"] ?? "").toString(), (m["voucherNo"] ?? "").toString()]);
      sanitizeCloudFile("s_challan.json", (m) => [(m["id"] ?? "").toString(), (m["billNo"] ?? "").toString()]);
      sanitizeCloudFile("p_challan.json", (m) {
        final pId = (m["partyId"] ?? "").toString().trim().toUpperCase();
        final bNo = (m["billNo"] ?? "").toString().trim();
        final iNo = (m["internalNo"] ?? "").toString().trim().toUpperCase();
        final comp2 = (pId.isNotEmpty && bNo.isNotEmpty) ? "${pId}_$bNo" : "";
        final comp3 = (pId.isNotEmpty && bNo.isNotEmpty && iNo.isNotEmpty) ? "${pId}_${bNo}_$iNo" : "";
        return [(m["id"] ?? "").toString(), iNo, comp2, comp3];
      });
      sanitizeCloudFile("s_return.json", (m) => [(m["id"] ?? "").toString(), (m["billNo"] ?? "").toString()]);
      sanitizeCloudFile("p_return.json", (m) => [(m["id"] ?? "").toString(), (m["billNo"] ?? "").toString()]);
      applyUniversalD1Shield("gst_sessions.json", "GST_DIARY_SESSION", (m) => [(m["id"] ?? "").toString()]);
      sanitizeCloudFile("gst_sessions.json", (m) => [(m["id"] ?? "").toString()]);

      // 5. Delta Merge Cloud Data into Memory
      bool hasChanges = DeltaMergeEngine.processCloudData(ph, cloudFiles, localRegistry, localHashes);

      // Final post-merge tombstone sweep so deleted records cannot slip past cloud snapshots
      final int postMergePreSweep = _countCoreRecords(ph);
      TombstoneEngine.purgeDeletedRecordsWithRegistry(ph, localRegistry);
      TombstoneEngine.purgeDeletedRecords(ph, localTombstones, localRegistry);
      final bool postMergePurged = _countCoreRecords(ph) != postMergePreSweep;

      hasChanges = hasChanges || preMergePurged || postMergePurged || d1AnyMutated;

      if (hasChanges) {
        // Harvest any missing products from transactions (#PH-REV-737)
        ProductIntegrityService.harvestProductsFromAllTransactions(
          medicines: ph.medicines,
          sales: ph.sales,
          purchases: ph.purchases,
          saleChallans: ph.saleChallans,
          purchaseChallans: ph.purchaseChallans,
          storeToken: storeToken,
          onMedicineSaved: (m) => ph.saveOrUpdateMedicine(m, triggerCloudSync: false),
        );
        for (final m in ph.medicines) {
          MasterCascadeService.cascadeProductUpdate(
            updatedMed: m,
            sales: ph.sales,
            purchases: ph.purchases,
            saleChallans: ph.saleChallans,
            purchaseChallans: ph.purchaseChallans,
            saleReturns: ph.saleReturns,
            purchaseReturns: ph.purchaseReturns,
          );
        }
        for (final p in ph.parties) {
          MasterCascadeService.cascadePartyUpdate(
            updatedParty: p,
            sales: ph.sales,
            purchases: ph.purchases,
            saleChallans: ph.saleChallans,
            purchaseChallans: ph.purchaseChallans,
            saleReturns: ph.saleReturns,
            purchaseReturns: ph.purchaseReturns,
            vouchers: ph.vouchers,
          );
        }
        // Rebuild stock & batches
        InventoryLogicCenter.rebuildAllInventory(
          medicines: ph.medicines,
          batchHistory: ph.batchHistory,
          purchases: ph.purchases,
          sales: ph.sales,
          saleReturns: ph.saleReturns,
          purchaseReturns: ph.purchaseReturns,
          saleChallans: ph.saleChallans,
          purchaseChallans: ph.purchaseChallans,
        );

        // Save directly to local disk files
        Future _w(String n, List data) async =>
            await File('$workingDir/$n').writeAsString(jsonEncode(data.map((e) => e.toMap()).toList()));

        await _w('meds.json', ph.medicines);
        await _w('parts.json', ph.parties);
        await _w('comps.json', ph.companies);
        await _w('salts.json', ph.salts);
        await _w('routs.json', ph.routes);
        await _w('shortage.json', ph.shortages);
        await _w('sales.json', ph.sales);
        await _w('purc.json', ph.purchases);
        await _w('vouc.json', ph.vouchers);
        await _w('s_challan.json', ph.saleChallans);
        await _w('p_challan.json', ph.purchaseChallans);
        await _w('s_return.json', ph.saleReturns);
        await _w('p_return.json', ph.purchaseReturns);
        await _w('gst_sessions.json', ph.gstDiarySessions);
        await File('$workingDir/bats.json').writeAsString(
          jsonEncode(ph.batchHistory.map((k, v) => MapEntry(k, v.map((b) => b.toMap()).toList()))),
        );
        await File('$workingDir/config.json').writeAsString(
          jsonEncode(ph.config.toMap()),
        );

        await TombstoneEngine.saveTombstoneRegistry(companyId, localRegistry);
        await TombstoneEngine.saveLocalTombstones(companyId, localTombstones);
        await SnapshotWatcher.takeSnapshot(ph);
      }

      // 6. Sync non-active FYs from Cloud Vault & D1 cross-FY edge events AFTER active FY disk files are up-to-date,
      // so any back-FY cascade into ph.currentFY is strictly authoritative and never overwritten by stale cloud snapshots!
      final bool vaultMutated = await MultiFyCloudVault.syncVaultYearsToLocalDisk(
        ph: ph,
        cloudData: cloudData,
        localTombstones: localTombstones,
        localRegistry: localRegistry,
      );
      bool crossEdgeMutated = false;
      if (fetchedEdgeEvents.isNotEmpty) {
        crossEdgeMutated = await MultiFyCloudVault.applyCrossFyEdgeEventsToLocalDisk(
          ph: ph,
          edgeEvents: fetchedEdgeEvents,
        );
      }
      if (vaultMutated || crossEdgeMutated) {
        await SnapshotWatcher.takeSnapshot(ph);
      }

      if (hasChanges || vaultMutated || crossEdgeMutated) {
        ph.notifyListeners();
        debugPrint("⚡ [FastPullEngine] Successfully pulled & merged latest cloud records!");
        return true;
      }
      return false;
    } catch (e) {
      debugPrint("⚠ [FastPullEngine] Pull error: $e");
      return false;
    } finally {
      // Lock ownership managed cleanly by pullAndMerge outer loop
    }
  }
}
