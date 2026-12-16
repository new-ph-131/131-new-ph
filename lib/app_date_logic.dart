import 'package:intl/intl.dart';

class AppDateLogic {
  // ===========================================================================
  // 1. FINANCIAL YEAR DETECTOR (FOR SETUP & INSTALL)
  // ===========================================================================

  /// Aaj ki system date dekh kar automatic Financial Year (FY) string nikalta hai.
  /// April-March Cycle Logic:
  /// Agar aaj 15 May 2024 hai -> "2024-25"
  /// Agar aaj 10 Feb 2025 hai -> "2024-25"
  static String getCurrentFYString() {
    return getFYForDate(DateTime.now());
  }

  /// Kisi bhi specific DateTime se uska Indian Financial Year ("YYYY-YY") nikalta hai.
  static String getFYForDate(DateTime dt) {
    if (dt.month >= 4) {
      return "${dt.year}-${(dt.year + 1).toString().substring(2)}";
    } else {
      return "${dt.year - 1}-${dt.year.toString().substring(2)}";
    }
  }

  /// Normalizes and sorts a list of Financial Year strings chronologically (e.g. ["2025-26", "2026-27"])
  static List<String> sortFYList(Iterable<String> fys) {
    final cleaned = fys
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty && e.contains("-"))
        .toSet()
        .toList();
    cleaned.sort((a, b) {
      int ya = int.tryParse(a.split("-").first) ?? 0;
      int yb = int.tryParse(b.split("-").first) ?? 0;
      if (ya < 2000 && ya > 0) ya += 2000;
      if (yb < 2000 && yb > 0) yb += 2000;
      return ya.compareTo(yb);
    });
    return cleaned;
  }

  // ===========================================================================
  // 2. BOUNDARY LOGIC (FOR CALENDAR LOCKING)
  // ===========================================================================

  /// Kisi bhi FY String (jaise "2024-25") ka Start Date (1st April) nikalna.
  static DateTime getFYStart(String fy) {
    try {
      List<String> parts = fy.split('-');
      int startYear = int.parse(parts[0]);
      if (startYear < 2000) startYear += 2000;
      return DateTime(startYear, 4, 1);
    } catch (e) {
      return DateTime(DateTime.now().year, 4, 1);
    }
  }

  /// Kisi bhi FY String ka End Date (31st March) nikalna.
  static DateTime getFYEnd(String fy) {
    try {
      List<String> parts = fy.split('-');
      int startYear = int.parse(parts[0]);
      if (startYear < 2000) startYear += 2000;
      return DateTime(startYear + 1, 3, 31, 23, 59, 59);
    } catch (e) {
      return DateTime(DateTime.now().year + 1, 3, 31, 23, 59, 59);
    }
  }

  // ===========================================================================
  // 3. SYSTEM ADMIN LOGIC (FOR YEAR TRANSFER)
  // ===========================================================================

  /// Current FY string se agla Financial Year calculate karna.
  /// Input: "2024-25" -> Output: "2025-26"
  static String getNextFYString(String currentFY) {
    try {
      int startYear = int.parse(currentFY.split('-')[0]);
      if (startYear < 2000) startYear += 2000;
      int nextStart = startYear + 1;
      int nextEnd = startYear + 2;
      return "$nextStart-${nextEnd.toString().substring(2)}";
    } catch (e) {
      return getCurrentFYString();
    }
  }

  // ===========================================================================
  // 4. UI HELPERS (FOR BILLING & DISPLAY)
  // ===========================================================================

  /// Naya bill kholte waqt Smart Date decide karna.
  /// Agar aaj ki date FY ke range mein hai toh 'Today' dikhayega.
  /// Agar user purane saal mein entry kar raha hai toh '31st March' dikhayega.
  static DateTime getSmartDate(String currentFY) {
    DateTime now = DateTime.now();
    DateTime fyStart = getFYStart(currentFY);
    DateTime fyEnd = getFYEnd(currentFY);

    if (now.isAfter(fyStart.subtract(const Duration(seconds: 1))) &&
        now.isBefore(fyEnd.add(const Duration(seconds: 1)))) {
      return now;
    } else if (now.isAfter(fyEnd)) {
      return fyEnd; // Lock to last day of selected FY
    } else {
      return fyStart; // Lock to first day of selected FY
    }
  }

  /// Global Date Formatter: dd/MM/yyyy
  static String format(DateTime date) {
    return DateFormat('dd/MM/yyyy').format(date);
  }

  /// Returns the default full-year (fromDate, toDate) range for Register / Summary views.
  /// Always starts from 1st April of `currentFY` so bills in earlier months of active or back FYs are never hidden!
  static ({DateTime fromDate, DateTime toDate}) getRegisterDateRange(String currentFY) {
    final DateTime fyStart = getFYStart(currentFY);
    final DateTime fyEnd = getFYEnd(currentFY);
    final DateTime now = DateTime.now();
    if (!now.isBefore(fyStart) && !now.isAfter(fyEnd)) {
      return (fromDate: fyStart, toDate: now);
    }
    return (fromDate: fyStart, toDate: fyEnd);
  }

  /// Safety Check: Kya koi date kisi specific FY ke andar hai?
  static bool isValidInFY(DateTime pickedDate, String currentFY) {
    if (currentFY.trim().isEmpty) return true;
    DateTime fyStart = getFYStart(currentFY);
    DateTime fyEnd = getFYEnd(currentFY);
    return !pickedDate.isBefore(fyStart) && !pickedDate.isAfter(fyEnd);
  }

  /// Ensures a transaction date being saved in [activeFy] falls within [activeFy].
  /// If a stale widget state (e.g. DateTime.now() from another FY) passed a date from
  /// another year, aligns it to the active FY smart date.
  static DateTime ensureDateInActiveFy(DateTime candidateDate, String activeFy) {
    final String cleanFy = activeFy.trim();
    if (cleanFy.isEmpty || cleanFy == "default_fy" || !cleanFy.contains('-')) {
      return candidateDate;
    }
    final DateTime fyStart = getFYStart(cleanFy);
    final DateTime fyEnd = getFYEnd(cleanFy);
    final DateTime dOnly = DateTime(candidateDate.year, candidateDate.month, candidateDate.day);
    final DateTime startOnly = DateTime(fyStart.year, fyStart.month, fyStart.day);
    final DateTime endOnly = DateTime(fyEnd.year, fyEnd.month, fyEnd.day);
    if (dOnly.isBefore(startOnly) || dOnly.isAfter(endOnly)) {
      final DateTime smart = getSmartDate(cleanFy);
      return DateTime(
        smart.year,
        smart.month,
        smart.day,
        candidateDate.hour,
        candidateDate.minute,
        candidateDate.second,
      );
    }
    return candidateDate;
  }

  /// Resolves a valid active FY string, falling back to available FYs or current system FY.
  static String resolveActiveFY(String? rawFy, [Iterable<String>? availableFys]) {
    final String clean = (rawFy ?? '').trim();
    if (clean.isNotEmpty && clean != 'default_fy' && clean.contains('-')) {
      return clean;
    }
    if (availableFys != null) {
      final sorted = sortFYList(availableFys);
      if (sorted.isNotEmpty) return sorted.last;
    }
    return getCurrentFYString();
  }

  /// Returns the immediately preceding Financial Year in [availableFys] before [activeFY], if any.
  static String? getPreviousFYString(String activeFY, Iterable<String>? availableFys) {
    if (availableFys == null) return null;
    final String cleanActive = activeFY.trim();
    if (cleanActive.isEmpty || !cleanActive.contains('-')) return null;
    final List<String> sorted = sortFYList([...availableFys, cleanActive]);
    int activeStartYear = int.tryParse(cleanActive.split('-').first) ?? 0;
    if (activeStartYear < 2000 && activeStartYear > 0) activeStartYear += 2000;
    final int idx = sorted.indexWhere((y) {
      int yr = int.tryParse(y.split('-').first) ?? 0;
      if (yr < 2000 && yr > 0) yr += 2000;
      return yr == activeStartYear;
    });
    if (idx > 0) return sorted[idx - 1];
    return null;
  }

  /// Resolves the effective Opening Stock / Opening Balance date (1st April of active FY)
  /// and the previous FY it was brought forward from, replacing legacy 01/01/2000 placeholders.
  static ({DateTime openingDate, String sourceFY, bool isCarriedForward}) resolveOpeningContext({
    required String activeFY,
    Iterable<String>? availableFys,
    String? explicitSourceFY,
    DateTime? explicitOpeningDate,
  }) {
    final String cleanActive = resolveActiveFY(activeFY, availableFys);
    final DateTime fyStart = getFYStart(cleanActive);
    final String? explicitClean = (explicitSourceFY != null && explicitSourceFY.trim().isNotEmpty)
        ? explicitSourceFY.trim()
        : null;
    final String? prevFy = explicitClean ?? getPreviousFYString(cleanActive, availableFys);
    DateTime effectiveDate = fyStart;
    if (explicitOpeningDate != null) {
      effectiveDate = DateTime(
        explicitOpeningDate.year,
        explicitOpeningDate.month,
        explicitOpeningDate.day,
      );
    }
    final bool carried = prevFy != null && prevFy.isNotEmpty;
    return (
      openingDate: effectiveDate,
      sourceFY: prevFy ?? '',
      isCarriedForward: carried,
    );
  }
}
