import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/motion/haptics.dart';
import '../../../core/motion/nexmile_loader.dart';
import '../../../core/push/open_chat.dart';
import '../../../core/router/app_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../generated/l10n/app_localizations.dart';
import '../../auth/data/auth_failure.dart';
import '../../catalogue/presentation/widgets/voice_search_sheet.dart';
import '../data/rider_chat_models.dart';
import '../data/rider_chat_repository.dart';
import '../state/rider_chat_controller.dart';
import 'quick_replies.dart';

/// The customer's chat with the delivery partner carrying their order:
/// typed messages, spoken ones turned into text, and one-tap quick replies.
///
/// Opened from the tracking screen's Message button, or from a chat
/// notification. The partner is usually riding, and the screen says so
/// rather than letting a slow answer read as being ignored.
class RiderChatScreen extends StatefulWidget {
  const RiderChatScreen({super.key, required this.args});

  final RiderChatArgs args;

  @override
  State<RiderChatScreen> createState() => _RiderChatScreenState();
}

class _RiderChatScreenState extends State<RiderChatScreen> {
  late final RiderChatController _chat = RiderChatController(
    repository: context.read<RiderChatRepository>(),
    orderId: widget.args.orderId,
  );
  final TextEditingController _field = TextEditingController();
  StreamSubscription<void>? _nudges;

  @override
  void initState() {
    super.initState();
    _chat.open();
    _field.addListener(() => setState(() {}));
    // A push for this thread reads it at once, and is not also shown as a
    // notification over it.
    OpenChat.opened('${widget.args.orderId}');
    _nudges = OpenChat.nudges.listen((_) => _chat.refreshNow());
  }

  @override
  void dispose() {
    _nudges?.cancel();
    OpenChat.closed('${widget.args.orderId}');
    _chat.dispose();
    _field.dispose();
    super.dispose();
  }

  String? get _name {
    final String? name = (_chat.riderName ?? widget.args.riderName)?.trim();
    return name == null || name.isEmpty ? null : name;
  }

  String? get _phone => _chat.riderPhone ?? widget.args.riderPhone;

  Future<void> _send(String text, {String? quickReply}) async {
    Haptics.tap();
    final String? refusal = await _chat.send(text, quickReply: quickReply);
    if (refusal != null && mounted) _say(refusal);
  }

  Future<void> _sendTyped() async {
    final String text = _field.text.trim();
    if (text.isEmpty) return;
    _field.clear();
    await _send(text);
  }

  Future<void> _speak() async {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final String? heard = await showVoiceInputSheet(
      context,
      listeningTitle: l10n.supportVoiceListening,
      hint: l10n.riderChatVoiceHint,
      actionLabel: l10n.supportSend,
      unavailableTitle: l10n.supportVoiceNotHeard,
      deniedBody: l10n.riderChatMicDenied,
    );
    if (!mounted || heard == null || heard.trim().isEmpty) return;
    await _send(heard);
  }

