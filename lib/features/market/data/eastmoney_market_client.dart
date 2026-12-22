import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:fast_gbk/fast_gbk.dart';

import '../../../core/utils/symbol_resolver.dart';
import '../domain/market_models.dart';

/// Client for Eastmoney market-data endpoints (limit pools, dragon-tiger
/// list, advance/decline counts, index money flow, research reports) and the
/// Sina per-stock money flow endpoint.
///
/// Every method never throws: failures degrade to empty results / `null`.
class EastmoneyMarketClient {
  EastmoneyMarketClient({Dio? dio}) : _dio = dio ?? Dio();

  static const String _ztPoolEndpoint =
      'https://push2ex.eastmoney.com/getTopicZTPool';
  static const String _dtPoolEndpoint =
      'https://push2ex.eastmoney.com/getTopicDTPool';
  static const String _zbPoolEndpoint =
      'https://push2ex.eastmoney.com/getTopicZBPool';
  static const String _lhbEndpoint =
      'https://datacenter-web.eastmoney.com/api/data/v1/get';
  static const String _adEndpoint =
      'https://push2.eastmoney.com/api/qt/ulist.np/get';
  static const String _researchEndpoint =
      'https://reportapi.eastmoney.com/report/list';
  static const String _sinaMoneyFlowEndpoint =
      'https://vip.stock.finance.sina.com.cn/quotes_service/api/json_v2.php/'
      'MoneyFlow.ssl_qsfx_zjlrqs';

  static const String _ztUt = '7eea3edcaed734bea9cbfc24409ed989';
  static const Duration _requestTimeout = Duration(seconds: 12);

  static const Map<String, String> _headers = <String, String>{
    'Accept': 'application/json',
    'Referer': 'https://quote.eastmoney.com/',
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
  };

  final Dio _dio;

  /// Fetches the limit-up pool for the given trading date (`yyyyMMdd`).
  Future<LimitPool> fetchLimitUpPool(String date, {int pageSize = 60}) async {
    final payload = await _getPool(_ztPoolEndpoint, date, pageSize);
    return parsePool(payload, date);
  }

  /// Fetches the limit-down pool for the given trading date.
  Future<LimitPool> fetchLimitDownPool(String date, {int pageSize = 40}) async {
    final payload = await _getPool(_dtPoolEndpoint, date, pageSize);
    return parsePool(payload, date);
  }

  /// Fetches the break-board (炸板) pool for the given trading date.
  Future<LimitPool> fetchBreakPool(String date, {int pageSize = 60}) async {
    final payload = await _getPool(_zbPoolEndpoint, date, pageSize);
    return parsePool(payload, date);
  }

  Future<Map<String, dynamic>?> _getPool(
    String endpoint,
    String date,
    int pageSize,
  ) async {
    try {
      final response = await _dio.get<dynamic>(
        endpoint,
        queryParameters: <String, dynamic>{
          'ut': _ztUt,
          'dpt': 'wz.ztzt',
          'Pageindex': 0,
          'pagesize': pageSize,
          'sort': 'fund:asc',
          'date': date,
        },
        options: Options(
          headers: _headers,
          receiveTimeout: _requestTimeout,
        ),
      );
      return _asMap(response.data);
    } catch (_) {
      return null;
    }
  }

  /// Parses a limit-pool JSON payload. Never throws.
  static LimitPool parsePool(Map<String, dynamic>? payload, String date) {
    if (payload == null) {
      return LimitPool(date: date, totalCount: 0, stocks: const []);
    }
    final data = payload['data'];
    if (data is! Map) {
      return LimitPool(date: date, totalCount: 0, stocks: const []);
    }
    final map = Map<String, dynamic>.from(data);
    final totalCount = _intOf(map['tc']) ?? 0;
    final rawPool = map['pool'];
    if (rawPool is! List) {
      return LimitPool(date: date, totalCount: totalCount, stocks: const []);
    }
    final stocks = <LimitPoolStock>[];
    for (final raw in rawPool) {
      if (raw is! Map) {
        continue;
      }
      final item = Map<String, dynamic>.from(raw);
      final code = _stringOf(item['c']);
      final name = _stringOf(item['n']);
      if (code.isEmpty || name.isEmpty) {
        continue;
      }
      stocks.add(
        LimitPoolStock(
          code: code,
          name: name,
          price: _doubleOrZero(item['p']) / 1000,
          changePct: _doubleOrZero(item['zdp']),
          amount: _doubleOrZero(item['amount']),
          turnoverRate: _doubleOrZero(item['hs']),
          floatMarketCap: _doubleOrZero(item['ltsz']),
          sealAmount: _doubleOrZero(item['fund']),
          consecutiveBoards: _intOf(item['lbc']) ?? 0,
          breakCount: _intOf(item['zbc']) ?? 0,
          industry: _stringOf(item['hybk']),
          firstSealTime: _stringOf(item['fbt']),
        ),
      );
    }
    return LimitPool(date: date, totalCount: totalCount, stocks: stocks);
  }

