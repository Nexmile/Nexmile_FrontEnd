import 'package:flutter/foundation.dart';

import 'auth_failure.dart';

/// Something that stops the account closing for now: an order on its way,
/// money still to be paid to a rider. Never permanent.
@immutable
class ClosureBlocker {
  const ClosureBlocker({required this.code, required this.message});

  /// `ORDER_IN_HAND`, `PAYOUT_OWED` …
  final String code;

  /// The server's own sentence, shown as it is: it can carry an amount only
  /// the server knows ("₹1,240.00 is still to be paid to you").
  final String message;
}

/// `GET /v1/profile/closure`: whether this account may close now, why not,
/// and what closing it costs and keeps, asked before the button is offered.
@immutable
class AccountClosure {
  const AccountClosure({
    required this.canClose,
    this.blockers = const <ClosureBlocker>[],
    this.forfeitedWalletBalance = 0,
    this.retained = const <String>[],
  });

  final bool canClose;
  final List<ClosureBlocker> blockers;

  /// Wallet money lost on closing. The wallet is closed-loop and cannot be
  /// paid out, so the balance never blocks; the screen that asks says so.
  final double forfeitedWalletBalance;

  /// What the server keeps after closing, in its own sentences.
  final List<String> retained;

  static AccountClosure fromJson(Map<String, dynamic> json) {
    final Object? rawBlockers = json['blockers'];
    final Object? rawRetained = json['retained'];
    final Object? balance = json['forfeited_wallet_balance'];
    final List<ClosureBlocker> blockers = <ClosureBlocker>[
      if (rawBlockers is List)
        for (final Object? raw in rawBlockers)
          if (raw is Map && '${raw['message'] ?? ''}'.trim().isNotEmpty)
            ClosureBlocker(
              code: '${raw['code'] ?? ''}',
              message: '${raw['message']}'.trim(),
            ),
    ];
    final Object? can = json['can_close'];
    return AccountClosure(
      canClose:
          (can == true || '$can' == 'true' || '$can' == '1') &&
          blockers.isEmpty,
      blockers: blockers,
      forfeitedWalletBalance:
          balance is num
              ? balance.toDouble()
              : double.tryParse('${balance ?? ''}') ?? 0,
      retained: <String>[
        if (rawRetained is List)
          for (final Object? line in rawRetained)
            if ('${line ?? ''}'.trim().isNotEmpty) '$line'.trim(),
      ],
    );
  }
}

/// What asking whether the account may close came back with.
@immutable
class ClosureCheck {
  const ClosureCheck.answered(AccountClosure this.closure) : failure = null;
  const ClosureCheck.failed(AuthFailure this.failure) : closure = null;

  final AccountClosure? closure;
  final AuthFailure? failure;
}

/// How `DELETE /v1/profile` went.
@immutable
class ClosureOutcome {
  const ClosureOutcome.closed() : failure = null, refusal = null;
  const ClosureOutcome.failed(AuthFailure this.failure, [this.refusal]);

  final AuthFailure? failure;

  /// The server's reason for refusing (an order in hand, money still owed),
  /// shown as it is.
  final String? refusal;

  bool get isClosed => failure == null;
}
