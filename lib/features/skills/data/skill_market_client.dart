import 'dart:convert';

import 'package:dio/dio.dart';

/// A GitHub repository found by the skill marketplace search.
class SkillSearchResult {
  const SkillSearchResult({
    required this.fullName,
    required this.repoName,
    required this.owner,
    required this.description,
    required this.stars,
    required this.htmlUrl,
    required this.defaultBranch,
  });

  /// `owner/repo`, e.g. `liusai0820/stock-analysis-skill`.
  final String fullName;

  final String repoName;
  final String owner;
  final String description;
  final int stars;
  final String htmlUrl;

  /// Default branch reported by GitHub (used to fetch raw files).
  final String defaultBranch;
}

/// A skill markdown file found inside a repository.
class SkillFileEntry {
  const SkillFileEntry({required this.path, required this.sizeBytes});

  final String path;
  final int? sizeBytes;
}

/// Searches GitHub for stock-analysis agent skills and fetches their
/// SKILL.md contents.
///
/// Uses the unauthenticated GitHub API (search: 10 requests/minute, core:
/// 60 requests/hour); failures degrade to empty results and never throw.
class SkillMarketClient {
  SkillMarketClient({Dio? dio}) : _dio = dio ?? Dio();

  static const String _searchEndpoint =
      'https://api.github.com/search/repositories';
  static const String _treesEndpointTemplate =
      'https://api.github.com/repos/{repo}/git/trees/{branch}?recursive=1';
  static const String _rawEndpointTemplate =
      'https://raw.githubusercontent.com/{repo}/{branch}/{path}';
  static const int _maxContentBytes = 64 * 1024;
  static const Duration _requestTimeout = Duration(seconds: 15);

  static const Map<String, String> _headers = <String, String>{
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'ai-stock-monitor',
  };

  final Dio _dio;

  /// Searches GitHub repositories for [query] (e.g. `claude skill 股票`),
  /// ordered by stars.
  Future<List<SkillSearchResult>> searchSkills(
    String query, {
    int perPage = 20,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const <SkillSearchResult>[];
    }
    try {
      final response = await _dio.get<dynamic>(
        _searchEndpoint,
        queryParameters: <String, dynamic>{
          'q': trimmed,
          'per_page': perPage,
          'sort': 'stars',
          'order': 'desc',
        },
        options: Options(headers: _headers, receiveTimeout: _requestTimeout),
      );
      final payload = _asMap(response.data);
      final items = payload?['items'];
      if (items is! List) {
        return const <SkillSearchResult>[];
      }
      final results = <SkillSearchResult>[];
      for (final item in items) {
        if (item is! Map) {
          continue;
        }
        final fullName = _stringOf(item['full_name']);
        if (fullName.isEmpty) {
          continue;
        }
        final slash = fullName.indexOf('/');
        results.add(
          SkillSearchResult(
            fullName: fullName,
            owner: slash > 0 ? fullName.substring(0, slash) : '',
            repoName: slash > 0 ? fullName.substring(slash + 1) : fullName,
            description: _stringOf(item['description']),
            stars: _intOf(item['stargazers_count']),
            htmlUrl: _stringOf(item['html_url']),
            defaultBranch: _stringOf(item['default_branch']),
          ),
        );
      }
      return results;
    } catch (_) {
      return const <SkillSearchResult>[];
    }
  }

  /// Lists `SKILL.md` files (and markdown files named like a skill) inside
  /// [fullName] via the git trees API.
  Future<List<SkillFileEntry>> listSkillFiles(
    String fullName, {
    String? branch,
  }) async {
    final repo = fullName.trim();
    if (repo.isEmpty) {
      return const <SkillFileEntry>[];
    }
    final resolvedBranch = (branch ?? '').trim();
    final branchPart =
        resolvedBranch.isEmpty ? 'HEAD' : Uri.encodeComponent(resolvedBranch);
    final url = _treesEndpointTemplate
        .replaceFirst('{repo}', repo)
        .replaceFirst('{branch}', branchPart);
    try {
      final response = await _dio.get<dynamic>(
        url,
        options: Options(headers: _headers, receiveTimeout: _requestTimeout),
      );
      final payload = _asMap(response.data);
      final tree = payload?['tree'];
      if (tree is! List) {
        return const <SkillFileEntry>[];
      }
      final entries = <SkillFileEntry>[];
      for (final node in tree) {
        if (node is! Map) {
          continue;
        }
        if (_stringOf(node['type']) != 'blob') {
          continue;
        }
        final path = _stringOf(node['path']).toLowerCase();
        if (!path.endsWith('.md')) {
          continue;
        }
        final fileName = path.split('/').last;
        if (fileName != 'skill.md' &&
            !fileName.endsWith('.skill.md') &&
            fileName != 'readme.md') {
          continue;
        }
        entries.add(
          SkillFileEntry(
            path: _stringOf(node['path']),
            sizeBytes: _intOrNull(node['size']),
          ),
        );
      }
      // Prefer SKILL.md files over README files.
      entries.sort((a, b) {
        final aIsSkill = a.path.toLowerCase().endsWith('skill.md');
        final bIsSkill = b.path.toLowerCase().endsWith('skill.md');
        if (aIsSkill != bIsSkill) {
          return aIsSkill ? -1 : 1;
        }
        // Root-level files first, then shorter paths.
        final aDepth = a.path.split('/').length;
        final bDepth = b.path.split('/').length;
        if (aDepth != bDepth) {
          return aDepth.compareTo(bDepth);
        }
        return a.path.compareTo(b.path);
      });
      return entries;
    } catch (_) {
      return const <SkillFileEntry>[];
    }
  }

  /// Fetches the raw content of `owner/repo` -> `branch` -> [path].
  ///
  /// Returns `null` on network errors, 404s or oversized payloads.
  Future<String?> fetchRawContent(
    String fullName, {
    String? branch,
    required String path,
  }) async {
    final repo = fullName.trim();
    if (repo.isEmpty || path.trim().isEmpty) {
      return null;
    }
    final resolvedBranch = (branch ?? '').trim();
    final branchPart =
        resolvedBranch.isEmpty ? 'HEAD' : Uri.encodeComponent(resolvedBranch);
    final url = _rawEndpointTemplate
        .replaceFirst('{repo}', repo)
        .replaceFirst('{branch}', branchPart)
        .replaceFirst('{path}', path);
    try {
      final response = await _dio.get<List<int>>(
        url,
        options: Options(
          responseType: ResponseType.bytes,
          headers: _headers,
          receiveTimeout: _requestTimeout,
        ),
      );
      final bytes = response.data;
      if (bytes == null || bytes.isEmpty || bytes.length > _maxContentBytes) {
        return null;
      }
      return utf8.decode(bytes);
    } catch (_) {
      return null;
    }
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

  static int _intOf(Object? value) {
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value.trim()) ?? 0;
    }
    return 0;
  }

  static int? _intOrNull(Object? value) {
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value.trim());
    }
    return null;
  }
}
