import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/motion/app_motion.dart';
import '../../../core/motion/haptics.dart';
import '../../../core/router/app_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../generated/l10n/app_localizations.dart';
import '../../account/presentation/account_sheets.dart' show openLink;
import '../../account/state/account_controller.dart';
import '../../catalogue/data/order_models.dart';
import '../../catalogue/data/storefront_repository.dart';
import '../../catalogue/presentation/reorder_flow.dart';
import '../data/support_models.dart';
import '../state/support_controller.dart';
import 'status_tone.dart';
import 'support_voice.dart';

/// The support chat. The assistant answers first and says it is the
/// assistant on every message; a person answers later, under their own
/// name, when it cannot help. The phone number stays one tap away.
class SupportScreen extends StatefulWidget {
  const SupportScreen({super.key, this.args = const SupportArgs()});

  final SupportArgs args;

  @override
  State<SupportScreen> createState() => _SupportScreenState();
}

class _SupportScreenState extends State<SupportScreen> {
  late final TextEditingController _composer = TextEditingController(
    text: context.read<SupportController>().draft,
  );

  /// So "type instead" after voice that heard nothing puts the cursor there.
  final FocusNode _composerFocus = FocusNode();

  late final SupportController _chat = context.read<SupportController>();

  /// The app config, for how long a silence lasts before the chat asks
  /// whether the thread is settled.
  late final AccountController _account = context.read<AccountController>();
  /// Looked up when the screen opens: it is still needed in [dispose], to
  /// stop a reply mid-sentence, when looking anything up is too late.
  late final SupportVoice _voice;

  /// Set when the customer asked by voice: the next reply is read aloud.
  bool _readNextReply = false;
  int _repliesBefore = 0;