  void _say(String message) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _call(String phone) async {
    final bool opened = await launchUrl(Uri(scheme: 'tel', path: phone));
    if (!opened && mounted) {
      _say(AppLocalizations.of(context).somethingWentWrong);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);

    return ListenableBuilder(
      listenable: _chat,
      builder: (BuildContext context, _) {
        final String? name = _name;
        final String? phone = _phone;
        final String? restaurant =
            _chat.restaurantName ?? widget.args.restaurantName;
        return Scaffold(
          appBar: AppBar(
            titleSpacing: 0,
            title: Row(
              children: <Widget>[
                _Initial(name: name),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        name ?? l10n.riderLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        <String>[
                          l10n.riderLabel,
                          if (restaurant != null)
                            l10n.riderChatOrderFrom(restaurant),
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            actions: <Widget>[
              if (phone != null && phone.isNotEmpty)
                IconButton(
                  key: const ValueKey<String>('rider-chat-call'),
                  tooltip: l10n.callRider,
                  icon: const Icon(Icons.call_rounded),
                  onPressed: () => _call(phone),
                ),
              const SizedBox(width: 4),
            ],
          ),
          body: Column(
            children: <Widget>[
              const _RidingNote(),
              Expanded(child: _thread(context, name)),
              if (_chat.canSend)
                _Composer(
                  field: _field,
                  onSend: _sendTyped,
                  onSpeak: _speak,
                  onQuickReply:
                      (String code, String text) =>
                          _send(text, quickReply: code),
                )
              else
                _Closed(key: const ValueKey<String>('rider-chat-closed')),
            ],
          ),
        );
      },
    );
  }

  Widget _thread(BuildContext context, String? name) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ThemeData theme = Theme.of(context);
    final List<ChatMessage> messages = _chat.messages;

    if (_chat.isLoading && messages.isEmpty) return const NexmileLoader();
    if (_chat.failure != null && messages.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                (_chat.failure ?? AuthFailure.unknown).message(l10n),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: _chat.open, child: Text(l10n.retry)),
            ],
          ),
        ),
      );
    }
    if (messages.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            name == null
                ? l10n.riderChatEmpty
                : l10n.riderChatEmptyNamed(name.split(' ').first),
            key: const ValueKey<String>('rider-chat-empty'),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              height: 1.5,
            ),
          ),
        ),
      );
    }
    return ListView.builder(
      reverse: true,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      itemCount: messages.length,
      itemBuilder: (BuildContext context, int index) {
        final ChatMessage message = messages[messages.length - 1 - index];
        return _Bubble(
          key: ValueKey<String>('rider-chat-message-${message.clientId}'),
          message: message,
          seen: _chat.isSeen(message),
          onRetry: () async {
            final String? refusal = await _chat.retry(message);
            if (refusal != null && mounted) _say(refusal);
          },
        );
      },
    );
  }
}

