import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../../../core/motion/haptics.dart';
import '../../../../../core/theme/app_colors.dart';
import '../../../../../generated/l10n/app_localizations.dart';
import '../../../../auth/data/auth_failure.dart';
import '../../../../auth/data/auth_user.dart';
import '../../../../auth/state/auth_controller.dart';
import '../../../../support/data/support_models.dart' show newClientId;
import '../../../../wallet/data/payment_gateway.dart';
import '../../../../wallet/state/wallet_controller.dart';
import '../../../data/order_models.dart';
import '../../../state/orders_controller.dart';
import '../catalogue_widgets.dart' show formatRupees;

/// A tip for the delivery partner, on the tracking sheet and on a delivered
/// order: a few one-tap amounts and "Other", paid from the wallet. When the
/// wallet is short, the same button adds the difference first.
///
/// Drawn only when the server sends a `tip` that is worth showing
/// ([OrderTip.isVisible]); after paying it turns into a thank-you.
class TipCard extends StatefulWidget {
  const TipCard({super.key, required this.tip, this.riderName});

  final OrderTip tip;

  /// The delivery partner, once one is assigned.
  final String? riderName;

  @override
  State<TipCard> createState() => _TipCardState();
}

class _TipCardState extends State<TipCard> {
  /// The amount picked, in rupees. Null until the customer picks one.
  int? _selected;

  /// Typed in through "Other", shown on that chip while it is the choice.
  int? _custom;

  /// One per amount, reused on a retry so a dropped connection never pays
  /// twice; a different amount is a different tip and gets a new one.
  String? _clientId;

