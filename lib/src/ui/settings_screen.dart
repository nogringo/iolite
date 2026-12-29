import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show appBuildName;
import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../config.dart';
import '../push/push_subscriptions.dart';
import '../services.dart';
import '../updates.dart';
import 'backup_dialog.dart';
import 'centered_scroll.dart';
import 'delete_account_dialog.dart';
import 'edit_profile_screen.dart';
import 'keys_screen.dart';
import 'l10n.dart';
import 'language_dialog.dart';
import 'moderation.dart';
import 'notifications_dialog.dart';
import 'pending_requests.dart';
import 'profile_widgets.dart';

/// What the user sets for the identity of [session], and for this device.
class SettingsScreen extends StatelessWidget {
  static const _maxWidth = 620.0;
  static const _gutter = 20.0;
  static const _columnWidth = _maxWidth + 2 * _gutter;

  final Session session;

  /// Null where iolite cannot be woken for new messages.
  final PushSubscriptions? push;

  /// Null where a store updates iolite.
  final Updates? updates;

  const SettingsScreen({
    super.key,
    required this.session,
    this.push,
    this.updates,
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final l10n = context.l10n;
    final services = session.services;
    final chat = session.chat!;
    final scheme = Theme.of(context).colorScheme;
    final quiet = TextStyle(color: scheme.onSurfaceVariant);
    // from edge to edge, a row needs no corners
    final shape = MediaQuery.sizeOf(context).width > _columnWidth
        ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))
        : null;

    void open(Widget screen) =>
        Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => screen));

    Widget entry(
      Widget leading,
      String title,
      VoidCallback onTap, {
      Widget? value,
      String? hint,
      Color? color,
    }) => ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: _gutter),
      shape: shape,
      iconColor: color,
      textColor: color,
      leading: leading,
      // a value too long for the line goes under the title
      title: Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: 16,
        children: [Text(title), ?value],
      ),
      subtitle: hint == null ? null : Text(hint),
      onTap: onTap,
    );

    return Scaffold(
      appBar: ColumnAppBar(
        title: Text(l10n.settings),
        maxWidth: _maxWidth,
        gutter: _gutter,
      ),
      body: BelowRequests(
        child: CenteredScroll(
          maxWidth: _columnWidth,
          padding: const EdgeInsets.only(top: 8, bottom: 40),
          alignment: Alignment.topCenter,
          child: Column(
            children: [
              entry(
                Avatar(
                  profiles: services.profiles,
                  pubkey: session.pubkey,
                  radius: 12,
                ),
                l10n.editProfile,
                () => openProfile(context, session.profile!),
                value: ProfileName(
                  profiles: services.profiles,
                  pubkey: session.pubkey,
                  style: quiet,
                ),
              ),
              if (canBackUp(session))
                entry(
                  const Icon(Icons.key_outlined),
                  backUpLabel(session, l10n),
                  () => showBackupDialog(context, session),
                  value: session.backupDue
                      ? Text(
                          l10n.notBackedUpYet,
                          style: TextStyle(color: scheme.error),
                        )
                      : Text(l10n.backedUp, style: quiet),
                ),
              if (push case final push?)
                entry(
                  const Icon(Icons.notifications_outlined),
                  l10n.notifications,
                  () => showNotificationsDialog(context, chat, push),
                ),
              entry(
                const Icon(Icons.block),
                l10n.blockedAccounts,
                () =>
                    open(BlockedScreen(chat: chat, profiles: session.profiles)),
              ),
              _HiddenAddressTile(services: services, chat: chat, shape: shape),
              entry(
                const Icon(Icons.language),
                l10n.language,
                () => showLanguageDialog(context, services.language),
                value: ValueListenableBuilder(
                  valueListenable: services.language,
                  builder: (_, picked, _) => Text(
                    picked == null
                        ? l10n.systemLanguage
                        : lookupAppLocalizations(picked).languageName,
                    style: quiet,
                  ),
                ),
              ),
              // the web only asks its own site
              if (updates case final updates? when !kIsWeb)
                ListenableBuilder(
                  listenable: updates,
                  builder: (_, _) => SwitchListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: _gutter,
                    ),
                    shape: shape,
                    secondary: const Icon(Icons.update),
                    title: Text(l10n.updates),
                    subtitle: Text(l10n.updatesHint),
                    value: updates.isOn,
                    onChanged: updates.setOn,
                  ),
                ),
              entry(
                const Icon(Icons.tune),
                l10n.advanced,
                () => open(KeysScreen(session: session)),
                hint: l10n.advancedHint,
              ),
              const Divider(height: 17, indent: _gutter, endIndent: _gutter),
              entry(
                const Icon(Icons.delete_outline),
                l10n.deleteAccount,
                () => showDeleteAccountDialog(context, session),
                color: scheme.error,
              ),
              if (appBuildName case final version?)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Text('$appName $version', style: quiet),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HiddenAddressTile extends StatefulWidget {
  final Services services;
  final ChatService chat;
  final ShapeBorder? shape;

  const _HiddenAddressTile({
    required this.services,
    required this.chat,
    required this.shape,
  });

  @override
  State<_HiddenAddressTile> createState() => _HiddenAddressTileState();
}

class _HiddenAddressTileState extends State<_HiddenAddressTile> {
  /// Null until it is known.
  bool? _isOffered;

  @override
  void initState() {
    super.initState();
    if (widget.services.hiddenAddress.value) _look();
  }

  Future<void> _look() async {
    final isOffered = await widget.services.callRelays.isOffered(widget.chat);
    if (mounted) setState(() => _isOffered = isOffered);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder(
      valueListenable: widget.services.hiddenAddress,
      builder: (_, isHidden, _) => SwitchListTile(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: SettingsScreen._gutter,
        ),
        shape: widget.shape,
        secondary: const Icon(Icons.phone_locked_outlined),
        title: Text(l10n.hideAddress),
        subtitle: isHidden && _isOffered == false
            ? Text(
                l10n.hideAddressUnavailable,
                style: TextStyle(color: scheme.error),
              )
            : Text(l10n.hideAddressHint),
        value: isHidden,
        onChanged: (isHidden) {
          widget.services.hiddenAddress.set(isHidden);
          if (isHidden) _look();
        },
      ),
    );
  }
}
