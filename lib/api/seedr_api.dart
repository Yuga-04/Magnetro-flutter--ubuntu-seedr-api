// import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import '../utils/storage.dart' as AppStorage;

// ─── Generic Cache ───────────────────────────────────────────────────────────
class _Cache<T> {
  T? _data;
  DateTime? _fetchedAt;
  final Duration duration;

  _Cache({this.duration = const Duration(seconds: 10)});

  bool get isValid =>
      _data != null &&
      _fetchedAt != null &&
      DateTime.now().difference(_fetchedAt!) < duration;

  T? get data => isValid ? _data : null;

  void set(T value) {
    _data = value;
    _fetchedAt = DateTime.now();
  }

  void invalidate() {
    _data = null;
    _fetchedAt = null;
  }
}

// ─── SeedrApi (official REST API v0.1, PAT auth) ──────────────────────────────
//
// NOTE ON ASSUMPTIONS:
// The Seedr API console docs you shared don't include sample JSON bodies for
// every endpoint. Two spots below are best-guesses and are marked with
// "// VERIFY:" comments. If a call fails, print `e.response?.data` from the
// DioException and paste it back — usually a one-line field-name fix.
class SeedrApi {
  static const _base = 'https://www.seedr.cc/api/v0.1/p';

  final ValueNotifier<Map<String, double>> storageNotifier = ValueNotifier({
    'used': 0,
    'max': 1,
  });

  late final Dio _dio;
  String? _token;

  final _torrentsCache = _Cache<List<dynamic>>();
  final _storageCache = _Cache<Map<String, double>>(
    duration: const Duration(seconds: 30),
  );
  final Map<String, String> _shortUrlCache = {};

  SeedrApi._(this._dio);

  // ─── Factory ───────────────────────────────────────────────────────────────
  static Future<SeedrApi> create() async {
    final dio = Dio(
      BaseOptions(
        baseUrl: _base,
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: const Duration(seconds: 30),
        sendTimeout: const Duration(seconds: 30),
        headers: {
          HttpHeaders.userAgentHeader:
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
          HttpHeaders.acceptHeader: 'application/json',
        },
        validateStatus: (code) => code != null && code >= 200 && code < 500,
        followRedirects: true,
      ),
    );

    if (kDebugMode) {
      (dio.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () {
        final client = HttpClient();
        client.badCertificateCallback = (cert, host, port) => true;
        return client;
      };
    }

    final api = SeedrApi._(dio);

    // Load any previously saved PAT.
    final saved = await AppStorage.Storage.getApiToken();
    if (saved != null && saved.isNotEmpty) {
      api._applyToken(saved);
    }

    return api;
  }

  void _applyToken(String token) {
    _token = token;
    _dio.options.headers['Authorization'] = 'Bearer $token';
  }

  // ─── Centralized Error Handler ─────────────────────────────────────────────
  // Translates low-level Dio/network failures into short, plain-English
  // messages that are safe to show directly in a snackbar — no stack
  // traces, no raw status codes, no "DioException" leaking into the UI.
  Future<T> _request<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on DioException catch (e) {
      throw Exception(_messageForDioException(e));
    } catch (_) {
      // Catch-all for anything that isn't a DioException (JSON shape
      // surprises, type casts, etc.) so a raw Dart error never reaches
      // the UI as-is.
      throw Exception('Something went wrong. Please try again.');
    }
  }