  /// Fetches the latest dragon-tiger list entries (most recent trading day
  /// first, capped at [limit]).
  Future<List<DragonTigerEntry>> fetchDragonTigerLatest({int limit = 30}) async {
    try {
      final response = await _dio.get<dynamic>(
        _lhbEndpoint,
        queryParameters: <String, dynamic>{
          'reportName': 'RPT_DAILYBILLBOARD_DETAILSNEW',
          'columns':
              'SECURITY_CODE,SECURITY_NAME_ABBR,TRADE_DATE,EXPLAIN,'
              'CLOSE_PRICE,CHANGE_RATE,BILLBOARD_NET_AMT,BILLBOARD_BUY_AMT,'
              'BILLBOARD_SELL_AMT,ACCUM_AMOUNT',
          'pageNumber': 1,
          'pageSize': limit,
          'sortColumns': 'TRADE_DATE',
          'sortTypes': -1,
          'source': 'WEB',
          'client': 'WEB',
        },
        options: Options(
          headers: _headers,
          receiveTimeout: _requestTimeout,
        ),
      );
      return parseDragonTigerEntries(response.data);
    } catch (_) {
      return const <DragonTigerEntry>[];
    }
  }

  /// Parses a dragon-tiger list payload. Never throws.
  static List<DragonTigerEntry> parseDragonTigerEntries(dynamic payload) {
    final map = _asMap(payload);
    if (map == null) {
      return const <DragonTigerEntry>[];
    }
    final result = map['result'];
    if (result is! Map) {
      return const <DragonTigerEntry>[];
    }
    final rows = Map<String, dynamic>.from(result)['data'];
    if (rows is! List) {
      return const <DragonTigerEntry>[];
    }
    final entries = <DragonTigerEntry>[];
    for (final raw in rows) {
      if (raw is! Map) {
        continue;
      }
      final item = Map<String, dynamic>.from(raw);
      entries.add(
        DragonTigerEntry(
          code: _stringOf(item['SECURITY_CODE']),
          name: _stringOf(item['SECURITY_NAME_ABBR']),
          tradeDate: (_stringOf(item['TRADE_DATE']).split(' ').first),
          explain: _stringOf(item['EXPLAIN']),
          closePrice: _doubleOrZero(item['CLOSE_PRICE']),
          changeRate: _doubleOrZero(item['CHANGE_RATE']),
          netAmount: _doubleOrZero(item['BILLBOARD_NET_AMT']),
          buyAmount: _doubleOrZero(item['BILLBOARD_BUY_AMT']),
          sellAmount: _doubleOrZero(item['BILLBOARD_SELL_AMT']),
          accumAmount: _doubleOrZero(item['ACCUM_AMOUNT']),
        ),
      );
    }
    return entries;
  }

  /// Fetches advance/decline counts for 上证指数 and 深证成指.
  Future<List<AdvanceDecline>> fetchAdvanceDecline() async {
    try {
      final response = await _dio.get<dynamic>(
        _adEndpoint,
        queryParameters: <String, dynamic>{
          'fltt': 2,
          'secids': '1.000001,0.399001',
          'fields': 'f12,f14,f104,f105,f106',
        },
        options: Options(
          headers: _headers,
          receiveTimeout: _requestTimeout,
        ),
      );
      return parseAdvanceDecline(response.data);
    } catch (_) {
      return const <AdvanceDecline>[];
    }
  }

  /// Parses the advance/decline payload. Never throws.
  static List<AdvanceDecline> parseAdvanceDecline(dynamic payload) {
    final map = _asMap(payload);
    if (map == null) {
      return const <AdvanceDecline>[];
    }
    final data = map['data'];
    if (data is! Map) {
      return const <AdvanceDecline>[];
    }
    final diff = Map<String, dynamic>.from(data)['diff'];
    if (diff is! List) {
      return const <AdvanceDecline>[];
    }
    final results = <AdvanceDecline>[];
    for (final raw in diff) {
      if (raw is! Map) {
        continue;
      }
      final item = Map<String, dynamic>.from(raw);
      final up = _intOf(item['f104']) ?? 0;
      final down = _intOf(item['f105']) ?? 0;
      if (up == 0 && down == 0) {
        continue;
      }
      results.add(
        AdvanceDecline(
          indexName: _indexName(_stringOf(item['f12'])),
          upCount: up,
          downCount: down,
          flatCount: _intOf(item['f106']) ?? 0,
        ),
      );
    }
    return results;
  }

