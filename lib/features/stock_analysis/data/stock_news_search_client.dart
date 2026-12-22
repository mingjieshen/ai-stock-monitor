import 'dart:convert';

import 'package:dio/dio.dart';

/// One news article returned by the Eastmoney search API.
class StockNewsItem {
  const StockNewsItem({
    required this.title,
    required this.date,
    required this.content,
    required this.mediaName,
    required this.url,
  });

  final String title;
  final String date;
  final String content;
  final String mediaName;
  final String url;

  /// Compact single-line form used inside AI prompts.
  String toPromptLine() {
    final summary = content.trim();
    return '【$date｜$mediaName】$title'
        '${summary.isEmpty ? '' : ' —— $summary'}';
  }
}

/// Searches stock-related news and policy via the Eastmoney public search
/// API (verified endpoint, JSONP response).
///
/// Any network or payload failure degrades to an empty list; never throws.
class StockNewsSearchClient {
  StockNewsSearchClient({Dio? dio}) : _dio = dio ?? Dio();

  static const String _endpoint =
      'https://search-api-web.eastmoney.com/search/jsonp';

  static const Duration _requestTimeout = Duration(seconds: 10);

  static const Map<String, String> _headers = <String, String>{
    'Accept': 'application/json',
    'Referer': 'https://so.eastmoney.com/',
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
  };

  final Dio _dio;

  /// Searches news for [keyword] (stock name, code, or factor keyword such as
  /// 「半导体 政策」), returning up to [pageSize] results ordered by relevance.
  Future<List<StockNewsItem>> searchNews(
    String keyword, {
    int pageSize = 10,
  }) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) {
      return const <StockNewsItem>[];
    }
    try {
      final param = <String, dynamic>{
        'uid': '',
        'keyword': trimmed,
        'type': <String>['cmsArticleWebOld'],
        'client': 'web',
        'clientType': 'web',
        'clientVersion': 'curr',
        'param': <String, dynamic>{
          'cmsArticleWebOld': <String, dynamic>{
            'searchScope': 'default',
            'sort': 'default',
            'pageIndex': 1,
            'pageSize': pageSize,
            'preTag': '',
            'postTag': '',
          },
        },
      };
      final response = await _dio.get<String>(
        _endpoint,
        queryParameters: <String, dynamic>{
          'cb': 'callback',
          'param': jsonEncode(param),
        },
        options: Options(
          sendTimeout: _requestTimeout,
          receiveTimeout: _requestTimeout,
          headers: _headers,
        ),
      );
      return extractNewsItems(response.data);
    } catch (_) {
      return const <StockNewsItem>[];
    }
  }

  /// Extracts news items from a JSONP response body.
  ///
  /// Handles `callback({...})` wrappers and plain JSON; never throws.
  static List<StockNewsItem> extractNewsItems(String? payload) {
    if (payload == null || payload.trim().isEmpty) {
      return const <StockNewsItem>[];
    }
    final text = payload.trim();
    String jsonText = text;
    final start = text.indexOf('(');
    final end = text.lastIndexOf(')');
    if (start >= 0 && end > start && (text.startsWith('callback') || text.startsWith('cb'))) {
      jsonText = text.substring(start + 1, end);
    }
    try {
      final decoded = jsonDecode(jsonText);
      if (decoded is! Map) {
        return const <StockNewsItem>[];
      }
      final map = Map<String, dynamic>.from(decoded);
      if (map['code'] != 0 && map['code'] != '0') {
        return const <StockNewsItem>[];
      }
      final result = map['result'];
      if (result is! Map) {
        return const <StockNewsItem>[];
      }
      final list = Map<String, dynamic>.from(result)['cmsArticleWebOld'];
      if (list is! List) {
        return const <StockNewsItem>[];
      }
      final items = <StockNewsItem>[];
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
          StockNewsItem(
            title: title,
            date: _stringOf(item['date']),
            content: _stringOf(item['content']),
            mediaName: _stringOf(item['mediaName']),
            url: _stringOf(item['url']),
          ),
        );
      }
      return items;
    } catch (_) {
      return const <StockNewsItem>[];
    }
  }

  static String _stringOf(Object? value) {
    if (value is String) {
      return value.trim();
    }
    return '';
  }
}
