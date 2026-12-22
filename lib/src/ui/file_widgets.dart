import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mime/mime.dart';

import '../chat/chat_service.dart';
import '../chat/models.dart';
import '../chat/pending_file.dart';
import '../media_metadata.dart';
import 'l10n.dart';
import 'media_player.dart';
import 'media_types.dart';
import 'menu_item.dart';
import 'pasted_files.dart';
import 'playable_media.dart';

String formatBytes(AppLocalizations l10n, int bytes) => bytes < 999500
    ? l10n.kilobytes(max(1, (bytes / 1000).round()))
    : l10n.megabytes(bytes / 1000000);

/// What the file of a message is called where it is not shown.
String fileLabel(AppLocalizations l10n, ChatFile file) {
  if (file.isImage) return l10n.image;
  if (file.isVideo) return l10n.video;
  if (file.isAudio) return l10n.audio;
  return file.isPdf ? 'PDF' : l10n.file;
}

String fileProblemText(
  AppLocalizations l10n,
  ChatFileProblem problem, [
  String? details,
]) => switch (problem) {
  ChatFileProblem.tooLarge => l10n.fileTooLarge(kMaxFileBytes ~/ 1000000),
  ChatFileProblem.notUploaded => l10n.fileNotUploaded(details ?? ''),
  ChatFileProblem.notFound => l10n.fileNotFound,
  ChatFileProblem.gone => l10n.fileGone,
  ChatFileProblem.damaged => l10n.fileDamaged,
};

IconData _iconOf(String mimeType) {
  if (mimeType.startsWith('image/')) return Icons.image_outlined;
  if (mimeType.startsWith('video/')) return Icons.movie_outlined;
  if (mimeType.startsWith('audio/')) return Icons.audiotrack_outlined;
  return mimeType == 'application/pdf'
      ? Icons.picture_as_pdf_outlined
      : Icons.insert_drive_file_outlined;
}

/// A file the user picked, read and ready to send.
class Attachment {
  final String name;
  final Uint8List bytes;
  final String mimeType;

  /// In pixels, for an image this device can decode.
  final int? width, height;

  /// It may still say where and when a camera took it.
  final bool keepsMetadata;

  const Attachment({
    required this.name,
    required this.bytes,
    required this.mimeType,
    this.width,
    this.height,
    this.keepsMetadata = false,
  });

  bool get isImage => mimeType.startsWith('image/');
}

/// Has the user pick a file, from the gallery of a phone when [fromGallery].
/// Null when they pick none. Throws a [ChatFileException] for a file over
/// [kMaxFileBytes], before it is read.
Future<Attachment?> pickAttachment({bool fromGallery = false}) async {
  final picked = await FilePicker.pickFile(
    type: fromGallery ? FileType.image : FileType.any,
  );
  if (picked == null) return null;
  final length = picked.lengthSync() ?? await picked.length();
  if (length != null && length > kMaxFileBytes) {
    throw const ChatFileException(ChatFileProblem.tooLarge);
  }
  return attachmentOf(picked.name, await picked.readAsBytes());
}

/// The image or the file in the clipboard, null when it holds neither.
/// Throws a [ChatFileException] for a file over [kMaxFileBytes].
Future<Attachment?> pasteAttachment() async {
  final pasted = await clipboardFile();
  return pasted == null ? null : attachmentOf(pasted.name, pasted.bytes);
}

/// What [bytes] are goes by what they start with, then by the extension of
/// [name]. A photo or a film loses what its camera wrote beside the picture,
/// such as the place. Throws a [ChatFileException] over [kMaxFileBytes].
Future<Attachment> attachmentOf(String name, Uint8List bytes) async {
  if (bytes.length > kMaxFileBytes) {
    throw const ChatFileException(ChatFileProblem.tooLarge);
  }
  final mimeType = _mimeTypeOf(name, bytes);
  final isImage = mimeType.startsWith('image/');
  final clean = withoutMetadata(bytes, mimeType);
  // drawn again, it has its pixels alone
  final redrawn = clean == null && isImage ? await _redrawn(bytes) : null;
  final sent = clean ?? redrawn ?? bytes;
  final size = isImage ? await _imageSize(sent) : null;
  return Attachment(
    name: name,
    bytes: sent,
    mimeType: redrawn == null ? mimeType : 'image/png',
    width: size?.$1,
    height: size?.$2,
    keepsMetadata: clean == null && redrawn == null,
  );
}