  @override
  void initState() {
    super.initState();
    _voice = context.read<SupportVoice>();
    _chat.addListener(_onChat);
    _account.addListener(_takeIdlePrompt);
    _takeIdlePrompt();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<SupportController>().open(
            orderId: widget.args.orderId,
            language: Localizations.localeOf(context).languageCode,
          );
      // For the call button: the number lives with the rest of the help
      // contacts.
      context.read<AccountController>().loadSupport();
      // Whether the platform can be reached at all, when this was opened
      // from somewhere other than the bubble.
      context.read<SupportController>().loadEntry();
    });
  }

  @override
  void dispose() {
    _chat.removeListener(_onChat);
    _account.removeListener(_takeIdlePrompt);
    // Leaving the chat stops a reply mid-sentence, as closing a call would.
    _voice.stop();
    _composerFocus.dispose();
    _composer.dispose();
    super.dispose();
  }

  /// `support.idle_prompt_seconds`, as the config has it now. The server
  /// sets the time; until the config is read, nothing is asked.
  void _takeIdlePrompt() =>
      _chat.askAfterSilence(_account.support?.idlePrompt);

  /// "I still need help": the question goes, not to come back until either
  /// side writes again.
  void _keepOpen() {
    Haptics.select();
    _chat.keepOpen();
  }

  /// The language to listen and speak in: the thread's, as the server has it
  /// now, else the app's.
  String get _language =>
      _chat.language ?? Localizations.localeOf(context).languageCode;

  /// The microphone: listen, send what was heard as an ordinary message,
  /// and read the reply aloud when it comes.
  Future<void> _speak() async {
    Haptics.tap();
    final String notHeard = AppLocalizations.of(context).supportVoiceNotHeard;
    await _voice.stop();
    if (!mounted) return;
    final String? heard = await _voice.listen(context, language: _language);
    if (!mounted || heard == null) return;
    if (heard.trim().isEmpty) {
      // Nothing recognised: typing is the way on, with the cursor there.
      _say(notHeard);
      _composerFocus.requestFocus();
      return;
    }
    _repliesBefore = _chat.messages.where((SupportMessage m) => m.isReply).length;
    _readNextReply = true;
    await _send(heard);
  }

  void _onChat() {
    if (!_readNextReply || !mounted) return;
    final List<SupportMessage> replies = <SupportMessage>[
      for (final SupportMessage m in _chat.messages)
        if (m.isReply) m,
    ];
    if (replies.length <= _repliesBefore) return;
    _readNextReply = false;
    final SupportMessage reply = replies.last;
    _voice.speak(reply.id, reply.toSpeak, language: _language);
  }

  void _readAloud(SupportMessage message) {
    if (_voice.speaking.value == message.id) {
      _voice.stop();
    } else {
      _voice.speak(message.id, message.toSpeak, language: _language);
    }
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _send([String? text]) async {
    final String content = (text ?? _composer.text).trim();
    if (content.isEmpty) return;
    Haptics.tap();
    if (text == null) _composer.clear();
    await context.read<SupportController>().send(content);
  }

  Future<bool> _handover() async {
    final String failed = AppLocalizations.of(context).supportActionFailed;
    final String? promise = await context.read<SupportController>().handover();
    if (promise == null) _say(failed);
    return promise != null;
  }

  Future<bool> _close() async {
    final String failed = AppLocalizations.of(context).supportActionFailed;
    final bool closed = await context.read<SupportController>().close();
    if (!closed) _say(failed);
    return closed;
  }

  /// A chip under an answer: marked chosen at once, the answer's other chips
  /// switched off, then done. If it does not go through, the chips come
  /// back so the customer can try again.
  Future<void> _onChip(SupportMessage message, SupportAction action) async {
    final SupportController chat = context.read<SupportController>();
    final String chip = chipId(action);
    // A choice is made once; a destination can be opened again.
    if (chat.chosenOn(message.id) == chip &&
        !reopenableChips.contains(action.code)) {
      return;
    }
    chat.choose(message.id, chip);
    final bool done = await _run(action);
    if (!done && mounted) chat.unchoose(message.id);
  }

  /// What a button under an answer does. Each goes somewhere and fetches
  /// what it shows there; nothing is read out of the assistant's words.
  /// True when it went through.
  Future<bool> _run(SupportAction action) async {
    Haptics.select();
    final NavigatorState navigator = Navigator.of(context);
    final StorefrontRepository orders = context.read<StorefrontRepository>();
    final String failed = AppLocalizations.of(context).supportActionFailed;
    final int? orderId = action.orderId;
    try {
      switch (action.code) {
        case 'talk_to_person':
          return await _handover();
        case 'close_thread':
          return await _close();
        case 'select_order' when orderId != null:
          final String closed = AppLocalizations.of(context).supportClosed;
          switch (await context.read<SupportController>().selectOrder(orderId)) {
            case OrderPick.failed:
              _say(failed);
              return false;
            case OrderPick.closed:
              _say(closed);
            // A note in the chat says it; the chat carries on. Not found or
            // unreachable: the note asks for something else, so the other
            // orders are offered again.
            case OrderPick.notFound || OrderPick.unavailable:
              return false;
            case OrderPick.sent:
              break;
          }
        case 'track_order' when orderId != null:
          await navigator.pushNamed(
            AppRoutes.liveTracking,
            arguments: OrderArgs(orderId: orderId),
          );
        case 'view_order' when orderId != null:
          await navigator.pushNamed(
            AppRoutes.orderStatus,
            arguments: OrderArgs(orderId: orderId),
          );
        case 'call_rider' when orderId != null:
          // The number comes from tracking, never from the message.
          final String? phone = (await orders.track(orderId)).riderPhone;
          if (!mounted) return false;
          if (phone == null) {
            _say(failed);
            return false;
          }
          await openLink(context, Uri(scheme: 'tel', path: phone));
        case 'reorder' when orderId != null:
          final Order order = await orders.order(orderId);
          if (!mounted) return false;
          await reorder(context, order);
        case 'leave_review' when orderId != null:
          final Order order = await orders.order(orderId);
          if (!mounted) return false;
          await navigator.pushNamed(
            AppRoutes.rateOrder,
            arguments: RateOrderArgs(order: order),
          );
      }
      return true;
    } on Object {
      _say(failed);
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final SupportController chat = context.watch<SupportController>();
    final String? phone = context.watch<AccountController>().support?.phone;
    final SupportConversation? thread = chat.thread;
    final bool closed = thread?.isClosed ?? false;
    final List<SupportMessage> messages = chat.messages;

    // The assistant has the thread: it answers in seconds, and a person is
    // one tap away at all times.
    final bool withAssistant = thread != null &&
        thread.status == ConversationStatus.open &&
        !chat.isOffline &&
        !chat.isUnavailable;

    final List<Widget> rows = <Widget>[
      for (int i = 0; i < messages.length; i++) ...<Widget>[
        // A day's first message is headed by the day; one after more than
        // an hour's quiet on the same day, by its time.
        if (i == 0 || !_sameDay(messages[i - 1].createdAt, messages[i].createdAt))
          _DayDivider(day: messages[i].createdAt)
        else if (_longGap(messages[i - 1].createdAt, messages[i].createdAt))
          _DayDivider(day: messages[i].createdAt, timeOnly: true),
        _MessageRow(
          message: messages[i],
          // A run is one voice on one day: its name and avatar open it, and
          // its time closes it, rather than every message saying both.
          opensRun: i == 0 || !_sameRun(messages[i - 1], messages[i]),
          closesRun: i == messages.length - 1 ||
              !_sameRun(messages[i], messages[i + 1]),
          chosen: chat.chosenOn(messages[i].id),
          onRetry: () => chat.retry(messages[i]),
          onRate: (String value) => chat.rate(messages[i], value),
          onAction: (SupportAction action) => _onChip(messages[i], action),
          onRead: _readAloud,
        ),
      ],
      if (chat.isWaiting) const _TypingRow(),
      // Half a minute with no answer is when people give up: a person is
      // offered first, asking again second.
      if (chat.replyTimedOut)
        _TimedOut(
          onPerson: thread?.status == ConversationStatus.open && !chat.isBusy
              ? _handover
              : null,
          onRetry: chat.askAgain,
        ),
      // A silence after an answer: asked once, in the thread, never as a
      // dialog over someone mid-sentence.
      if (chat.asksIfSettled)
        _SettledAsk(
          onYes: chat.isBusy ? null : _close,
          onNo: chat.isBusy ? null : _keepOpen,
        ),
      // A person owns the thread: no dots, no timeout, just the promise.
      // The composer stays open; what the customer writes reaches them.
      if (chat.isHandedOver && !closed)
        _NoticeRow(
          key: const ValueKey<String>('support-handed-over'),
          icon: Icons.support_agent_rounded,
          text: l10n.supportHandedOverNote,
          // The thread is reused on every open while it waits for a person,
          // so this is the way back to the assistant if nobody answers.
          action: l10n.supportStartNew,
          actionKey: const ValueKey<String>('support-handed-over-new'),
          onAction: chat.isBusy || chat.isLoading
              ? null
              : () => chat.startOverFromHandover(
                    orderId: widget.args.orderId,
                    language: Localizations.localeOf(context).languageCode,
                  ),
        ),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(l10n.supportTitle),
            if (withAssistant)
              Text(
                l10n.supportRepliesFast,
                key: const ValueKey<String>('support-subtitle'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  height: 1.3,
                ),
              ),
          ],
        ),
        actions: <Widget>[
          if (phone != null)
            IconButton(
              key: const ValueKey<String>('support-call'),
              tooltip: l10n.helpCall,
              icon: const Icon(Icons.call_rounded),
              onPressed: () => openLink(context, Uri(scheme: 'tel', path: phone)),
            ),
          // "Talk to a person" is not in here: it sits above the composer,
          // always in view.
          if (thread != null && !closed)
            PopupMenuButton<String>(
              key: const ValueKey<String>('support-menu'),
              onSelected: (_) => _close(),
              itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
                PopupMenuItem<String>(
                  value: 'close',
                  child: Text(l10n.supportMarkSolved),
                ),
              ],
            ),
        ],
      ),
      body: Column(
        children: <Widget>[
          if (chat.isDemo)
            _Banner(
              icon: Icons.science_outlined,
              text: l10n.supportDemoBanner,
              colour: AppColors.orangeDeep,
            ),
          if (chat.isOffline)
            _Banner(
              key: const ValueKey<String>('support-offline'),
              icon: Icons.cloud_off_rounded,
              text: l10n.supportOffline,
              colour: theme.colorScheme.onSurfaceVariant,
            ),
          if (chat.notice case final SupportNotice notice)
            _Banner(
              key: const ValueKey<String>('support-notice'),
              icon: Icons.info_outline_rounded,
              text: switch (notice) {
                SupportNotice.orderNotFound => l10n.supportOrderNotFound,
                SupportNotice.orderLookupDown => l10n.supportOrderLookupDown,
              },
              colour: theme.colorScheme.onSurfaceVariant,
              onClose: context.read<SupportController>().dismissNotice,
            ),
          if (chat.problem == SupportProblem.slowDown)
            _Banner(
              icon: Icons.hourglass_bottom_rounded,
              text: l10n.supportSlowDown,
              colour: theme.colorScheme.onSurfaceVariant,
            ),
          if (chat.problem == SupportProblem.unreachable ||
              chat.isUnavailable)
            _Unreachable(
              phone: phone,
              onRetry: chat.isLoading
                  ? null
                  : () async {
                      final SupportController support =
                          context.read<SupportController>();
                      final String language =
                          Localizations.localeOf(context).languageCode;
                      await support.loadEntry();
                      await support.open(
                        orderId: widget.args.orderId,
                        language: language,
                      );
                    },
            ),
          Expanded(
            child: messages.isEmpty && !chat.isWaiting
                ? (chat.isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : _EmptyChat(
                        onSuggest: thread == null || closed ? null : _send,
                      ))
                // Newest at the foot, and opened there.
                : ListView.builder(
                    key: const ValueKey<String>('support-thread'),
                    reverse: true,
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                    itemCount: rows.length,
                    itemBuilder: (BuildContext context, int i) =>
                        rows[rows.length - 1 - i],
                  ),
          ),
          if (closed)
            _ClosedBar(
              onStartNew: chat.isLoading
                  ? null
                  : () => chat.startNew(
                        orderId: widget.args.orderId,
                        language: Localizations.localeOf(context).languageCode,
                      ),
            )
          else
            _Composer(
              controller: _composer,
              focusNode: _composerFocus,
              onSpeak: _speak,
              // Open while a reply is on its way: a second thought typed
              // while waiting must not be lost. Read-only offline, or with
              // no thread to post to.
              enabled: thread != null && !chat.isOffline,
              onChanged: chat.saveDraft,
              onSend: _send,
              showPerson: withAssistant,
              onPerson: chat.isBusy ? null : _handover,
            ),
        ],
      ),
    );
  }
}

