import 'dart:typed_data';

import 'package:dostr_core/dostr_core.dart';
import 'package:material_ui/material_ui.dart';

import '../profile_editor.dart';
import '../profiles.dart';
import '../storage/asked_files.dart';
import 'avatar_picture.dart';
import 'centered_scroll.dart';
import 'file_widgets.dart';
import 'form_widgets.dart';
import 'given_file.dart';
import 'l10n.dart';
import 'lost_files.dart';
import 'pending_requests.dart';
import 'profile_widgets.dart';
import 'theme.dart';

/// Opens the profile, with the [name] typed and the picture [given] before
/// Android ended iolite.
void openProfile(
  BuildContext context,
  ProfileEditor editor, {
  String? name,
  GivenFiles? given,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => EditProfileScreen(editor: editor, name: name, given: given),
  ),
);

/// Changes the name and the picture others see next to the identity.
class EditProfileScreen extends StatefulWidget {
  final ProfileEditor editor;

  /// What the user typed already, in place of the name of the profile.
  final String? name;

  /// The picture they picked already.
  final GivenFiles? given;

  const EditProfileScreen({
    super.key,
    required this.editor,
    this.name,
    this.given,
  });

  @override
  State<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends State<EditProfileScreen> {
  final _name = TextEditingController();
  Nip01Event? _current;
  var _profile = const Profile();
  var _loading = true;

  /// Why the profile was not read. Nothing is saved then.
  String? _notRead;
  Uint8List? _newPicture;
  var _removePicture = false;
  var _busy = false;
  String? _error;
  late final _request = FilesRequest(widget.editor.asked);
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () async => _show(await _request.lost()),
    );
    if (widget.given case final given?) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _show(given));
    }
    _load();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _notRead = null;
    });
    try {
      final current = await widget.editor.read();
      if (!mounted) return;
      _current = current;
      _profile = current == null
          ? const Profile()
          : Profile.fromContent(current.content);
      _name.text = widget.name ?? _profile.name ?? '';
    } on ProfileNotReadException catch (e) {
      _notRead = e.reason;
    }
    if (mounted) setState(() => _loading = false);
  }

  ImageProvider? get _picture {
    final picked = _newPicture;
    if (picked != null) return MemoryImage(picked);
    final current = _profile.picture;
    return current == null || _removePicture ? null : NetworkImage(current);
  }

  bool get _changed =>
      _newPicture != null ||
      _removePicture ||
      _name.text.trim() != (_profile.name ?? '');

  Future<void> _choosePicture() async {
    final l10n = context.l10n;
    setState(() => _error = null);
    try {
      await _show(
        await _request.ask(pickImage, purpose: ForProfile(_name.text)),
      );
    } on Exception catch (e) {
      if (mounted) setState(() => _error = givenFileProblemText(l10n, e));
    }
  }

  /// Shows the picture of [given], or says why it cannot.
  Future<void> _show(GivenFiles given) async {
    final file = given.files.firstOrNull;
    if (!mounted || file == null) return given.discard();
    final l10n = context.l10n;
    Uint8List? picture;
    String? error;
    try {
      final copy = await file.copy();
      try {
        picture = await avatarPictureOf(await copy.read());
      } finally {
        await copy.discard();
      }
      if (picture == null) error = l10n.notAnImage;
    } catch (e) {
      // what a browser throws is no Exception
      error = givenFileProblemText(l10n, e);
    }
    await given.discard();
    if (!mounted) return;
    setState(() {
      _error = error;
      if (picture == null) return;
      _newPicture = picture;
      _removePicture = false;
    });
  }

  Future<void> _save() async {
    final l10n = context.l10n;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.editor.save(
        current: _current,
        name: _name.text.trim(),
        picture: _newPicture,
        removePicture: _removePicture,
      );
      if (mounted) Navigator.of(context).pop();
    } on PictureNotUploadedException catch (e) {
      _error = l10n.fileNotUploaded(e.details);
    } on Exception catch (e) {
      _error = l10n.notSaved('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: ColumnAppBar(
        title: Text(l10n.editProfile),
        maxWidth: 440,
        gutter: 24,
      ),
      body: SafeArea(
        child: _loading
            ? Center(
                child: CircularProgressIndicator(semanticsLabel: l10n.loading),
              )
            : BelowRequests(
                child: CenteredScroll(
                  maxWidth: 440,
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
                  alignment: Alignment.topCenter,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: _notRead == null
                        ? _form(l10n)
                        : [
                            ErrorText(l10n.profileNotRead(_notRead!)),
                            const SizedBox(height: 16),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: FilledButton(
                                onPressed: _load,
                                child: Text(l10n.tryAgain),
                              ),
                            ),
                          ],
                  ),
                ),
              ),
      ),
    );
  }

  List<Widget> _form(AppLocalizations l10n) {
    final picture = _picture;
    final name = _name.text.trim();
    return [
      Center(
        child: AvatarCircle(
          pubkey: widget.editor.me,
          name: name.isEmpty ? null : name,
          picture: picture,
          radius: 48,
        ),
      ),
      const SizedBox(height: 8),
      Wrap(
        alignment: WrapAlignment.center,
        children: [
          TextButton(
            onPressed: _busy ? null : _choosePicture,
            child: Text(l10n.choosePicture),
          ),
          if (picture != null)
            TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                      _newPicture = null;
                      _removePicture = true;
                    }),
              child: Text(l10n.removePicture),
            ),
        ],
      ),
      const SizedBox(height: 16),
      TextField(
        controller: _name,
        enabled: !_busy,
        textCapitalization: TextCapitalization.words,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          labelText: l10n.name,
          helperText: l10n.nameHelper,
        ),
      ),
      const SizedBox(height: 20),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 5, right: 12),
            child: KeyMark(KeyAxis.identity),
          ),
          Expanded(
            child: Text(
              l10n.profileIsPublic,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
      const SizedBox(height: 20),
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton(
          onPressed: _busy || !_changed ? null : _save,
          child: Text(l10n.save),
        ),
      ),
      if (_error != null) ...[const SizedBox(height: 12), ErrorText(_error!)],
      if (_busy) ...[
        const SizedBox(height: 16),
        LinearProgressIndicator(semanticsLabel: l10n.working),
      ],
    ];
  }
}