String _mimeTypeOf(String name, Uint8List bytes) {
  final byStart =
      lookupMimeType(
        name,
        headerBytes: Uint8List.sublistView(
          bytes,
          0,
          min(bytes.length, defaultMagicNumbersMaxLength),
        ),
      ) ??
      'application/octet-stream';
  // a sound in an MP4 starts like a film
  final byName = lookupMimeType(name);
  return byStart.startsWith('video/') && (byName?.startsWith('audio/') ?? false)
      ? byName!
      : byStart;
}

Future<Uint8List?> _redrawn(Uint8List bytes) async {
  try {
    return await _drawnAsPng(bytes);
  } catch (_) {
    return null;
  }
}

/// Decoded, so that a photo its camera turned has the size it is shown at.
Future<(int, int)?> _imageSize(Uint8List bytes) async {
  try {
    final codec = await ui.instantiateImageCodec(bytes);
    final image = (await codec.getNextFrame()).image;
    final size = (image.width, image.height);
    image.dispose();
    codec.dispose();
    return size;
  } catch (_) {
    return null;
  }
}

/// Has the paste shortcut of the fields under it try [onPaste] first, and
/// paste text as usual when it answers false. A field pastes only text, so
/// an image in the clipboard would otherwise do nothing.
class PasteAttachments extends StatelessWidget {
  final Future<bool> Function() onPaste;
  final Widget child;

  const PasteAttachments({
    super.key,
    required this.onPaste,
    required this.child,
  });

  @override
  Widget build(BuildContext context) =>
      Actions(actions: {PasteTextIntent: _PasteAction(onPaste)}, child: child);
}

class _PasteAction extends ContextAction<PasteTextIntent> {
  final Future<bool> Function() onPaste;

  _PasteAction(this.onPaste);

  @override
  Object? invoke(PasteTextIntent intent, [BuildContext? context]) {
    // only set while this runs
    final pasteText = callingAction;
    onPaste().then((pasted) {
      if (!pasted && (context?.mounted ?? true)) pasteText?.invoke(intent);
    });
    return null;
  }
}

/// The file that waits above the message field to be sent.
class AttachmentBar extends StatelessWidget {
  final Attachment attachment;
  final bool sending;
  final VoidCallback onRemove;

  const AttachmentBar({
    super.key,
    required this.attachment,
    required this.sending,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final icon = Icon(_iconOf(attachment.mimeType));
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox.square(
              dimension: 44,
              child: attachment.isImage
                  ? Image.memory(
                      attachment.bytes,
                      fit: BoxFit.cover,
                      cacheWidth: 132,
                      excludeFromSemantics: true,
                      errorBuilder: (_, _, _) => icon,
                    )
                  : icon,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  attachment.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  formatBytes(l10n, attachment.bytes.length),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (attachment.keepsMetadata)
                  Text(
                    l10n.metadataKept,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
          if (sending)
            Padding(
              padding: const EdgeInsets.all(14),
              child: SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  semanticsLabel: l10n.sendingFile,
                ),
              ),
            )
          else
            IconButton(
              tooltip: l10n.removeAttachment,
              icon: const Icon(Icons.close),
              onPressed: onRemove,
            ),
        ],
      ),
    );
  }
}

/// A file that waits for a server to answer, or that none took since.
class PendingFileBar extends StatelessWidget {
  final PendingFile file;
  final VoidCallback onTryAgain;
  final VoidCallback onRemove;

  const PendingFileBar({
    super.key,
    required this.file,
    required this.onTryAgain,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final refusal = file.refusal;
    final size = file.file.size;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(_iconOf(file.file.mimeType)),
          const SizedBox(width: 12),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    [
                      fileLabel(l10n, file.file),
                      if (size != null) formatBytes(l10n, size),
                    ].join(', '),
                  ),
                  Text(
                    switch (refusal) {
                      null => l10n.fileWaiting,
                      ChatFileException(:final problem, :final details) =>
                        fileProblemText(l10n, problem, details),
                      _ => l10n.notSent('$refusal'),
                    },
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: refusal == null
                          ? theme.colorScheme.onSurfaceVariant
                          : theme.colorScheme.error,
                    ),
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            tooltip: l10n.tryAgain,
            icon: const Icon(Icons.refresh),
            onPressed: onTryAgain,
          ),
          IconButton(
            tooltip: l10n.removeAttachment,
            icon: const Icon(Icons.close),
            onPressed: onRemove,
          ),
        ],
      ),
    );
  }
}