/// One message, drawn by who wrote it.
class _MessageRow extends StatelessWidget {
  const _MessageRow({
    required this.message,
    required this.opensRun,
    required this.closesRun,
    required this.chosen,
    required this.onRetry,
    required this.onRate,
    required this.onAction,
    required this.onRead,
  });

  final SupportMessage message;

  /// First of its run: carries the name and avatar.
  final bool opensRun;

  /// Last of its run: carries the time.
  final bool closesRun;

  /// The chip tapped on this message, if any: see [chipId].
  final String? chosen;
  final VoidCallback onRetry;
  final ValueChanged<String> onRate;
  final ValueChanged<SupportAction> onAction;
  final ValueChanged<SupportMessage> onRead;

  @override
  Widget build(BuildContext context) {
    return switch (message.sender) {
      SupportSender.customer => _Mine(
          message: message,
          closesRun: closesRun,
          onRetry: onRetry,
        ),
      SupportSender.system => _NoticeRow(text: message.content),
      SupportSender.ai || SupportSender.agent => _Theirs(
          message: message,
          opensRun: opensRun,
          closesRun: closesRun,
          chosen: chosen,
          onRate: onRate,
          onAction: onAction,
          onRead: () => onRead(message),
        ),
    };
  }
}

class _Mine extends StatelessWidget {
  const _Mine({
    required this.message,
    required this.closesRun,
    required this.onRetry,
  });

  final SupportMessage message;

  /// Last of the customer's run: the time goes under this one.
  final bool closesRun;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final bool failed = message.state == DeliveryState.failed;
    final bool sending = message.state == DeliveryState.sending;

    return Padding(
      // On an 8 grid: 8 inside a run, 24 between runs.
      padding: EdgeInsets.only(bottom: closesRun || failed ? 24 : 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: <Widget>[
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * 0.78,
            ),
            child: Opacity(
              opacity: sending ? 0.7 : 1,
              child: Container(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                // The text-safe green: white on the brand green is 4.37:1,
                // under AA for words this size.
                decoration: const BoxDecoration(
                  color: AppColors.greenInk,
                  borderRadius: BorderRadius.only(
                    topLeft: Radius.circular(18),
                    topRight: Radius.circular(18),
                    bottomLeft: Radius.circular(18),
                    bottomRight: Radius.circular(4),
                  ),
                ),
                child: Text(
                  message.content,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: Colors.white, height: 1.35),
                ),
              ),
            ),
          ),
          if (failed || sending || closesRun) const SizedBox(height: 4),
          if (failed)
            InkWell(
              key: ValueKey<String>('support-retry-${message.clientId}'),
              onTap: onRetry,
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      Icons.error_outline_rounded,
                      size: 14,
                      color: theme.colorScheme.error,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        '${l10n.supportNotSent} · ${l10n.retry}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.error,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
          else if (sending || closesRun)
            Text(
              sending ? '…' : _time(context, message.createdAt),
              style: theme.textTheme.labelSmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
        ],
      ),
    );
  }
}

/// The assistant or a person. Never alike: the assistant has its spark, its
/// label and a filled bubble; a person their initial, their first name in
/// orange and a bubble with a border. Both are said once at the head of a
/// run of messages, not on every one.
class _Theirs extends StatelessWidget {
  const _Theirs({
    required this.message,
    required this.opensRun,
    required this.closesRun,
    required this.chosen,
    required this.onRate,
    required this.onAction,
    required this.onRead,
  });

  final SupportMessage message;

  /// First of the run: the avatar and the name go here.
  final bool opensRun;

  /// Last of the run: the time goes here.
  final bool closesRun;
  final String? chosen;
  final ValueChanged<String> onRate;
  final ValueChanged<SupportAction> onAction;

  /// Reads this reply aloud, or stops it if it is the one being read.
  final VoidCallback onRead;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final bool isAi = message.sender == SupportSender.ai;
    final bool isDark = theme.brightness == Brightness.dark;
    final Color green = isDark ? AppColors.greenLight : AppColors.greenInk;
    // A person's name in orange: darkened on the light theme, where the
    // brand orange is 3.2:1 against white.
    final Color personColour = isDark ? AppColors.orangeDeep : AppColors.orangeInk;
    final List<SupportAction> actions = <SupportAction>[
      for (final SupportAction action in message.actions)
        // A destination needs its order; without one there is nowhere to go.
        if (action.orderId != null ||
            action.code == 'talk_to_person' ||
            action.code == 'close_thread')
          action,
    ];
    final String name = isAi
        ? l10n.supportAiLabel
        : l10n.supportAgentLabel(message.agentName ?? '');

