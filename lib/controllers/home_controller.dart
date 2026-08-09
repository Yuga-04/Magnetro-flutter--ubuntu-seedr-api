import 'dart:async';
import 'package:get/get.dart';
import '../api/seedr_api.dart';
import '../utils/snack.dart';

class HomeController extends GetxController {
  final SeedrApi api;
  HomeController(this.api);

  // ── Top-level list: completed folders + active tasks ──────────────────────
  final torrents = <Map<String, dynamic>>[].obs;
  final isLoading = false.obs;
  final isAddingMagnet = false.obs;

  // Cache of folder id -> its file list, populated in the background so a
  // folder holding exactly one file can be rendered as that file directly
  // instead of requiring a tap to open it.
  final folderContents = <String, List<Map<String, dynamic>>>{}.obs;

  // ── Drill-down state: when non-null, the UI shows this folder's files ─────
  final openFolder = Rxn<Map<String, dynamic>>();
  final folderFiles = <Map<String, dynamic>>[].obs;
  final isLoadingFolder = false.obs;

  // IDs currently being deleted (torrent/folder ids, and file ids inside an
  // open folder). While an id sits in here, it is scrubbed out of any list
  // we assign from a server response.
  //
  // WHY THIS EXISTS: deleteTorrent()/deleteFile() remove the item from the
  // UI immediately (optimistic update) *before* the delete request to
  // Seedr has actually finished propagating on their end. The background
  // completion-check timer (below) — or the user hitting refresh — can
  // fire a `loadTorrents(force: true, ...)` in that window. That fetch
  // hits Seedr's servers, which may not have caught up yet and still
  // return the item as present. `torrents.assignAll(mapped)` then
  // overwrites the optimistic removal, so the deleted item flashes back
  // into the list — then disappears again a few seconds later once the
  // next refresh catches Seedr's servers having actually applied the
  // delete. That's the "deleted → reappears → deleted again" flicker.
  // Filtering by `_pendingDeleteIds` here means a stale/racing server
  // response can never resurrect something the user just deleted.
  final Set<String> _pendingDeleteIds = {};

  Timer? _completionCheckTimer;

