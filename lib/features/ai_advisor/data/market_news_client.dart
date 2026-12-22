import 'dart:convert';

import 'package:dio/dio.dart';

import '../../portfolio/domain/holding.dart';

/// One announcement with its publish date, used for subscription push.
class AnnouncementItem {
  const AnnouncementItem({required this.title, required this.noticeDate});

  final String title;

  /// Publish date `yyyy-MM-dd HH:mm:ss`.
  final String noticeDate;
}

/// Fetches daily market news and holding-related announcements from Eastmoney
/// public JSON endpoints.
///
/// Two endpoints are used:
///
/// 1. 7x24 global financial fast news:
///    `GET https://np-listapi.eastmoney.com/comm/web/getFastNewsList`
///    Query: `client=web&biz=web_724&fastColumn=102&sortEnd=&pageSize=50&req_trace=<ms>`
///    Response shape (verified against live responses):
///    ```json
///    {
///      "code": "1",
///      "message": "success",
///      "data": {
///        "fastNewsList": [
///          {
///            "code": "...",
///            "title": "...",
///            "summary": "...",
///            "showTime": "2026-12-18 14:31:12",
///            "stockList": ["1.600519", ...]
///          }
///        ]
///      }
///    }
///    ```
///    `title` is the headline (falling back to `summary` when empty).
///
/// 2. Holding announcements:
///    `GET https://np-anotice-stock.eastmoney.com/api/security/ann`
///    Query: `sr=-1&page_size=5&page_index=1&ann_type=A&client_source=web&stock_list=<6位代码>&f_node=0&s_node=0`
///    Response shape (verified against live responses):
///    ```json
///    {
///      "success": 1,
///      "data": {
///        "list": [
///          {
///            "art_code": "AN...",
///            "title": "贵州茅台:贵州茅台2026年中期权益分派实施公告",
///            "title_ch": "...",
///            "notice_date": "2026-12-12 00:00:00",
///            "codes": [{"stock_code": "600519", "short_name": "贵州茅台"}]
///          }
///        ]
///      }
///    }
///    ```
///    Titles are filtered by the holding name / code keywords so that only
///    relevant announcements are kept.
///
/// Every network or payload failure degrades to an empty list (or skips the
/// failed source); methods never throw.
class MarketNewsClient {
  MarketNewsClient({Dio? dio}) : _dio = dio ?? Dio();

  static const String fastNewsEndpoint =
      'https://np-listapi.eastmoney.com/comm/web/getFastNewsList';
  static const String announcementEndpoint =
      'https://np-anotice-stock.eastmoney.com/api/security/ann';

  /// Maximum number of headlines returned by [fetchLatestNews].
  static const int maxNewsCount = 30;

  static const int _fastNewsPageSize = 50;
  static const int _announcementPageSize = 5;
  static const int _maxAnnouncementsPerHolding = 3;
  static const int _maxAnnouncementCount = 10;
  static const Duration _requestTimeout = Duration(seconds: 10);

  static final RegExp _sixDigitCode = RegExp(r'^\d{6}$');
  static final RegExp _whitespace = RegExp(r'\s+');

  static const Map<String, String> _headers = <String, String>{
    'Accept': 'application/json',
    'Referer': 'https://finance.eastmoney.com/',
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
  };

  final Dio _dio;

  /// Fetches the latest 7x24 fast news headlines plus holding-related
  /// announcement titles.
  ///
  /// Results are merged, deduplicated (keeping first occurrence) and capped at
  /// [maxNewsCount]. Fast news come first while room is reserved for
  /// announcements so they are not crowded out by the 50-item fast news page.
  /// Any network or structure failure yields an empty/partial list and never
  /// throws.
  Future<List<String>> fetchLatestNews(List<Holding> holdings) async {
    try {
      final results = await Future.wait<List<String>>(<Future<List<String>>>[
        _fetchFastNewsTitles(),
        _fetchAnnouncementTitles(holdings),
      ]);
      final fastTitles = results[0];
      final announcementTitles = results[1];

      final merged = <String>[];
      final seen = <String>{};

      bool addTitle(String raw) {
        final title = raw.trim();
        if (title.isEmpty) {
          return false;
        }
        if (!seen.add(title)) {
          return false;
        }
        merged.add(title);
        return true;
      }

      final announcementBudget =
          announcementTitles.length > _maxAnnouncementCount
          ? _maxAnnouncementCount
          : announcementTitles.length;
      final fastBudget = maxNewsCount - announcementBudget;

      for (final title in fastTitles) {
        if (merged.length >= fastBudget) {
          break;
        }
        addTitle(title);
      }

      var addedAnnouncements = 0;
      for (final title in announcementTitles) {
        if (merged.length >= maxNewsCount ||
            addedAnnouncements >= announcementBudget) {
          break;
        }
        if (addTitle(title)) {
          addedAnnouncements++;
        }
      }

      // Backfill any remaining slots (e.g. when announcements duplicated fast
      // news titles) with the rest of the fast news list.
      for (final title in fastTitles) {
        if (merged.length >= maxNewsCount) {
          break;
        }
        addTitle(title);
      }

      return merged;
    } catch (_) {
      return <String>[];
    }
  }