    final Widget avatar = isAi
        ? CircleAvatar(
            radius: 15,
            backgroundColor: green.withValues(alpha: 0.14),
            child: Icon(Icons.auto_awesome_rounded, size: 16, color: green),
          )
        : CircleAvatar(
            radius: 15,
            backgroundColor: AppColors.orangeInk,
            child: Text(
              (message.agentName ?? '?').characters.first.toUpperCase(),
              style: theme.textTheme.labelLarge?.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w800,
              ),
            ),
          );

    bool enabledFor(SupportAction action) =>
        chosen == null ||
        (chosen == chipId(action) && reopenableChips.contains(action.code));

    // Under the order cards, one button is filled and the rest are text: the
    // filled one is the obvious next step, the first place to go ("Track
    // it"); with nowhere to go, it is the way to a person. Order choices
    // with no card are tonal chips, all of one weight.
    final List<SupportAction> rest = <SupportAction>[
      for (final SupportAction action in actions)
        if (!action.isOrderCard) action,
    ];
    final SupportAction? primary = rest
            .where((SupportAction a) =>
                a.code != 'select_order' && a.code != 'talk_to_person')
            .firstOrNull ??
        rest.where((SupportAction a) => a.code == 'talk_to_person').firstOrNull;
    final List<SupportAction> choices = <SupportAction>[
      for (final SupportAction action in rest)
        if (action.code == 'select_order') action,
    ];
    final List<SupportAction> others = <SupportAction>[
      for (final SupportAction action in rest)
        if (action != primary && action.code != 'select_order') action,
    ];
    // Reaching a person under a row of order cards is as wide as they are.
    final bool personLast = primary?.code == 'talk_to_person';
    Key keyFor(SupportAction action) => ValueKey<String>(
          action.code == 'select_order'
              ? 'support-action-select_order-${action.orderId}'
              : 'support-action-${action.code}',
        );
    Widget filled(SupportAction action, {required bool wide}) => _PrimaryAction(
          key: keyFor(action),
          label: action.label,
          icon: action.code == 'talk_to_person'
              ? Icons.support_agent_rounded
              : null,
          wide: wide,
          chosen: chosen == chipId(action),
          enabled: enabledFor(action),
          onPressed: () => onAction(action),
        );

    return Padding(
      // On an 8 grid: 8 inside a run, 24 between runs.
      padding: EdgeInsets.only(bottom: closesRun ? 24 : 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          // The avatar heads the run; the rest of it lines up under it.
          if (opensRun) avatar else const SizedBox(width: 30),
          const SizedBox(width: 8),
          Flexible(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * 0.78,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (opensRun) ...<Widget>[
                    Text(
                      name,
                      key: ValueKey<String>('support-sender-${message.id}'),
                      style: theme.textTheme.labelMedium?.copyWith(
                        // The assistant's label is plain; green is kept for
                        // the customer's own words and the one action.
                        color: isAi
                            ? theme.colorScheme.onSurfaceVariant
                            : personColour,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 3),
                  ],
                  Container(
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                    decoration: BoxDecoration(
                      color: isAi
                          ? theme.colorScheme.surfaceContainerLow
                          : theme.colorScheme.surfaceContainerLowest,
                      border: isAi
                          ? null
                          : Border.all(
                              color: AppColors.orangeDeep.withValues(alpha: 0.5),
                              width: 1.4,
                            ),
                      borderRadius: BorderRadius.only(
                        topLeft: Radius.circular(opensRun ? 4 : 18),
                        topRight: const Radius.circular(18),
                        bottomLeft: const Radius.circular(18),
                        bottomRight: const Radius.circular(18),
                      ),
                    ),
                    child: Text(
                      message.content,
                      style: theme.textTheme.bodyMedium?.copyWith(height: 1.35),
                    ),
                  ),
                  if (message.card case final SupportOrderCard card) ...<Widget>[
                    const SizedBox(height: 8),
                    _OrderCard(
                      key: ValueKey<String>('support-card-${message.id}'),
                      card: card,
                    ),
                  ],
                  // "Which order?" with the order's facts: a card each, the
                  // whole width, above any other chips.
                  for (final SupportAction action in actions)
                    if (action.isOrderCard) ...<Widget>[
                      const SizedBox(height: 8),
                      _OrderChoice(
                        key: ValueKey<String>(
                          'support-action-select_order-${action.orderId}',
                        ),
                        action: action,
                        colour: green,
                        selected: chosen == chipId(action),
                        enabled: chosen == null,
                        onPressed: () => onAction(action),
                      ),
                    ],
                  if (choices.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        for (final SupportAction action in choices)
                          _Chip(
                            key: keyFor(action),
                            action: action,
                            selected: chosen == chipId(action),
                            // Once one is chosen, the others are off.
                            enabled: enabledFor(action),
                            onPressed: () => onAction(action),
                          ),
                      ],
                    ),
                  ],
                  if ((primary != null && !personLast) || others.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        if (primary != null && !personLast)
                          Padding(
                            padding: const EdgeInsetsDirectional.only(end: 4),
                            child: filled(primary, wide: false),
                          ),
                        for (final SupportAction action in others)
                          _TextAction(
                            key: keyFor(action),
                            label: action.label,
                            icon: action.code == 'talk_to_person'
                                ? Icons.support_agent_rounded
                                : null,
                            chosen: chosen == chipId(action),
                            enabled: enabledFor(action),
                            onPressed: () => onAction(action),
                          ),
                      ],
                    ),
                  ],
                  if (primary != null && personLast) ...<Widget>[
                    const SizedBox(height: 8),
                    filled(primary, wide: true),
                  ],
                  const SizedBox(height: 2),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      if (closesRun) ...<Widget>[
                        Text(
                          _time(context, message.createdAt),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 2),
                      ],
                      // Read aloud, or stop: the playback control for a
                      // reply, the assistant's or a person's.
                      ValueListenableBuilder<String?>(
                        valueListenable: context.read<SupportVoice>().speaking,
                        builder: (BuildContext context, String? speaking, _) {
                          final bool playing = speaking == message.id;
                          return IconButton(
                            key: ValueKey<String>('support-read-${message.id}'),
                            tooltip: playing
                                ? l10n.supportVoiceStop
                                : l10n.supportVoiceReadAloud,
                            visualDensity: VisualDensity.compact,
                            iconSize: 18,
                            onPressed: onRead,
                            icon: Icon(
                              playing
                                  ? Icons.stop_circle_rounded
                                  : Icons.volume_up_outlined,
                              color: playing ? green : _quiet(theme),
                            ),
                          );
                        },
                      ),
                      if (isAi) ...<Widget>[
                        const SizedBox(width: 4),
                        _Thumb(
                          key: ValueKey<String>('support-up-${message.id}'),
                          up: true,
                          chosen: message.feedback == 'up',
                          tooltip: l10n.supportHelpful,
                          onTap: () => onRate('up'),
                        ),
                        _Thumb(
                          key: ValueKey<String>('support-down-${message.id}'),
                          up: false,
                          chosen: message.feedback == 'down',
                          tooltip: l10n.supportNotHelpful,
                          onTap: () => onRate('down'),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The controls under a reply that are there if wanted (read aloud, was
/// this helpful): present, and quiet beside the answer itself.
Color _quiet(ThemeData theme) =>
    theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6);

/// The one filled button on a reply: the next step, or the way to a person
/// when there is nowhere to go. Filled because it is the primary action, not
/// because it was tapped: a choice made once gets a tick and keeps its look.
/// Faded when another choice on the same reply was taken.
class _PrimaryAction extends StatelessWidget {
  const _PrimaryAction({
    super.key,
    required this.label,
    required this.icon,
    required this.wide,
    required this.chosen,
    required this.enabled,
    required this.onPressed,
  });

  /// The server's words, shown as given.
  final String label;
  final IconData? icon;

  /// As wide as the reply, under a column of order cards.
  final bool wide;
  final bool chosen;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final IconData? shown = chosen && !enabled ? Icons.check_rounded : icon;
    final ButtonStyle style = FilledButton.styleFrom(
      backgroundColor: AppColors.greenInk,
      foregroundColor: Colors.white,
      disabledBackgroundColor: AppColors.greenInk,
      disabledForegroundColor: Colors.white,
      minimumSize: Size(wide ? double.infinity : 0, 44),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
    final Widget text = Text(
      label,
      textAlign: TextAlign.center,
      style: const TextStyle(fontWeight: FontWeight.w700, height: 1.3),
    );
    return Opacity(
      opacity: enabled || chosen ? 1 : 0.5,
      child: shown == null
          ? FilledButton(
              onPressed: enabled ? onPressed : null,
              style: style,
              child: text,
            )
          : FilledButton.icon(
              onPressed: enabled ? onPressed : null,
              style: style,
              icon: Icon(shown, size: 20),
              label: text,
            ),
    );
  }
}

/// A secondary action on a reply: plain text, no outline, no green, so
/// the one filled button is the only thing asking to be pressed.
class _TextAction extends StatelessWidget {
  const _TextAction({
    super.key,
    required this.label,
    required this.icon,
    required this.chosen,
    required this.enabled,
    required this.onPressed,
  });

  final String label;
  final IconData? icon;
  final bool chosen;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final IconData? shown = chosen && !enabled ? Icons.check_rounded : icon;
    return TextButton(
      onPressed: enabled ? onPressed : null,
      style: TextButton.styleFrom(
        foregroundColor: theme.colorScheme.onSurface,
        disabledForegroundColor: chosen
            ? theme.colorScheme.onSurface
            : theme.colorScheme.onSurface.withValues(alpha: 0.38),
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        textStyle: theme.textTheme.labelLarge
            ?.copyWith(fontWeight: FontWeight.w700, height: 1.3),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (shown != null) ...<Widget>[
            Icon(shown, size: 18),
            const SizedBox(width: 6),
          ],
          Flexible(child: Text(label)),
        ],
      ),
    );
  }
}

