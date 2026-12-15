import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/motion/nexmile_loader.dart';
import '../../../core/theme/app_theme.dart';
import '../../../generated/l10n/app_localizations.dart';
import '../../auth/data/auth_failure.dart';
import '../../catalogue/presentation/widgets/catalogue_widgets.dart';
import '../data/payment_settings.dart';
import '../state/wallet_controller.dart';

/// Payment settings: the way checkout pays by default, and the cards the
/// customer saved while paying.
///
/// There is no "add card" here and there cannot be one. A card is saved
/// inside the Razorpay sheet, with the customer's consent, while paying; this
/// screen only lists and forgets them. UPI apps, Amazon Pay and the like are
/// not saved against a customer at all (the sheet offers whatever is on the
/// phone), so they get no rows either.
class PaymentSettingsScreen extends StatefulWidget {
  const PaymentSettingsScreen({super.key});

  @override
  State<PaymentSettingsScreen> createState() => _PaymentSettingsScreenState();
}

class _PaymentSettingsScreenState extends State<PaymentSettingsScreen> {
  bool _isBusy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => context.read<WalletController>().loadPaymentSettings(),
    );
  }

  void _say(String text) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _choose(String method) async {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final AuthFailure? failure =
        await context.read<WalletController>().setDefaultPaymentMethod(method);
    if (!mounted || failure == null) return;
    _say(failure.message(l10n));
  }

  Future<void> _remove(SavedCard card) async {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final WalletController wallet = context.read<WalletController>();

    final bool confirmed = await showDialog<bool>(
          context: context,
          builder: (BuildContext context) => AlertDialog(
            title: Text(l10n.savedCardRemoveTitle),
            content: Text(l10n.savedCardRemoveMessage),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(l10n.cancelLabel),
              ),
              FilledButton(
                key: const ValueKey<String>('saved-card-remove-confirm'),
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(l10n.couponRemove),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;

    setState(() => _isBusy = true);
    final AuthFailure? failure = await wallet.removeSavedCard(card);
    if (!mounted) return;
    setState(() => _isBusy = false);
    _say(failure == null ? l10n.savedCardRemoved : failure.message(l10n));
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final WalletController wallet = context.watch<WalletController>();
    final PaymentSettings? settings = wallet.paymentSettings;
    final AuthFailure? failure = wallet.paymentSettingsFailure;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.paymentSettingsTitle)),
      body: RefreshIndicator(
        color: theme.colorScheme.primary,
        backgroundColor: theme.colorScheme.surface,
        displacement: 28,
        onRefresh: wallet.loadPaymentSettings,
        child: Builder(
          builder: (BuildContext context) {
            if (settings == null) {
              if (failure == null) return const NexmileLoader();
              return ListView(
                children: <Widget>[
                  EmptyState(
                    emoji: '📡',
                    alert: true,
                    title: l10n.somethingWentWrong,
                    subtitle: failure.message(l10n),
                    action: OutlinedButton(
                      onPressed: wallet.loadPaymentSettings,
                      child: Text(l10n.retry),
                    ),
                  ),
                ],
              );
            }

            final List<String> choices = settings.defaultChoices;
            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
              children: <Widget>[
                if (choices.isNotEmpty) ...<Widget>[
                  _Heading(l10n.paymentPreferredHeading),
                  const SizedBox(height: 4),
                  Text(l10n.paymentPreferredHint,
                      style: theme.textTheme.bodySmall),
                  const SizedBox(height: 8),
                  RadioGroup<String>(
                    groupValue: settings.defaultMethod,
                    onChanged: (String? method) {
                      if (method != null) _choose(method);
                    },
                    child: Column(
                      children: <Widget>[
                        for (final String method in choices)
                          RadioListTile<String>(
                            key: ValueKey<String>('pay-default-$method'),
                            value: method,
                            contentPadding: EdgeInsets.zero,
                            title: Text(_methodName(l10n, method)),
                          ),
                      ],
                    ),
                  ),
                ],
                // Cash-only until the Razorpay live keys are in: no card can
                // be saved, so the section is not shown at all.
                if (settings.savedCardsAvailable) ...<Widget>[
                  const SizedBox(height: 20),
                  _Heading(l10n.savedCardsHeading),
                  const SizedBox(height: 10),
                  if (!settings.savedCardsReachable)
                    _Unreachable(
                      onRetry: wallet.isLoadingPaymentSettings
                          ? null
                          : wallet.loadPaymentSettings,
                    )
                  else if (settings.savedCards.isEmpty)
                    Text(l10n.savedCardsEmpty,
                        style: theme.textTheme.bodyMedium)
                  else
                    for (final SavedCard card in settings.savedCards) ...<Widget>[
                      _CardTile(
                        card: card,
                        onRemove: _isBusy ? null : () => _remove(card),
                      ),
                      const SizedBox(height: 12),
                    ],
                  const SizedBox(height: 12),
                  Text(l10n.walletSecuredBy, style: theme.textTheme.bodySmall),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  /// Only the two methods checkout can pay an order with are ever offered.
  static String _methodName(AppLocalizations l10n, String method) =>
      method == 'wallet' ? l10n.walletTitle : l10n.payOnDelivery;
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
        text,
        style: Theme.of(context)
            .textTheme
            .titleMedium
            ?.copyWith(fontWeight: FontWeight.w800),
      );
}

/// The list is unknown, not empty: Razorpay could not be asked.
class _Unreachable extends StatelessWidget {
  const _Unreachable({required this.onRetry});

  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    return Column(
      key: const ValueKey<String>('saved-cards-unreachable'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(l10n.savedCardsUnreachable, style: theme.textTheme.bodyMedium),
        const SizedBox(height: 8),
        OutlinedButton(onPressed: onRetry, child: Text(l10n.retry)),
      ],
    );
  }
}

class _CardTile extends StatelessWidget {
  const _CardTile({required this.card, required this.onRemove});

  final SavedCard card;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final String? network = card.network;
    final String? expiry = card.expiry;
    final String details = <String>[
      if (card.issuer != null) card.issuer!,
      if (expiry != null) l10n.savedCardExpiry(expiry),
    ].join(' · ');

    return Container(
      key: ValueKey<String>('saved-card-${card.id}'),
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppTheme.radius),
        border: Border.all(color: theme.colorScheme.outline),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            Icons.credit_card_rounded,
            size: 22,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  network == null
                      ? l10n.savedCardEndingPlain(card.last4)
                      : l10n.savedCardEnding(network, card.last4),
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                if (details.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 2),
                  Text(details, style: theme.textTheme.bodySmall),
                ],
              ],
            ),
          ),
          IconButton(
            onPressed: onRemove,
            icon: const Icon(Icons.delete_outline_rounded),
            color: theme.colorScheme.error,
            tooltip: l10n.couponRemove,
          ),
        ],
      ),
    );
  }
}
