import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../generated/l10n/app_localizations.dart';
import '../auth/data/account_closure.dart';
import '../auth/data/auth_failure.dart';
import '../auth/state/auth_controller.dart';
import '../catalogue/presentation/widgets/catalogue_widgets.dart'
    show formatRupees;

/// Asks the server whether the account may close before offering the button,
/// then asks the customer. True only when they confirmed.
///
/// A reason it cannot close yet (an order on its way) is shown first, in the
/// server's own words, rather than after the customer has steeled
/// themselves to tap. Wallet money that would be lost is confirmed here, on
/// the screen that asks, never discovered afterwards.
Future<bool> confirmAccountClosure(BuildContext context) async =>
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => const _ClosureSheet(),
    ) ??
    false;

class _ClosureSheet extends StatefulWidget {
  const _ClosureSheet();

  @override
  State<_ClosureSheet> createState() => _ClosureSheetState();
}

class _ClosureSheetState extends State<_ClosureSheet> {
  late Future<ClosureCheck> _check =
      context.read<AuthController>().checkClosure();

  /// Ticked to accept losing the wallet balance.
  bool _accepted = false;

  void _retry() =>
      setState(() => _check = context.read<AuthController>().checkClosure());

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      child: FutureBuilder<ClosureCheck>(
        future: _check,
        builder: (BuildContext context, AsyncSnapshot<ClosureCheck> snap) {
          final ClosureCheck? check = snap.data;
          if (check == null) return _checking(context, l10n);
          final AccountClosure? closure = check.closure;
          if (closure == null) {
            return _failed(context, l10n, check.failure ?? AuthFailure.unknown);
          }
          return closure.canClose
              ? _confirm(context, l10n, closure)
              : _blocked(context, l10n, closure);
        },
      ),
    );
  }

  Widget _title(BuildContext context, String text) => Text(
    text,
    style: Theme.of(
      context,
    ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
  );

  Widget _checking(BuildContext context, AppLocalizations l10n) {
    return Column(
      key: const ValueKey<String>('closure-checking'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _title(context, l10n.deleteAccountTitle),
        const SizedBox(height: 24),
        const Center(child: CircularProgressIndicator()),
        const SizedBox(height: 12),
        Text(l10n.deleteAccountChecking, textAlign: TextAlign.center),
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _failed(
    BuildContext context,
    AppLocalizations l10n,
    AuthFailure failure,
  ) {
    return Column(
      key: const ValueKey<String>('closure-failed'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _title(context, l10n.deleteAccountTitle),
        const SizedBox(height: 12),
        Text(failure.message(l10n)),
        const SizedBox(height: 20),
        // Full-width buttons, stacked: the theme sizes them to fill the row.
        FilledButton(onPressed: _retry, child: Text(l10n.retry)),
        const SizedBox(height: 8),
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.cancelLabel),
        ),
      ],
    );
  }

  /// Not yet: each reason, in the server's words. Never permanent.
  Widget _blocked(
    BuildContext context,
    AppLocalizations l10n,
    AccountClosure closure,
  ) {
    final ThemeData theme = Theme.of(context);
    return Column(
      key: const ValueKey<String>('closure-blocked'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _title(context, l10n.deleteAccountBlockedTitle),
        const SizedBox(height: 8),
        Text(
          l10n.deleteAccountBlockedBody,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        for (final ClosureBlocker blocker in closure.blockers)
          Padding(
            key: ValueKey<String>('closure-blocker-${blocker.code}'),
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.info_outline_rounded,
                  size: 20,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    blocker.message,
                    style: theme.textTheme.bodyLarge?.copyWith(height: 1.45),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.closeLabel),
        ),
      ],
    );
  }

  Widget _confirm(
    BuildContext context,
    AppLocalizations l10n,
    AccountClosure closure,
  ) {
    final ThemeData theme = Theme.of(context);
    final double lost = closure.forfeitedWalletBalance;
    final bool losesMoney = lost > 0;
    final String amount = formatRupees(lost);

    return Column(
      key: const ValueKey<String>('closure-confirm'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _title(context, l10n.deleteAccountTitle),
        const SizedBox(height: 8),
        Text(
          l10n.deleteAccountPermanent,
          style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
        ),
        if (losesMoney) ...<Widget>[
          const SizedBox(height: 16),
          // A Material, not a coloured box, so the tick box below keeps its
          // tap highlight.
          Material(
            key: const ValueKey<String>('closure-forfeit'),
            color: theme.colorScheme.errorContainer,
            borderRadius: BorderRadius.circular(14),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 8, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    l10n.deleteAccountForfeit(amount),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onErrorContainer,
                      fontWeight: FontWeight.w700,
                      height: 1.4,
                    ),
                  ),
                  CheckboxListTile(
                    key: const ValueKey<String>('closure-accept'),
                    value: _accepted,
                    onChanged:
                        (bool? value) =>
                            setState(() => _accepted = value ?? false),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(
                      l10n.deleteAccountForfeitConfirm(amount),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
        if (closure.retained.isNotEmpty) ...<Widget>[
          const SizedBox(height: 16),
          Text(
            l10n.deleteAccountKept,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          for (final String line in closure.retained)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                '•  $line',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  height: 1.4,
                ),
              ),
            ),
        ],
        const SizedBox(height: 20),
        // Full-width buttons, stacked: the theme sizes them to fill the row.
        FilledButton(
          key: const ValueKey<String>('closure-delete'),
          style: FilledButton.styleFrom(
            backgroundColor: theme.colorScheme.error,
            foregroundColor: theme.colorScheme.onError,
          ),
          onPressed:
              !losesMoney || _accepted
                  ? () => Navigator.of(context).pop(true)
                  : null,
          child: Text(l10n.deleteAccount),
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.cancelLabel),
        ),
      ],
    );
  }
}