  Future<List<String>> _fetchFastNewsTitles() async {
    try {
      final response = await _dio.get<dynamic>(
        fastNewsEndpoint,
        queryParameters: <String, dynamic>{
          'client': 'web',
          'biz': 'web_724',
          'fastColumn': '102',
          'sortEnd': '',
          'pageSize': '$_fastNewsPageSize',
          'req_trace': DateTime.now().millisecondsSinceEpoch.toString(),
        },
        options: Options(
          sendTimeout: _requestTimeout,
          receiveTimeout: _requestTimeout,
          headers: _headers,
        ),
      );
      return extractFastNewsTitles(response.data);
    } catch (_) {
      return const <String>[];
    }
  }

  Future<List<String>> _fetchAnnouncementTitles(List<Holding> holdings) async {
    try {
      final tasks = <Future<List<String>>>[];
      final seenCodes = <String>{};
      for (final holding in holdings) {
        final code = holding.code.trim();
        if (!_sixDigitCode.hasMatch(code) || !seenCodes.add(code)) {
          continue;
        }
        tasks.add(_fetchAnnouncementTitlesForHolding(holding, code));
      }
      if (tasks.isEmpty) {
        return const <String>[];
      }
      final lists = await Future.wait<List<String>>(tasks);
      final titles = <String>[];
      final seen = <String>{};
      for (final list in lists) {
        for (final title in list) {
          if (seen.add(title)) {
            titles.add(title);
          }
        }
      }
      if (titles.length > _maxAnnouncementCount) {
        return titles.sublist(0, _maxAnnouncementCount);
      }
      return titles;
    } catch (_) {
      return const <String>[];
    }
  }

  Future<List<String>> _fetchAnnouncementTitlesForHolding(
    Holding holding,
    String code,
  ) async {
    try {
      final response = await _dio.get<dynamic>(
        announcementEndpoint,
        queryParameters: <String, dynamic>{
          'sr': '-1',
          'page_size': '$_announcementPageSize',
          'page_index': '1',
          'ann_type': 'A',
          'client_source': 'web',
          'stock_list': code,
          'f_node': '0',
          's_node': '0',
        },
        options: Options(
          sendTimeout: _requestTimeout,
          receiveTimeout: _requestTimeout,
          headers: _headers,
        ),
      );
      final titles = extractAnnouncementTitles(
        response.data,
        name: holding.name,
        code: code,
      );
      if (titles.length > _maxAnnouncementsPerHolding) {
        return titles.sublist(0, _maxAnnouncementsPerHolding);
      }
      return titles;
    } catch (_) {
      return const <String>[];
    }
  }

  /// Extracts fast news headlines from an Eastmoney
  /// `getFastNewsList` payload (decoded map or raw JSON string).
  ///
  /// Accepts `title`, falling back to `summary` when `title` is empty.
  /// Returns an empty list for error payloads or malformed structures; never
  /// throws.
  static List<String> extractFastNewsTitles(dynamic payload) {
    try {
      final map = _decodePayload(payload);
      if (map == null) {
        return const <String>[];
      }
      if (map.containsKey('code') && !_isSuccessValue(map['code'])) {
        return const <String>[];
      }
      final data = map['data'];
      if (data is! Map) {
        return const <String>[];
      }
      final list = data['fastNewsList'];
      if (list is! List) {
        return const <String>[];
      }
      final titles = <String>[];
      final seen = <String>{};
      for (final item in list) {
        if (item is! Map) {
          continue;
        }
        var title = _stringOf(item['title']);
        if (title.isEmpty) {
          title = _stringOf(item['summary']);
        }
        if (title.isEmpty) {
          continue;
        }
        if (seen.add(title)) {
          titles.add(title);
        }
      }
      return titles;
    } catch (_) {
      return const <String>[];
    }
  }

