import 'package:flutter/foundation.dart';

import 'storefront_models.dart';

/// Where tapping a banner goes.
@immutable
class BannerAction {
  const BannerAction({required this.type, required this.value});

  /// `restaurant`, `collection`, `cuisine`, `url`, or `none`. Kept as a string
  /// rather than an enum so a new destination the server invents is inert
  /// rather than a crash.
  final String type;
  final String value;

  bool get isNone => type.isEmpty || type == 'none' || value.isEmpty;

  static const BannerAction none = BannerAction(type: 'none', value: '');

  static BannerAction fromJson(Object? raw) {
    // The generated schema types this as an array; the API sends an object.
    // Accept either rather than losing every banner tap to a shape mismatch.
    if (raw is! Map<String, dynamic>) return none;
    return BannerAction(
      type: asString(raw['type'], 'none'),
      value: asString(raw['value']),
    );
  }

  /// Where a tap goes, or null when this build cannot open it. The banner is
  /// then drawn but not tappable, and no click is counted.
  ///
  /// The value is checked, not trusted. Banners are typed into an admin form
  /// by hand, and live ones have arrived with the literal word "none" as
  /// their value. A restaurant needs a numeric id; a cuisine has to be one
  /// the storefront lists in [cuisines]. `collection` and `url` have no
  /// screen in the app yet, and a type this build has never heard of is
  /// treated the same way.
  BannerTarget? resolve(List<Cuisine> cuisines) {
    final String id = value.trim();
    switch (type) {
      case 'restaurant':
        return _restaurantId.hasMatch(id) ? RestaurantTarget(id) : null;
      case 'cuisine':
        for (final Cuisine cuisine in cuisines) {
          if (cuisine.slug == id) return CuisineTarget(cuisine);
        }
        return null;
      default:
        return null;
    }
  }

  static final RegExp _restaurantId = RegExp(r'^[1-9][0-9]*$');
}

/// A banner action this build can open, from [BannerAction.resolve].
sealed class BannerTarget {
  const BannerTarget();
}

class RestaurantTarget extends BannerTarget {
  const RestaurantTarget(this.id);
  final String id;
}

class CuisineTarget extends BannerTarget {
  const CuisineTarget(this.cuisine);
  final Cuisine cuisine;
}

@immutable
class HomeBanner {
  const HomeBanner({
    required this.id,
    required this.imageUrl,
    required this.altText,
    required this.action,
    this.sponsored = false,
  });

  final int id;

  /// A paid placement. The banner must then carry a visible "Sponsored"
  /// label: undisclosed paid placement is an advertising-standards problem
  /// in India, and this is the one legally load-bearing part of banners. The
  /// server sends it on every banner, house ones included.
  final bool sponsored;

  /// Signed and expiring, like every image URL in this API. Cache the bytes,
  /// never the URL.
  final String? imageUrl;

  final String altText;
  final BannerAction action;

  /// [altText] when it says something, for the screen reader. Live banners
  /// have arrived with a bare "-", which is not a label; that and an empty
  /// one give null, and the carousel says "Offers for you" instead.
  String? get label {
    final String text = altText.trim();
    return _hasWords.hasMatch(text) ? text : null;
  }

  /// A letter or a digit, in any script.
  static final RegExp _hasWords = RegExp(r'[\p{L}\p{N}]', unicode: true);

  static HomeBanner fromJson(Map<String, dynamic> json) => HomeBanner(
        id: asInt(json['id']),
        imageUrl: json['image_url'] as String?,
        altText: asString(json['alt_text']),
        action: BannerAction.fromJson(json['action']),
        sponsored: asBool(json['sponsored']),
      );
}

/// One tile on the cuisine rail — "Biryani", "Cake", "Pizza".
@immutable
class Cuisine {
  const Cuisine({
    required this.slug,
    required this.name,
    required this.imageUrl,
  });

  final String slug;
  final String name;
  final String? imageUrl;

  static Cuisine fromJson(Map<String, dynamic> json) => Cuisine(
        slug: asString(json['slug']),
        name: asString(json['name']),
        imageUrl: json['image_url'] as String?,
      );
}

/// A section of the home screen.
///
/// Sealed on purpose: the screen switches on the runtime type, and an
/// unrecognised `type` from the server decodes to null and is dropped. That is
/// the contract — new section types ship server-side before the app supports
/// them, so the app must never crash on one and must never assume a position.
sealed class HomeSection {
  const HomeSection();