/// What identifies a chip on its message: the action, and the order it is
/// for when there is one (several "select_order" chips share a code).
String chipId(SupportAction action) => action.orderId == null
    ? action.code
    : '${action.code}-${action.orderId}';

/// Chips that go somewhere and can be gone to again: tapping one marks it
/// chosen but leaves it working. The rest are choices, made once.
const Set<String> reopenableChips = <String>{
  'track_order',
  'view_order',
  'call_rider',
  'reorder',
  'leave_review',
};

/// An order choice that has no card (an offer from before the order
/// fields): a tonal chip with the server's label. All of one weight, no
/// outline. Chosen, it gets a tick and keeps its look, since filling on a
/// tap would read as "switched on"; the others on the same answer fade.
class _Chip extends StatelessWidget {
  const _Chip({
    super.key,
    required this.action,
    required this.selected,
    required this.enabled,
    required this.onPressed,
  });

  final SupportAction action;
  final bool selected;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color ink = theme.colorScheme.onSurface;
    return TextButton(
      onPressed: enabled ? onPressed : null,
      style: TextButton.styleFrom(
        foregroundColor: ink,
        backgroundColor: theme.colorScheme.surfaceContainerLow,
        disabledForegroundColor: selected ? ink : ink.withValues(alpha: 0.38),
        disabledBackgroundColor: theme.colorScheme.surfaceContainerLow,
        minimumSize: const Size(0, 40),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(100)),
        textStyle: theme.textTheme.labelLarge?.copyWith(height: 1.3),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (selected) ...<Widget>[
            const Icon(Icons.check_rounded, size: 16),
            const SizedBox(width: 6),
          ],
          // The label alone: it is the server's finished, translated text,
          // and already names the order.
          Flexible(child: Text(action.label)),
        ],
      ),
    );
  }
}

/// A "Which order?" choice drawn as a card, each fact in its own place so
/// three orders from one kitchen are told apart at a glance:
///
///     kishore food                ₹302.50
///     ● Ready · 4:10 pm
///     NX261128V1C6
///
/// The restaurant at body size and the amount (figures aligned, since price
/// and time are what tell them apart), then the state with the time it was
/// placed, its dot coloured from the raw status, then the order number,
/// smallest and grey. The time is `placed_at` as the server wrote it, read
/// and never converted. A card from a server that sends only `detail` shows
/// that sentence whole under the restaurant instead, never split. A faint
/// fill, no outline. Chosen, it takes a tick and a green tint; once another
/// is chosen, it fades.
class _OrderChoice extends StatelessWidget {
  const _OrderChoice({
    super.key,
    required this.action,
    required this.colour,
    required this.selected,
    required this.enabled,
    required this.onPressed,
  });