  static String _indexName(String code) {
    switch (code) {
      case '000001':
        return '上证';
      case '399001':
        return '深证';
      default:
        return code;
    }
  }

  /// Fetches main-force money flow for 上证/深证 indices. May degrade to an
  /// empty list (the push2 endpoint is rate-limited aggressively).
  Future<List<IndexMoneyFlow>> fetchIndexMoneyFlow() async {
    try {
      final response = await _dio.get<dynamic>(
        _adEndpoint,
        queryParameters: <String, dynamic>{
          'fltt': 2,
          'secids': '1.000001,0.399001',
          'fields': 'f12,f14,f62,f184',
        },
        options: Options(
          headers: _headers,
          receiveTimeout: _requestTimeout,
        ),
      );
      return parseIndexMoneyFlow(response.data);
    } catch (_) {
      return const <IndexMoneyFlow>[];
    }
  }

  /// Parses the index money-flow payload. Never throws.
  static List<IndexMoneyFlow> parseIndexMoneyFlow(dynamic payload) {
    final map = _asMap(payload);
    if (map == null) {
      return const <IndexMoneyFlow>[];
    }
    final data = map['data'];
    if (data is! Map) {
      return const <IndexMoneyFlow>[];
    }
    final diff = Map<String, dynamic>.from(data)['diff'];
    if (diff is! List) {
      return const <IndexMoneyFlow>[];
    }
    final results = <IndexMoneyFlow>[];
    for (final raw in diff) {
      if (raw is! Map) {
        continue;
      }
      final item = Map<String, dynamic>.from(raw);
      final name = _indexName(_stringOf(item['f12']));
      final inflow = _doubleOf(item['f62']);
      if (inflow == null) {
        continue;
      }
      results.add(
        IndexMoneyFlow(
          indexName: name,
          mainNetInflow: inflow,
          mainNetPct: _doubleOf(item['f184']) ?? 0,
        ),
      );
    }
    return results;
  }

  /// Fetches the latest per-stock money flow from Sina for [rawOrFullSymbol].
  Future<StockMoneyFlow?> fetchStockMoneyFlow(String rawOrFullSymbol) async {
    final fullSymbol = SymbolResolver.resolveFullSymbol(rawOrFullSymbol);
    if (fullSymbol == null) {
      return null;
    }
    try {
      final response = await _dio.get<List<int>>(
        _sinaMoneyFlowEndpoint,
        queryParameters: <String, dynamic>{
          'page': 1,
          'num': 1,
          'sort': 'opendate',
          'asc': 0,
          'daima': fullSymbol,
        },
        options: Options(
          responseType: ResponseType.bytes,
          headers: <String, String>{
            'Referer': 'https://finance.sina.com.cn/',
            'User-Agent': _headers['User-Agent']!,
          },
          receiveTimeout: _requestTimeout,
        ),
      );
      final bytes = response.data;
      if (bytes == null || bytes.isEmpty) {
        return null;
      }
      final text = gbk.decode(bytes).trim();
      if (text.isEmpty || text == 'null' || text == '[]') {
        return null;
      }
      final decoded = jsonDecode(text);
      if (decoded is! List || decoded.isEmpty) {
        return null;
      }
      return parseStockMoneyFlowItem(Map<String, dynamic>.from(decoded.first));
    } catch (_) {
      return null;
    }
  }

  /// Parses one Sina money-flow item. Never throws.
  static StockMoneyFlow? parseStockMoneyFlowItem(Map<String, dynamic> item) {
    final date = _stringOf(item['opendate']);
    if (date.isEmpty) {
      return null;
    }
    return StockMoneyFlow(
      date: date,
      avgPrice: _doubleOrZero(item['trade']),
      changeRatio: _doubleOrZero(item['changeratio']),
      turnoverRate: _doubleOrZero(item['turnover']),
      netAmount: _doubleOrZero(item['netamount']),
      netRatio: _doubleOrZero(item['ratioamount']),
      mainNet: _doubleOrZero(item['r0_net']),
      mainNetRatio: _doubleOrZero(item['r0_ratio']),
      mainDegree: _doubleOrZero(item['r0x_ratio']),
      consecutiveInflowDays: _intOf(item['cnt_r0x_ratio']) ?? 0,
    );
  }