  /// Returns null for a section this build does not understand, or one that
  /// arrived empty.
  static HomeSection? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final String type = asString(raw['type']);

    switch (type) {
      case 'banners':
        final List<HomeBanner> items =
            asMapList(raw['items']).map(HomeBanner.fromJson).toList();
        return items.isEmpty ? null : BannerSection(items);

      // The `home_top` slot: above everything else on home.
      case 'banner_top':
        final List<HomeBanner> items =
            asMapList(raw['items']).map(HomeBanner.fromJson).toList();
        return items.isEmpty ? null : BannerTopSection(items);

      case 'cuisines':
        final List<Cuisine> items =
            asMapList(raw['items']).map(Cuisine.fromJson).toList();
        return items.isEmpty ? null : CuisineSection(items);

      case 'collection_tile':
        final String slug = asString(raw['slug']);
        return slug.isEmpty
            ? null
            : CollectionTileSection(
                slug: slug,
                title: asString(raw['title']),
                imageUrl: raw['image_url'] as String?,
              );

      case 'restaurants':
        final List<Restaurant> items =
            asMapList(raw['items']).map(Restaurant.fromJson).toList();
        return items.isEmpty
            ? null
            : RestaurantSection(
                // Already localised by the server for the customer's
                // preferred_locale, like `status_label` on an order.
                title: asString(raw['title']),
                isGrid: asString(raw['layout']) == 'grid',
                items: items,
              );

      default:
        return null;
    }
  }
}

class BannerSection extends HomeSection {
  const BannerSection(this.items);
  final List<HomeBanner> items;
}

/// Banners sold for the top of home, drawn above everything else.
class BannerTopSection extends HomeSection {
  const BannerTopSection(this.items);
  final List<HomeBanner> items;
}

class CuisineSection extends HomeSection {
  const CuisineSection(this.items);
  final List<Cuisine> items;
}

class CollectionTileSection extends HomeSection {
  const CollectionTileSection({
    required this.slug,
    required this.title,
    this.imageUrl,
  });

  final String slug;
  final String title;
  final String? imageUrl;
}

class RestaurantSection extends HomeSection {
  const RestaurantSection({
    required this.title,
    required this.isGrid,
    required this.items,
  });

  final String title;

  /// `grid` renders two across, `list` one — the server decides which, so a
  /// section can be promoted without an app release.
  final bool isGrid;

  final List<Restaurant> items;
}

/// The whole home payload.
@immutable
class HomeScreen {
  const HomeScreen({
    required this.sections,
    this.radiusMetres,
    this.vegOnly = false,
  });

  final List<HomeSection> sections;

  /// How far the server searched. Worth showing when a list comes back short.
  final int? radiusMetres;

  /// `meta.veg_only`: the server left out non-veg restaurants and dishes.
  /// Read from the answer rather than assumed from the request, so a server
  /// that ignores `veg_only=1` is never trusted to have filtered.
  final bool vegOnly;

  bool get isEmpty => sections.isEmpty;

  /// The cuisine rail, or none when the server sent no rail.
  List<Cuisine> get cuisines {
    for (final HomeSection section in sections) {
      if (section is CuisineSection) return section.items;
    }
    return const <Cuisine>[];
  }

  static HomeScreen fromJson(
    Map<String, dynamic> data,
    Map<String, dynamic> meta,
  ) {
    final Object? raw = data['sections'];
    final List<HomeSection> sections = <HomeSection>[];
    if (raw is List) {
      for (final Object? entry in raw) {
        final HomeSection? section = HomeSection.fromJson(entry);
        if (section != null) sections.add(section);
      }
    }
    return HomeScreen(
      sections: sections,
      radiusMetres:
          meta['radius_metres'] == null ? null : asInt(meta['radius_metres']),
      vegOnly: asBool(meta['veg_only']),
    );
  }
}

/// One page of `GET /v1/restaurants`, with the paginator's own count.
///
/// `meta.total` is what lets the filter sheet say "Show results (42)" before it
/// closes, which is the entire point of that button.
@immutable
class RestaurantPage {
  const RestaurantPage({
    required this.items,
    this.total,
    this.radiusMetres,
  });

  final List<Restaurant> items;
  final int? total;
  final int? radiusMetres;

  static const RestaurantPage empty = RestaurantPage(items: <Restaurant>[]);
}