  final SupportAction action;
  final Color colour;
  final bool selected;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color muted = theme.colorScheme.onSurfaceVariant;
    // The restaurant and amount in the main ink: they lead the card.
    final TextStyle? head = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurface,
      fontWeight: FontWeight.w600,
      height: 1.3,
    );
    final TextStyle? quiet =
        theme.textTheme.bodySmall?.copyWith(color: muted, height: 1.35);
    final String? statusLabel = action.statusLabel;
    final String? number = action.orderNumber;
    final DateTime? placed = action.placedClock;
    final String? when = placed == null ? null : _placedText(context, placed);
    // Laid out from its parts when there are parts; the server's sentence
    // otherwise.
    final bool fromParts = statusLabel != null || placed != null;
    final String? sentence = fromParts ? null : action.detail;

    return Opacity(
      opacity: enabled || selected ? 1 : 0.5,
      child: Material(
        color: selected
            ? colour.withValues(alpha: 0.10)
            : theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled ? onPressed : null,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    if (selected) ...<Widget>[
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Icon(
                          Icons.check_circle_rounded,
                          size: 18,
                          color: colour,
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: Text(
                        action.title!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: head,
                      ),
                    ),
                    if (action.amount case final String amount) ...<Widget>[
                      const SizedBox(width: 12),
                      Text(
                        amount,
                        style: head?.copyWith(
                          fontFeatures: const <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
                if (fromParts) ...<Widget>[
                  const SizedBox(height: 4),
                  if (statusLabel != null)
                    StatusLine(
                      label: when == null ? statusLabel : '$statusLabel · $when',
                      status: action.status,
                      style: quiet,
                    )
                  else
                    Text(when!, style: quiet),
                  if (number != null) ...<Widget>[
                    const SizedBox(height: 4),
                    Text(
                      number,
                      textDirection: TextDirection.ltr,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: muted,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ],
                ] else if (sentence != null) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(sentence, style: quiet),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// When an order was placed: the clock time for today, the date and time
/// for any other day, in the chat's own time format.
String _placedText(BuildContext context, DateTime placed) {
  final MaterialLocalizations words = MaterialLocalizations.of(context);
  final String clock = words.formatTimeOfDay(
    TimeOfDay.fromDateTime(placed),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
  return _sameDay(placed, DateTime.now())
      ? clock
      : '${words.formatShortMonthDay(placed)} · $clock';
}

/// The order a reply is about, under the reply:
///
///     kishore food                 NX261128V1C6
///
///     ● Ready, waiting for a rider to collect it
///
/// The restaurant, with the order number beside it, smallest and grey;
/// then the state in the server's words, a sentence in plain weight, after
/// a dot coloured from the raw status; then what else the server knows, a
/// small labelled fact each. A fact with nothing to say is not drawn, so an
/// order still in the kitchen shows its state and nothing pretending to be
/// an arrival time. A faint fill, no outline, no divider: space does that.
class _OrderCard extends StatelessWidget {
  const _OrderCard({super.key, required this.card});

  final SupportOrderCard card;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final Color muted = theme.colorScheme.onSurfaceVariant;
    final String? restaurant = card.restaurant;
    final String? number = card.orderNumber;

    final int? metres = card.distanceMetres;
    final String? distance = metres == null
        ? null
        : l10n.kilometresAway((metres / 1000).toStringAsFixed(1));
    final String? rider = card.riderName?.split(RegExp(r'\s+')).first;
    final String? riderLine = rider != null && distance != null
        ? l10n.trackingRiderAway(rider, distance)
        : rider ?? distance;

    // Icon, label, value, and whether it is stale: greyed when the last
    // fix is old, where the rider was rather than where they are.
    final List<(IconData, String, String, bool)> facts =
        <(IconData, String, String, bool)>[
      if (card.etaMinutes case final int eta)
        (Icons.schedule_rounded, l10n.arrivingIn, l10n.minutesAway(eta), false),
      if (riderLine != null)
        (
          Icons.two_wheeler_rounded,
          l10n.riderLabel,
          riderLine,
          card.trackingStale && distance != null,
        ),
    ];

    final List<Widget> parts = <Widget>[
      if (restaurant != null || number != null)
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: restaurant == null
                  ? const SizedBox.shrink()
                  : Text(
                      restaurant,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurface,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
            ),
            if (number != null) ...<Widget>[
              const SizedBox(width: 12),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  number,
                  textDirection: TextDirection.ltr,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: muted,
                    letterSpacing: 0.2,
                  ),
                ),
              ),
            ],
          ],
        ),
      if (card.statusLabel case final String status)
        StatusLine(
          label: status,
          status: card.status,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurface,
            height: 1.35,
          ),
        ),
      for (final (IconData icon, String label, String value, bool stale)
          in facts)
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(icon, size: 16, color: muted),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    label,
                    style: theme.textTheme.labelSmall?.copyWith(color: muted),
                  ),
                  Text(
                    value,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                      color: stale
                          ? muted.withValues(alpha: 0.7)
                          : theme.colorScheme.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
    ];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (int i = 0; i < parts.length; i++) ...<Widget>[
            // A little more room under the heading than between facts.
            if (i > 0) SizedBox(height: i == 1 ? 12 : 8),
            parts[i],
          ],
        ],
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({
    super.key,
    required this.up,
    required this.chosen,
    required this.tooltip,
    required this.onTap,
  });

  final bool up;
  final bool chosen;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      iconSize: 16,
      isSelected: chosen,
      onPressed: chosen ? null : onTap,
      icon: Icon(
        up ? Icons.thumb_up_outlined : Icons.thumb_down_outlined,
        color: _quiet(theme),
      ),
      selectedIcon: Icon(
        up ? Icons.thumb_up_rounded : Icons.thumb_down_rounded,
        color: theme.brightness == Brightness.dark
            ? AppColors.greenLight
            : AppColors.greenInk,
      ),
    );
  }
}

/// The assistant at work: named, so the wait is attributed to it and not to
/// a person.
///
/// Replies are not streamed: one lands whole, a few seconds to half a minute
/// after sending. Past [slow] the words change, because the same dots for
/// that long read as a broken app.
class _TypingRow extends StatefulWidget {
  const _TypingRow();

  static const Duration slow = Duration(seconds: 10);

  @override
  State<_TypingRow> createState() => _TypingRowState();
}