  /// Fetches research reports. With [code] (6-digit), only reports for that
  /// stock are returned; otherwise the latest reports overall.
  Future<List<ResearchReport>> fetchResearchReports({
    String? code,
    String? beginTime,
    String? endTime,
    int pageSize = 20,
  }) async {
    try {
      final response = await _dio.get<dynamic>(
        _researchEndpoint,
        queryParameters: <String, dynamic>{
          'industryCode': '*',
          'pageSize': pageSize,
          'industry': '*',
          'rating': '*',
          'ratingChange': '*',
          'beginTime': beginTime ?? '2020-01-01',
          'endTime': endTime ?? _todayText(),
          'pageNo': 1,
          'fields': '',
          'qType': 0,
          if (code != null && code.isNotEmpty) 'code': code,
        },
        options: Options(
          headers: <String, String>{
            'Referer': 'https://data.eastmoney.com/report/',
            'User-Agent': _headers['User-Agent']!,
          },
          receiveTimeout: _requestTimeout,
        ),
      );
      return parseResearchReports(response.data);
    } catch (_) {
      return const <ResearchReport>[];
    }
  }

  /// Parses a research-report payload. Never throws.
  static List<ResearchReport> parseResearchReports(dynamic payload) {
    final map = _asMap(payload);
    if (map == null) {
      return const <ResearchReport>[];
    }
    final rows = map['data'];
    if (rows is! List) {
      return const <ResearchReport>[];
    }
    final reports = <ResearchReport>[];
    for (final raw in rows) {
      if (raw is! Map) {
        continue;
      }
      final item = Map<String, dynamic>.from(raw);
      final title = _stringOf(item['title']);
      if (title.isEmpty) {
        continue;
      }
      reports.add(
        ResearchReport(
          title: title,
          stockName: _stringOf(item['stockName']),
          stockCode: _stringOf(item['stockCode']),
          orgName: _stringOf(item['orgSName']),
          publishDate: _stringOf(item['publishDate']),
          ratingName: _stringOf(item['emRatingName']),
          researcher: _stringOf(item['researcher']),
          thisYearEps: _stringOf(item['predictThisYearEps']),
          thisYearPe: _stringOf(item['predictThisYearPe']),
          infoCode: _stringOf(item['infoCode']),
        ),
      );
    }
    return reports;
  }

  /// Fetches industry-sector rows (quotes + main-force flow) from the
  /// Eastmoney board list API. [sortByInflow] sorts by main net inflow
  /// (rankings); otherwise by change percentage (heatmap).
  ///
  /// Degrades to an empty list on failure or rate limiting.
  Future<List<SectorFlow>> fetchSectorFlows({
    int pageSize = 100,
    bool sortByInflow = false,
  }) async {
    try {
      final response = await _dio.get<dynamic>(
        'https://push2.eastmoney.com/api/qt/clist/get',
        queryParameters: <String, dynamic>{
          'pn': 1,
          'pz': pageSize,
          'po': 1,
          'np': 1,
          'fltt': 2,
          'invt': 2,
          'fid': sortByInflow ? 'f62' : 'f3',
          'fs': 'm:90+t:2',
          'fields': 'f12,f14,f2,f3,f62,f184',
        },
        options: Options(
          headers: _headers,
          receiveTimeout: _requestTimeout,
        ),
      );
      return parseSectorFlows(response.data);
    } catch (_) {
      return const <SectorFlow>[];
    }
  }

  /// Parses the sector clist payload. Never throws.
  static List<SectorFlow> parseSectorFlows(dynamic payload) {
    final map = _asMap(payload);
    if (map == null) {
      return const <SectorFlow>[];
    }
    final data = map['data'];
    if (data is! Map) {
      return const <SectorFlow>[];
    }
    final diff = Map<String, dynamic>.from(data)['diff'];
    if (diff is! List) {
      return const <SectorFlow>[];
    }
    final flows = <SectorFlow>[];
    for (final raw in diff) {
      if (raw is! Map) {
        continue;
      }
      final item = Map<String, dynamic>.from(raw);
      final name = _stringOf(item['f14']);
      if (name.isEmpty) {
        continue;
      }
      flows.add(
        SectorFlow(
          code: _stringOf(item['f12']),
          name: name,
          indexValue: _doubleOrZero(item['f2']),
          changePct: _doubleOrZero(item['f3']),
          mainNetInflow: _doubleOrZero(item['f62']),
          mainNetPct: _doubleOrZero(item['f184']),
        ),
      );
    }
    return flows;
  }