  @override
  void onInit() {
    super.onInit();
    loadTorrents();
    // Periodic silent check — NOT progress tracking. This does not drive
    // any progress bar or percentage (that stays removed). Its only job is
    // to notice when an active task finishes downloading and becomes a
    // completed folder, so the tile flips over on its own instead of
    // requiring the user to manually refresh. Runs every 5s, only while at
    // least one active task exists and the user isn't inside a folder
    // (drilling into a folder pauses this so it doesn't fight the
    // folder-files view). 5s keeps the detection-to-UI-update lag small;
    // it's cheap here since — unlike the old progress timer — each tick is
    // just a couple of list calls, not per-item progress work.
    _completionCheckTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      final hasActiveTask = torrents.any((t) => t['_kind'] == 'task');
      if (hasActiveTask && openFolder.value == null) {
        loadTorrents(force: true, silent: true);
      }
    });
  }

  @override
  void onClose() {
    _completionCheckTimer?.cancel();
    super.onClose();
  }

  Future<void> loadTorrents({bool force = false, bool silent = false}) async {
    if (!silent) isLoading.value = true;
    try {
      final result = await api.listTorrents(forceRefresh: force);
      var mapped = result.map((t) => Map<String, dynamic>.from(t)).toList();

      // Scrub out anything currently being deleted, in case the server
      // response is stale and still includes it (see _pendingDeleteIds
      // doc comment above for why this matters).
      if (_pendingDeleteIds.isNotEmpty) {
        mapped = mapped.where((t) {
          final id = (t['id'] ?? t['folder_id'] ?? '').toString();
          return !_pendingDeleteIds.contains(id);
        }).toList();
      }

      // Classify folders BEFORE publishing to `torrents`. If we published
      // first and classified after (the old order), a newly-completed
      // single-file torrent would paint as a plain folder for one frame,
      // then flip to a FileTile the moment folderContents resolved —
      // exactly the flicker we're avoiding. Awaiting here, for BOTH
      // foreground and silent loads, means torrents.assignAll below only
      // ever publishes an already-fully-classified list, so any single-
      // file folder renders as a FileTile immediately, with no visible
      // folder frame in between — whether this came from app start, a
      // manual refresh, or the silent completion-check poll.
      await _prefetchFolderContents(mapped);

      torrents.assignAll(mapped);
      await api.refreshStorageUsage(forceRefresh: force);
    } catch (e) {
      if (!silent) AppSnack.error(_friendlyMessage(e));
    } finally {
      if (!silent) isLoading.value = false;
    }
  }

  Future<void> _prefetchFolderContents(List<Map<String, dynamic>> items) async {
    final folders = items.where((t) => t['_kind'] == 'folder').toList();
    const concurrency = 8;
    for (var i = 0; i < folders.length; i += concurrency) {
      final chunk = folders.skip(i).take(concurrency);
      await Future.wait(
        chunk.map((f) async {
          final id = (f['id'] ?? f['folder_id']).toString();
          if (folderContents.containsKey(id)) return;
          try {
            final files = await api.listFiles(id, isTask: false);
            folderContents[id] = files
                .map((x) => Map<String, dynamic>.from(x))
                .toList();
          } catch (_) {
            // Leave unresolved — the UI just falls back to showing it as a
            // regular folder until the next successful fetch.
          }
        }),
      );
    }
  }

  // ── Folder drill-down ──────────────────────────────────────────────────────
  Future<void> openFolderView(Map<String, dynamic> item) async {
    openFolder.value = item;
    folderFiles.clear();
    isLoadingFolder.value = true;
    try {
      final id = (item['id'] ?? item['folder_id']).toString();
      final isTask = item['_kind'] == 'task';
      final result = await api.listFiles(id, isTask: isTask);
      var files = result.map((f) => Map<String, dynamic>.from(f)).toList();
      if (_pendingDeleteIds.isNotEmpty) {
        files = files.where((f) {
          final fid = (f['id'] ?? '').toString();
          return !_pendingDeleteIds.contains(fid);
        }).toList();
      }
      folderFiles.assignAll(files);
    } catch (e) {
      AppSnack.error(_friendlyMessage(e));
    } finally {
      isLoadingFolder.value = false;
    }
  }

  void closeFolderView() {
    openFolder.value = null;
    folderFiles.clear();
  }

  // ── Add magnet ──────────────────────────────────────────────────────────────
  Future<void> addMagnet(String magnet) async {
    isAddingMagnet.value = true;
    try {
      final result = await api.addMagnet(magnet);

      if (result is Map &&
          result['reason_phrase'] == 'not_enough_space_added_to_wishlist') {
        AppSnack.info('Not enough space — added to your wishlist instead.');
        return;
      }

      AppSnack.success('Magnet added!');
      // silent: true — refreshes the list in the background so the new
      // torrent appears without flashing the full-screen loading spinner
      // over the list that's already on screen.
      await loadTorrents(force: true, silent: true);
    } catch (e) {
      AppSnack.error(_friendlyMessage(e));
    } finally {
      isAddingMagnet.value = false;
    }
  }

  // ── Add torrent file (upload) ─────────────────────────────────────────────
  Future<void> addTorrentFile(String filePath) async {
    isAddingMagnet.value = true; // reuse the same "adding" flag/UI state
    try {
      final result = await api.addTorrentFile(filePath);

      if (result is Map &&
          result['reason_phrase'] == 'not_enough_space_added_to_wishlist') {
        AppSnack.info('Not enough space — added to your wishlist instead.');
        return;
      }

      AppSnack.success('Torrent added!');
      await loadTorrents(force: true, silent: true);
    } catch (e) {
      AppSnack.error(_friendlyMessage(e));
    } finally {
      isAddingMagnet.value = false;
    }
  }

  // ── Pause / resume ───────────────────────────────────────────────────────────
  Future<void> pauseTask(String taskId) async {
    try {
      await api.pauseTask(taskId);
      await loadTorrents(force: true, silent: true);
    } catch (e) {
      AppSnack.error(_friendlyMessage(e));
    }
  }

  Future<void> resumeTask(String taskId) async {
    try {
      await api.resumeTask(taskId);
      await loadTorrents(force: true, silent: true);
    } catch (e) {
      AppSnack.error(_friendlyMessage(e));
    }
  }

  // ── Delete a top-level torrent (folder or active task) ──────────────────────
  // NOTE: For a completed folder that contains exactly one file, the UI
  // renders it as a single FileTile (see HomeScreen). Its delete action
  // still routes here, deleting the parent folder via /fs/folder/{id} —
  // Seedr has no concept of a "loose" file at the top level, so removing
  // the folder is what removes the file.
  Future<void> deleteTorrent(Map<String, dynamic> item) async {
    final id = (item['id'] ?? item['folder_id']).toString();
    final isTask = item['_kind'] == 'task';

    // Mirrors the same single-file-vs-folder check HomeScreen uses to
    // decide how to render this row, so the confirmation snack matches
    // what the user actually saw on screen — a lone-file "folder" says
    // "File deleted!", a real multi-file folder says "Folder deleted!".
    final isSingleFile = !isTask && (folderContents[id]?.length == 1);

    _pendingDeleteIds.add(id); // guard against stale reappearance first
    torrents.removeWhere((t) => (t['id'] ?? t['folder_id']).toString() == id);
    folderContents.remove(id);

    try {
      if (isTask) {
        await api.deleteTask(id);
      } else {
        // Pass the name so the API can also clean up any stale task
        // Seedr left lingering under the same name — otherwise it
        // resurfaces as a "new" download right after this folder (or the
        // single file rendered from it) is deleted.
        final name = (item['name'] ?? item['path'])?.toString();
        await api.deleteFolder(id, name: name);
      }
      await api.refreshStorageUsage(forceRefresh: true);

      AppSnack.success(
        isTask ? 'Download removed!' : (isSingleFile ? 'File deleted!' : 'Folder deleted!'),
      );
    } catch (e) {
      AppSnack.error(_friendlyMessage(e));
      _pendingDeleteIds.remove(id); // delete failed — allow it to reappear
      await loadTorrents(force: true);
      return;
    }

    // Give Seedr's backend a moment to fully propagate the delete before
    // trusting its list responses for this id again. Without this, a
    // refresh landing just after the delete call returns can still race
    // a not-yet-consistent server read.
    Future.delayed(const Duration(seconds: 8), () {
      _pendingDeleteIds.remove(id);
    });
  }

  // ── Delete a single file inside an opened folder ─────────────────────────────
  Future<void> deleteFile(String fileId, String name) async {
    _pendingDeleteIds.add(fileId);
    folderFiles.removeWhere((f) => (f['id'] ?? '').toString() == fileId);
    try {
      await api.deleteFile(fileId);
      AppSnack.success('File deleted!');
      await api.refreshStorageUsage(forceRefresh: true);
      Future.delayed(const Duration(seconds: 8), () {
        _pendingDeleteIds.remove(fileId);
      });
    } catch (e) {
      AppSnack.error(_friendlyMessage(e));
      _pendingDeleteIds.remove(fileId);
      if (openFolder.value != null) await openFolderView(openFolder.value!);
    }
  }

  // ── Error formatting ─────────────────────────────────────────────────────
  // SeedrApi already throws Exception(userFriendlyMessage) for anything
  // that reaches this layer, so this just strips Dart's default
  // "Exception: " prefix. Centralized here so every catch block in this
  // controller formats errors identically.
  String _friendlyMessage(Object e) {
    final msg = e.toString().replaceFirst('Exception: ', '').trim();
    return msg.isEmpty ? 'Something went wrong. Please try again.' : msg;
  }
}