  @override
  void initState() {
    super.initState();
    // The balance decides the button, so read it if the wallet tab has not.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final WalletController wallet = context.read<WalletController>();
      if (!wallet.isAvailable && !wallet.isLoading) wallet.load();
    });
  }

  String? get _firstName {
    final String? name = widget.riderName?.trim();
    if (name == null || name.isEmpty) return null;
    return name.split(' ').first;
  }

  void _pick(int rupees, {bool custom = false}) {
    Haptics.select();
    setState(() {
      if (_selected == rupees && !custom) {
        _selected = null;
      } else {
        _selected = rupees;
        _custom = custom ? rupees : null;
      }
      _clientId = null;
    });
  }

  Future<void> _other() async {
    final int? rupees = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder:
          (BuildContext context) =>
              _OtherAmountSheet(tip: widget.tip, initial: _custom),
    );
    if (rupees != null && mounted) _pick(rupees, custom: true);
  }

  Future<void> _pay() async {
    final int? rupees = _selected;
    if (rupees == null) return;
    final OrdersController orders = context.read<OrdersController>();
    final WalletController wallet = context.read<WalletController>();
    if (orders.isTipping || wallet.isAdding) return;
    Haptics.tap();

    final AppLocalizations l10n = AppLocalizations.of(context);
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    void say(String message) =>
        messenger
          ..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text(message)));

    // Short of the tip: add the difference first, never less than the
    // wallet's smallest top-up, through the same Razorpay flow as the wallet.
    final double short = rupees - wallet.balance;
    if (short > 0) {
      final double topUp = math.max(
        short.ceilToDouble(),
        WalletController.minTopUp,
      );
      if (topUp > wallet.maxAddable) {
        say(l10n.walletTopUpUnavailable);
        return;
      }
      final AuthUser? user = context.read<AuthController>().user;
      final TopUpOutcome outcome = await wallet.addMoney(
        topUp,
        PayerDetails(name: user?.name, email: user?.email, phone: user?.phone),
      );
      if (!mounted) return;
      if (outcome != TopUpOutcome.added) {
        final String? message = switch (outcome) {
          TopUpOutcome.cancelled => null,
          TopUpOutcome.paymentFailed => l10n.walletPaymentFailed,
          TopUpOutcome.confirming => l10n.walletPaymentConfirming,
          TopUpOutcome.rejected => wallet.rejection ?? l10n.somethingWentWrong,
          TopUpOutcome.unavailable => l10n.walletTopUpUnavailable,
          _ => l10n.somethingWentWrong,
        };
        if (message != null) say(message);
        return;
      }
    }

    final String clientId = _clientId ??= newClientId();
    final TipAttempt attempt = await orders.addTip(rupees, clientId: clientId);
    if (!mounted) return;
    if (attempt.isPaid) {
      Haptics.success();
      // The balance moved; the server's figure is the one to show.
      wallet.load();
      say(l10n.tipThanksSnack(formatRupees(rupees.toDouble())));
      setState(() {
        _selected = null;
        _custom = null;
        _clientId = null;
      });
    } else {
      final AuthFailure failure = attempt.failure ?? AuthFailure.unknown;
      say(attempt.message ?? failure.message(l10n));
    }
  }

  @override
  Widget build(BuildContext context) {
    final OrderTip tip = widget.tip;
    if (tip.isPaid) return _Thanks(tip: tip, firstName: _firstName);
    if (tip.isRefunded) return _Refunded(tip: tip);
    if (!tip.canTip) return const SizedBox.shrink();

    final AppLocalizations l10n = AppLocalizations.of(context);
    final OrdersController orders = context.watch<OrdersController>();
    final WalletController wallet = context.watch<WalletController>();
    final bool busy = orders.isTipping || wallet.isAdding;
    final int? selected = _selected;
    final String? name = _firstName;

    final List<int> presets = tip.presets
        .where(tip.allows)
        .toList(growable: false);
    final bool customPicked = _custom != null && selected == _custom;

    return _Frame(
      key: const ValueKey<String>('tip-card'),
      icon: Icons.volunteer_activism_rounded,
      title: name == null ? l10n.tipTitle : l10n.tipTitleNamed(name),
      body: l10n.tipBody,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const SizedBox(height: 14),
          Row(
            children: <Widget>[
              for (final int rupees in presets) ...<Widget>[
                Expanded(
                  child: _AmountChip(
                    key: ValueKey<String>('tip-chip-$rupees'),
                    label: formatRupees(rupees.toDouble()),
                    selected: selected == rupees && !customPicked,
                    onTap: busy ? null : () => _pick(rupees),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: _AmountChip(
                  key: const ValueKey<String>('tip-chip-other'),
                  label:
                      customPicked
                          ? formatRupees(_custom!.toDouble())
                          : l10n.tipOther,
                  selected: customPicked,
                  onTap: busy ? null : _other,
                ),
              ),
            ],
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child:
                selected == null
                    ? const SizedBox(width: double.infinity)
                    : _PayRow(
                      rupees: selected,
                      balance: wallet.isAvailable ? wallet.balance : null,
                      busy: busy,
                      onPay: _pay,
                    ),
          ),
        ],
      ),
    );
  }
}

/// The pay button, and where the money comes from.
class _PayRow extends StatelessWidget {
  const _PayRow({
    required this.rupees,
    required this.balance,
    required this.busy,
    required this.onPay,
  });

  final int rupees;

  /// Null until the wallet has been read.
  final double? balance;
  final bool busy;
  final VoidCallback onPay;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final String amount = formatRupees(rupees.toDouble());
    final double? have = balance;
    final bool short = have != null && have < rupees;
    final double topUp =
        short
            ? math.max(
              (rupees - have).ceilToDouble(),
              WalletController.minTopUp,
            )
            : 0;

    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          FilledButton(
            key: const ValueKey<String>('tip-pay'),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.greenDeep,
              foregroundColor: AppColors.white,
              minimumSize: const Size.fromHeight(48),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            onPressed: busy || have == null ? null : onPay,
            child:
                busy
                    ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: AppColors.white,
                      ),
                    )
                    : Text(
                      short
                          ? l10n.tipAddAndPay(formatRupees(topUp))
                          : l10n.tipPay(amount),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
          ),
          const SizedBox(height: 8),
          if (have != null)
            Text(
              short
                  ? l10n.tipWalletShort(formatRupees(have), amount)
                  : l10n.tipFromWallet(formatRupees(have)),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                height: 1.4,
              ),
            ),
        ],
      ),
    );
  }
}