  /// Fetches the full text of a research report page and extracts the plain
  /// text body. Returns `null` on failure.
  Future<String?> fetchReportContent(String infoCode) async {
    final trimmed = infoCode.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    try {
      final response = await _dio.get<String>(
        'https://data.eastmoney.com/report/zw_stock.jshtml?infocode=$trimmed',
        options: Options(
          headers: <String, String>{
            'Referer': 'https://data.eastmoney.com/report/',
            'User-Agent': _headers['User-Agent']!,
          },
          receiveTimeout: _requestTimeout,
        ),
      );
      final html = response.data;
      if (html == null || html.isEmpty) {
        return null;
      }
      return extractReportText(html);
    } catch (_) {
      return null;
    }
  }

  /// Extracts readable text from a research-report HTML page. Never throws.
  ///
  /// The report body lives in `<div id="ctx-content">`; everything around it
  /// (navigation bars, sidebars, recommendation lists, footer links and the
  /// dynamic "最新宏观研报" tables) is page furniture, not report content, so
  /// the extraction cuts the page down to that region first.
  static String? extractReportText(String html) {
    try {
      var text = html;

      // 1. Keep only the main content container when present.
      final contentStart = text.indexOf('id="ctx-content"');
      if (contentStart >= 0) {
        // Start at the opening `<` of the container tag so the whole tag is
        // stripped later instead of leaking attribute text.
        var start = contentStart;
        final bracket = text.lastIndexOf('<', contentStart);
        if (bracket >= 0 && contentStart - bracket <= 60) {
          start = bracket;
        }
        text = text.substring(start);
        // 2. Cut the trailing noise sections that follow the report body.
        var cut = text.length;
        for (final marker in const <String>[
          'zw_macsearch_table',
          'zw_neweast_table',
          'zw_mutiplestock_table',
          'zw_hotindustry_table',
          'ctx-grid',
          'hisWrap',
          'report-recommend',
        ]) {
          final index = text.indexOf(marker);
          if (index >= 0 && index < cut) {
            cut = index;
          }
        }
        if (cut < text.length) {
          text = text.substring(0, cut);
        }
      }

      text = text.replaceAll(
        RegExp(r'<script[\s\S]*?</script>', caseSensitive: false),
        '',
      );
      text = text.replaceAll(
        RegExp(r'<style[\s\S]*?</style>', caseSensitive: false),
        '',
      );
      text = text.replaceAll(RegExp(r'<[^>]+>'), '\n');
      text = text
          .replaceAll('&nbsp;', ' ')
          .replaceAll('&amp;', '&')
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .replaceAll('&quot;', '"')
          .replaceAll('&#39;', "'");
      final lines = <String>[];
      for (final rawLine in const LineSplitter().convert(text)) {
        final line = rawLine.trim();
        if (line.isEmpty) {
          continue;
        }
        // Defensive: drop obvious navigation/footer leftovers.
        if (_isNoiseLine(line)) {
          continue;
        }
        lines.add(line);
      }
      final joined = lines.join('\n');
      if (joined.trim().isEmpty) {
        return null;
      }
      const maxLength = 20000;
      return joined.length > maxLength
          ? joined.substring(0, maxLength)
          : joined;
    } catch (_) {
      return null;
    }
  }

  /// Navigation/footer fragments that are never report content.
  static bool _isNoiseLine(String line) {
    if (RegExp(
      r'^(点击查看全部|查看全部|更多&gt;&gt;|扫码|关注|下载.*APP|'
      r'www\.eastmoney\.com|东方财富网|返回顶部|免责声明)$',
    ).hasMatch(line)) {
      return true;
    }
    return false;
  }

  static String _todayText() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
  }

  static Map<String, dynamic>? _asMap(dynamic payload) {
    if (payload is Map) {
      try {
        return Map<String, dynamic>.from(payload);
      } catch (_) {
        return null;
      }
    }
    if (payload is String) {
      try {
        final decoded = jsonDecode(payload);
        if (decoded is Map) {
          return Map<String, dynamic>.from(decoded);
        }
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  static String _stringOf(Object? value) {
    if (value is String) {
      return value.trim();
    }
    return '';
  }

  static int? _intOf(Object? value) {
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value.trim());
    }
    return null;
  }

  static double? _doubleOf(Object? value) {
    if (value is num) {
      final parsed = value.toDouble();
      return parsed.isFinite ? parsed : null;
    }
    if (value is String) {
      final parsed = double.tryParse(value.trim());
      return parsed != null && parsed.isFinite ? parsed : null;
    }
    return null;
  }

  static double _doubleOrZero(Object? value) {
    return _doubleOf(value) ?? 0;
  }
}
