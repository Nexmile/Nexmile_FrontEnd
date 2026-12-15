import 'dart:async';

import '../../../core/network/api_client.dart';
import 'home_models.dart';
import 'storefront_models.dart';

/// Banners sold for a screen other than home, and the two counts that go
/// with every banner: seen, and tapped.
///
/// Home does not use [placement]: `GET /v1/home` already carries its banners,
/// and a second request to draw the first screen is the one worth not making.
abstract class PromotionsRepository {
  /// `GET /v1/promotions?placement=search` (or `category` with a [cuisine]).
  /// Asked once per screen open. Identical for every customer and cached by
  /// the server for a minute.
  Future<List<HomeBanner>> placement(String placement, {String? cuisine});

  /// `POST /v1/promotions/impressions`: the banners a screen drew. Never
  /// throws; an undercounted banner is the right failure.
  Future<void> impressions(Iterable<int> bannerIds);

  /// `POST /v1/promotions/{banner}/click`, fired as the destination opens,
  /// never instead of opening it. Never throws.
  Future<void> click(int bannerId);
}

/// No promotions: what a build without the server, and every test that does
/// not ask for them, gets.
class NoPromotions implements PromotionsRepository {
  const NoPromotions();

  @override
  Future<List<HomeBanner>> placement(
    String placement, {
    String? cuisine,
  }) async => const <HomeBanner>[];

  @override
  Future<void> impressions(Iterable<int> bannerIds) async {}

  @override
  Future<void> click(int bannerId) async {}
}

class ApiPromotionsRepository implements PromotionsRepository {
  const ApiPromotionsRepository(this._client);

  final ApiClient _client;

  /// The server counts at most this many ids per call.
  static const int maxIdsPerCall = 20;

  @override
  Future<List<HomeBanner>> placement(
    String placement, {
    String? cuisine,
  }) async {
    try {
      final Map<String, dynamic> response = await _client.get(
        '/v1/promotions',
        query: <String, dynamic>{
          'placement': placement,
          if (cuisine != null && cuisine.isNotEmpty) 'cuisine': cuisine,
        },
      );
      return asMapList(response['data']).map(HomeBanner.fromJson).toList();
    } catch (_) {
      // A banner is never worth an error on the screen it decorates.
      return const <HomeBanner>[];
    }
  }

  @override
  Future<void> impressions(Iterable<int> bannerIds) async {
    final List<int> ids = bannerIds.toSet().take(maxIdsPerCall).toList();
    if (ids.isEmpty) return;
    try {
      await _client.post(
        '/v1/promotions/impressions',
        body: <String, dynamic>{'banner_ids': ids},
      );
    } catch (_) {
      // Dropped, never retried: the counts are not an invoice.
    }
  }

  @override
  Future<void> click(int bannerId) async {
    try {
      await _client.post('/v1/promotions/$bannerId/click');
    } catch (_) {
      // Dropped, never retried.
    }
  }
}

/// The banners one screen drew, sent once.
///
/// "Once per screen, not per frame": ids are gathered as banners are shown,
/// then sent in a single call, ten seconds after the first one appeared or
/// when the screen closes, whichever comes first. A banner shown after that
/// goes uncounted, which the backend calls the correct failure.
class BannerImpressions {
  BannerImpressions(
    this._repository, {
    this.window = const Duration(seconds: 10),
  });

  final PromotionsRepository _repository;
  final Duration window;
  final Set<int> _seen = <int>{};
  bool _sent = false;
  Timer? _timer;

  /// [banner] was drawn on screen.
  void seen(HomeBanner banner) {
    if (_sent || banner.id <= 0) return;
    _seen.add(banner.id);
    _timer ??= Timer(window, flush);
  }

  /// Sends what was seen, once. Called when the screen closes too.
  void flush() {
    _timer?.cancel();
    if (_sent || _seen.isEmpty) return;
    _sent = true;
    _repository.impressions(_seen);
  }
}