class _AmountChip extends StatelessWidget {
  const _AmountChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool dark = theme.brightness == Brightness.dark;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color:
            selected
                ? (dark
                    ? AppColors.greenDeep.withValues(alpha: 0.28)
                    : AppColors.greenWash)
                : theme.colorScheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color:
                selected
                    ? AppColors.greenDeep
                    : theme.colorScheme.outlineVariant,
            width: selected ? 1.6 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: SizedBox(
            height: 46,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    color:
                        selected && !dark
                            ? AppColors.greenDeep
                            : theme.colorScheme.onSurface,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// After paying: the tip, and that all of it goes to the partner.
class _Thanks extends StatelessWidget {
  const _Thanks({required this.tip, this.firstName});

  final OrderTip tip;
  final String? firstName;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final String? name = firstName;
    return _Frame(
      key: const ValueKey<String>('tip-paid'),
      icon: Icons.favorite_rounded,
      title: l10n.tipPaidTitle(formatRupees(tip.amount)),
      body: name == null ? l10n.tipPaidBody : l10n.tipPaidBodyNamed(name),
    );
  }
}

/// The order was cancelled, so the tip went back to the wallet.
class _Refunded extends StatelessWidget {
  const _Refunded({required this.tip});

  final OrderTip tip;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    return _Frame(
      key: const ValueKey<String>('tip-refunded'),
      icon: Icons.account_balance_wallet_rounded,
      muted: true,
      title: l10n.tipRefundedTitle(formatRupees(tip.amount)),
      body: l10n.tipRefundedBody,
    );
  }
}

/// The card around every state: a round icon, a title and a line under it.
class _Frame extends StatelessWidget {
  const _Frame({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    this.child,
    this.muted = false,
  });

  final IconData icon;
  final String title;
  final String body;
  final Widget? child;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool dark = theme.brightness == Brightness.dark;
    final Color accent =
        muted ? theme.colorScheme.onSurfaceVariant : AppColors.greenDeep;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color:
                      muted
                          ? theme.colorScheme.surfaceContainerHighest
                          : (dark
                              ? AppColors.greenDeep.withValues(alpha: 0.28)
                              : AppColors.greenWash),
                ),
                child: Icon(
                  icon,
                  size: 22,
                  color: dark && !muted ? AppColors.greenLight : accent,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      body,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (child case final Widget child) child,
        ],
      ),
    );
  }
}

/// "Other": a whole-rupee amount inside the server's limits.
class _OtherAmountSheet extends StatefulWidget {
  const _OtherAmountSheet({required this.tip, this.initial});

  final OrderTip tip;
  final int? initial;

  @override
  State<_OtherAmountSheet> createState() => _OtherAmountSheetState();
}

class _OtherAmountSheetState extends State<_OtherAmountSheet> {
  late final TextEditingController _field = TextEditingController(
    text: widget.initial?.toString() ?? '',
  );

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  int? get _value => int.tryParse(_field.text.trim());

  bool get _valid {
    final int? value = _value;
    return value != null && widget.tip.allows(value);
  }

  void _done() {
    if (_valid) Navigator.of(context).pop(_value);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final String min = formatRupees(widget.tip.min);
    final String max = formatRupees(widget.tip.max);
    final bool showError = _field.text.trim().isNotEmpty && !_valid;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        20 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            l10n.tipOtherTitle,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey<String>('tip-other-field'),
            controller: _field,
            autofocus: true,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            inputFormatters: <TextInputFormatter>[
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(5),
            ],
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _done(),
            decoration: InputDecoration(
              prefixText: '₹ ',
              hintText: l10n.tipOtherHint,
              helperText: showError ? null : l10n.tipOtherRange(min, max),
              errorText: showError ? l10n.tipOtherRange(min, max) : null,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(
            key: const ValueKey<String>('tip-other-done'),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.greenDeep,
              foregroundColor: AppColors.white,
              minimumSize: const Size.fromHeight(48),
            ),
            onPressed: _valid ? _done : null,
            child: Text(l10n.tipOtherDone),
          ),
        ],
      ),
    );
  }
}