class _TypingRowState extends State<_TypingRow> {
  Timer? _timer;
  bool _slow = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(_TypingRow.slow, () {
      if (mounted) setState(() => _slow = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final Color green = theme.brightness == Brightness.dark
        ? AppColors.greenLight
        : AppColors.greenDeep;
    return Padding(
      key: const ValueKey<String>('support-typing'),
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: <Widget>[
          CircleAvatar(
            radius: 15,
            backgroundColor: green.withValues(alpha: 0.14),
            child: Icon(Icons.auto_awesome_rounded, size: 16, color: green),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(18),
            ),
            child: const _Dots(),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              _slow ? l10n.supportTypingSlow : l10n.supportTyping,
              key: ValueKey<String>(_slow ? 'support-typing-slow' : 'support-typing-text'),
              style: theme.textTheme.labelSmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

class _Dots extends StatefulWidget {
  const _Dots();

  @override
  State<_Dots> createState() => _DotsState();
}

class _DotsState extends State<_Dots> with SingleTickerProviderStateMixin {
  late final AnimationController _beat = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Still, not hidden, when the phone asks for less motion.
    if (AppMotion.reduced(context)) {
      _beat.stop();
    } else if (!_beat.isAnimating) {
      _beat.repeat();
    }
  }

  @override
  void dispose() {
    _beat.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Color colour = Theme.of(context).colorScheme.onSurfaceVariant;
    return AnimatedBuilder(
      animation: _beat,
      builder: (BuildContext context, Widget? _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (int i = 0; i < 3; i++)
            Padding(
              padding: EdgeInsets.only(left: i == 0 ? 0 : 4),
              child: Opacity(
                opacity: 0.35 +
                    0.65 *
                        (1 -
                                ((_beat.value * 3 - i).abs().clamp(0.0, 1.0)))
                            .clamp(0.0, 1.0),
                child: CircleAvatar(radius: 3.5, backgroundColor: colour),
              ),
            ),
        ],
      ),
    );
  }
}

/// The app talking, not a person: a small grey line under the replies,
/// never a bubble, never centred italics.
class _NoticeRow extends StatelessWidget {
  const _NoticeRow({
    super.key,
    required this.text,
    this.action,
    this.actionKey,
    this.onAction,
    this.icon,
  });

  final String text;
  final String? action;
  final Key? actionKey;
  final VoidCallback? onAction;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color muted = theme.colorScheme.onSurfaceVariant;
    return Padding(
      // Lined up with the replies, not centred: a quiet line in the
      // thread, not a heading over it.
      padding: const EdgeInsetsDirectional.fromSTEB(38, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  icon ?? Icons.info_outline_rounded,
                  size: 15,
                  color: muted,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: muted, height: 1.4),
                ),
              ),
            ],
          ),
          if (action != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 15),
              child: TextButton(
                key: actionKey,
                onPressed: onAction,
                child: Text(action!),
              ),
            ),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    super.key,
    required this.icon,
    required this.text,
    required this.colour,
    this.onClose,
  });

  final IconData icon;
  final String text;
  final Color colour;

  /// Shown as a small cross when the note can be put aside.
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      color: colour.withValues(alpha: 0.1),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 18, color: colour),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colour,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (onClose != null)
            IconButton(
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              onPressed: onClose,
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
              padding: EdgeInsets.zero,
              icon: Icon(Icons.close_rounded, size: 18, color: colour),
            ),
        ],
      ),
    );
  }
}

/// The support platform cannot be reached, so nothing typed now would be
/// saved, and asking for a person would not get through either: the phone
/// number first, and a way to try again.
class _Unreachable extends StatelessWidget {
  const _Unreachable({required this.phone, required this.onRetry});