  String _messageForDioException(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return 'Connection timed out. Check your internet and try again.';
      case DioExceptionType.connectionError:
        return 'Cannot connect to Seedr. Check your connection or try a VPN.';
      case DioExceptionType.cancel:
        return 'Request cancelled.';
      case DioExceptionType.badCertificate:
        return 'Could not verify Seedr\'s connection security.';
      case DioExceptionType.badResponse:
        return _messageForStatus(e.response?.statusCode, e.response?.data);
      case DioExceptionType.unknown:
        return 'Network error. Please check your connection and try again.';
      case DioExceptionType.transformTimeout:
        // TODO: Handle this case.
        throw UnimplementedError();
    }
  }

  String _messageForStatus(int? status, dynamic data) {
    final serverDesc = (data is Map)
        ? (data['error_description'] ?? data['error'])?.toString()
        : null;

    switch (status) {
      case 400:
        return serverDesc != null
            ? 'Request rejected: $serverDesc'
            : 'That request wasn\'t valid. Please try again.';
      case 401:
        return 'Your session has expired. Please sign in again.';
      case 403:
        return 'You don\'t have permission to do that.';
      case 404:
        return 'That item couldn\'t be found — it may have already been removed.';
      case 409:
        return 'That action conflicts with the current state. Please refresh and try again.';
      case 413:
        return 'That file is too large for this action.';
      case 422:
        return serverDesc != null
            ? serverDesc
            : 'Seedr couldn\'t process that request.';
      case 429:
        return 'Too many requests. Please wait a moment and try again.';
      case 500:
      case 502:
      case 503:
      case 504:
        return 'Seedr is having trouble right now. Please try again shortly.';
      default:
        return serverDesc != null
            ? 'Seedr error: $serverDesc'
            : 'Something went wrong${status != null ? ' (code $status)' : ''}. Please try again.';
    }
  }

  // ─── Retry with Exponential Backoff ───────────────────────────────────────
  Future<Response> _retryGet(
    String path, {
    int maxRetries = 3,
    Options? options,
  }) async {
    int attempt = 0;
    while (true) {
      try {
        return await _dio.get(path, options: options);
      } on DioException catch (e) {
        attempt++;
        final retryable =
            e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.receiveTimeout ||
            e.type == DioExceptionType.connectionError;
        if (!retryable || attempt >= maxRetries) rethrow;
        await Future.delayed(Duration(seconds: attempt * 2));
      }
    }
  }

  // ─── Auth (Personal Access Token) ─────────────────────────────────────────
  bool get isLoggedIn => _token != null && _token!.isNotEmpty;

  /// Store and apply a Personal Access Token generated from the Seedr
  /// dashboard (API Console → Personal Access Tokens → Manage Tokens →
  /// create a non-expiring token).
  Future<void> loginWithToken(String token) async {
    final trimmed = token.trim();
    if (trimmed.isEmpty) throw Exception('Please enter a token.');

    _applyToken(trimmed);

    // Verify the token works before persisting it.
    await _request(() async {
      final r = await _dio.get('/user');
      if (r.statusCode == 200) return;
      _token = null;
      _dio.options.headers.remove('Authorization');
      if (r.statusCode == 401 || r.statusCode == 403) {
        throw Exception('That token is invalid or has expired.');
      }
      throw Exception(_messageForStatus(r.statusCode, r.data));
    });

    await AppStorage.Storage.saveApiToken(trimmed);
  }

  Future<void> ensureLogin() async {
    if (isLoggedIn) return;
    final saved = await AppStorage.Storage.getApiToken();
    if (saved != null && saved.isNotEmpty) {
      _applyToken(saved);
      return;
    }
    throw Exception(
      'You\'re not logged in. Add a Seedr Personal Access Token in settings.',
    );
  }

  Future<void> logout() async {
    _token = null;
    _dio.options.headers.remove('Authorization');
    _torrentsCache.invalidate();
    _storageCache.invalidate();
    await AppStorage.Storage.clearApiToken();
    storageNotifier.value = {'used': 0, 'max': 1};
  }

  // ─── Torrents / Tasks ──────────────────────────────────────────────────────

  /// Adds a magnet link as a new task.
  /// Per docs: POST /tasks takes torrent_magnet (or torrent_url for a
  /// .torrent file URL) and an optional folder_id (0 = root).
  Future<dynamic> addMagnet(String magnet, {String folderId = '0'}) async {
    await ensureLogin();
    return _request(() async {
      final r = await _dio.post(
        '/tasks',
        data: {'torrent_magnet': magnet, 'folder_id': folderId},
        options: Options(
          headers: {HttpHeaders.contentTypeHeader: 'application/json'},
        ),
      );
      _torrentsCache.invalidate();

      if (r.statusCode == 200 || r.statusCode == 201) return r.data;
      throw Exception(_messageForStatus(r.statusCode, r.data));
    });
  }

  /// Adds a task from a local .torrent file.
  ///
  /// The console docs for POST /tasks say it "Adds a new task via torrent
  /// file, URL, or magnet link" but — like several other endpoints here —
  /// don't give a sample request body for the file-upload case. Sent as
  /// multipart/form-data (the standard way to upload a file over REST),
  /// with the field named 'torrent_file' by analogy with the confirmed
  /// 'torrent_magnet' field for magnets.
  /// VERIFY: if this 400s, print `e.response?.data` — Seedr's error
  /// responses tend to name the exact field they expected, the same way
  /// they did for `archive_arr` on the archive endpoint.
  Future<dynamic> addTorrentFile(
    String filePath, {
    String folderId = '0',
  }) async {
    await ensureLogin();
    return _request(() async {
      final fileName = filePath.split(Platform.pathSeparator).last;
      final formData = FormData.fromMap({
        'folder_id': folderId,
        'torrent_file': await MultipartFile.fromFile(
          filePath,
          filename: fileName,
        ),
      });

      final r = await _dio.post('/tasks', data: formData);
      _torrentsCache.invalidate();

      if (r.statusCode == 200 || r.statusCode == 201) return r.data;
      throw Exception(_messageForStatus(r.statusCode, r.data));
    });
  }

  /// Returns the combined list of completed torrent folders (from
  /// /fs/root/contents) and still-active torrent tasks (from /tasks, which
  /// is the dedicated Tasks endpoint and carries live progress/status
  /// fields). Each item is tagged with '_kind': 'folder' or 'task' so
  /// callers know which endpoint family to use for its contents/actions.
  Future<List<dynamic>> listTorrents({bool forceRefresh = false}) async {
    await ensureLogin();

    if (!forceRefresh && _torrentsCache.isValid) {
      return _torrentsCache.data!;
    }

    return _request(() async {
      final rootRes = await _retryGet('/fs/root/contents');
      final tasksRes = await _retryGet('/tasks');

      List folders = [];
      if (rootRes.statusCode == 200 && rootRes.data is Map) {
        folders = ((rootRes.data as Map)['folders'] as List?) ?? [];
      }

      List tasks = [];
      if (tasksRes.statusCode == 200) {
        final d = tasksRes.data;
        if (d is List) {
          tasks = d;
        } else if (d is Map && d['tasks'] is List) {
          tasks = d['tasks'] as List;
        }
      }

      // A task can linger in /tasks with a stale "downloading" status even
      // after its files have already materialized into a completed folder.
      // Drop any task that matches an existing folder to avoid showing the
      // same torrent twice.
      //
      // Matching on the raw name/path with only trim+lowercase (the old
      // approach) was too strict: Seedr's completed-folder name and the
      // original task name frequently differ in small formatting-only ways
      // — different dash characters ('-' vs '–'), doubled spaces, trailing
      // punctuation — none of which trim/lowercase catches. When that
      // happens the "duplicate" goes undetected and the finished download
      // sits there forever showing "Downloading" right next to its own
      // completed/playable folder.
      //
      // Fixed by matching on a punctuation-stripped key (so only letters
      // and digits count, which absorbs virtually all formatting drift),
      // plus two additional signals — a shared info hash or the task
      // explicitly referencing the folder's id — either of which alone is
      // enough to call it a duplicate.
      String looseKey(dynamic v) => (v ?? '')
          .toString()
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]'), '');

      final folderNameKeys = folders
          .map((f) => looseKey((f as Map)['name'] ?? f['path']))
          .where((k) => k.isNotEmpty)
          .toSet();
      final folderHashKeys = folders
          .map(
            (f) => looseKey(
              (f as Map)['hash'] ?? f['torrent_hash'] ?? f['info_hash'],
            ),
          )
          .where((k) => k.isNotEmpty)
          .toSet();
      final folderIds = folders
          .map((f) => (f as Map)['id']?.toString())
          .where((id) => id != null && id.isNotEmpty)
          .toSet();

      final staleTaskIds = <String>[];
      tasks = tasks.where((t) {
        final map = t as Map;
        final nameKey = looseKey(map['name'] ?? map['path']);
        final hashKey = looseKey(
          map['hash'] ?? map['torrent_hash'] ?? map['info_hash'],
        );
        final folderIdRef = map['folder_id']?.toString();

        final isDuplicate =
            (nameKey.isNotEmpty && folderNameKeys.contains(nameKey)) ||
            (hashKey.isNotEmpty && folderHashKeys.contains(hashKey)) ||
            (folderIdRef != null &&
                folderIdRef.isNotEmpty &&
                folderIds.contains(folderIdRef));

        if (isDuplicate) {
          final tid = map['id']?.toString();
          if (tid != null && tid.isNotEmpty) staleTaskIds.add(tid);
        }
        return !isDuplicate;
      }).toList();

      // Best-effort cleanup: now that we know these tasks are stale
      // (already materialized into a folder), delete them server-side too
      // so future loads don't need to filter them out at all. Fire-and-
      // forget — this must never block or fail the list that's about to
      // be returned.
      for (final tid in staleTaskIds) {
        _dio
            .delete('/tasks/$tid')
            .catchError(
              (_) =>
                  Response(requestOptions: RequestOptions(path: '/tasks/$tid')),
            );
      }

      final combined = [
        ...folders.map(
          (f) => {...Map<String, dynamic>.from(f), '_kind': 'folder'},
        ),
        ...tasks.map((t) => {...Map<String, dynamic>.from(t), '_kind': 'task'}),
      ];
      _torrentsCache.set(combined);
      return combined;
    });
  }

  /// Full detail for one active task (used if you need a one-off refresh
  /// of a single task's progress rather than the whole list).
  // VERIFY: exact field names for progress (e.g. 'progress', 'progress_percent',
  // 'percent') and status aren't documented with a sample body — the
  // TorrentTile widget checks a few likely candidates defensively.
  Future<Map<String, dynamic>> getTaskDetails(String taskId) async {
    await ensureLogin();
    return _request(() async {
      final r = await _dio.get('/tasks/$taskId');
      if (r.statusCode == 200 && r.data is Map) {
        return Map<String, dynamic>.from(r.data as Map);
      }
      throw Exception(_messageForStatus(r.statusCode, r.data));
    });
  }

  Future<void> pauseTask(String taskId) async {
    await ensureLogin();
    await _request(() async {
      final r = await _dio.post('/tasks/$taskId/pause');
      if (r.statusCode != 200 && r.statusCode != 204) {
        throw Exception(_messageForStatus(r.statusCode, r.data));
      }
    });
    _torrentsCache.invalidate();
  }

  Future<void> resumeTask(String taskId) async {
    await ensureLogin();
    await _request(() async {
      final r = await _dio.post('/tasks/$taskId/resume');
      if (r.statusCode != 200 && r.statusCode != 204) {
        throw Exception(_messageForStatus(r.statusCode, r.data));
      }
    });
    _torrentsCache.invalidate();
  }

  /// Lists files inside a completed folder or an in-progress task.
  /// Pass the `_kind` tag from [listTorrents] via [isTask] when known;
  /// otherwise it tries the folder endpoint first and falls back to task.
  Future<List<dynamic>> listFiles(String id, {bool? isTask}) async {
    await ensureLogin();
    return _request(() async {
      final path = isTask == true
          ? '/tasks/$id/contents'
          : '/fs/folder/$id/contents';
      final r = await _retryGet(path);
      if (r.statusCode == 200 && r.data is Map) {
        return ((r.data as Map)['files'] as List?) ?? [];
      }
      if (isTask == null && r.statusCode != 200) {
        // Fallback: try the other endpoint type once.
        final r2 = await _retryGet('/tasks/$id/contents');
        if (r2.statusCode == 200 && r2.data is Map) {
          return ((r2.data as Map)['files'] as List?) ?? [];
        }
      }
      throw Exception(_messageForStatus(r.statusCode, r.data));
    });
  }

  Future<String> getFileDownload(String fileId) async {
    await ensureLogin();
    return _request(() async {
      final r = await _dio.get('/download/file/$fileId/url');
      if (r.statusCode == 200) {
        final data = r.data;
        if (data is Map && data['url'] is String) return data['url'] as String;
        if (data is String) return data;
      }
      if (r.statusCode == 404) {
        throw Exception('That file is no longer available.');
      }
      throw Exception(_messageForStatus(r.statusCode, r.data));
    });
  }

  /// Generates a random RFC-4122-ish v4 UUID for use as the client-generated
  /// identifier that PUT /download/archive/init/{uuid} requires. No `uuid`
  /// package dependency needed — Dart's cryptographically secure Random is
  /// enough to produce a unique-per-request string.
  String _generateUuidV4() {
    final rnd = Random.secure();
    final bytes = List<int>.generate(16, (_) => rnd.nextInt(256));
    bytes[6] = (bytes[6] & 0x0F) | 0x40; // version 4
    bytes[8] = (bytes[8] & 0x3F) | 0x80; // variant 10
    String hex(int start, int end) => bytes
        .sublist(start, end)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
  }

  /// Resolves the download URL for a completed folder/archive, so a whole
  /// folder can be downloaded as a single zip the same way a single file
  /// can be downloaded.
  ///
  /// Per the API console docs, this is a two-step flow:
  ///   1. PUT /download/archive/init/{uuid} — {uuid} is a *client-generated*
  ///      UUID (not the folder id). This tells Seedr which folder to zip
  ///      and, per the docs, "returns a signed download URL" directly.
  ///   2. GET /download/archive/{uniq} — uses that same UUID as {uniq} and
  ///      *redirects* (3xx) to the finished archive once it's ready. This
  ///      is only needed as a fallback if step 1 doesn't hand back a usable
  ///      URL immediately (e.g. the archive is still being zipped).
  ///
  /// The PUT body isn't documented in the console, but Seedr's batch-style
  /// operations (copy/move/delete) represent the items to act on as a JSON
  /// array of `{type, id}` objects rather than a single flat id — this
  /// matches the pattern used by other Seedr API clients for archive
  /// creation. `archive_arr` is confirmed as the required field name (the
  /// server's own 400 response names it explicitly); `type`/`id` shape is
  /// a best guess. If this still errors, print `e.response?.data` and
  /// adjust the shape below — it'll usually name the next missing/invalid
  /// field just like it named `archive_arr`.
  Future<String> getFolderArchiveDownload(String folderId) async {
    await ensureLogin();
    final uuid = _generateUuidV4();

    return _request(() async {
      // Step 1: initialize the archive for this folder.
      final initRes = await _dio.put(
        '/download/archive/init/$uuid',
        data: {
          'archive_arr': [
            {'type': 'folder', 'id': int.tryParse(folderId) ?? folderId},
          ],
        },
        options: Options(
          headers: {HttpHeaders.contentTypeHeader: 'application/json'},
        ),
      );

      if (initRes.statusCode != null &&
          initRes.statusCode! >= 200 &&
          initRes.statusCode! < 300) {
        final data = initRes.data;
        if (data is Map) {
          final url = data['url'] ?? data['download_url'] ?? data['signed_url'];
          if (url is String && url.isNotEmpty) return url;
        } else if (data is String && data.trim().startsWith('http')) {
          return data.trim();
        }
      } else {
        throw Exception(_messageForStatus(initRes.statusCode, initRes.data));
      }

      // Step 2 fallback: the init call succeeded but didn't hand back a
      // ready-to-use URL (the zip may still be building server-side), so
      // poll the redirect endpoint briefly until it resolves.
      const maxAttempts = 5;
      for (var attempt = 0; attempt < maxAttempts; attempt++) {
        final r = await _dio.get(
          '/download/archive/$uuid',
          options: Options(
            followRedirects: false,
            validateStatus: (code) => code != null && code < 500,
          ),
        );

        final location = r.headers.value(HttpHeaders.locationHeader);
        if (location != null && location.isNotEmpty) return location;

        if (r.statusCode == 200) {
          final data = r.data;
          if (data is Map && data['url'] is String)
            return data['url'] as String;
          if (data is String && data.trim().startsWith('http')) {
            return data.trim();
          }
        }

        // Not ready yet (archive still zipping) — wait and retry.
        if (attempt < maxAttempts - 1) {
          await Future.delayed(Duration(milliseconds: 800 * (attempt + 1)));
        }
      }

      throw Exception(
        'The download archive is taking longer than usual. Please try again in a moment.',
      );
    });
  }

  /// Deletes a single file. Treats a 404 as an already-successful delete
  /// (the file is simply gone), rather than surfacing it as an error —
  /// this matters when a delete races a background refresh and the item
  /// has already been removed by a prior call.
  Future<dynamic> deleteFile(String fileId) async {
    await ensureLogin();
    return _request(() async {
      final r = await _dio.delete('/fs/file/$fileId');
      _torrentsCache.invalidate();
      _storageCache.invalidate();
      if (r.statusCode == 200 || r.statusCode == 204 || r.statusCode == 404) {
        return r.data;
      }
      throw Exception(_messageForStatus(r.statusCode, r.data));
    });
  }

  /// Deletes a completed folder. If [name] is provided, this also cleans up
  /// any stale task under /tasks that shares that name.
  ///
  /// WHY: Seedr sometimes keeps a task entry lingering in "downloading"
  /// status even after its files have already finished and materialized
  /// into a completed folder. listTorrents() hides that stale task as long
  /// as a same-named folder exists (see the dedup logic there) — but the
  /// task itself is never actually deleted, just hidden. Once the folder is
  /// deleted, there's nothing left to hide it behind, so on the next
  /// refresh it "reappears" looking like a brand-new download. Deleting the
  /// matching task here (best-effort, non-fatal on failure) prevents that.
  ///
  /// A 404 here is treated the same way as deleteFile — as an already-
  /// successful delete rather than an error.
  Future<dynamic> deleteFolder(String folderId, {String? name}) async {
    await ensureLogin();
    return _request(() async {
      final r = await _dio.delete('/fs/folder/$folderId');
      if (r.statusCode == 200 || r.statusCode == 204 || r.statusCode == 404) {
        _torrentsCache.invalidate();
        _storageCache.invalidate();
        if (name != null && name.trim().isNotEmpty) {
          await _deleteOrphanTasksByName(name);
        }
        return r.data;
      }
      throw Exception(_messageForStatus(r.statusCode, r.data));
    });
  }

  /// Finds any task(s) under /tasks whose name matches [name] and deletes
  /// them. Used by [deleteFolder] to clean up stale lingering tasks.
  /// Swallows all errors — this is a best-effort cleanup step and should
  /// never cause the primary folder deletion to be reported as failed.
  Future<void> _deleteOrphanTasksByName(String name) async {
    try {
      final tasksRes = await _dio.get('/tasks');
      if (tasksRes.statusCode != 200) return;

      final d = tasksRes.data;
      List tasks = [];
      if (d is List) {
        tasks = d;
      } else if (d is Map && d['tasks'] is List) {
        tasks = d['tasks'] as List;
      }
      if (tasks.isEmpty) return;

      String normalize(dynamic v) => (v ?? '').toString().trim().toLowerCase();
      final target = normalize(name);

      final matches = tasks.where((t) {
        final n = normalize((t as Map)['name'] ?? t['path']);
        return n.isNotEmpty && n == target;
      }).toList();

      if (matches.isEmpty) return;

      for (final t in matches) {
        final taskId = ((t as Map)['id'] ?? '').toString();
        if (taskId.isEmpty) continue;
        try {
          await _dio.delete('/tasks/$taskId');
        } catch (_) {
          // Best-effort per-task cleanup — if one fails, still try the
          // rest rather than aborting the whole cleanup pass.
        }
      }
      _torrentsCache.invalidate();
    } catch (_) {
      // Non-critical — the primary folder delete already succeeded by the
      // time this runs, so a failure here shouldn't surface as an error.
    }
  }

  /// A 404 here is treated the same way as deleteFile/deleteFolder — as an
  /// already-successful delete rather than an error.
  Future<dynamic> deleteTask(String taskId) async {
    await ensureLogin();
    return _request(() async {
      final r = await _dio.delete('/tasks/$taskId');
      _torrentsCache.invalidate();
      if (r.statusCode == 200 || r.statusCode == 204 || r.statusCode == 404) {
        return r.data;
      }
      throw Exception(_messageForStatus(r.statusCode, r.data));
    });
  }

  // ─── Flat File List (chunked concurrency) ─────────────────────────────────
  Future<List<Map<String, dynamic>>> listAllFilesFlat({
    bool forceRefresh = false,
    int concurrency = 4,
  }) async {
    await ensureLogin();
    final torrents = await listTorrents(forceRefresh: forceRefresh);
    final out = <Map<String, dynamic>>[];

    for (var i = 0; i < torrents.length; i += concurrency) {
      final chunk = torrents.skip(i).take(concurrency);
      final results = await Future.wait(
        chunk.map((t) async {
          final tid = (t['id'] ?? t['folder_id']).toString();
          final tname = (t['path'] ?? t['name'] ?? 'Torrent').toString();
          final isTask = t['_kind'] == 'task';
          final files = await listFiles(tid, isTask: isTask);
          return files
              .map(
                (f) => {
                  ...Map<String, dynamic>.from(f as Map),
                  'parent_id': tid,
                  'parent_name': tname,
                },
              )
              .toList();
        }),
      );
      for (final r in results) {
        out.addAll(r);
      }
    }

    return out;
  }

  // ─── Storage ───────────────────────────────────────────────────────────────
  // VERIFY: exact key names in /me/quota aren't documented with an example.
  // Checking several likely candidates defensively, same pattern as before.
  Future<Map<String, double>> getStorageUsage({
    bool forceRefresh = false,
  }) async {
    await ensureLogin();

    if (!forceRefresh && _storageCache.isValid) {
      return Map<String, double>.from(_storageCache.data!);
    }

    return _request(() async {
      final r = await _dio.get('/me/quota');
      if (r.statusCode == 200 && r.data is Map) {
        final d = r.data as Map;
        final usedRaw = (d['used'] ?? d['space_used'] ?? d['storage_used'] ?? 0)
            .toDouble();
        final maxRaw =
            (d['max'] ?? d['space_max'] ?? d['quota'] ?? d['limit'] ?? 1)
                .toDouble();

        final result = <String, double>{
          // Some APIs report MB instead of bytes; heuristic same as before.
          'used': usedRaw > 100000 ? usedRaw : usedRaw * 1024 * 1024,
          'max': maxRaw > 100000 ? maxRaw : maxRaw * 1024 * 1024,
        };
        _storageCache.set(result);
        return result;
      }
      throw Exception('Couldn\'t load your storage usage right now.');
    });
  }

  Future<void> refreshStorageUsage({bool forceRefresh = false}) async {
    try {
      final usage = await getStorageUsage(forceRefresh: forceRefresh);
      storageNotifier.value = usage;
    } catch (_) {
      // Non-critical background refresh — a failure here shouldn't
      // interrupt whatever primary action (delete, add magnet, etc.)
      // triggered it.
    }
  }

  // ─── URL Shortener (unrelated to Seedr auth, unchanged) ────────────────────

  Future<String> shortUrl(String url) async {
    if (_shortUrlCache.containsKey(url)) {
      return _shortUrlCache[url]!;
    }

    return _request(() async {
      final options = Options(
        responseType: ResponseType.plain,
        sendTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
      );

      final services = <Future<String?> Function()>[
        // 1. is.gd
        () async {
          final response = await _dio.get<String>(
            'https://is.gd/create.php',
            queryParameters: {'format': 'simple', 'url': url},
            options: options,
          );
          return response.data?.trim();
        },

        // 2. v.gd
        () async {
          final response = await _dio.get<String>(
            'https://v.gd/create.php',
            queryParameters: {'format': 'simple', 'url': url},
            options: options,
          );
          return response.data?.trim();
        },

        // 3. da.gd
        () async {
          final response = await _dio.get<String>(
            'https://da.gd/s',
            queryParameters: {'url': url},
            options: options,
          );
          return response.data?.trim();
        },
      ];

      for (final service in services) {
        try {
          final shortened = await service();

          if (shortened == null || shortened.isEmpty) continue;

          final uri = Uri.tryParse(shortened);

          if (uri != null &&
              (uri.scheme == 'https' || uri.scheme == 'http') &&
              uri.host.isNotEmpty &&
              shortened.length < url.length) {
            _shortUrlCache[url] = shortened;
            return shortened;
          }
        } catch (_) {
          // Try the next shortening service.
          continue;
        }
      }

      throw Exception(
        'Couldn\'t shorten that link right now. Please try again.',
      );
    });
  }
}