/// The file of a message, in its bubble. An image shows itself and opens
/// larger, a sound and a film play, anything else is saved to the device.
class FileContent extends StatefulWidget {
  final ChatService chat;
  final ChatMessage message;
  final Color foreground;

  /// Whether an image is downloaded before the user asks: its server learns
  /// the address of who reads it.
  final bool loadsImage;

  const FileContent({
    super.key,
    required this.chat,
    required this.message,
    required this.foreground,
    required this.loadsImage,
  });

  @override
  State<FileContent> createState() => _FileContentState();
}

class _FileContentState extends State<FileContent> {
  Uint8List? _bytes;
  Future<Uint8List?>? _loading;
  ChatFileException? _problem;

  /// Why the last copy or save did not happen.
  String Function(AppLocalizations)? _notDone;

  ChatFile get _file => widget.message.file!;

  @override
  void initState() {
    super.initState();
    _bytes = widget.chat.openedFile(widget.message);
    if (_bytes == null && _file.isImage && widget.loadsImage) {
      _loading = _open();
    }
  }

  Future<Uint8List?> _load() {
    final bytes = _bytes;
    if (bytes != null) return Future.value(bytes);
    final loading = _loading ?? _open();
    setState(() {
      _loading = loading;
      _problem = null;
      _notDone = null;
    });
    return loading;
  }

  Future<Uint8List?> _open() async {
    Uint8List? bytes;
    ChatFileException? problem;
    try {
      bytes = await widget.chat.openFile(widget.message);
    } on ChatFileException catch (e) {
      problem = e;
    }
    if (mounted) {
      setState(() {
        _bytes = bytes;
        _problem = problem;
        _loading = null;
      });
    }
    return bytes;
  }

  Future<void> _save() async {
    final bytes = await _load();
    if (bytes == null) return;
    final extension = extensionOf(_file.mimeType);
    var saved = true;
    try {
      await FilePicker.saveFile(
        fileName: 'iolite-${widget.message.id.substring(0, 8)}.$extension',
        bytes: bytes,
        mimeType: _file.mimeType,
      );
    } on Exception {
      saved = false;
    }
    if (!mounted) return;
    setState(() => _notDone = saved ? null : (l10n) => l10n.fileNotSaved);
  }

  Future<void> _copy(Uint8List bytes) async {
    final l10n = context.l10n;
    final view = View.of(context);
    final direction = Directionality.of(context);
    final copied = await _copyImage(bytes);
    if (!mounted) return;
    setState(() => _notDone = copied ? null : (l10n) => l10n.imageNotCopied);
    // nothing on the screen says so
    if (copied) SemanticsService.sendAnnouncement(view, l10n.copied, direction);
  }

  void _view(Uint8List bytes) => showDialog<void>(
    context: context,
    builder: (_) => _ImageViewer(bytes: bytes, onSave: _save),
  );

  Future<void> _watch() async {
    final bytes = await _load();
    if (bytes == null || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) =>
          VideoViewer(bytes: bytes, mimeType: _file.mimeType, onSave: _save),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    if (_file.isAudio) return _audio(context);
    if (_file.isVideo && playsVideo) return _video(context);
    if (!_file.isImage) return _tile(context);
    return bytes == null ? _placeholder(context) : _image(context, bytes);
  }

  Widget _image(BuildContext context, Uint8List bytes) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      _ImageActions(
        onCopy: () => _copy(bytes),
        onSave: _save,
        child: Semantics(
          button: true,
          label: '${context.l10n.image}, ${context.l10n.openImage}',
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => _view(bytes),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: 280,
                    maxHeight: 320,
                  ),
                  child: Image.memory(
                    bytes,
                    cacheWidth: (280 * MediaQuery.devicePixelRatioOf(context))
                        .round(),
                    gaplessPlayback: true,
                    excludeFromSemantics: true,
                    // a format this device does not draw can still be saved
                    errorBuilder: (context, _, _) => _tile(context),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      if (_problemIn(context.l10n) case final problem?) _problemText(problem),
    ],
  );

