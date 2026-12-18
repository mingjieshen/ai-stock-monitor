import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:fast_gbk/fast_gbk.dart';

import '../../../core/utils/symbol_resolver.dart';
import '../domain/quote.dart';

/// Client for Tencent Finance real-time quotes (`qt.gtimg.cn`) and daily
/// K-line data (`web.ifzq.gtimg.cn`).
///
/// The quote endpoint returns GBK-encoded bytes and must be decoded with
/// `fast_gbk`; decoding as UTF-8 would corrupt Chinese security names.
class TencentQuoteClient {
  TencentQuoteClient({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  static const String _quoteBaseUrl = 'https://qt.gtimg.cn/q=';
  static const String _klineBaseUrl =
      'https://web.ifzq.gtimg.cn/appstock/app/fqkline/get';

  static final RegExp _lineHeader = RegExp(
    r'v_([a-z]{2})(\d{6})',
    caseSensitive: false,
  );

  static const int _fieldName = 1;
  static const int _fieldTime = 30;
  static const int _fieldChangePercent = 32;
  static const int _fieldHigh = 33;
  static const int _fieldLow = 34;

  /// Instrument type field (`ETF`, `GP-A`, `GP-A-CYB`, ...).
  static const int _fieldInstrumentType = 61;

  /// IOPV premium/discount rate field.
  ///
  /// The implementation plan lists index 77; this was verified against both
  /// the sample line in tests (`-0.04`) and a live `qt.gtimg.cn` ETF response
  /// (index 77 holds the premium rate, index 78 the IOPV value itself, and
  /// index 61 holds the `ETF` instrument type).
  static const int _fieldIopvPremiumRate = 77;

  /// Fetches a single quote for [rawOrFullSymbol] (bare 6-digit code or
  /// market-prefixed symbol). Returns `null` for invalid symbols or on error.
  Future<StockQuote?> fetchQuote(String rawOrFullSymbol) async {
    final fullSymbol = SymbolResolver.resolveFullSymbol(rawOrFullSymbol);
    if (fullSymbol == null) {
      return null;
    }
    final quotes = await fetchBatchQuotes(<String>[fullSymbol]);
    return quotes[fullSymbol];
  }

  /// Fetches quotes for multiple symbols in a single request.
  ///
  /// Each entry may be a bare 6-digit code or a market-prefixed symbol.
  /// Unresolvable entries are ignored. The returned map is keyed by the
  /// normalized full symbol (e.g. `sh518880`). Network or decoding failures
  /// yield an empty map rather than throwing.
  Future<Map<String, StockQuote>> fetchBatchQuotes(List<String> symbols) async {
    final resolved = <String>{};
    for (final symbol in symbols) {
      final fullSymbol = SymbolResolver.resolveFullSymbol(symbol);
      if (fullSymbol != null) {
        resolved.add(fullSymbol);
      }
    }
    if (resolved.isEmpty) {
      return <String, StockQuote>{};
    }

    try {
      final response = await _dio.get<List<int>>(
        '$_quoteBaseUrl${resolved.join(',')}',
        options: Options(responseType: ResponseType.bytes),
      );
      final bytes = response.data;
      if (bytes == null || bytes.isEmpty) {
        return <String, StockQuote>{};
      }

      final text = gbk.decode(bytes);
      final quotes = <String, StockQuote>{};
      for (final line in const LineSplitter().convert(text)) {
        final quote = parseSingleQuoteLine(line);
        if (quote != null) {
          quotes[quote.fullSymbol] = quote;
        }
      }
      return quotes;
    } catch (_) {
      return <String, StockQuote>{};
    }
  }

  /// Fetches the latest daily bars for [fullSymbol] and summarizes them.
  ///
  /// Returns `null` when the response is missing, malformed, or a network
  /// error occurs; this method never throws.
  Future<KlineSummary?> fetch30DayKlineSummary(String fullSymbol) async {
    final resolved = SymbolResolver.resolveFullSymbol(fullSymbol);
    if (resolved == null) {
      return null;
    }

    try {
      final response = await _dio.get<dynamic>(
        '$_klineBaseUrl?param=$resolved,day,,,30,qfq',
      );
      final data = response.data;
      if (data is Map) {
        return parseKlineJson(Map<String, dynamic>.from(data), resolved);
      }
      if (data is String && data.isNotEmpty) {
        final decoded = jsonDecode(data);
        if (decoded is Map) {
          return parseKlineJson(Map<String, dynamic>.from(decoded), resolved);
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Parses a raw Tencent quote line such as:
  /// `v_sh518880="1~黄金ETF华安~518880~7.600~7.557~...";`
  ///
  /// Returns `null` when the line is not a recognizable Tencent quote line.
  /// Numeric fields never produce `NaN` or `Infinity`.
  static StockQuote? parseSingleQuoteLine(String rawLine) {
    final line = rawLine.trim();
    final headerMatch = _lineHeader.firstMatch(line);
    if (headerMatch == null) {
      return null;
    }
    final prefix = headerMatch.group(1)!.toLowerCase();
    final code = headerMatch.group(2)!;

    final payloadStart = line.indexOf('="');
    final payloadEnd = line.lastIndexOf('"');
    if (payloadStart < 0 || payloadEnd <= payloadStart + 2) {
      return null;
    }
    final payload = line.substring(payloadStart + 2, payloadEnd);
    if (payload.isEmpty) {
      return null;
    }

    final fields = payload.split('~');
    if (fields.length < 5) {
      return null;
    }

    final name = fields[_fieldName].trim();
    final prevClose = _parseNumberOrZero(_fieldAt(fields, 4));
    var currentPrice = _parseNumberOrZero(_fieldAt(fields, 3));
    var changePercent = _parseNumberOrZero(
      _fieldAt(fields, _fieldChangePercent),
    );

    // Pre-market / suspended feeds report a 0 price. Fall back to the
    // previous close and neutral change so downstream math never divides by
    // zero or propagates NaN.
    if (currentPrice <= 0 && prevClose > 0) {
      currentPrice = prevClose;
      changePercent = 0.0;
    }

    double? iopvPremiumRate;
    final instrumentType = _fieldAt(
      fields,
      _fieldInstrumentType,
    ).trim().toUpperCase();
    if (instrumentType == 'ETF' && fields.length > _fieldIopvPremiumRate) {
      iopvPremiumRate = _parseNumberOrNull(fields[_fieldIopvPremiumRate]);
    }

    return StockQuote(
      fullSymbol: '$prefix$code',
      code: code,
      name: name,
      currentPrice: currentPrice,
      prevClose: prevClose,
      openPrice: _parseNumberOrZero(_fieldAt(fields, 5)),
      highPrice: _parseNumberOrZero(_fieldAt(fields, _fieldHigh)),
      lowPrice: _parseNumberOrZero(_fieldAt(fields, _fieldLow)),
      changePercent: changePercent,
      iopvPremiumRate: iopvPremiumRate,
      updatedAt: _parseUpdatedAt(_fieldAt(fields, _fieldTime)),
    );
  }

  /// Parses the JSON payload of the K-line endpoint for [fullSymbol].
  ///
  /// Reads `data[fullSymbol].qfqday` (falling back to `day`), where each row
  /// is `[date, open, close, high, low, volume, ...]`. Returns `null` when the
  /// structure is missing or contains no usable rows; never throws.
  static KlineSummary? parseKlineJson(
    Map<String, dynamic> json,
    String fullSymbol,
  ) {
    final data = json['data'];
    if (data is! Map) {
      return null;
    }
    final stockData = data[fullSymbol];
    if (stockData is! Map) {
      return null;
    }

    Object? rawRows = stockData['qfqday'];
    if (rawRows is! List) {
      rawRows = stockData['day'];
    }
    if (rawRows is! List || rawRows.isEmpty) {
      return null;
    }

    final highs = <double>[];
    final lows = <double>[];
    final closes = <double>[];
    for (final row in rawRows) {
      if (row is! List || row.length < 5) {
        continue;
      }
      final close = _parseJsonNumber(row[2]);
      final high = _parseJsonNumber(row[3]);
      final low = _parseJsonNumber(row[4]);
      if (close == null || high == null || low == null) {
        continue;
      }
      closes.add(close);
      highs.add(high);
      lows.add(low);
    }
    if (closes.isEmpty) {
      return null;
    }

    var high30d = highs.first;
    var low30d = lows.first;
    for (var i = 1; i < highs.length; i++) {
      if (highs[i] > high30d) {
        high30d = highs[i];
      }
      if (lows[i] < low30d) {
        low30d = lows[i];
      }
    }

    final window = closes.length > 20
        ? closes.sublist(closes.length - 20)
        : closes;
    var sum = 0.0;
    for (final close in window) {
      sum += close;
    }
    final ma20 = sum / window.length;

    return KlineSummary(
      high30d: high30d,
      low30d: low30d,
      ma20: ma20,
      recentCloses: closes,
    );
  }

  static String _fieldAt(List<String> fields, int index) {
    if (index < 0 || index >= fields.length) {
      return '';
    }
    return fields[index];
  }

  /// Parses [raw] as a finite double, returning `0.0` when invalid.
  static double _parseNumberOrZero(String raw) {
    final parsed = double.tryParse(raw.trim());
    if (parsed == null || !parsed.isFinite) {
      return 0.0;
    }
    return parsed;
  }

  /// Parses [raw] as a finite double, returning `null` when invalid.
  static double? _parseNumberOrNull(String raw) {
    final parsed = double.tryParse(raw.trim());
    if (parsed == null || !parsed.isFinite) {
      return null;
    }
    return parsed;
  }

  /// Parses a JSON number or numeric string, returning `null` when invalid.
  static double? _parseJsonNumber(Object? raw) {
    double? parsed;
    if (raw is num) {
      parsed = raw.toDouble();
    } else if (raw is String) {
      parsed = double.tryParse(raw.trim());
    }
    if (parsed == null || !parsed.isFinite) {
      return null;
    }
    return parsed;
  }

  /// Parses a `yyyyMMddHHmmss` timestamp, falling back to now on failure.
  static DateTime _parseUpdatedAt(String raw) {
    final value = raw.trim();
    final match = RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})$')
        .firstMatch(value);
    if (match != null) {
      try {
        final year = int.parse(match.group(1)!);
        final month = int.parse(match.group(2)!);
        final day = int.parse(match.group(3)!);
        final hour = int.parse(match.group(4)!);
        final minute = int.parse(match.group(5)!);
        final second = int.parse(match.group(6)!);
        final parsed = DateTime(year, month, day, hour, minute, second);
        if (parsed.year == year &&
            parsed.month == month &&
            parsed.day == day &&
            parsed.hour == hour &&
            parsed.minute == minute &&
            parsed.second == second) {
          return parsed;
        }
      } catch (_) {
        // Fall through to DateTime.now().
      }
    }
    return DateTime.now();
  }
}
