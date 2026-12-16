import '../outbox/sync_queue_manager.dart';
import '../../models.dart';
import '../../logic/app_settings_model.dart';
import '../../logic/pharoah_numbering_engine.dart';
import '../../web_live_sync/web_pharoah_numbering_engine.dart';
// FILE: lib/sync_core/orchestrator/master_sync_orchestrator.dart
import 'package:flutter/foundation.dart';
import '../d1_sales_ledger_service.dart';
import '../models/sync_envelope.dart';
import '../modules/sales_sync_module.dart';
import '../modules/purchase_sync_module.dart';
import '../modules/sale_challan_sync_module.dart';
import '../modules/purchase_challan_sync_module.dart';
import '../modules/challan_sync_module.dart';
import '../modules/returns_sync_module.dart';
import '../modules/credit_note_sync_module.dart';
import '../modules/debit_note_sync_module.dart';
import '../modules/voucher_sync_module.dart';
import '../modules/party_sync_module.dart';
import '../modules/medicine_sync_module.dart';
import '../modules/batch_sync_module.dart';
import '../modules/company_sync_module.dart';
import '../modules/salt_sync_module.dart';
import '../modules/route_sync_module.dart';
import '../modules/gst_diary_sync_module.dart';
import '../../inventory_logic_center.dart';
import '../../pharoah_manager.dart';
import '../../web_live_sync/pharoah_web_manager.dart';
import '../../web_live_sync/sync_protocol/tombstone_engine.dart';

/// MasterSyncOrchestrator: Combined routing facade merging all domain modules.
/// Complies with Enterprise File Separation Architecture: Sales, Purchases, Challans,
/// Returns, and Vouchers each reside in their own clean, isolated file, and this orchestrator
/// routes and merges them dynamically upon incoming sync batches.
class MasterSyncOrchestrator {
  static final MasterSyncOrchestrator instance = MasterSyncOrchestrator._internal();
  MasterSyncOrchestrator._internal();

  /// Dispatches an individual SyncEnvelope to the appropriate domain module
  static const Set<String> _fyScopedTransactionTypes = {
    'SALE',
    'PURCHASE',
    'CHALLAN',
    'SALE_CHALLAN',
    'PURCHASE_CHALLAN',
    'RETURN',
    'SALE_RETURN',
    'CREDIT_NOTE',
    'PURCHASE_RETURN',
    'DEBIT_NOTE',
    'VOUCHER',
    'GST_DIARY_SESSION',
    'GST_SESSION',
  };

  static DateTime? _extractEnvelopeDate(Map<String, dynamic> data) {
    final raw = data['date'] ?? data['fromDate'] ?? data['billDate'];
    if (raw == null) return null;
    if (raw is DateTime) return raw;
    return DateTime.tryParse(raw.toString());
  }