  Widget _audio(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: AudioPlayerBar(
          mimeType: _file.mimeType,
          load: _load,
          foreground: widget.foreground,
          description: _description(context),
        ),
      ),
      const SizedBox(width: 4),
      _saveButton(context),
    ],
  );

  Widget _video(BuildContext context) {
    final l10n = context.l10n;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: l10n.play,
          color: widget.foreground,
          onPressed: _loading == null ? _watch : null,
          icon: _loading == null
              ? const Icon(Icons.play_circle_outline, size: 32)
              : _progress(),
        ),
        const SizedBox(width: 4),
        Flexible(child: _description(context)),
        const SizedBox(width: 4),
        _saveButton(context),
      ],
    );
  }

  Widget _saveButton(BuildContext context) => IconButton(
    tooltip: context.l10n.save,
    color: widget.foreground,
    onPressed: _loading == null ? _save : null,
    icon: const Icon(Icons.download_outlined),
  );

  Widget _progress() => SizedBox.square(
    dimension: 20,
    child: CircularProgressIndicator(strokeWidth: 2, color: widget.foreground),
  );

  /// Takes the room of the image, so the messages do not move when it comes.
  Widget _placeholder(BuildContext context) {
    final l10n = context.l10n;
    final (width, height) = (_file.width ?? 0, _file.height ?? 0);
    final ratio = width > 0 && height > 0 ? width / height : 4 / 3;
    final style = TextButton.styleFrom(foregroundColor: widget.foreground);
    final Widget child;
    if (_loading != null) {
      child = SizedBox.square(
        dimension: 24,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          color: widget.foreground,
          semanticsLabel: l10n.image,
        ),
      );
    } else if (_problemIn(context.l10n) case final problem?) {
      child = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _problemText(problem),
          TextButton(
            style: style,
            onPressed: _load,
            child: Text(l10n.tryAgain),
          ),
        ],
      );
    } else {
      child = TextButton.icon(
        style: style,
        onPressed: _load,
        icon: const Icon(Icons.image_outlined),
        label: Text(l10n.showImage),
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 240, minHeight: 120),
      child: AspectRatio(
        aspectRatio: ratio.clamp(0.75, 2).toDouble(),
        child: Center(child: child),
      ),
    );
  }

  /// What the file is, and its size or what went wrong.
  Widget _description(BuildContext context) {
    final l10n = context.l10n;
    final size = _file.size;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          fileLabel(l10n, _file),
          style: TextStyle(
            color: widget.foreground,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (_problemIn(l10n) case final problem?)
          _problemText(problem)
        else if (size != null)
          Text(
            formatBytes(l10n, size),
            style: TextStyle(
              color: widget.foreground.withValues(alpha: 0.8),
              fontSize: 12,
            ),
          ),
      ],
    );
  }

  Widget _tile(BuildContext context) {
    final l10n = context.l10n;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: _loading == null ? _save : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(_iconOf(_file.mimeType), color: widget.foreground, size: 32),
              const SizedBox(width: 10),
              Flexible(child: _description(context)),
              const SizedBox(width: 14),
              if (_loading != null)
                _progress()
              else
                Icon(
                  Icons.download_outlined,
                  color: widget.foreground,
                  semanticLabel: l10n.save,
                ),
            ],
          ),
        ),
      ),
    );
  }

  String? _problemIn(AppLocalizations l10n) {
    if (_notDone case final notDone?) return notDone(l10n);
    final problem = _problem;
    return problem == null
        ? null
        : fileProblemText(l10n, problem.problem, problem.details);
  }

  Widget _problemText(String problem) => Semantics(
    liveRegion: true,
    child: Text(
      problem,
      style: TextStyle(color: widget.foreground, fontSize: 12),
    ),
  );
}

/// [bytes] as a PNG, the one image format every clipboard takes.
Future<Uint8List> _pngOf(Uint8List bytes) async {
  const signature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  if (bytes.length > 8 &&
      listEquals(Uint8List.sublistView(bytes, 0, 8), signature)) {
    return bytes;
  }
  return _drawnAsPng(bytes);
}

