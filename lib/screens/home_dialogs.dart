import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_neumorphic_plus/flutter_neumorphic.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:file_picker/file_picker.dart';
import '../api/seedr_api.dart';
import '../controllers/home_controller.dart';
import '../utils/snack.dart';

/// Dialog and bottom-sheet builders extracted from HomeScreen so that file
/// can stay focused on layout. All methods are static and take the
/// context/controller/api they need explicitly.
class HomeDialogs {
  static const bgTop = Color.fromARGB(255, 26, 26, 26);
  static const bgMid = Color.fromARGB(255, 21, 21, 21);
  static const bgBottom = Color.fromARGB(255, 0, 0, 0);
  static const accent = Color.fromARGB(255, 169, 23, 67);
  static const textColor = Color(0xFFE0E0E0);

  static const btnStyle = NeumorphicStyle(
    depth: 4,
    shape: NeumorphicShape.convex,
    intensity: 0.9,
    surfaceIntensity: 0.2,
    color: Color(0xFF121212),
    lightSource: LightSource.topLeft,
    shadowLightColor: Colors.white10,
    shadowDarkColor: Colors.black87,
  );

  static const _bgGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [bgTop, bgMid, bgBottom],
    stops: [0.0, 0.45, 1.0],
  );

  static double _dialogWidth(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;
    return screenWidth > 1400
        ? 900.0
        : screenWidth > 1000
            ? 750.0
            : screenWidth * 0.92;
  }

  // ─── Add Magnet ────────────────────────────────────────────────────────────
  static void showAddMagnet(BuildContext context, HomeController ctrl) {
    final magnetCtrl = TextEditingController();

    void submitMagnet() {
      if (ctrl.isAddingMagnet.value) return;
      final magnet = magnetCtrl.text.trim();
      if (magnet.isEmpty || !magnet.startsWith('magnet:')) {
        AppSnack.error('Please enter a valid magnet link');
        return;
      }
      Get.back();
      ctrl.addMagnet(magnet);
    }

    // Opens the OS file picker restricted to .torrent files and, once one
    // is chosen, closes this dialog and hands the path straight to
    // HomeController.addTorrentFile() — that method (and the underlying
    // SeedrApi.addTorrentFile()) is already implemented and wired up to
    // the same "adding" loading state / snackbars as addMagnet.
    Future<void> pickAndUploadTorrentFile() async {
      if (ctrl.isAddingMagnet.value) return;
      try {
        final result = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: ['torrent'],
          withData: false,
        );
        final path = result?.files.single.path;
        if (path == null) return; // user cancelled the picker
        Get.back();
        await ctrl.addTorrentFile(path);
      } catch (_) {
        AppSnack.error('Could not read that .torrent file. Please try again.');
      }
    }

    void cancelDialog() {
      if (!ctrl.isAddingMagnet.value) Get.back();
    }

    Get.dialog(
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.75),
      Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: Shortcuts(
          shortcuts: const <ShortcutActivator, Intent>{
            SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
            SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
          },
          child: Actions(
            actions: <Type, Action<Intent>>{
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  submitMagnet();
                  return null;
                },
              ),
              DismissIntent: CallbackAction<DismissIntent>(
                onInvoke: (_) {
                  cancelDialog();
                  return null;
                },
              ),
            },
            child: Focus(
              autofocus: false,
              child: Builder(
                builder: (context) {
                  return Container(
                    width: _dialogWidth(context),
                    height: 420,
                    decoration: BoxDecoration(
                      gradient: _bgGradient,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.6),
                          blurRadius: 24,
                          offset: const Offset(0, 10),
                        ),
                      ],
                    ),
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.add_link_rounded, color: accent, size: 32),
                            SizedBox(width: 12),
                            Text(
                              'Add Magnet',
                              style: TextStyle(
                                color: textColor,
                                fontWeight: FontWeight.bold,
                                fontSize: 24,
                                fontFamily: 'UberMove',
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 20),
                        Obx(
                          () => Neumorphic(
                            style: NeumorphicStyle(
                              depth: 4,
                              intensity: 0.9,
                              color: const Color(0xFF0E0E0E),
                              lightSource: LightSource.topLeft,
                              shadowLightColor: Colors.white12,
                              shadowDarkColor: Colors.black87,
                              boxShape: NeumorphicBoxShape.roundRect(BorderRadius.circular(12)),
                            ),
                            child: TextField(
                              controller: magnetCtrl,
                              autofocus: true,
                              enabled: !ctrl.isAddingMagnet.value,
                              minLines: 6,
                              maxLines: 6,
                              keyboardType: TextInputType.text,
                              textInputAction: TextInputAction.done,
                              onSubmitted: (_) => submitMagnet(),
                              style: const TextStyle(
                                color: textColor,
                                fontSize: 16,
                                fontFamily: 'UberMove',
                              ),
                              decoration: const InputDecoration(
                                hintText: 'magnet:?xt=urn:btih:...',
                                hintStyle: TextStyle(
                                  color: Colors.grey,
                                  fontSize: 16,
                                  fontFamily: 'UberMove',
                                ),
                                border: InputBorder.none,
                                contentPadding: EdgeInsets.symmetric(horizontal: 18, vertical: 18),
                              ),
                            ),
                          ),
                        ),
                        const Spacer(),
                        const Divider(color: Color(0x22FFFFFF), height: 1),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            const Expanded(
                              child: Text(
                                'Enter → Add    Esc → Cancel',
                                style: TextStyle(color: Colors.grey, fontSize: 13, fontFamily: 'UberMove'),
                              ),
                            ),
                            Obx(
                              () => NeumorphicButton(
                                onPressed: ctrl.isAddingMagnet.value ? null : cancelDialog,
                                minDistance: 5,
                                style: btnStyle.copyWith(
                                  color: const Color(0xFFD53B30),
                                  boxShape: NeumorphicBoxShape.roundRect(BorderRadius.circular(8)),
                                ),
                                padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
                                child: const Text(
                                  'Cancel',
                                  style: TextStyle(
                                    fontSize: 16,
                                    color: Colors.white,
                                    fontFamily: 'UberMove',
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Obx(
                              () => NeumorphicButton(
                                onPressed: ctrl.isAddingMagnet.value ? null : submitMagnet,
                                style: btnStyle.copyWith(
                                  boxShape: NeumorphicBoxShape.roundRect(BorderRadius.circular(8)),
                                ),
                                padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 12),
                                child: Text(
                                  ctrl.isAddingMagnet.value ? 'Adding...' : 'Add',
                                  style: TextStyle(
                                    color: ctrl.isAddingMagnet.value ? Colors.grey : Colors.white,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 16,
                                    fontFamily: 'UberMove',
                                  ),
                                ),
                              ),
                            ),
                            // ── Upload .torrent file ─────────────────────────
                            // Added after the Add button. Reuses
                            // ctrl.isAddingMagnet as its busy/disabled state
                            // (same flag addTorrentFile() already drives) and
                            // routes straight into HomeController.addTorrentFile(),
                            // which was already implemented and wired to
                            // SeedrApi.addTorrentFile().
                            const SizedBox(width: 12),
                            Obx(
                              () => NeumorphicButton(
                                onPressed: ctrl.isAddingMagnet.value ? null : pickAndUploadTorrentFile,
                                minDistance: 5,
                                style: btnStyle.copyWith(
                                  color: const Color(0xFF2A2A2A),
                                  boxShape: NeumorphicBoxShape.roundRect(BorderRadius.circular(8)),
                                ),
                                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.upload_file_rounded,
                                      size: 18,
                                      color: ctrl.isAddingMagnet.value ? Colors.grey : Colors.white,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      'Upload .torrent',
                                      style: TextStyle(
                                        color: ctrl.isAddingMagnet.value ? Colors.grey : Colors.white,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 14,
                                        fontFamily: 'UberMove',
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ─── Delete confirmation (works for a torrent OR a single file) ────────────
  static void confirmDelete(
    BuildContext context, {
    required String name,
    required VoidCallback onConfirm,
  }) {
    final focusNode = FocusNode(debugLabel: 'delete_dialog_focus');

    void doDelete() {
      Get.back();
      onConfirm();
    }

    void cancelDelete() => Get.back();

    Get.dialog(
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.75),
      Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: Shortcuts(
          shortcuts: const <ShortcutActivator, Intent>{
            SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
            SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
          },
          child: Actions(
            actions: <Type, Action<Intent>>{
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  doDelete();
                  return null;
                },
              ),
              DismissIntent: CallbackAction<DismissIntent>(
                onInvoke: (_) {
                  cancelDelete();
                  return null;
                },
              ),
            },
            child: Focus(
              autofocus: true,
              focusNode: focusNode,
              child: Builder(
                builder: (context) {
                  return Container(
                    width: _dialogWidth(context),
                    height: 320,
                    decoration: BoxDecoration(
                      gradient: _bgGradient,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.6),
                          blurRadius: 24,
                          offset: const Offset(0, 10),
                        ),
                      ],
                    ),
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.delete_outline_rounded, color: Color(0xFFFF6B6B), size: 32),
                            SizedBox(width: 12),
                            Text(
                              'Delete',
                              style: TextStyle(
                                color: textColor,
                                fontWeight: FontWeight.bold,
                                fontSize: 24,
                                fontFamily: 'UberMove',
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'Are you sure you want to permanently delete:',
                          style: TextStyle(color: Colors.grey, fontSize: 14, fontFamily: 'UberMove'),
                        ),
                        const SizedBox(height: 16),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.04),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.white.withValues(alpha: 0.05)),
                          ),
                          child: Text(
                            name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                              fontFamily: 'UberMove',
                            ),
                          ),
                        ),
                        const Spacer(),
                        const Divider(color: Color(0x22FFFFFF), height: 1),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            const Text(
                              'Enter → Delete    Esc → Cancel',
                              style: TextStyle(color: Colors.grey, fontSize: 13, fontFamily: 'UberMove'),
                            ),
                            const Spacer(),
                            NeumorphicButton(
                              onPressed: cancelDelete,
                              minDistance: 5,
                              style: btnStyle.copyWith(
                                boxShape: NeumorphicBoxShape.roundRect(BorderRadius.circular(8)),
                              ),
                              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
                              child: const Text(
                                'Cancel',
                                style: TextStyle(
                                  fontSize: 16,
                                  color: Colors.white,
                                  fontFamily: 'UberMove',
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            NeumorphicButton(
                              onPressed: doDelete,
                              minDistance: 5,
                              style: btnStyle.copyWith(
                                color: const Color(0xFFD53B30),
                                boxShape: NeumorphicBoxShape.roundRect(BorderRadius.circular(8)),
                              ),
                              padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 12),
                              child: const Text(
                                'Delete',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                  fontFamily: 'UberMove',
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    ).whenComplete(() => focusNode.dispose());
  }

  // ─── Download link bottom sheet (single file) ───────────────────────────────
  static Future<void> showDownloadLink(
    BuildContext context,
    SeedrApi api,
    String fileId,
  ) async {
    try {
      final url = await api.getFileDownload(fileId);
      _showDownloadSheet(context, api, url);
    } catch (e) {
      AppSnack.error(e.toString().replaceAll('Exception: ', ''));
    }
  }

  // ─── Download link bottom sheet (whole folder, as an archive/zip) ──────────
  // Backed by GET /download/archive/{uniq}, where uniq is the folder's id.
  // Shares the exact same bottom-sheet UI as showDownloadLink so folders and
  // files look and behave identically apart from how the URL is resolved.
  static Future<void> showFolderDownloadLink(
    BuildContext context,
    SeedrApi api,
    String folderId,
  ) async {
    try {
      final url = await api.getFolderArchiveDownload(folderId);
      _showDownloadSheet(context, api, url);
    } catch (e) {
      AppSnack.error(e.toString().replaceAll('Exception: ', ''));
    }
  }

  static void _showDownloadSheet(BuildContext context, SeedrApi api, String url) {
    Get.bottomSheet(
      FractionallySizedBox(
        widthFactor: 1.0,
        child: Container(
          width: double.infinity,
          decoration: BoxDecoration(
            gradient: _bgGradient,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.6),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 50,
                        height: 5,
                        margin: const EdgeInsets.only(bottom: 18),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                    const Row(
                      children: [
                        Icon(Icons.link_rounded, color: accent, size: 32),
                        SizedBox(width: 10),
                        Text(
                          'Download Link',
                          style: TextStyle(
                            color: textColor,
                            fontWeight: FontWeight.bold,
                            fontSize: 22,
                            fontFamily: 'UberMove',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      child: Neumorphic(
                        style: NeumorphicStyle(
                          depth: 4,
                          intensity: 0.9,
                          color: const Color(0xFF0E0E0E),
                          lightSource: LightSource.topLeft,
                          shadowLightColor: Colors.white10,
                          shadowDarkColor: Colors.black87,
                          boxShape: NeumorphicBoxShape.roundRect(BorderRadius.circular(12)),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: SelectableText(
                            url,
                            style: const TextStyle(color: Colors.grey, fontSize: 15, fontFamily: 'UberMove'),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: NeumorphicButton(
                            onPressed: () {
                              Clipboard.setData(ClipboardData(text: url));
                              Get.back();
                              AppSnack.success('Link copied to clipboard');
                            },
                            minDistance: 3,
                            style: btnStyle.copyWith(
                              boxShape: NeumorphicBoxShape.roundRect(BorderRadius.circular(6)),
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            child: const Center(
                              child: Text(
                                'Copy Link',
                                style: TextStyle(color: Colors.white, fontFamily: 'UberMove', fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: NeumorphicButton(
                            onPressed: () async {
                              Get.back();
                              try {
                                final short = await api.shortUrl(url);
                                Clipboard.setData(ClipboardData(text: short));
                                AppSnack.success('Short URL copied');
                              } catch (_) {
                                AppSnack.error('URL shortening failed');
                              }
                            },
                            minDistance: 3,
                            style: btnStyle.copyWith(
                              boxShape: NeumorphicBoxShape.roundRect(BorderRadius.circular(6)),
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            child: const Center(
                              child: Text(
                                'Short & Copy',
                                style: TextStyle(color: Colors.white, fontFamily: 'UberMove', fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: NeumorphicButton(
                        onPressed: () async {
                          Get.back();
                          final uri = Uri.parse(url);
                          if (await canLaunchUrl(uri)) {
                            await launchUrl(uri, mode: LaunchMode.externalApplication);
                          } else {
                            AppSnack.error('Could not open link');
                          }
                        },
                        minDistance: 3,
                        style: btnStyle.copyWith(
                          color: accent,
                          boxShape: NeumorphicBoxShape.roundRect(BorderRadius.circular(6)),
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        child: const Center(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.open_in_browser_rounded, color: Colors.white, size: 18),
                              SizedBox(width: 8),
                              Text(
                                'Download',
                                style: TextStyle(color: Colors.white, fontFamily: 'UberMove', fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      ignoreSafeArea: false,
    );
  }
}