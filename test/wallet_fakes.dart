import 'package:nexmile/core/network/api_exception.dart';
import 'package:nexmile/features/wallet/data/payment_gateway.dart';
import 'package:nexmile/features/wallet/data/payment_settings.dart';
import 'package:nexmile/features/wallet/data/wallet_models.dart';
import 'package:nexmile/features/wallet/data/wallet_repository.dart';

/// A wallet held in memory. Credits on verify the way the server would.
class FakeWalletRepository implements WalletRepository {
  FakeWalletRepository({
    this.balance = 0,
    this.unavailable = false,
    List<WalletTransaction>? transactions,
  }) : transactions = transactions ?? <WalletTransaction>[];

  double balance;

  /// Newest first, as the server sends them. A verified top-up is put on top.
  final List<WalletTransaction> transactions;

  /// How many top-ups were started, to prove a double tap starts one.
  int topUpsStarted = 0;

  /// Answers every call with a 404-shaped failure, like a server that has no
  /// wallet endpoints yet.
  bool unavailable;

  /// Makes verify fail after the gateway has taken the money.
  bool failVerify = false;

  /// When verify fails, whether the webhook has already credited the top-up,
  /// so a re-read shows the new balance.
  bool webhookCredits = false;

  /// Thrown by the next [createTopUp], to stand in for a 422 or a 503.
  ApiException? failCreateWith;

  double? lastTopUpAmount;
  GatewayReceipt? lastReceipt;

  void _check() {
    if (unavailable) {
      throw const ApiException(kind: ApiErrorKind.server, statusCode: 404);
    }
  }

  Wallet _snapshot() => Wallet(
        balance: balance,
        transactions: List<WalletTransaction>.of(transactions),
      );

  @override
  Future<Wallet> wallet() async {
    _check();
    return _snapshot();
  }

  @override
  Future<TopUp> createTopUp(double amount) async {
    _check();
    final ApiException? failure = failCreateWith;
    if (failure != null) throw failure;
    lastTopUpAmount = amount;
    topUpsStarted++;
    return TopUp(
      id: 41,
      gatewayOrderId: 'order_test',
      keyId: 'rzp_test_key',
      amountPaise: (amount * 100).round(),
    );
  }

  @override
  Future<Wallet> verifyTopUp(int topUpId, GatewayReceipt receipt) async {
    _check();
    if (failVerify) {
      if (webhookCredits) _credit();
      throw const ApiException(kind: ApiErrorKind.network);
    }
    lastReceipt = receipt;
    _credit();
    return _snapshot();
  }
  void _credit() {
    final double amount = lastTopUpAmount ?? 0;
    balance += amount;
    transactions.insert(
      0,
      WalletTransaction(
        id: 900 + transactions.length,
        kind: WalletEntryKind.topUp,
        amount: amount,
        description: '',
        createdAt: DateTime.now(),
      ),
    );
  }

  /// What `GET /v1/payment-methods` answers: cash-only by default, as every
  /// deployment is until the Razorpay live keys are in.
  PaymentSettings settings = const PaymentSettings(
    savedCardsAvailable: false,
    savedCardsReachable: true,
    savedCards: <SavedCard>[],
    availableMethods: <String>['cod', 'wallet'],
  );

  /// Thrown by the next settings call, to stand in for a 422 or a 503.
  ApiException? failSettingsWith;

  int settingsReads = 0;
  final List<String> defaultsSet = <String>[];
  final List<String> cardsRemoved = <String>[];

  @override
  Future<PaymentSettings> paymentSettings() async {
    settingsReads++;
    final ApiException? failure = failSettingsWith;
    if (failure != null) throw failure;
    return settings;
  }

  @override
  Future<void> setDefaultPaymentMethod(String method) async {
    final ApiException? failure = failSettingsWith;
    if (failure != null) throw failure;
    defaultsSet.add(method);
    settings = settings.copyWith(defaultMethod: () => method);
  }

  @override
  Future<void> removeSavedCard(String tokenId) async {
    final ApiException? failure = failSettingsWith;
    if (failure != null) throw failure;
    cardsRemoved.add(tokenId);
    settings = settings.copyWith(
      savedCards: <SavedCard>[
        for (final SavedCard card in settings.savedCards)
          if (card.id != tokenId) card,
      ],
    );
  }
}

/// Answers every payment with [outcome], without opening anything.
class FakePaymentGateway implements PaymentGateway {
  FakePaymentGateway([this.outcome = const GatewayPaid(_receipt)]);

  GatewayOutcome outcome;
  int opened = 0;

  static const GatewayReceipt _receipt = GatewayReceipt(
    paymentId: 'pay_test',
    orderId: 'order_test',
    signature: 'sig_test',
  );

  @override
  Future<GatewayOutcome> pay(TopUp topUp, PayerDetails payer) async {
    opened++;
    return outcome;
  }
}