/// Throws when this device does not draw [bytes].
Future<Uint8List> _drawnAsPng(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final image = (await codec.getNextFrame()).image;
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  codec.dispose();
  return Uint8List.sublistView(png!);
}

/// Puts an image in the clipboard. False when this device does not draw it
/// or refuses the copy.
Future<bool> _copyImage(Uint8List bytes) async {
  try {
    await copyImage(await _pngOf(bytes));
    return true;
  } catch (_) {
    return false;
  }
}

/// Opens the menu of an image where it is right-clicked or pressed long, and
/// in its middle for the menu key.
class _ImageActions extends StatelessWidget {
  final VoidCallback onCopy;
  final VoidCallback onSave;
  final Widget child;

  const _ImageActions({
    required this.onCopy,
    required this.onSave,
    required this.child,
  });

  Future<void> _menu(BuildContext context, Offset at) async {
    final l10n = context.l10n;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final action = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(
        at & Size.zero,
        Offset.zero & overlay.size,
      ),
      items: [
        if (canCopyImages) MenuItem(value: onCopy, child: Text(l10n.copyImage)),
        MenuItem(value: onSave, child: Text(l10n.save)),
      ],
    );
    action?.call();
  }

  @override
  Widget build(BuildContext context) {
    void menuAtCenter() {
      final box = context.findRenderObject()! as RenderBox;
      _menu(context, box.localToGlobal(box.size.center(Offset.zero)));
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.contextMenu): menuAtCenter,
        const SingleActivator(LogicalKeyboardKey.f10, shift: true):
            menuAtCenter,
      },
      child: Semantics(
        onLongPress: menuAtCenter,
        onLongPressHint: context.l10n.showActions,
        child: GestureDetector(
          excludeFromSemantics: true,
          onLongPressStart: (details) => _menu(context, details.globalPosition),
          onSecondaryTapUp: (details) => _menu(context, details.globalPosition),
          child: child,
        ),
      ),
    );
  }
}

class _ImageViewer extends StatefulWidget {
  final Uint8List bytes;
  final VoidCallback onSave;

  const _ImageViewer({required this.bytes, required this.onSave});

  @override
  State<_ImageViewer> createState() => _ImageViewerState();
}

class _ImageViewerState extends State<_ImageViewer> {
  /// Null until the image is copied, then whether it was.
  bool? _copied;
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    final copied = await _copyImage(widget.bytes);
    if (!mounted) return;
    setState(() => _copied = copied);
    _reset?.cancel();
    _reset = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _copied = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final style = IconButton.styleFrom(
      backgroundColor: Colors.black54,
      foregroundColor: Colors.white,
    );
    return CallbackShortcuts(
      bindings: {
        if (canCopyImages) ...{
          const SingleActivator(LogicalKeyboardKey.keyC, meta: true): _copy,
          const SingleActivator(LogicalKeyboardKey.keyC, control: true): _copy,
        },
      },
      child: Dialog.fullscreen(
        backgroundColor: Colors.black,
        child: Stack(
          children: [
            Positioned.fill(
              child: _ImageActions(
                onCopy: _copy,
                onSave: widget.onSave,
                child: InteractiveViewer(
                  maxScale: 8,
                  child: Center(
                    child: Image.memory(
                      widget.bytes,
                      semanticLabel: l10n.image,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: SafeArea(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (canCopyImages) ...[
                          Semantics(
                            liveRegion: _copied == true,
                            child: IconButton(
                              style: style,
                              tooltip: _copied == true
                                  ? l10n.copied
                                  : l10n.copyImage,
                              icon: Icon(
                                _copied == true ? Icons.check : Icons.copy,
                              ),
                              onPressed: _copy,
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        IconButton(
                          style: style,
                          tooltip: l10n.save,
                          icon: const Icon(Icons.download_outlined),
                          onPressed: widget.onSave,
                        ),
                        const SizedBox(width: 8),
                        IconButton(
                          style: style,
                          autofocus: true,
                          tooltip: l10n.close,
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                    if (_copied == false)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            l10n.imageNotCopied,
                            style: const TextStyle(color: Colors.white),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