  static bool dispatchEnvelope({
    required SyncEnvelope envelope,
    PharoahManager? phApp,
    PharoahWebManager? phWeb,
  }) {
    final docType = envelope.documentType.toUpperCase().trim();
    final String targetFy = (phApp != null ? phApp.currentFY : (phWeb != null ? phWeb.financialYear : D1SalesLedgerService.activeFinancialYear)).trim();
    if (_fyScopedTransactionTypes.contains(docType)) {
      final DateTime? envDate = _extractEnvelopeDate(envelope.billData);
      if (!D1SalesLedgerService.doesEventBelongToActiveFY(envelope.billData, envDate, targetFy)) {
        final String status = (envelope.billData['status'] ?? '').toString();
        final bool isDelEnv = envelope.isDeleted == 1 || envelope.action.toUpperCase() == 'DELETE';
        final bool isChallanDoc = docType == 'CHALLAN' || docType == 'SALE_CHALLAN' || docType == 'PURCHASE_CHALLAN';
        final String eventFy = D1SalesLedgerService.extractEventFy(envelope.billData, envDate);

        final String normEventFy = normalizeFyString(eventFy);
        final String normTargetFy = normalizeFyString(targetFy);
        final String cleanSyncId = envelope.syncId.trim();
        final String envBNo = (envelope.billData['billNo'] ?? '').toString().trim().toUpperCase();

        // 🛡️ CRITICAL FY DIRECTION GUARD (#PH-CHALLAN-FY-ISOLATION):
        // Future-FY records (eventFy > targetFy) must NEVER leak into active older FY memory!
        final bool isFutureEvent = normEventFy.isNotEmpty && normTargetFy.isNotEmpty && compareFyStrings(normEventFy, normTargetFy) > 0;

        if (phWeb != null && normEventFy.isNotEmpty && normEventFy != normTargetFy &&
            ((isDelEnv && (docType == 'SALE' || docType == 'PURCHASE' || isChallanDoc)) || isChallanDoc)) {
          final bool vaultChanged = phWeb.applyCrossFyBatchEnvelopeToVault(
            eventFy: eventFy,
            docType: docType,
            envelope: envelope,
          );
          if (!isChallanDoc || isFutureEvent) {
            // 🛡️ Future challans routed directly to vault slice; purge any accidental local copy in active view
            if (isChallanDoc && isFutureEvent && cleanSyncId.isNotEmpty) {
              if (docType == 'PURCHASE_CHALLAN') {
                phWeb.purchaseChallans.removeWhere((c) => c.id.trim() == cleanSyncId);
              } else {
                phWeb.saleChallans.removeWhere((c) => c.id.trim() == cleanSyncId);
              }
            }
            return vaultChanged;
          }
          // Strictly ID-matched for carry-forward active memory fall-through (Old FY -> New FY only)
          final bool existsInActiveWeb = isChallanDoc && (
            docType == 'PURCHASE_CHALLAN'
              ? phWeb.purchaseChallans.any((c) => cleanSyncId.isNotEmpty
                  ? c.id.trim() == cleanSyncId
                  : (normalizeFyString(c.effectiveOriginalFy) == normEventFy && envBNo.isNotEmpty && c.billNo.trim().toUpperCase() == envBNo))
              : phWeb.saleChallans.any((c) => cleanSyncId.isNotEmpty
                  ? c.id.trim() == cleanSyncId
                  : (normalizeFyString(c.effectiveOriginalFy) == normEventFy && envBNo.isNotEmpty && c.billNo.trim().toUpperCase() == envBNo))
          );
          if (!existsInActiveWeb && !isDelEnv && status != 'Pending') {
            return vaultChanged;
          }
        } else {
          if (phApp != null && normEventFy.isNotEmpty && normEventFy != normTargetFy &&
              ((isDelEnv && (docType == 'SALE' || docType == 'PURCHASE' || isChallanDoc)) || isChallanDoc)) {
            Future(() => phApp.applyCrossFyChallanOrBillDeleteToDisk(
              eventFy: eventFy,
              docType: docType,
              envelope: envelope,
            ));
            if (!isChallanDoc || isFutureEvent) {
              if (isChallanDoc && isFutureEvent && cleanSyncId.isNotEmpty) {
                if (docType == 'PURCHASE_CHALLAN') {
                  phApp.purchaseChallans.removeWhere((c) => c.id.trim() == cleanSyncId);
                } else {
                  phApp.saleChallans.removeWhere((c) => c.id.trim() == cleanSyncId);
                }
              }
              return false;
            }
          }
          final bool isPendingChallan = isChallanDoc && status == 'Pending';
          final bool isDeletedChallan = isChallanDoc && isDelEnv;
          final bool existsInActiveApp = phApp != null && isChallanDoc && (
            docType == 'PURCHASE_CHALLAN'
              ? phApp.purchaseChallans.any((c) => cleanSyncId.isNotEmpty
                  ? c.id.trim() == cleanSyncId
                  : (normalizeFyString(c.effectiveOriginalFy) == normEventFy && envBNo.isNotEmpty && c.billNo.trim().toUpperCase() == envBNo))
              : phApp.saleChallans.any((c) => cleanSyncId.isNotEmpty
                  ? c.id.trim() == cleanSyncId
                  : (normalizeFyString(c.effectiveOriginalFy) == normEventFy && envBNo.isNotEmpty && c.billNo.trim().toUpperCase() == envBNo))
          );
          if (!isPendingChallan && !isDeletedChallan && !existsInActiveApp) {
            return false;
          }
        }
      }
    }
    bool mutated = false;

    if (phApp != null) {
      switch (docType) {
        case 'SALE':
          final sBill = envelope.billData;
          final String sBNo = (sBill['billNo'] ?? '').toString().trim().toUpperCase();
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPermanentlyDeleted(envelope.syncId, sBNo, "", targetFy);
            if (phApp.activeCompany != null) {
              TombstoneEngine.recordBatchTombstones(phApp.activeCompany!.id, [envelope.syncId, if (sBNo.isNotEmpty) sBNo]);
            }
            // 🔄 Cross-Platform Revert: linked challans back to Pending
            final List<dynamic> combinedLinked = <dynamic>[
              if (sBill['linkedChallanIds'] is List) ...(sBill['linkedChallanIds'] as List),
            ];
            final List<dynamic> combinedItems = <dynamic>[
              if (sBill['items'] is List) ...(sBill['items'] as List),
            ];
            String billPartyId = (sBill['partyId'] ?? '').toString().trim();
            try {
              final loc = phApp.sales.firstWhere((s) => s.id == envelope.syncId || (sBNo.isNotEmpty && s.billNo.trim().toUpperCase() == sBNo));
              if (billPartyId.isEmpty && loc.partyId.trim().isNotEmpty) billPartyId = loc.partyId.trim();
              combinedLinked.addAll(loc.linkedChallanIds);
              combinedItems.addAll(loc.items);
            } catch (_) {}
            final links = ChallanLinkMatcher.extractLinks(
              linkedChallanIds: combinedLinked,
              items: combinedItems,
            );
            if (links.explicitIds.isNotEmpty || links.legacyNos.isNotEmpty) {
              bool revMut = false;
              for (var c in phApp.saleChallans) {
                if (ChallanLinkMatcher.matchesSaleChallan(
                  c,
                  explicitIds: links.explicitIds,
                  legacyNos: links.legacyNos,
                  billPartyId: billPartyId,
                  billFy: targetFy,
                )) {
                  if (c.status != 'Pending') {
                    c.status = 'Pending';
                    c.clearBilledMeta();
                    c.version += 1;
                    c.updatedAt = envelope.updatedAt > 0 ? envelope.updatedAt : DateTime.now().millisecondsSinceEpoch;
                    D1SalesLedgerService.unmarkPermanentlyDeleted(c.id, c.billNo, "", targetFy);
                    if (phApp.activeCompany != null) {
                      TombstoneEngine.unmarkTombstoneWithTimestamp(phApp.activeCompany!.id, id: c.id, secondaryKey: c.billNo, fy: targetFy);
                    }
                    phApp.propagateChallanStatusAcrossDiskFolders(
                      challanId: c.id,
                      newStatus: 'Pending',
                      isPurchase: false,
                      customVersion: c.version,
                      customUpdatedAt: c.updatedAt,
                      clearBilledMeta: true,
                    );
                    revMut = true;
                  }
                }
              }
              if (revMut) {
                phApp.save(triggerCloudSync: false);
                phApp.notifyListeners();
                if (targetFy.isNotEmpty) {
                  Future(() => phApp.cascadePendingChallansOnlyFromBackYear(targetFy));
                }
              }
            }
          } else {
            D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, sBNo, "", targetFy);
            if (phApp.activeCompany != null) {
              TombstoneEngine.unmarkTombstoneWithTimestamp(phApp.activeCompany!.id, id: envelope.syncId, secondaryKey: sBNo);
            }
            final links = ChallanLinkMatcher.extractLinks(
              linkedChallanIds: sBill['linkedChallanIds'] is List ? (sBill['linkedChallanIds'] as List) : const [],
              items: sBill['items'] is List ? (sBill['items'] as List) : const [],
            );
            final String billPartyId = (sBill['partyId'] ?? '').toString().trim();
            if (links.explicitIds.isNotEmpty || links.legacyNos.isNotEmpty) {
              bool cMutated = false;
              for (var c in phApp.saleChallans) {
                if (ChallanLinkMatcher.matchesSaleChallan(
                  c,
                  explicitIds: links.explicitIds,
                  legacyNos: links.legacyNos,
                  billPartyId: billPartyId,
                  billFy: targetFy,
                )) {
                  if (c.status != 'Billed' || c.billedInvoiceNo.isEmpty) {
                    c.markBilled(
                      invoiceFy: targetFy,
                      invoiceId: envelope.syncId,
                      invoiceNo: sBNo,
                      invoiceDate: _extractEnvelopeDate(sBill),
                    );
                    c.version = envelope.version > c.version ? envelope.version : c.version + 1;
                    c.updatedAt = envelope.updatedAt > 0 ? envelope.updatedAt : DateTime.now().millisecondsSinceEpoch;
                    phApp.propagateChallanStatusAcrossDiskFolders(
                      challanId: c.id,
                      newStatus: 'Billed',
                      isPurchase: false,
                      customVersion: c.version,
                      customUpdatedAt: c.updatedAt,
                      billedInFy: targetFy,
                      billedInvoiceId: envelope.syncId,
                      billedInvoiceNo: sBNo,
                      billedDate: _extractEnvelopeDate(sBill)?.toIso8601String(),
                    );
                    cMutated = true;
                  }
                }
              }
              if (cMutated) {
                phApp.save(triggerCloudSync: false);
                phApp.notifyListeners();
              }
            }
          }
          mutated = SalesSyncModule.mergeIncomingSaleEnvelope(phApp.sales, envelope);
          break;
        case 'PURCHASE':
          final billData = envelope.billData;
          final String bNo = (billData['billNo'] ?? '').toString().trim();
          final String pId = (billData['partyId'] ?? '').toString().trim().toUpperCase();
          final String iNo = (billData['internalNo'] ?? '').toString().trim().toUpperCase();
          final String comp2 = (pId.isNotEmpty && bNo.isNotEmpty) ? "${pId}_$bNo" : "";
          final String comp3 = (pId.isNotEmpty && bNo.isNotEmpty && iNo.isNotEmpty) ? "${pId}_${bNo}_$iNo" : "";
          final String comp2Upper = comp2.isNotEmpty ? comp2.toUpperCase() : "";
          final String comp3Upper = comp3.isNotEmpty ? comp3.toUpperCase() : "";
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPurchasePermanentlyDeleted(
              envelope.syncId,
              pId,
              bNo,
              iNo,
              targetFy,
              envelope.updatedAt > 0 ? envelope.updatedAt : null,
            );
            if (phApp.activeCompany != null) {
              final delKeys = [
                envelope.syncId,
                if (iNo.isNotEmpty) iNo,
                if (comp2.isNotEmpty) comp2,
                if (comp3.isNotEmpty) comp3,
                if (comp2Upper.isNotEmpty && comp2Upper != comp2) comp2Upper,
                if (comp3Upper.isNotEmpty && comp3Upper != comp3) comp3Upper,
              ];
              TombstoneEngine.recordBatchTombstones(
                phApp.activeCompany!.id,
                delKeys,
                timestamp: envelope.updatedAt > 0 ? envelope.updatedAt : null,
                fy: targetFy,
              );
            }
            // 🔄 Cross-Platform Revert: linked purchase challans back to Pending
            final List<dynamic> combinedLinked = <dynamic>[
              if (billData['linkedChallanIds'] is List) ...(billData['linkedChallanIds'] as List),
            ];
            final List<dynamic> combinedItems = <dynamic>[
              if (billData['items'] is List) ...(billData['items'] as List),
            ];
            String billPartyId = (billData['partyId'] ?? '').toString().trim();
            try {
              final loc = phApp.purchases.firstWhere((p) => p.id == envelope.syncId || (iNo.isNotEmpty && p.internalNo.trim().toUpperCase() == iNo));
              if (billPartyId.isEmpty && loc.partyId.trim().isNotEmpty) billPartyId = loc.partyId.trim();
              combinedLinked.addAll(loc.linkedChallanIds);
              combinedItems.addAll(loc.items);
            } catch (_) {}
            final links = ChallanLinkMatcher.extractLinks(
              linkedChallanIds: combinedLinked,
              items: combinedItems,
            );
            if (links.explicitIds.isNotEmpty || links.legacyNos.isNotEmpty) {
              bool revMut = false;
              for (var c in phApp.purchaseChallans) {
                if (ChallanLinkMatcher.matchesPurchaseChallan(
                  c,
                  explicitIds: links.explicitIds,
                  legacyNos: links.legacyNos,
                  billPartyId: billPartyId,
                  billFy: targetFy,
                )) {
                  if (c.status != 'Pending') {
                    c.status = 'Pending';
                    c.clearBilledMeta();
                    c.version += 1;
                    c.updatedAt = envelope.updatedAt > 0 ? envelope.updatedAt : DateTime.now().millisecondsSinceEpoch;
                    D1SalesLedgerService.unmarkPermanentlyDeleted(c.id, c.billNo, c.internalNo, targetFy);
                    D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(c.id, c.partyId, c.billNo, c.internalNo, targetFy);
                    if (phApp.activeCompany != null) {
                      TombstoneEngine.unmarkTombstoneWithTimestamp(phApp.activeCompany!.id, id: c.id, secondaryKey: c.internalNo, fy: targetFy);
                    }
                    phApp.propagateChallanStatusAcrossDiskFolders(
                      challanId: c.id,
                      newStatus: 'Pending',
                      isPurchase: true,
                      customVersion: c.version,
                      customUpdatedAt: c.updatedAt,
                      clearBilledMeta: true,
                    );
                    revMut = true;
                  }
                }
              }
              if (revMut) {
                phApp.save(triggerCloudSync: false);
                phApp.notifyListeners();
                if (targetFy.isNotEmpty) {
                  Future(() => phApp.cascadePendingChallansOnlyFromBackYear(targetFy));
                }
              }
            }
          } else {
            final bool isFreshInsert = envelope.action.toUpperCase() == 'INSERT';
            if (D1SalesLedgerService.isPurchaseIdDeleted(envelope.syncId, targetFy)) {
              break;
            }
            final int secDelTs = D1SalesLedgerService.getPurchaseSecondaryDeleteTimestamp(pId, bNo, iNo, targetFy);
            if (!isFreshInsert && secDelTs > 0 && envelope.updatedAt > 0 && envelope.updatedAt <= secDelTs) {
              break;
            }
            int knownVer = D1SalesLedgerService.getPurchaseIdKnownVersion(envelope.syncId, targetFy);
            int localUpd = 0;
            for (final p in phApp.purchases) {
              if (p.id == envelope.syncId || (!isFreshInsert && iNo.isNotEmpty && p.internalNo.trim().toUpperCase() == iNo)) {
                if (p.version > knownVer) knownVer = p.version;
                if (p.updatedAt > localUpd) localUpd = p.updatedAt;
              }
            }
            if (knownVer >= 99999 || (envelope.version < knownVer && (envelope.updatedAt == 0 || envelope.updatedAt < localUpd))) {
              break;
            }
            D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(envelope.syncId, pId, bNo, iNo, targetFy);
            if (phApp.activeCompany != null) {
              final cid = phApp.activeCompany!.id;
              final int uTs = envelope.updatedAt > 0 ? envelope.updatedAt : DateTime.now().millisecondsSinceEpoch;
              TombstoneEngine.unmarkTombstoneWithTimestamp(
                cid,
                id: envelope.syncId,
                secondaryKey: comp3.isNotEmpty ? comp3 : comp2,
                fy: targetFy,
                timestamp: uTs,
              );
              if (iNo.isNotEmpty) TombstoneEngine.unmarkTombstoneWithTimestamp(cid, id: iNo, fy: targetFy, timestamp: uTs);
              if (comp2.isNotEmpty) TombstoneEngine.unmarkTombstoneWithTimestamp(cid, id: comp2, fy: targetFy, timestamp: uTs);
              if (comp2Upper.isNotEmpty && comp2Upper != comp2) TombstoneEngine.unmarkTombstoneWithTimestamp(cid, id: comp2Upper, fy: targetFy, timestamp: uTs);
              if (comp3Upper.isNotEmpty && comp3Upper != comp3) TombstoneEngine.unmarkTombstoneWithTimestamp(cid, id: comp3Upper, fy: targetFy, timestamp: uTs);
            }
            final links = ChallanLinkMatcher.extractLinks(
              linkedChallanIds: billData['linkedChallanIds'] is List ? (billData['linkedChallanIds'] as List) : const [],
              items: billData['items'] is List ? (billData['items'] as List) : const [],
            );
            if (links.explicitIds.isNotEmpty || links.legacyNos.isNotEmpty) {
              bool cMutated = false;
              for (var c in phApp.purchaseChallans) {
                if (ChallanLinkMatcher.matchesPurchaseChallan(
                  c,
                  explicitIds: links.explicitIds,
                  legacyNos: links.legacyNos,
                  billPartyId: (billData['partyId'] ?? '').toString().trim(),
                  billFy: targetFy,
                )) {
                  if (c.status != 'Billed' || c.billedInvoiceNo.isEmpty) {
                    c.markBilled(
                      invoiceFy: targetFy,
                      invoiceId: envelope.syncId,
                      invoiceNo: bNo.isNotEmpty ? bNo : iNo,
                      invoiceDate: _extractEnvelopeDate(billData),
                    );
                    c.version = envelope.version > c.version ? envelope.version : c.version + 1;
                    c.updatedAt = envelope.updatedAt > 0 ? envelope.updatedAt : DateTime.now().millisecondsSinceEpoch;
                    phApp.propagateChallanStatusAcrossDiskFolders(
                      challanId: c.id,
                      newStatus: 'Billed',
                      isPurchase: true,
                      customVersion: c.version,
                      customUpdatedAt: c.updatedAt,
                      billedInFy: targetFy,
                      billedInvoiceId: envelope.syncId,
                      billedInvoiceNo: bNo.isNotEmpty ? bNo : iNo,
                      billedDate: _extractEnvelopeDate(billData)?.toIso8601String(),
                    );
                    cMutated = true;
                  }
                }
              }
              if (cMutated) {
                phApp.save(triggerCloudSync: false);
                phApp.notifyListeners();
              }
            }
          }
          mutated = PurchaseSyncModule.mergeIncomingPurchaseEnvelope(phApp.purchases, envelope, fy: targetFy);
          break;
        case 'CHALLAN':
        case 'SALE_CHALLAN':
          final bNo = (envelope.billData['billNo'] ?? '').toString().trim().toUpperCase();
          final int envTs = envelope.updatedAt > 0 ? envelope.updatedAt : DateTime.now().millisecondsSinceEpoch;
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markSaleChallanPermanentlyDeleted(envelope.syncId, bNo, targetFy, envTs);
            if (phApp.activeCompany != null) {
              TombstoneEngine.recordBatchTombstones(
                phApp.activeCompany!.id,
                [envelope.syncId, if (bNo.isNotEmpty) bNo],
                timestamp: envTs,
                fy: targetFy,
              );
            }
          } else {
            final bool isFreshInsert = envelope.action.toUpperCase() == 'INSERT';
            if (D1SalesLedgerService.isSaleChallanIdDeleted(envelope.syncId, targetFy)) {
              break;
            }
            final int secDelTs = D1SalesLedgerService.getSaleChallanSecondaryDeleteTimestamp(bNo, targetFy);
            if (!isFreshInsert && secDelTs > 0 && envelope.updatedAt > 0 && envelope.updatedAt <= secDelTs) {
              break;
            }
            int knownVer = D1SalesLedgerService.getSaleChallanIdKnownVersion(envelope.syncId, targetFy);
            int localUpd = 0;
            for (final c in phApp.saleChallans) {
              if (c.id == envelope.syncId) {
                if (c.version > knownVer) knownVer = c.version;
                if (c.updatedAt > localUpd) localUpd = c.updatedAt;
              }
            }
            if (knownVer >= 99999 || (envelope.version < knownVer && (envelope.updatedAt == 0 || envelope.updatedAt < localUpd))) {
              break;
            }
            D1SalesLedgerService.unmarkSaleChallanPermanentlyDeleted(envelope.syncId, bNo, targetFy);
            if (phApp.activeCompany != null) {
              TombstoneEngine.unmarkTombstoneWithTimestamp(
                phApp.activeCompany!.id,
                id: envelope.syncId,
                secondaryKey: bNo,
                fy: targetFy,
                timestamp: envTs,
              );
            }
          }
          mutated = SaleChallanSyncModule.mergeIncomingSaleChallanEnvelope(phApp.saleChallans, envelope);
          if (mutated && (envelope.billData['status'] ?? '').toString() == 'Billed') {
            phApp.propagateChallanStatusAcrossDiskFolders(
              challanId: envelope.syncId,
              newStatus: 'Billed',
              isPurchase: false,
              customVersion: envelope.version,
              customUpdatedAt: envelope.updatedAt,
            );
          }
          final bool scHwmAuditMut = D1SalesLedgerService.applyEdgeHwmAndAuditFromEvents(
            currentConfig: phApp.config,
            edgeEvents: [
              {
                'seq': 0,
                'bill_id': envelope.syncId,
                'action': envelope.action,
                'sale_data': envelope.billData,
              }
            ],
            companyID: phApp.activeCompany?.id ?? '',
            recordFloor: AppConfig.computeChallanRecordFloor(
              companyID: phApp.activeCompany?.id ?? '',
              saleChallans: phApp.saleChallans,
              purchaseChallans: phApp.purchaseChallans,
              targetFy: phApp.currentFY,
            ),
            targetLogs: phApp.logs,
          );
          if (scHwmAuditMut) {
            PharoahNumberingEngine.absorbChallanHwmState(
              hwm: phApp.config.challanHwm,
              meta: phApp.config.challanHwmMeta,
              companyScopes: [if ((phApp.activeCompany?.id ?? '').trim().isNotEmpty) phApp.activeCompany!.id.trim()],
            );
          }
          if (mutated || scHwmAuditMut) {
            phApp.save(triggerCloudSync: false);
            phApp.notifyListeners();
          }
          break;
        case 'PURCHASE_CHALLAN':
          final pBill = envelope.billData;
          final iNo = (pBill['internalNo'] ?? '').toString().trim().toUpperCase();
          final bNo = (pBill['billNo'] ?? '').toString().trim();
          final pId = (pBill['partyId'] ?? '').toString().trim().toUpperCase();
          final comp2 = (pId.isNotEmpty && bNo.isNotEmpty) ? "${pId}_$bNo" : "";
          final comp3 = (pId.isNotEmpty && bNo.isNotEmpty && iNo.isNotEmpty) ? "${pId}_${bNo}_$iNo" : "";
          final comp2Upper = comp2.isNotEmpty ? comp2.toUpperCase() : "";
          final comp3Upper = comp3.isNotEmpty ? comp3.toUpperCase() : "";
          final int envTs = envelope.updatedAt > 0 ? envelope.updatedAt : DateTime.now().millisecondsSinceEpoch;
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPurchasePermanentlyDeleted(
              envelope.syncId,
              pId,
              bNo,
              iNo,
              targetFy,
              envTs,
            );
            if (phApp.activeCompany != null) {
              TombstoneEngine.recordBatchTombstones(
                phApp.activeCompany!.id,
                [
                  envelope.syncId,
                  if (iNo.isNotEmpty) iNo,
                  if (comp2.isNotEmpty) comp2,
                  if (comp3.isNotEmpty) comp3,
                  if (comp2Upper.isNotEmpty && comp2Upper != comp2) comp2Upper,
                  if (comp3Upper.isNotEmpty && comp3Upper != comp3) comp3Upper,
                ],
                timestamp: envTs,
                fy: targetFy,
              );
            }
          } else {
            final bool isFreshInsert = envelope.action.toUpperCase() == 'INSERT';
            if (D1SalesLedgerService.isPurchaseIdDeleted(envelope.syncId, targetFy)) {
              break;
            }
            final int secDelTs = D1SalesLedgerService.getPurchaseSecondaryDeleteTimestamp(pId, bNo, iNo, targetFy);
            if (!isFreshInsert && secDelTs > 0 && envelope.updatedAt > 0 && envelope.updatedAt <= secDelTs) {
              break;
            }
            int knownVer = D1SalesLedgerService.getPurchaseIdKnownVersion(envelope.syncId, targetFy);
            int localUpd = 0;
            for (final c in phApp.purchaseChallans) {
              if (c.id == envelope.syncId) {
                if (c.version > knownVer) knownVer = c.version;
                if (c.updatedAt > localUpd) localUpd = c.updatedAt;
              }
            }
            if (knownVer >= 99999 || (envelope.version < knownVer && (envelope.updatedAt == 0 || envelope.updatedAt < localUpd))) {
              break;
            }
            D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(envelope.syncId, pId, bNo, iNo, targetFy);
            D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, bNo, iNo, targetFy);
            if (phApp.activeCompany != null) {
              final cid = phApp.activeCompany!.id;
              TombstoneEngine.unmarkTombstoneWithTimestamp(
                cid,
                id: envelope.syncId,
                secondaryKey: comp3.isNotEmpty ? comp3 : comp2,
                fy: targetFy,
                timestamp: envTs,
              );
              if (iNo.isNotEmpty) TombstoneEngine.unmarkTombstoneWithTimestamp(cid, id: iNo, fy: targetFy, timestamp: envTs);
              if (comp2.isNotEmpty) TombstoneEngine.unmarkTombstoneWithTimestamp(cid, id: comp2, fy: targetFy, timestamp: envTs);
              if (comp2Upper.isNotEmpty && comp2Upper != comp2) TombstoneEngine.unmarkTombstoneWithTimestamp(cid, id: comp2Upper, fy: targetFy, timestamp: envTs);
              if (comp3Upper.isNotEmpty && comp3Upper != comp3) TombstoneEngine.unmarkTombstoneWithTimestamp(cid, id: comp3Upper, fy: targetFy, timestamp: envTs);
              if (bNo.isNotEmpty) TombstoneEngine.unmarkTombstoneWithTimestamp(cid, id: bNo, fy: targetFy, timestamp: envTs);
            }
          }
          mutated = PurchaseChallanSyncModule.mergeIncomingPurchaseChallanEnvelope(phApp.purchaseChallans, envelope);
          if (mutated && (envelope.billData['status'] ?? '').toString() == 'Billed') {
            phApp.propagateChallanStatusAcrossDiskFolders(
              challanId: envelope.syncId,
              newStatus: 'Billed',
              isPurchase: true,
              customVersion: envelope.version,
              customUpdatedAt: envelope.updatedAt,
            );
          }
          final bool pcHwmAuditMut = D1SalesLedgerService.applyEdgeHwmAndAuditFromEvents(
            currentConfig: phApp.config,
            edgeEvents: [
              {
                'seq': 0,
                'bill_id': envelope.syncId,
                'action': envelope.action,
                'sale_data': envelope.billData,
              }
            ],
            companyID: phApp.activeCompany?.id ?? '',
            recordFloor: AppConfig.computeChallanRecordFloor(
              companyID: phApp.activeCompany?.id ?? '',
              saleChallans: phApp.saleChallans,
              purchaseChallans: phApp.purchaseChallans,
              targetFy: phApp.currentFY,
            ),
            targetLogs: phApp.logs,
          );
          if (pcHwmAuditMut) {
            PharoahNumberingEngine.absorbChallanHwmState(
              hwm: phApp.config.challanHwm,
              meta: phApp.config.challanHwmMeta,
              companyScopes: [if ((phApp.activeCompany?.id ?? '').trim().isNotEmpty) phApp.activeCompany!.id.trim()],
            );
          }
          if (mutated || pcHwmAuditMut) {
            phApp.save(triggerCloudSync: false);
            phApp.notifyListeners();
          }
          break;
        case 'SALE_RETURN':
        case 'CREDIT_NOTE':
          final bNo = (envelope.billData['billNo'] ?? '').toString().trim().toUpperCase();
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPermanentlyDeleted(envelope.syncId, bNo, "", targetFy);
            if (phApp.activeCompany != null) {
              TombstoneEngine.recordBatchTombstones(phApp.activeCompany!.id, [envelope.syncId, if (bNo.isNotEmpty) bNo]);
            }
          } else {
            D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, bNo, "", targetFy);
            if (phApp.activeCompany != null) {
              TombstoneEngine.unmarkTombstoneWithTimestamp(phApp.activeCompany!.id, id: envelope.syncId, secondaryKey: bNo);
            }
          }
          mutated = CreditNoteSyncModule.mergeIncomingCreditNoteEnvelope(phApp.saleReturns, envelope);
          break;
        case 'PURCHASE_RETURN':
        case 'DEBIT_NOTE':
          final bNo = (envelope.billData['billNo'] ?? '').toString().trim().toUpperCase();
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPermanentlyDeleted(envelope.syncId, bNo, "", targetFy);
            if (phApp.activeCompany != null) {
              TombstoneEngine.recordBatchTombstones(phApp.activeCompany!.id, [envelope.syncId, if (bNo.isNotEmpty) bNo]);
            }
          } else {
            D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, bNo, "", targetFy);
            if (phApp.activeCompany != null) {
              TombstoneEngine.unmarkTombstoneWithTimestamp(phApp.activeCompany!.id, id: envelope.syncId, secondaryKey: bNo);
            }
          }
          mutated = DebitNoteSyncModule.mergeIncomingDebitNoteEnvelope(phApp.purchaseReturns, envelope);
          break;
        case 'PARTY':
        case 'PARTY_MASTER':
          mutated = PartySyncModule.mergeIncomingPartyEnvelope(phApp.parties, envelope);
          if (mutated) {
            phApp.save(triggerCloudSync: false);
            phApp.notifyListeners();
          }
          break;
        case 'MEDICINE':
        case 'ITEM':
        case 'PRODUCT':
          mutated = MedicineSyncModule.mergeIncomingMedicineEnvelope(phApp.medicines, envelope);
          if (mutated) {
            phApp.save(triggerCloudSync: false);
            phApp.notifyListeners();
          }
          break;
        case 'VOUCHER':
          final vMap = envelope.billData;
          final String vNo = (vMap['voucherNo'] ?? '').toString().trim().toUpperCase();
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPermanentlyDeleted(envelope.syncId, vNo, "", targetFy);
            if (phApp.activeCompany != null) {
              final List<String> tKeys = [envelope.syncId, if (vNo.isNotEmpty) vNo];
              TombstoneEngine.recordBatchTombstones(phApp.activeCompany!.id, tKeys);
            }
            final int beforeLen = phApp.vouchers.length;
            phApp.vouchers.removeWhere((v) =>
              v.id == envelope.syncId ||
              (vNo.isNotEmpty && v.voucherNo.trim().toUpperCase() == vNo)
            );
            mutated = phApp.vouchers.length != beforeLen;
          } else {
            D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, vNo, "", targetFy);
            if (phApp.activeCompany != null) {
              TombstoneEngine.unmarkTombstoneWithTimestamp(phApp.activeCompany!.id, id: envelope.syncId, secondaryKey: vNo);
            }
            mutated = VoucherSyncModule.mergeIncomingVoucherEnvelope(phApp.vouchers, envelope);
          }
          if (mutated) {
            phApp.save(triggerCloudSync: false);
            phApp.notifyListeners();
          }
          break;
        case 'BATCH':
          final bData = envelope.billData;
          final String medKey = (bData['medKey'] ?? '').toString().trim();
          final dynamic rawBatch = bData['batch'];
          final String rawBNo = (rawBatch is Map ? (rawBatch['batch'] ?? '') : '').toString().trim();
          final String bNo = rawBNo.toUpperCase();
          final String batchExp = (rawBatch is Map ? (rawBatch['exp'] ?? '') : '').toString().trim();
          final double batchMrp = double.tryParse((rawBatch is Map ? rawBatch['mrp'] : 0)?.toString() ?? '0') ?? 0.0;
          final double batchPurRate = double.tryParse((rawBatch is Map ? rawBatch['purchaseRate'] : 0)?.toString() ?? '0') ?? 0.0;
          final String canonicalSyncId = BatchSyncModule.getBatchSyncId(
            medKey,
            rawBNo,
            exp: batchExp,
            mrp: batchMrp,
            purRate: batchPurRate,
          );
          final String batchEnvFy = (bData['fy'] ?? (rawBatch is Map ? rawBatch['fy'] : '') ?? '').toString().trim();
          if (batchEnvFy.isNotEmpty && targetFy.isNotEmpty && batchEnvFy != targetFy &&
              (envelope.isDeleted == 1 || envelope.action == 'DELETE')) {
            break;
          }
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPermanentlyDeleted(envelope.syncId, bNo, medKey, targetFy);
            if (canonicalSyncId != envelope.syncId) {
              D1SalesLedgerService.markPermanentlyDeleted(canonicalSyncId, bNo, medKey, targetFy);
            }
            if (phApp.activeCompany != null) {
              TombstoneEngine.recordBatchTombstones(
                phApp.activeCompany!.id,
                [
                  envelope.syncId,
                  if (canonicalSyncId != envelope.syncId) canonicalSyncId,
                  if (bNo.isNotEmpty) bNo,
                ],
                fy: targetFy,
              );
            }
            if (phApp.batchHistory.containsKey(medKey)) {
              final list = phApp.batchHistory[medKey]!;
              final beforeLen = list.length;
              if (bNo.isNotEmpty) {
                list.removeWhere((b) => b.batch.trim().toUpperCase() == bNo);
              } else {
                final int matchIdx = InventoryLogicCenter.findMatchingBatchIndex(
                  list,
                  batchNo: rawBNo,
                  exp: batchExp,
                  mrp: batchMrp,
                  purRate: batchPurRate,
                  exactEmptyBatchLot: true,
                );
                if (matchIdx != -1) {
                  list.removeAt(matchIdx);
                } else {
                  list.removeWhere((b) =>
                      b.batch.trim().isEmpty &&
                      BatchSyncModule.getBatchSyncId(
                        medKey,
                        b.batch,
                        exp: b.exp,
                        mrp: b.mrp,
                        purRate: b.purRate,
                      ) == envelope.syncId);
                }
              }
              mutated = list.length != beforeLen;
            }
          } else {
            D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, bNo, medKey, targetFy);
            if (canonicalSyncId != envelope.syncId) {
              D1SalesLedgerService.unmarkPermanentlyDeleted(canonicalSyncId, bNo, medKey, targetFy);
            }
            if (phApp.activeCompany != null) {
              TombstoneEngine.unmarkTombstoneWithTimestamp(
                phApp.activeCompany!.id,
                id: envelope.syncId,
                secondaryKey: bNo.isNotEmpty ? bNo : null,
                fy: targetFy,
              );
            }
            mutated = BatchSyncModule.mergeIncomingBatchEnvelope(phApp.batchHistory, envelope);
          }
          if (mutated) {
            InventoryLogicCenter.rebuildAllInventory(
              medicines: phApp.medicines,
              batchHistory: phApp.batchHistory,
              purchases: phApp.purchases,
              sales: phApp.sales,
              saleReturns: phApp.saleReturns,
              purchaseReturns: phApp.purchaseReturns,
              saleChallans: phApp.saleChallans,
              purchaseChallans: phApp.purchaseChallans,
            );
            phApp.save(triggerCloudSync: false);
            phApp.notifyListeners();
          }
          break;
        case 'CONFIG':
        case 'APP_CONFIG':
          final incomingCfg = AppConfig.fromMap(envelope.billData);
          final appFloor = AppConfig.computeChallanRecordFloor(
            companyID: phApp.activeCompany?.id ?? '',
            saleChallans: phApp.saleChallans,
            purchaseChallans: phApp.purchaseChallans,
            targetFy: phApp.currentFY,
          );
          final bool fieldsWin = phApp.config.updatedAt == 0 ||
              incomingCfg.updatedAt >= phApp.config.updatedAt ||
              incomingCfg.version >= phApp.config.version;
          final mergedCfg = AppConfig.mergeAppConfigWithCausalHwm(
            local: phApp.config,
            incoming: incomingCfg,
            recordFloor: appFloor,
            incomingFieldsWin: fieldsWin,
          );
          final bool hwmDiff =
              mergedCfg.challanHwm.toString() != phApp.config.challanHwm.toString() ||
              mergedCfg.challanHwmMeta.length != phApp.config.challanHwmMeta.length ||
              mergedCfg.challanHwmTailMigrated != phApp.config.challanHwmTailMigrated;
          if (fieldsWin || hwmDiff) {
            phApp.config = mergedCfg;
            PharoahNumberingEngine.absorbChallanHwmState(
              hwm: phApp.config.challanHwm,
              meta: phApp.config.challanHwmMeta,
              recordFloor: appFloor,
              companyScopes: [if ((phApp.activeCompany?.id ?? '').trim().isNotEmpty) phApp.activeCompany!.id.trim()],
            );
            mutated = true;
            phApp.save(triggerCloudSync: false);
            phApp.notifyListeners();
          }
          break;
        case 'COMPANY':
          final String cName = (envelope.billData['name'] ?? '').toString().trim().toUpperCase();
          final String cKey = cName.isNotEmpty ? "COMP_${CompanySyncModule.cleanString(cName)}" : "";
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPermanentlyDeleted(envelope.syncId, cKey);
            if (phApp.activeCompany != null) {
              TombstoneEngine.recordBatchTombstones(phApp.activeCompany!.id, [envelope.syncId, if (cKey.isNotEmpty) cKey]);
            }
          } else {
            D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, cKey);
            if (phApp.activeCompany != null) {
              TombstoneEngine.unmarkTombstoneWithTimestamp(phApp.activeCompany!.id, id: envelope.syncId, secondaryKey: cKey);
            }
          }
          mutated = CompanySyncModule.mergeIncomingCompanyEnvelope(
            phApp.companies,
            envelope,
            medicines: phApp.medicines,
            shortages: phApp.shortages,
          );
          if (mutated) {
            phApp.save(triggerCloudSync: false);
            phApp.notifyListeners();
          }
          break;
        case 'SALT':
          final String sName = (envelope.billData['name'] ?? '').toString().trim().toUpperCase();
          final String sKey = sName.isNotEmpty ? "SALT_${SaltSyncModule.cleanString(sName)}" : "";
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPermanentlyDeleted(envelope.syncId, sKey);
            if (phApp.activeCompany != null) {
              TombstoneEngine.recordBatchTombstones(phApp.activeCompany!.id, [envelope.syncId, if (sKey.isNotEmpty) sKey]);
            }
          } else {
            D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, sKey);
            if (phApp.activeCompany != null) {
              TombstoneEngine.unmarkTombstoneWithTimestamp(phApp.activeCompany!.id, id: envelope.syncId, secondaryKey: sKey);
            }
          }
          mutated = SaltSyncModule.mergeIncomingSaltEnvelope(
            phApp.salts,
            envelope,
            medicines: phApp.medicines,
          );
          if (mutated) {
            phApp.save(triggerCloudSync: false);
            phApp.notifyListeners();
          }
          break;
        case 'ROUTE':
          final String rName = (envelope.billData['name'] ?? '').toString().trim().toUpperCase();
          final String rKey = rName.isNotEmpty ? "ROUTE_${RouteSyncModule.cleanString(rName)}" : "";
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPermanentlyDeleted(envelope.syncId, rKey);
            if (phApp.activeCompany != null) {
              TombstoneEngine.recordBatchTombstones(phApp.activeCompany!.id, [envelope.syncId, if (rKey.isNotEmpty) rKey]);
            }
          } else {
            D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, rKey);
            if (phApp.activeCompany != null) {
              TombstoneEngine.unmarkTombstoneWithTimestamp(phApp.activeCompany!.id, id: envelope.syncId, secondaryKey: rKey);
            }
          }
          mutated = RouteSyncModule.mergeIncomingRouteEnvelope(
            phApp.routes,
            envelope,
            parties: phApp.parties,
          );
          if (mutated) {
            phApp.save(triggerCloudSync: false);
            phApp.notifyListeners();
          }
          break;
        case 'GST_DIARY_SESSION':
        case 'GST_SESSION':
          final sId = (envelope.billData['id'] ?? envelope.syncId).toString().trim();
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPermanentlyDeleted(sId, sId);
            if (phApp.activeCompany != null) {
              TombstoneEngine.recordBatchTombstones(phApp.activeCompany!.id, [sId]);
            }
          } else {
            D1SalesLedgerService.unmarkPermanentlyDeleted(sId, sId);
            if (phApp.activeCompany != null) {
              TombstoneEngine.unmarkTombstoneWithTimestamp(phApp.activeCompany!.id, id: sId);
            }
          }
          mutated = GstDiarySyncModule.mergeIncomingSessionEnvelope(phApp.gstDiarySessions, envelope);
          if (mutated) {
            phApp.save(triggerCloudSync: false);
            phApp.notifyListeners();
          }
          break;
        default:
          debugPrint("⚠ [MasterSyncOrchestrator] Unknown document type: $docType");
      }
    }

    if (phWeb != null) {
      switch (docType) {
        case 'SALE':
          final sBill = envelope.billData;
          final String sBNo = (sBill['billNo'] ?? '').toString().trim().toUpperCase();
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            // 🔄 Cross-Platform Revert: Find linked challan IDs BEFORE deleting sale from memory
            final List<dynamic> combinedLinked = <dynamic>[
              if (sBill['linkedChallanIds'] is List) ...(sBill['linkedChallanIds'] as List),
            ];
            final List<dynamic> combinedItems = <dynamic>[
              if (sBill['items'] is List) ...(sBill['items'] as List),
            ];
            String billPartyId = (sBill['partyId'] ?? '').toString().trim();
            try {
              final loc = phWeb.sales.firstWhere((s) => s.id == envelope.syncId || (sBNo.isNotEmpty && s.billNo.trim().toUpperCase() == sBNo));
              if (billPartyId.isEmpty && loc.partyId.trim().isNotEmpty) billPartyId = loc.partyId.trim();
              combinedLinked.addAll(loc.linkedChallanIds);
              combinedItems.addAll(loc.items);
            } catch (_) {}

            D1SalesLedgerService.markPermanentlyDeleted(envelope.syncId, sBNo, "", targetFy);
            phWeb.purgeDeletedIds([envelope.syncId, if (sBNo.isNotEmpty) sBNo]);

            final links = ChallanLinkMatcher.extractLinks(
              linkedChallanIds: combinedLinked,
              items: combinedItems,
            );
            if (links.explicitIds.isNotEmpty || links.legacyNos.isNotEmpty) {
              bool revMut = false;
              for (var c in phWeb.saleChallans) {
                if (ChallanLinkMatcher.matchesSaleChallan(
                  c,
                  explicitIds: links.explicitIds,
                  legacyNos: links.legacyNos,
                  billPartyId: billPartyId,
                  billFy: targetFy,
                )) {
                  if (c.status != 'Pending') {
                    c.status = 'Pending';
                    c.clearBilledMeta();
                    c.version += 1;
                    c.updatedAt = envelope.updatedAt > 0 ? envelope.updatedAt : DateTime.now().millisecondsSinceEpoch;
                    phWeb.unmarkDeletedId(c.id, referenceNo: c.billNo, fy: targetFy);
                    D1SalesLedgerService.unmarkPermanentlyDeleted(c.id, c.billNo, "", targetFy);
                    phWeb.propagateChallanStatusAcrossVault(
                      challanId: c.id,
                      newStatus: 'Pending',
                      isPurchase: false,
                      customVersion: c.version,
                      customUpdatedAt: c.updatedAt,
                      clearBilledMeta: true,
                    );
                    revMut = true;
                  }
                }
              }
              if (revMut) {
                phWeb.notifyListeners();
              }
            }
          } else {
            D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, sBNo, "", targetFy);
            phWeb.unmarkDeletedId(envelope.syncId, referenceNo: sBNo);
            final links = ChallanLinkMatcher.extractLinks(
              linkedChallanIds: sBill['linkedChallanIds'] is List ? (sBill['linkedChallanIds'] as List) : const [],
              items: sBill['items'] is List ? (sBill['items'] as List) : const [],
            );
            final String billPartyId = (sBill['partyId'] ?? '').toString().trim();
            if (links.explicitIds.isNotEmpty || links.legacyNos.isNotEmpty) {
              bool cMutated = false;
              for (var c in phWeb.saleChallans) {
                if (ChallanLinkMatcher.matchesSaleChallan(
                  c,
                  explicitIds: links.explicitIds,
                  legacyNos: links.legacyNos,
                  billPartyId: billPartyId,
                  billFy: targetFy,
                )) {
                  if (c.status != 'Billed' || c.billedInvoiceNo.isEmpty) {
                    c.markBilled(
                      invoiceFy: targetFy,
                      invoiceId: envelope.syncId,
                      invoiceNo: sBNo,
                      invoiceDate: _extractEnvelopeDate(sBill),
                    );
                    c.version = envelope.version > c.version ? envelope.version : c.version + 1;
                    c.updatedAt = envelope.updatedAt > 0 ? envelope.updatedAt : DateTime.now().millisecondsSinceEpoch;
                    phWeb.propagateChallanStatusAcrossVault(
                      challanId: c.id,
                      newStatus: 'Billed',
                      isPurchase: false,
                      customVersion: c.version,
                      customUpdatedAt: c.updatedAt,
                      billedInFy: targetFy,
                      billedInvoiceId: envelope.syncId,
                      billedInvoiceNo: sBNo,
                      billedDate: _extractEnvelopeDate(sBill)?.toIso8601String(),
                    );
                    cMutated = true;
                  }
                }
              }
              if (cMutated) {
                phWeb.notifyListeners();
              }
            }
          }
          mutated = SalesSyncModule.mergeIncomingSaleEnvelope(phWeb.sales, envelope);
          break;
        case 'PURCHASE':
          final billData = envelope.billData;
          final String bNo = (billData['billNo'] ?? '').toString().trim();
          final String pId = (billData['partyId'] ?? '').toString().trim().toUpperCase();
          final String iNo = (billData['internalNo'] ?? '').toString().trim().toUpperCase();
          final String comp2 = (pId.isNotEmpty && bNo.isNotEmpty) ? "${pId}_$bNo" : "";
          final String comp3 = (pId.isNotEmpty && bNo.isNotEmpty && iNo.isNotEmpty) ? "${pId}_${bNo}_$iNo" : "";
          final String comp2Upper = comp2.isNotEmpty ? comp2.toUpperCase() : "";
          final String comp3Upper = comp3.isNotEmpty ? comp3.toUpperCase() : "";
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            // 🔄 Cross-Platform Revert: extract linked challans BEFORE purgeDeletedIds removes loc from phWeb.purchases!
            final List<dynamic> combinedLinked = <dynamic>[
              if (billData['linkedChallanIds'] is List) ...(billData['linkedChallanIds'] as List),
            ];
            final List<dynamic> combinedItems = <dynamic>[
              if (billData['items'] is List) ...(billData['items'] as List),
            ];
            String billPartyId = (billData['partyId'] ?? '').toString().trim();
            try {
              final loc = phWeb.purchases.firstWhere((p) => p.id == envelope.syncId || (iNo.isNotEmpty && p.internalNo.trim().toUpperCase() == iNo));
              if (billPartyId.isEmpty && loc.partyId.trim().isNotEmpty) billPartyId = loc.partyId.trim();
              combinedLinked.addAll(loc.linkedChallanIds);
              combinedItems.addAll(loc.items);
            } catch (_) {}
            D1SalesLedgerService.markPurchasePermanentlyDeleted(envelope.syncId, pId, bNo, iNo, targetFy);
            final List<String> delList = [
              envelope.syncId,
              if (iNo.isNotEmpty) iNo,
              if (comp2.isNotEmpty) comp2,
              if (comp3.isNotEmpty) comp3,
              if (comp2Upper.isNotEmpty && comp2Upper != comp2) comp2Upper,
              if (comp3Upper.isNotEmpty && comp3Upper != comp3) comp3Upper,
            ];
            phWeb.purgeDeletedIds(delList);
            final links = ChallanLinkMatcher.extractLinks(
              linkedChallanIds: combinedLinked,
              items: combinedItems,
            );
            if (links.explicitIds.isNotEmpty || links.legacyNos.isNotEmpty) {
              bool revMut = false;
              for (var c in phWeb.purchaseChallans) {
                if (ChallanLinkMatcher.matchesPurchaseChallan(
                  c,
                  explicitIds: links.explicitIds,
                  legacyNos: links.legacyNos,
                  billPartyId: billPartyId,
                  billFy: targetFy,
                )) {
                  if (c.status != 'Pending') {
                    c.status = 'Pending';
                    c.clearBilledMeta();
                    c.version += 1;
                    c.updatedAt = envelope.updatedAt > 0 ? envelope.updatedAt : DateTime.now().millisecondsSinceEpoch;
                    phWeb.unmarkDeletedId(c.id, referenceNo: c.internalNo, fy: targetFy);
                    final c3 = PurchaseChallanSyncModule.makeCompositeKey(c.partyId, c.billNo, c.internalNo);
                    if (c3.isNotEmpty) phWeb.unmarkDeletedId(c3, preserveCase: true, fy: targetFy);
                    D1SalesLedgerService.unmarkPermanentlyDeleted(c.id, c.billNo, c.internalNo, targetFy);
                    D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(c.id, c.partyId, c.billNo, c.internalNo, targetFy);
                    phWeb.propagateChallanStatusAcrossVault(
                      challanId: c.id,
                      newStatus: 'Pending',
                      isPurchase: true,
                      customVersion: c.version,
                      customUpdatedAt: c.updatedAt,
                      clearBilledMeta: true,
                    );
                    revMut = true;
                  }
                }
              }
              if (revMut) {
                phWeb.notifyListeners();
              }
            }
          } else {
            final bool isFreshInsert = envelope.action.toUpperCase() == 'INSERT';
            if (D1SalesLedgerService.isPurchaseIdDeleted(envelope.syncId, targetFy)) {
              break;
            }
            final int secDelTs = D1SalesLedgerService.getPurchaseSecondaryDeleteTimestamp(pId, bNo, iNo, targetFy);
            if (!isFreshInsert && secDelTs > 0 && envelope.updatedAt > 0 && envelope.updatedAt <= secDelTs) {
              break;
            }
            int knownVer = D1SalesLedgerService.getPurchaseIdKnownVersion(envelope.syncId, targetFy);
            int localUpd = 0;
            for (final p in phWeb.purchases) {
              if (p.id == envelope.syncId || (!isFreshInsert && iNo.isNotEmpty && p.internalNo.trim().toUpperCase() == iNo)) {
                if (p.version > knownVer) knownVer = p.version;
                if (p.updatedAt > localUpd) localUpd = p.updatedAt;
              }
            }
            if (knownVer >= 99999 || (envelope.version < knownVer && (envelope.updatedAt == 0 || envelope.updatedAt < localUpd))) {
              break;
            }
            D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(envelope.syncId, pId, bNo, iNo, targetFy);
            phWeb.unmarkDeletedId(envelope.syncId, referenceNo: iNo.isNotEmpty ? iNo : null, fy: targetFy);
            if (comp2.isNotEmpty) phWeb.unmarkDeletedId(comp2, preserveCase: true, fy: targetFy);
            if (comp3.isNotEmpty) phWeb.unmarkDeletedId(comp3, preserveCase: true, fy: targetFy);
            if (comp2Upper.isNotEmpty && comp2Upper != comp2) phWeb.unmarkDeletedId(comp2Upper, preserveCase: true, fy: targetFy);
            if (comp3Upper.isNotEmpty && comp3Upper != comp3) phWeb.unmarkDeletedId(comp3Upper, preserveCase: true, fy: targetFy);
            final links = ChallanLinkMatcher.extractLinks(
              linkedChallanIds: billData['linkedChallanIds'] is List ? (billData['linkedChallanIds'] as List) : const [],
              items: billData['items'] is List ? (billData['items'] as List) : const [],
            );
            if (links.explicitIds.isNotEmpty || links.legacyNos.isNotEmpty) {
              bool cMutated = false;
              for (var c in phWeb.purchaseChallans) {
                if (ChallanLinkMatcher.matchesPurchaseChallan(
                  c,
                  explicitIds: links.explicitIds,
                  legacyNos: links.legacyNos,
                  billPartyId: (billData['partyId'] ?? '').toString().trim(),
                  billFy: targetFy,
                )) {
                  if (c.status != 'Billed' || c.billedInvoiceNo.isEmpty) {
                    c.markBilled(
                      invoiceFy: targetFy,
                      invoiceId: envelope.syncId,
                      invoiceNo: bNo.isNotEmpty ? bNo : iNo,
                      invoiceDate: _extractEnvelopeDate(billData),
                    );
                    c.version = envelope.version > c.version ? envelope.version : c.version + 1;
                    c.updatedAt = envelope.updatedAt > 0 ? envelope.updatedAt : DateTime.now().millisecondsSinceEpoch;
                    phWeb.propagateChallanStatusAcrossVault(
                      challanId: c.id,
                      newStatus: 'Billed',
                      isPurchase: true,
                      customVersion: c.version,
                      customUpdatedAt: c.updatedAt,
                      billedInFy: targetFy,
                      billedInvoiceId: envelope.syncId,
                      billedInvoiceNo: bNo.isNotEmpty ? bNo : iNo,
                      billedDate: _extractEnvelopeDate(billData)?.toIso8601String(),
                    );
                    cMutated = true;
                  }
                }
              }
              if (cMutated) {
                phWeb.notifyListeners();
              }
            }
          }
          mutated = PurchaseSyncModule.mergeIncomingPurchaseEnvelope(phWeb.purchases, envelope, fy: targetFy);
          break;
        case 'CHALLAN':
        case 'SALE_CHALLAN':
          final bNo = (envelope.billData['billNo'] ?? '').toString().trim().toUpperCase();
          final int envTs = envelope.updatedAt > 0 ? envelope.updatedAt : DateTime.now().millisecondsSinceEpoch;
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markSaleChallanPermanentlyDeleted(envelope.syncId, bNo, targetFy, envTs);
            final scopedB = bNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(bNo, targetFy) : "";
            phWeb.purgeDeletedIds([envelope.syncId, if (scopedB.isNotEmpty) scopedB, if (bNo.isNotEmpty) bNo]);
          } else {
            final bool isFreshInsert = envelope.action.toUpperCase() == 'INSERT';
            if (D1SalesLedgerService.isSaleChallanIdDeleted(envelope.syncId, targetFy)) {
              break;
            }
            final int secDelTs = D1SalesLedgerService.getSaleChallanSecondaryDeleteTimestamp(bNo, targetFy);
            if (!isFreshInsert && secDelTs > 0 && envelope.updatedAt > 0 && envelope.updatedAt <= secDelTs) {
              break;
            }
            int knownVer = D1SalesLedgerService.getSaleChallanIdKnownVersion(envelope.syncId, targetFy);
            int localUpd = 0;
            for (final c in phWeb.saleChallans) {
              if (c.id == envelope.syncId) {
                if (c.version > knownVer) knownVer = c.version;
                if (c.updatedAt > localUpd) localUpd = c.updatedAt;
              }
            }
            if (knownVer >= 99999 || (envelope.version < knownVer && (envelope.updatedAt == 0 || envelope.updatedAt < localUpd))) {
              break;
            }
            phWeb.unmarkDeletedId(envelope.syncId, referenceNo: bNo, fy: targetFy);
            D1SalesLedgerService.unmarkSaleChallanPermanentlyDeleted(envelope.syncId, bNo, targetFy);
          }
          mutated = SaleChallanSyncModule.mergeIncomingSaleChallanEnvelope(phWeb.saleChallans, envelope);
          if (mutated && (envelope.billData['status'] ?? '').toString() == 'Billed') {
            phWeb.propagateChallanStatusAcrossVault(
              challanId: envelope.syncId,
              newStatus: 'Billed',
              isPurchase: false,
              customVersion: envelope.version,
              customUpdatedAt: envelope.updatedAt,
            );
          }
          final bool webScHwmAuditMut = D1SalesLedgerService.applyEdgeHwmAndAuditFromEvents(
            currentConfig: phWeb.appConfig,
            edgeEvents: [
              {
                'seq': 0,
                'bill_id': envelope.syncId,
                'action': envelope.action,
                'sale_data': envelope.billData,
              }
            ],
            companyID: phWeb.activeStoreToken,
            recordFloor: AppConfig.computeChallanRecordFloor(
              companyID: phWeb.activeStoreToken,
              saleChallans: phWeb.saleChallans,
              purchaseChallans: phWeb.purchaseChallans,
              targetFy: phWeb.financialYear,
            ),
            targetLogs: phWeb.logs,
          );
          if (webScHwmAuditMut) {
            WebPharoahNumberingEngine.absorbChallanHwmState(
              hwm: phWeb.appConfig.challanHwm,
              meta: phWeb.appConfig.challanHwmMeta,
              companyScopes: [phWeb.activeStoreToken, (phWeb.companyProfile['id'] ?? '').toString()],
            );
          }
          if (mutated || webScHwmAuditMut) {
            phWeb.snapshotActiveFyToVault();
            phWeb.notifyListeners();
          }
          break;
        case 'PURCHASE_CHALLAN':
          final pBill = envelope.billData;
          final iNo = (pBill['internalNo'] ?? '').toString().trim().toUpperCase();
          final bNo = (pBill['billNo'] ?? '').toString().trim();
          final pId = (pBill['partyId'] ?? '').toString().trim().toUpperCase();
          final comp2 = (pId.isNotEmpty && bNo.isNotEmpty) ? "${pId}_$bNo" : "";
          final comp3 = (pId.isNotEmpty && bNo.isNotEmpty && iNo.isNotEmpty) ? "${pId}_${bNo}_$iNo" : "";
          final comp2Upper = comp2.isNotEmpty ? comp2.toUpperCase() : "";
          final comp3Upper = comp3.isNotEmpty ? comp3.toUpperCase() : "";
          final int envTs = envelope.updatedAt > 0 ? envelope.updatedAt : DateTime.now().millisecondsSinceEpoch;
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPurchasePermanentlyDeleted(envelope.syncId, pId, bNo, iNo, targetFy, envTs);
            final scopedI = iNo.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(iNo, targetFy) : "";
            final scopedC2 = comp2.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(comp2, targetFy, true) : "";
            final scopedC3 = comp3.isNotEmpty ? D1SalesLedgerService.scopeSecondaryKey(comp3, targetFy, true) : "";
            phWeb.purgeDeletedIds([
              envelope.syncId,
              if (scopedI.isNotEmpty) scopedI,
              if (scopedC2.isNotEmpty) scopedC2,
              if (scopedC3.isNotEmpty) scopedC3,
              if (iNo.isNotEmpty) iNo,
              if (comp2.isNotEmpty) comp2,
              if (comp3.isNotEmpty) comp3,
            ]);
          } else {
            final bool isFreshInsert = envelope.action.toUpperCase() == 'INSERT';
            if (D1SalesLedgerService.isPurchaseIdDeleted(envelope.syncId, targetFy)) {
              break;
            }
            final int secDelTs = D1SalesLedgerService.getPurchaseSecondaryDeleteTimestamp(pId, bNo, iNo, targetFy);
            if (!isFreshInsert && secDelTs > 0 && envelope.updatedAt > 0 && envelope.updatedAt <= secDelTs) {
              break;
            }
            int knownVer = D1SalesLedgerService.getPurchaseIdKnownVersion(envelope.syncId, targetFy);
            int localUpd = 0;
            for (final c in phWeb.purchaseChallans) {
              if (c.id == envelope.syncId) {
                if (c.version > knownVer) knownVer = c.version;
                if (c.updatedAt > localUpd) localUpd = c.updatedAt;
              }
            }
            if (knownVer >= 99999 || (envelope.version < knownVer && (envelope.updatedAt == 0 || envelope.updatedAt < localUpd))) {
              break;
            }
            D1SalesLedgerService.unmarkPurchasePermanentlyDeleted(envelope.syncId, pId, bNo, iNo, targetFy);
            D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, bNo, iNo, targetFy);
            phWeb.unmarkDeletedId(envelope.syncId, referenceNo: iNo, fy: targetFy);
            if (bNo.isNotEmpty) phWeb.unmarkDeletedId(bNo, fy: targetFy);
            if (comp2.isNotEmpty) phWeb.unmarkDeletedId(comp2, preserveCase: true, fy: targetFy);
            if (comp3.isNotEmpty) phWeb.unmarkDeletedId(comp3, preserveCase: true, fy: targetFy);
            if (comp2Upper.isNotEmpty && comp2Upper != comp2) phWeb.unmarkDeletedId(comp2Upper, preserveCase: true, fy: targetFy);
            if (comp3Upper.isNotEmpty && comp3Upper != comp3) phWeb.unmarkDeletedId(comp3Upper, preserveCase: true, fy: targetFy);
          }
          mutated = PurchaseChallanSyncModule.mergeIncomingPurchaseChallanEnvelope(phWeb.purchaseChallans, envelope);
          if (mutated && (envelope.billData['status'] ?? '').toString() == 'Billed') {
            phWeb.propagateChallanStatusAcrossVault(
              challanId: envelope.syncId,
              newStatus: 'Billed',
              isPurchase: true,
              customVersion: envelope.version,
              customUpdatedAt: envelope.updatedAt,
            );
          }
          final bool webPcHwmAuditMut = D1SalesLedgerService.applyEdgeHwmAndAuditFromEvents(
            currentConfig: phWeb.appConfig,
            edgeEvents: [
              {
                'seq': 0,
                'bill_id': envelope.syncId,
                'action': envelope.action,
                'sale_data': envelope.billData,
              }
            ],
            companyID: phWeb.activeStoreToken,
            recordFloor: AppConfig.computeChallanRecordFloor(
              companyID: phWeb.activeStoreToken,
              saleChallans: phWeb.saleChallans,
              purchaseChallans: phWeb.purchaseChallans,
              targetFy: phWeb.financialYear,
            ),
            targetLogs: phWeb.logs,
          );
          if (webPcHwmAuditMut) {
            WebPharoahNumberingEngine.absorbChallanHwmState(
              hwm: phWeb.appConfig.challanHwm,
              meta: phWeb.appConfig.challanHwmMeta,
              companyScopes: [phWeb.activeStoreToken, (phWeb.companyProfile['id'] ?? '').toString()],
            );
          }
          if (mutated || webPcHwmAuditMut) {
            phWeb.snapshotActiveFyToVault();
            phWeb.notifyListeners();
          }
          break;
        case 'SALE_RETURN':
        case 'CREDIT_NOTE':
          final bNo = (envelope.billData['billNo'] ?? '').toString().trim().toUpperCase();
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            phWeb.purgeDeletedIds([envelope.syncId, if (bNo.isNotEmpty) bNo]);
          } else {
            phWeb.unmarkDeletedId(envelope.syncId, referenceNo: bNo);
          }
          mutated = CreditNoteSyncModule.mergeIncomingCreditNoteEnvelope(phWeb.saleReturns, envelope);
          break;
        case 'PURCHASE_RETURN':
        case 'DEBIT_NOTE':
          final bNo = (envelope.billData['billNo'] ?? '').toString().trim().toUpperCase();
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            phWeb.purgeDeletedIds([envelope.syncId, if (bNo.isNotEmpty) bNo]);
          } else {
            phWeb.unmarkDeletedId(envelope.syncId, referenceNo: bNo);
          }
          mutated = DebitNoteSyncModule.mergeIncomingDebitNoteEnvelope(phWeb.purchaseReturns, envelope);
          break;
        case 'PARTY':
        case 'PARTY_MASTER':
          mutated = PartySyncModule.mergeIncomingPartyEnvelope(phWeb.parties, envelope);
          if (mutated) {
            phWeb.notifyListeners();
          }
          break;
        case 'MEDICINE':
        case 'ITEM':
        case 'PRODUCT':
          mutated = MedicineSyncModule.mergeIncomingMedicineEnvelope(phWeb.medicines, envelope);
          if (mutated) {
            phWeb.notifyListeners();
          }
          break;
        case 'VOUCHER':
          final vMap = envelope.billData;
          final String vNo = (vMap['voucherNo'] ?? '').toString().trim().toUpperCase();
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPermanentlyDeleted(envelope.syncId, vNo, "", targetFy);
            phWeb.purgeDeletedIds([envelope.syncId, if (vNo.isNotEmpty) vNo]);
            mutated = true;
          } else {
            D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, vNo, "", targetFy);
            phWeb.unmarkDeletedId(envelope.syncId, referenceNo: vNo);
            mutated = VoucherSyncModule.mergeIncomingVoucherEnvelope(phWeb.vouchers, envelope);
          }
          if (mutated) {
            phWeb.notifyListeners();
          }
          break;
        case 'BATCH':
          final bData = envelope.billData;
          final String medKey = (bData['medKey'] ?? '').toString().trim();
          final dynamic rawBatch = bData['batch'];
          final String rawBNo = (rawBatch is Map ? (rawBatch['batch'] ?? '') : '').toString().trim();
          final String bNo = rawBNo.toUpperCase();
          final String batchExp = (rawBatch is Map ? (rawBatch['exp'] ?? '') : '').toString().trim();
          final double batchMrp = double.tryParse((rawBatch is Map ? rawBatch['mrp'] : 0)?.toString() ?? '0') ?? 0.0;
          final double batchPurRate = double.tryParse((rawBatch is Map ? rawBatch['purchaseRate'] : 0)?.toString() ?? '0') ?? 0.0;
          final String canonicalSyncId = BatchSyncModule.getBatchSyncId(
            medKey,
            rawBNo,
            exp: batchExp,
            mrp: batchMrp,
            purRate: batchPurRate,
          );
          final String batchEnvFy = (bData['fy'] ?? (rawBatch is Map ? rawBatch['fy'] : '') ?? '').toString().trim();
          if (batchEnvFy.isNotEmpty && targetFy.isNotEmpty && batchEnvFy != targetFy &&
              (envelope.isDeleted == 1 || envelope.action == 'DELETE')) {
            break;
          }
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPermanentlyDeleted(envelope.syncId, bNo, medKey, targetFy);
            if (canonicalSyncId != envelope.syncId) {
              D1SalesLedgerService.markPermanentlyDeleted(canonicalSyncId, bNo, medKey, targetFy);
            }
            phWeb.purgeDeletedIds([
              envelope.syncId,
              if (canonicalSyncId != envelope.syncId) canonicalSyncId,
              if (bNo.isNotEmpty) bNo,
            ]);
            if (phWeb.batchHistory.containsKey(medKey)) {
              final list = phWeb.batchHistory[medKey]!;
              final beforeLen = list.length;
              if (bNo.isNotEmpty) {
                list.removeWhere((b) => b.batch.trim().toUpperCase() == bNo);
              } else {
                final int matchIdx = InventoryLogicCenter.findMatchingBatchIndex(
                  list,
                  batchNo: rawBNo,
                  exp: batchExp,
                  mrp: batchMrp,
                  purRate: batchPurRate,
                  exactEmptyBatchLot: true,
                );
                if (matchIdx != -1) {
                  list.removeAt(matchIdx);
                } else {
                  list.removeWhere((b) =>
                      b.batch.trim().isEmpty &&
                      BatchSyncModule.getBatchSyncId(
                        medKey,
                        b.batch,
                        exp: b.exp,
                        mrp: b.mrp,
                        purRate: b.purRate,
                      ) == envelope.syncId);
                }
              }
              mutated = list.length != beforeLen;
            }
          } else {
            D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, bNo, medKey, targetFy);
            if (canonicalSyncId != envelope.syncId) {
              D1SalesLedgerService.unmarkPermanentlyDeleted(canonicalSyncId, bNo, medKey, targetFy);
            }
            phWeb.unmarkDeletedId(envelope.syncId, referenceNo: bNo.isNotEmpty ? bNo : null);
            mutated = BatchSyncModule.mergeIncomingBatchEnvelope(phWeb.batchHistory, envelope);
          }
          if (mutated) {
            phWeb.rebuildInventory();
            phWeb.notifyListeners();
          }
          break;
        case 'CONFIG':
        case 'APP_CONFIG':
          final incomingCfg = AppConfig.fromMap(envelope.billData);
          final webFloor = AppConfig.computeChallanRecordFloor(
            companyID: phWeb.activeStoreToken,
            saleChallans: phWeb.saleChallans,
            purchaseChallans: phWeb.purchaseChallans,
            targetFy: phWeb.financialYear,
          );
          final bool fieldsWin = phWeb.appConfig.updatedAt == 0 ||
              incomingCfg.updatedAt >= phWeb.appConfig.updatedAt ||
              incomingCfg.version >= phWeb.appConfig.version;
          final mergedCfg = AppConfig.mergeAppConfigWithCausalHwm(
            local: phWeb.appConfig,
            incoming: incomingCfg,
            recordFloor: webFloor,
            incomingFieldsWin: fieldsWin,
          );
          final bool hwmDiff =
              mergedCfg.challanHwm.toString() != phWeb.appConfig.challanHwm.toString() ||
              mergedCfg.challanHwmMeta.length != phWeb.appConfig.challanHwmMeta.length ||
              mergedCfg.challanHwmTailMigrated != phWeb.appConfig.challanHwmTailMigrated;
          if (fieldsWin || hwmDiff) {
            phWeb.appConfig = mergedCfg;
            WebPharoahNumberingEngine.absorbChallanHwmState(
              hwm: phWeb.appConfig.challanHwm,
              meta: phWeb.appConfig.challanHwmMeta,
              recordFloor: webFloor,
              companyScopes: [phWeb.activeStoreToken, (phWeb.companyProfile['id'] ?? '').toString()],
            );
            mutated = true;
            phWeb.notifyListeners();
          }
          break;
        case 'COMPANY':
          final String cName = (envelope.billData['name'] ?? '').toString().trim().toUpperCase();
          final String cKey = cName.isNotEmpty ? "COMP_${CompanySyncModule.cleanString(cName)}" : "";
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPermanentlyDeleted(envelope.syncId, cKey);
            phWeb.purgeDeletedIds([envelope.syncId, if (cKey.isNotEmpty) cKey]);
          } else {
            D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, cKey);
            phWeb.unmarkDeletedId(envelope.syncId, referenceNo: cKey);
          }
          mutated = CompanySyncModule.mergeIncomingCompanyEnvelope(
            phWeb.companies,
            envelope,
            medicines: phWeb.medicines,
            shortages: phWeb.shortages,
          );
          if (mutated) {
            phWeb.notifyListeners();
          }
          break;
        case 'SALT':
          final String sName = (envelope.billData['name'] ?? '').toString().trim().toUpperCase();
          final String sKey = sName.isNotEmpty ? "SALT_${SaltSyncModule.cleanString(sName)}" : "";
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPermanentlyDeleted(envelope.syncId, sKey);
            phWeb.purgeDeletedIds([envelope.syncId, if (sKey.isNotEmpty) sKey]);
          } else {
            D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, sKey);
            phWeb.unmarkDeletedId(envelope.syncId, referenceNo: sKey);
          }
          mutated = SaltSyncModule.mergeIncomingSaltEnvelope(
            phWeb.salts,
            envelope,
            medicines: phWeb.medicines,
          );
          if (mutated) {
            phWeb.notifyListeners();
          }
          break;
        case 'ROUTE':
          final String rName = (envelope.billData['name'] ?? '').toString().trim().toUpperCase();
          final String rKey = rName.isNotEmpty ? "ROUTE_${RouteSyncModule.cleanString(rName)}" : "";
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPermanentlyDeleted(envelope.syncId, rKey);
            phWeb.purgeDeletedIds([envelope.syncId, if (rKey.isNotEmpty) rKey]);
          } else {
            D1SalesLedgerService.unmarkPermanentlyDeleted(envelope.syncId, rKey);
            phWeb.unmarkDeletedId(envelope.syncId, referenceNo: rKey);
          }
          mutated = RouteSyncModule.mergeIncomingRouteEnvelope(
            phWeb.routes,
            envelope,
            parties: phWeb.parties,
          );
          if (mutated) {
            phWeb.notifyListeners();
          }
          break;
        case 'GST_DIARY_SESSION':
        case 'GST_SESSION':
          final sId = (envelope.billData['id'] ?? envelope.syncId).toString().trim();
          if (envelope.isDeleted == 1 || envelope.action == 'DELETE') {
            D1SalesLedgerService.markPermanentlyDeleted(sId, sId);
            phWeb.purgeDeletedIds([sId]);
          } else {
            D1SalesLedgerService.unmarkPermanentlyDeleted(sId, sId);
            phWeb.unmarkDeletedId(sId);
          }
          mutated = GstDiarySyncModule.mergeIncomingSessionEnvelope(phWeb.gstDiarySessions, envelope);
          if (mutated) {
            phWeb.notifyListeners();
          }
          break;
        default:
          debugPrint("⚠ [MasterSyncOrchestrator] Unknown document type: $docType");
      }
    }

    return mutated;
  }

  /// Processes a complete JSON Batch payload
  static int dispatchBatchOperations({
    required List<dynamic> operations,
    PharoahManager? phApp,
    PharoahWebManager? phWeb,
  }) {
    if (operations.isEmpty) return 0;
    int appliedCount = 0;
    for (final rawOp in operations) {
      try {
        final Map<String, dynamic> opMap = rawOp is Map<String, dynamic>
            ? rawOp
            : Map<String, dynamic>.from(rawOp as Map);
        final envelope = SyncEnvelope.fromMap(opMap);
        if (envelope.deviceId.trim().isNotEmpty && envelope.deviceId.trim() == SyncQueueManager.deviceId) {
          continue; // Ignore self-echoed batch operation from D1
        }
        final success = dispatchEnvelope(envelope: envelope, phApp: phApp, phWeb: phWeb);
        if (success) appliedCount++;
      } catch (e) {
        debugPrint("⚠ [MasterSyncOrchestrator] Failed to apply operation: $e");
      }
    }

    if (appliedCount > 0) {
      if (phApp != null) {
        InventoryLogicCenter.rebuildAllInventory(
          medicines: phApp.medicines,
          batchHistory: phApp.batchHistory,
          purchases: phApp.purchases,
          sales: phApp.sales,
          saleReturns: phApp.saleReturns,
          purchaseReturns: phApp.purchaseReturns,
          saleChallans: phApp.saleChallans,
          purchaseChallans: phApp.purchaseChallans,
        );
        phApp.save(triggerCloudSync: false);
        phApp.notifyListeners();
      }
      if (phWeb != null) {
        phWeb.rebuildInventory();
        phWeb.snapshotActiveFyToVault();
        phWeb.notifyListeners();
      }
      debugPrint("🚀 [MasterSyncOrchestrator] Applied $appliedCount mutations from JSON batch!");
    }
    return appliedCount;
  }
}