/// "Your partner may be riding": why an answer can take a minute.
class _RidingNote extends StatelessWidget {
  const _RidingNote();

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final bool dark = theme.brightness == Brightness.dark;
    final Color ink = dark ? AppColors.orangeLight : const Color(0xFF8A4B00);
    return Container(
      key: const ValueKey<String>('rider-chat-riding'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      color:
          dark
              ? AppColors.orange.withValues(alpha: 0.14)
              : const Color(0xFFFFF4E5),
      child: Row(
        children: <Widget>[
          Icon(Icons.two_wheeler_rounded, color: ink, size: 28),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  l10n.riderChatRidingTitle,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: ink,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  l10n.riderChatRidingBody,
                  style: theme.textTheme.bodySmall?.copyWith(color: ink),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Initial extends StatelessWidget {
  const _Initial({this.name});

  final String? name;

  @override
  Widget build(BuildContext context) {
    final String? n = name;
    return CircleAvatar(
      radius: 20,
      backgroundColor: AppColors.greenWash,
      foregroundColor: AppColors.greenDeep,
      child:
          n == null
              ? const Icon(Icons.delivery_dining_rounded)
              : Text(
                n.characters.first.toUpperCase(),
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 18,
                ),
              ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    super.key,
    required this.message,
    required this.seen,
    required this.onRetry,
  });

  final ChatMessage message;
  final bool seen;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    // A code wins over the sender's words: the reader's language, not theirs.
    final String text = message.sender == ChatSender.system
        ? systemLineText(l10n, message.systemCode) ?? message.body
        : quickReplyText(l10n, message.quickReply) ?? message.body;

    if (message.sender == ChatSender.system) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 24),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }

    final bool mine = message.isMine;
    final bool failed = message.delivery == ChatDelivery.failed;
    final DateTime? at = message.createdAt;
    final String? time =
        at == null
            ? null
            : MaterialLocalizations.of(
              context,
            ).formatTimeOfDay(TimeOfDay.fromDateTime(at.toLocal()));
    final String? status =
        !mine
            ? time
            : switch (message.delivery) {
              ChatDelivery.sending => l10n.riderChatSending,
              ChatDelivery.failed => l10n.riderChatNotSent,
              ChatDelivery.sent => <String>[
                if (time != null) time,
                seen ? l10n.riderChatSeen : l10n.riderChatSent,
              ].join(' · '),
            };

    final Widget bubble = Container(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * 0.78,
      ),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
        color:
            mine
                ? (failed
                    ? theme.colorScheme.errorContainer
                    : AppColors.greenDeep)
                : theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(18),
          topRight: const Radius.circular(18),
          bottomLeft: Radius.circular(mine ? 18 : 4),
          bottomRight: Radius.circular(mine ? 4 : 18),
        ),
      ),
      child: Text(
        text,
        style: theme.textTheme.bodyLarge?.copyWith(
          color:
              mine
                  ? (failed
                      ? theme.colorScheme.onErrorContainer
                      : AppColors.white)
                  : theme.colorScheme.onSurface,
          height: 1.4,
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment:
            mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: <Widget>[
          if (failed)
            InkWell(
              key: ValueKey<String>('rider-chat-retry-${message.clientId}'),
              borderRadius: BorderRadius.circular(18),
              onTap: onRetry,
              child: bubble,
            )
          else
            bubble,
          if (status != null)
            Padding(
              padding: const EdgeInsets.only(top: 3, left: 4, right: 4),
              child: Text(
                status,
                style: theme.textTheme.labelSmall?.copyWith(
                  color:
                      failed
                          ? theme.colorScheme.error
                          : theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Quick replies above a text field, with the microphone in the send
/// button's place until there is something typed.
class _Composer extends StatelessWidget {
  const _Composer({
    required this.field,
    required this.onSend,
    required this.onSpeak,
    required this.onQuickReply,
  });

  final TextEditingController field;
  final VoidCallback onSend;
  final VoidCallback onSpeak;
  final void Function(String code, String text) onQuickReply;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final bool hasText = field.text.trim().isNotEmpty;

    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SizedBox(
              height: 52,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                children: <Widget>[
                  for (final String code in customerQuickReplies)
                    if (quickReplyText(l10n, code) case final String text)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 8),
                        child: ActionChip(
                          key: ValueKey<String>('rider-chat-qr-$code'),
                          label: Text(text),
                          onPressed: () => onQuickReply(code, text),
                          shape: StadiumBorder(
                            side: BorderSide(
                              color: theme.colorScheme.outlineVariant,
                            ),
                          ),
                        ),
                      ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 8, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      key: const ValueKey<String>('rider-chat-field'),
                      controller: field,
                      minLines: 1,
                      maxLines: 4,
                      maxLength: 500,
                      textCapitalization: TextCapitalization.sentences,
                      textInputAction: TextInputAction.newline,
                      decoration: InputDecoration(
                        hintText: l10n.riderChatHint,
                        counterText: '',
                        filled: true,
                        fillColor: theme.colorScheme.surface,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 12,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide(
                            color: theme.colorScheme.outlineVariant,
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide(
                            color: theme.colorScheme.outlineVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  hasText
                      ? IconButton.filled(
                        key: const ValueKey<String>('rider-chat-send'),
                        tooltip: l10n.supportSend,
                        style: IconButton.styleFrom(
                          backgroundColor: AppColors.greenDeep,
                          foregroundColor: AppColors.white,
                          minimumSize: const Size.square(48),
                        ),
                        onPressed: onSend,
                        icon: const Icon(Icons.send_rounded),
                      )
                      : IconButton(
                        key: const ValueKey<String>('rider-chat-mic'),
                        tooltip: l10n.supportVoiceSpeak,
                        style: IconButton.styleFrom(
                          minimumSize: const Size.square(48),
                        ),
                        onPressed: onSpeak,
                        icon: const Icon(Icons.mic_rounded),
                      ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Closed extends StatelessWidget {
  const _Closed({super.key});

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
          child: Text(
            l10n.riderChatClosed,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}