  /// Extracts announcement titles from an Eastmoney `security/ann` payload
  /// that match [name] or [code] keywords (case/whitespace insensitive).
  ///
  /// Returns an empty list for error payloads, malformed structures, or when
  /// no keyword is available; never throws.
  static List<String> extractAnnouncementTitles(
    dynamic payload, {
    required String name,
    required String code,
  }) {
    try {
      final map = _decodePayload(payload);
      if (map == null) {
        return const <String>[];
      }
      if (map.containsKey('success') && !_isSuccessValue(map['success'])) {
        return const <String>[];
      }
      final data = map['data'];
      if (data is! Map) {
        return const <String>[];
      }
      final list = data['list'];
      if (list is! List) {
        return const <String>[];
      }

      final keywords = <String>[
        if (name.trim().isNotEmpty) _normalizeKeyword(name),
        if (code.trim().isNotEmpty) _normalizeKeyword(code),
      ];
      if (keywords.isEmpty) {
        return const <String>[];
      }

      final titles = <String>[];
      final seen = <String>{};
      for (final item in list) {
        if (item is! Map) {
          continue;
        }
        var title = _stringOf(item['title']);
        if (title.isEmpty) {
          title = _stringOf(item['title_ch']);
        }
        if (title.isEmpty) {
          continue;
        }
        final normalizedTitle = title.toLowerCase().replaceAll(_whitespace, '');
        final matches = keywords.any(normalizedTitle.contains);
        if (!matches) {
          continue;
        }
        if (seen.add(title)) {
          titles.add(title);
        }
      }
      return titles;
    } catch (_) {
      return const <String>[];
    }
  }

  static String _normalizeKeyword(String raw) {
    return raw.trim().toLowerCase().replaceAll(_whitespace, '');
  }

  /// Fetches the latest announcements for one 6-digit [code] with publish
  /// dates (used by the subscription push). Empty list on failure.
  Future<List<AnnouncementItem>> fetchAnnouncementsForCode(
    String code, {
    int pageSize = 5,
  }) async {
    final trimmed = code.trim();
    if (!_sixDigitCode.hasMatch(trimmed)) {
      return const <AnnouncementItem>[];
    }
    try {
      final response = await _dio.get<dynamic>(
        announcementEndpoint,
        queryParameters: <String, dynamic>{
          'sr': '-1',
          'page_size': '$pageSize',
          'page_index': '1',
          'ann_type': 'A',
          'client_source': 'web',
          'stock_list': trimmed,
          'f_node': '0',
          's_node': '0',
        },
        options: Options(
          sendTimeout: _requestTimeout,
          receiveTimeout: _requestTimeout,
          headers: _headers,
        ),
      );
      return extractAnnouncementItems(response.data);
    } catch (_) {
      return const <AnnouncementItem>[];
    }
  }

  /// Extracts all announcement rows (title + notice date) from a
  /// `security/ann` payload. Never throws.
  static List<AnnouncementItem> extractAnnouncementItems(dynamic payload) {
    try {
      final map = _decodePayload(payload);
      if (map == null) {
        return const <AnnouncementItem>[];
      }
      if (map.containsKey('success') && !_isSuccessValue(map['success'])) {
        return const <AnnouncementItem>[];
      }
      final data = map['data'];
      if (data is! Map) {
        return const <AnnouncementItem>[];
      }
      final list = Map<String, dynamic>.from(data)['list'];
      if (list is! List) {
        return const <AnnouncementItem>[];
      }
      final items = <AnnouncementItem>[];
      for (final raw in list) {
        if (raw is! Map) {
          continue;
        }
        final item = Map<String, dynamic>.from(raw);
        final title = _stringOf(item['title']);
        if (title.isEmpty) {
          continue;
        }
        items.add(
          AnnouncementItem(
            title: title,
            noticeDate: _stringOf(item['notice_date']),
          ),
        );
      }
      return items;
    } catch (_) {
      return const <AnnouncementItem>[];
    }
  }

  static Map<String, dynamic>? _decodePayload(dynamic payload) {
    if (payload == null) {
      return null;
    }
    if (payload is Map) {
      try {
        return Map<String, dynamic>.from(payload);
      } catch (_) {
        return null;
      }
    }
    if (payload is String) {
      final text = payload.trim();
      if (text.isEmpty) {
        return null;
      }
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map) {
          return Map<String, dynamic>.from(decoded);
        }
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  static bool _isSuccessValue(Object? value) {
    return value == 1 || value == '1' || value == true || value == 'true';
  }

  static String _stringOf(Object? value) {
    if (value is String) {
      return value.trim();
    }
    if (value is num || value is bool) {
      return value.toString();
    }
    return '';
  }
}
