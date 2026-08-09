import 'package:flutter/material.dart';
import 'package:flutter_neumorphic_plus/flutter_neumorphic.dart';
import 'package:get/get.dart';
import '../screens/video_player_screen.dart';
import '../screens/home_dialogs.dart';
import '../api/seedr_api.dart';
import '../utils/snack.dart';

/// Unified tile for both in-progress torrent tasks and completed
/// files/folders. Replaces the old separate TorrentTile / FileTile widgets.
///
/// Behavior:
///  - item['_kind'] == 'task'  -> in-progress torrent: shows a downloading
///    icon instead of a play button (no pause/resume control anymore).
///  - isFolder == true         -> completed folder: shows a folder icon
///    instead of a play button.
///  - otherwise                -> completed playable file: shows the play
///    button (with a spinner while the stream URL is being fetched).
class MediaTile extends StatefulWidget {
  /// Raw item data. Expected keys:
  ///   - name / path : String
  ///   - size        : num (bytes)
  ///   - _kind       : 'task' for an in-progress torrent, anything else
  ///                   (or absent) for a completed file/folder
  final Map<String, dynamic> item;
  final int index;

  /// Called when the row itself is tapped (e.g. open a folder).
  final VoidCallback onTap;

  /// Called to actually perform the delete, only after the user confirms
  /// in the dialog. Returns a Future — success/error feedback is owned
  /// entirely by HomeController, not shown here, so there's only ever one
  /// snackbar per delete instead of a duplicate.
  final Future<void> Function() onDelete;

  /// Whether this completed item is a folder (as opposed to a playable file).
  final bool isFolder;

  /// Only needed for playable files.
  final String? fileId;
  final SeedrApi? api;
  final VoidCallback? onDownload;

  const MediaTile({
    super.key,
    required this.item,
    required this.index,
    required this.onTap,
    required this.onDelete,
    this.isFolder = false,
    this.fileId,
    this.api,
    this.onDownload,
  });

  @override
  State<MediaTile> createState() => _MediaTileState();
}

class _MediaTileState extends State<MediaTile> {
  bool _isLoadingPlay = false;

  static const _accent = Color.fromARGB(255, 169, 23, 67);

  bool get _isTask => widget.item['_kind'] == 'task';

  String get _name =>
      (widget.item['name'] ?? widget.item['path'] ?? 'Torrent').toString();

  double get _size => (widget.item['size'] as num? ?? 0).toDouble();