  final String? phone;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    return Container(
      key: const ValueKey<String>('support-down'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      color: theme.colorScheme.error.withValues(alpha: 0.08),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(l10n.supportUnreachable, style: theme.textTheme.bodySmall),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              if (phone != null)
                FilledButton.icon(
                  key: const ValueKey<String>('support-down-call'),
                  onPressed: () =>
                      openLink(context, Uri(scheme: 'tel', path: phone)),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.greenInk,
                    foregroundColor: Colors.white,
                  ),
                  icon: const Icon(Icons.call_rounded, size: 18),
                  label: Text(l10n.helpCall),
                ),
              OutlinedButton.icon(
                key: const ValueKey<String>('support-down-retry'),
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(l10n.retry),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _EmptyChat extends StatelessWidget {
  const _EmptyChat({required this.onSuggest});

  final ValueChanged<String>? onSuggest;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final Color green = theme.brightness == Brightness.dark
        ? AppColors.greenLight
        : AppColors.greenDeep;
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
      children: <Widget>[
        Center(
          child: CircleAvatar(
            radius: 30,
            backgroundColor: green.withValues(alpha: 0.12),
            child: Icon(Icons.auto_awesome_rounded, size: 28, color: green),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          l10n.supportEmptyTitle,
          textAlign: TextAlign.center,
          style:
              theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 8),
        Text(
          l10n.supportEmptyBody,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 20),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final String suggestion in <String>[
              l10n.supportSuggestWhere,
              l10n.supportSuggestMissing,
              l10n.supportSuggestRefund,
            ])
              ActionChip(
                label: Text(suggestion),
                onPressed: onSuggest == null ? null : () => onSuggest!(suggestion),
              ),
          ],
        ),
      ],
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.focusNode,
    required this.enabled,
    required this.onChanged,
    required this.onSend,
    required this.onSpeak,
    this.showPerson = false,
    this.onPerson,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool enabled;
  final ValueChanged<String> onChanged;
  final VoidCallback onSend;

  /// The microphone: asks the question by voice.
  final VoidCallback onSpeak;

  /// "Talk to a person", above the box, for as long as the assistant has
  /// the thread: the way out is never more than one tap away, and never
  /// hidden in a menu.
  final bool showPerson;

  /// Null while a request is out, which greys the button.
  final VoidCallback? onPerson;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    return Material(
      color: theme.colorScheme.surface,
      child: SafeArea(
        top: false,
        child: Container(
          padding: EdgeInsets.fromLTRB(12, showPerson ? 2 : 8, 8, 8),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: theme.colorScheme.outline)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (showPerson)
                TextButton.icon(
                  key: const ValueKey<String>('support-person'),
                  onPressed: onPerson,
                  // Always there, never loud: green is kept for the
                  // customer's words and the one action on a reply.
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.onSurface,
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  icon: const Icon(Icons.support_agent_rounded, size: 18),
                  label: Text(
                    l10n.supportTalkToPerson,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      key: const ValueKey<String>('support-composer'),
                      controller: controller,
                      focusNode: focusNode,
                      enabled: enabled,
                      minLines: 1,
                      maxLines: 5,
                      textCapitalization: TextCapitalization.sentences,
                      onChanged: onChanged,
                      decoration: InputDecoration(
                        hintText: l10n.supportComposerHint,
                        isDense: true,
                        filled: true,
                        fillColor: theme.colorScheme.surfaceContainerLow,
                        contentPadding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide.none,
                        ),
                        // The microphone lives in the box, quiet: speaking
                        // is another way to type, not a second send.
                        suffixIcon: IconButton(
                          key: const ValueKey<String>('support-mic'),
                          tooltip: l10n.supportVoiceSpeak,
                          onPressed: enabled ? onSpeak : null,
                          icon: Icon(
                            Icons.mic_rounded,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  // Always there, lit once there is something to send.
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: controller,
                    builder: (BuildContext context, TextEditingValue value, _) {
                      final bool typed = value.text.trim().isNotEmpty;
                      return IconButton.filled(
                        key: const ValueKey<String>('support-send'),
                        tooltip: l10n.supportSend,
                        onPressed: enabled && typed ? onSend : null,
                        style: IconButton.styleFrom(
                          backgroundColor: AppColors.greenInk,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor:
                              theme.colorScheme.surfaceContainerLow,
                          disabledForegroundColor:
                              theme.colorScheme.onSurfaceVariant,
                        ),
                        icon: const Icon(Icons.arrow_upward_rounded),
                      );
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ClosedBar extends StatelessWidget {
  const _ClosedBar({required this.onStartNew});

  final VoidCallback? onStartNew;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    return SafeArea(
      top: false,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: theme.colorScheme.outline)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              l10n.supportClosed,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            FilledButton(
              key: const ValueKey<String>('support-start-new'),
              onPressed: onStartNew,
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.greenInk,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(46),
              ),
              child: Text(l10n.supportStartNew),
            ),
          ],
        ),
      ),
    );
  }
}

String _time(BuildContext context, DateTime at) =>
    MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(at),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );

/// Same calendar day, on the phone's clock.
bool _sameDay(DateTime a, DateTime b) {
  final DateTime x = a.toLocal();
  final DateTime y = b.toLocal();
  return x.year == y.year && x.month == y.month && x.day == y.day;
}

/// More than an hour between two messages: marked in the thread, since an
/// afternoon's quiet between replies otherwise looks like a moment.
bool _longGap(DateTime earlier, DateTime later) =>
    later.difference(earlier) > const Duration(hours: 1);

/// Two messages in one run: the same voice (the assistant, the customer, or
/// one named person) on the same day, with no long gap between them. A note
/// from the app ends any run.
bool _sameRun(SupportMessage a, SupportMessage b) {
  if (a.sender == SupportSender.system || b.sender == SupportSender.system) {
    return false;
  }
  return a.sender == b.sender &&
      (a.sender != SupportSender.agent || a.agentName == b.agentName) &&
      _sameDay(a.createdAt, b.createdAt) &&
      !_longGap(a.createdAt, b.createdAt);
}

/// "Today", or the date, over the first message of each day; the time over
/// a message that comes more than an hour after the one before it.
class _DayDivider extends StatelessWidget {
  const _DayDivider({required this.day, this.timeOnly = false});

  final DateTime day;

  /// The same day as the message above: the time is what is news.
  final bool timeOnly;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final DateTime local = day.toLocal();
    final String label = timeOnly
        ? _time(context, local)
        : _sameDay(local, DateTime.now())
            // The wallet's "Today": the same word, already in every language.
            ? AppLocalizations.of(context).walletToday
            : MaterialLocalizations.of(context).formatMediumDate(local);
    return Center(
      key: ValueKey<String>(
        timeOnly
            ? 'support-gap-${local.year}-${local.month}-${local.day}-'
                '${local.hour}-${local.minute}'
            : 'support-day-${local.year}-${local.month}-${local.day}',
      ),
      child: Container(
        margin: const EdgeInsets.only(top: 8, bottom: 16),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 3),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

/// "Did that sort it out?", after `support.idle_prompt_seconds` of silence.
/// A row at the foot of the thread, not a dialog: it interrupts nobody.
/// "Yes" closes the thread (`POST …/close`); "I still need help" takes the
/// row away until either side writes again. The two weigh the same, so
/// neither answer is pushed.
class _SettledAsk extends StatelessWidget {
  const _SettledAsk({required this.onYes, required this.onNo});

  /// Null while a request is already out.
  final VoidCallback? onYes;
  final VoidCallback? onNo;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final Color line = theme.colorScheme.outlineVariant;
    final ButtonStyle style = OutlinedButton.styleFrom(
      foregroundColor: theme.colorScheme.onSurface,
      side: BorderSide(color: theme.colorScheme.outline),
      minimumSize: const Size(0, 44),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(100)),
    );
    return Padding(
      key: const ValueKey<String>('support-settled-ask'),
      padding: const EdgeInsets.only(top: 8, bottom: 16),
      child: Column(
        children: <Widget>[
          // The question centred between two rules of equal length; a long
          // translation wraps rather than pushing the rules off.
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints box) => Row(
              children: <Widget>[
                Expanded(child: Divider(color: line)),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: box.maxWidth * 0.7),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    // Read out when it appears, since it appears on its own.
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        l10n.supportSettledAsk,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(child: Divider(color: line)),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              OutlinedButton.icon(
                key: const ValueKey<String>('support-settled-yes'),
                onPressed: onYes,
                style: style,
                icon: Icon(
                  Icons.check_rounded,
                  size: 18,
                  color: theme.brightness == Brightness.dark
                      ? AppColors.greenLight
                      : AppColors.greenInk,
                ),
                label: Text(l10n.supportSettledYes),
              ),
              OutlinedButton(
                key: const ValueKey<String>('support-settled-no'),
                onPressed: onNo,
                style: style,
                child: Text(l10n.supportSettledNo),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// No answer after half a minute. Not shown as a failure: it is the moment
/// somebody is most likely to give up, so a person is offered first, filled,
/// and asking the assistant again comes second.
class _TimedOut extends StatelessWidget {
  const _TimedOut({required this.onPerson, required this.onRetry});

  /// Null when a person cannot be asked for now (the thread is not with
  /// the assistant, or a request is already out).
  final VoidCallback? onPerson;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    return Padding(
      key: const ValueKey<String>('support-timed-out'),
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
      child: Column(
        children: <Widget>[
          Text(
            l10n.supportTimedOutOffer,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurface,
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 10),
          if (onPerson != null)
            FilledButton.icon(
              key: const ValueKey<String>('support-timeout-person'),
              onPressed: onPerson,
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.greenInk,
                foregroundColor: Colors.white,
                minimumSize: const Size(0, 46),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: const Icon(Icons.support_agent_rounded, size: 20),
              label: Text(
                l10n.supportTalkToPerson,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          // Second, and plain: the filled button is the one to see.
          TextButton(
            onPressed: onRetry,
            style: TextButton.styleFrom(
              foregroundColor: theme.colorScheme.onSurface,
            ),
            child: Text(l10n.retry),
          ),
        ],
      ),
    );
  }
}