  String _fmt(double bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  Future<void> _onPlay() async {
    if (_isLoadingPlay || widget.api == null || widget.fileId == null) return;
    setState(() => _isLoadingPlay = true);
    try {
      final url = await widget.api!.getFileDownload(widget.fileId!);
      if (!mounted) return;
      await Get.to(
        () => VideoPlayerScreen(url: url, title: _name),
        transition: Transition.fadeIn,
        duration: const Duration(milliseconds: 300),
      );
    } catch (e) {
      if (mounted) {
        AppSnack.error(
          e.toString().replaceFirst('Exception: ', '').trim(),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoadingPlay = false);
    }
  }

  void _confirmDelete() {
    HomeDialogs.confirmDelete(
      context,
      name: _name,
      onConfirm: _performDelete,
    );
  }

  // NOTE: no AppSnack call here on purpose. HomeController's
  // deleteTorrent()/deleteFile() are the only source of truth for whether
  // the delete actually succeeded against the server, and they already
  // show the right success/error snack once that's known. Firing a second
  // snack here — especially before the real result is known — is exactly
  // what caused the old "full name" snack to flash before the real
  // "File deleted!" / "Folder deleted!" one.
  //
  // No loading state here either: HomeController already removes the item
  // from its list optimistically the moment delete is called (see
  // deleteTorrent()/deleteFile()), so this tile is gone from the UI before
  // a spinner would ever have a chance to show.
  Future<void> _performDelete() async {
    await widget.onDelete();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: NeumorphicButton(
        onPressed: widget.onTap,
        style: NeumorphicStyle(
          depth: 0,
          intensity: 0,
          color: Colors.transparent,
          shadowLightColor: Colors.transparent,
          shadowDarkColor: Colors.transparent,
          boxShape: NeumorphicBoxShape.roundRect(BorderRadius.circular(14)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
        child: _buildInfo(),
      ),
    );
  }

  Widget _buildNumber() {
    return SizedBox(
      width: 25,
      child: Text(
        '${widget.index + 1}',
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontFamily: 'UberMove',
          fontSize: 20,
          fontWeight: FontWeight.w600,
          color: Color(0xFF7A7A7A),
        ),
      ),
    );
  }

  Widget _buildInfo() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _buildNumber(),
        const SizedBox(width: 18),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _buildTitle(),
              const SizedBox(height: 3),
              _buildMetaRow(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTitle() {
    const style = TextStyle(
      fontFamily: 'UberMove',
      fontSize: 20,
      fontWeight: FontWeight.w500,
      color: Color(0xFFEDEDED),
    );
    return SizedBox(
      height: 30,
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          _name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
      ),
    );
  }

  // Size text + action icons sit flush together, right after the size —
  // no Spacer pushing icons off to the far edge, matching the original
  // FileTile / TorrentTile layouts.
  Widget _buildMetaRow() {
    return Row(
      children: [
        Text(
          _isTask
              ? 'Downloading${_size > 0 ? '  •  ${_fmt(_size)}' : ''}'
              : _fmt(_size),
          style: TextStyle(
            fontFamily: 'UberMove',
            fontSize: _isTask ? 15 : 18,
            fontWeight: FontWeight.w500,
            color: const Color(0xFF7A7A7A),
          ),
        ),
        const SizedBox(width: 10),
        ..._buildActionIcons(),
      ],
    );
  }

  List<Widget> _buildActionIcons() {
    // In-progress torrent: just a downloading indicator, no pause/resume.
    if (_isTask) {
      return [
        _buildStaticIcon(icon: Icons.downloading_rounded, color: _accent),
        const SizedBox(width: 10),
        _buildDeleteButton(),
      ];
    }

    // Completed folder: folder icon instead of play.
    if (widget.isFolder) {
      return [
        // const SizedBox(width: 10),
        _buildStaticIcon(
          icon: Icons.folder_rounded,
          color: const Color(0xFF7A7A7A),
        ),
        const SizedBox(width: 10),
        if (widget.onDownload != null) ...[
          _buildActionButton(
            icon: Icons.download_rounded,
            onTap: widget.onDownload!,
          ),
          const SizedBox(width: 10),
        ],
        _buildDeleteButton(),
      ];
    }

    // Completed playable file.
    return [
      _isLoadingPlay
          ? const SizedBox(
              width: 35,
              height: 35,
              child: Padding(
                padding: EdgeInsets.all(6),
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Color(0xFF7A7A7A),
                ),
              ),
            )
          : _buildActionButton(icon: Icons.play_arrow_rounded, onTap: _onPlay),
      const SizedBox(width: 10),
      if (widget.onDownload != null) ...[
        _buildActionButton(
          icon: Icons.download_rounded,
          onTap: widget.onDownload!,
        ),
        const SizedBox(width: 10),
      ],
      _buildDeleteButton(),
    ];
  }

  // No more spinner state for delete — always just the tappable delete
  // icon. HomeController's optimistic removal (see deleteTorrent()/
  // deleteFile()) takes the row out of the list immediately, so there's
  // nothing left on screen for a loading indicator to attach to.
  Widget _buildDeleteButton() {
    return _buildActionButton(
      icon: Icons.delete_outline_rounded,
      onTap: _confirmDelete,
    );
  }

  // Non-interactive status icon (folder / downloading), padded exactly like
  // _buildActionButton so it lines up flush with the tappable icons instead
  // of sitting closer to the size text than they do.
  Widget _buildStaticIcon({required IconData icon, required Color color}) {
    return Padding(
      padding: const EdgeInsets.all(6),
      child: Icon(icon, color: color, size: 26),
    );
  }

  Widget _buildActionButton({
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        radius: 10,
        borderRadius: BorderRadius.circular(18),
        splashColor: Colors.white.withValues(alpha: 0.08),
        highlightColor: Colors.white.withValues(alpha: 0.04),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(icon, color: const Color(0xFF7A7A7A), size: 28),
        ),
      ),
    );
  }
}