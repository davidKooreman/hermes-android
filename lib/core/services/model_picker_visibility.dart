// Which providers and models the chat model pickers offer.
//
// Two inputs decide it. The gateway's own signal is the Automatic default, and
// the user's per-provider Show/Hide and per-model hides override it. Both the
// Classic chat picker and the NextGen model sheet go through
// [filterModelPickerChoices], so they always agree.
//
// The gateway signal needs care. Every `model/options` producer marks each
// provider it can find credentials for `authenticated: true`, including
// credentials that belong to another tool (a gh CLI token, another app's
// login). Only the dashboard's `explicit_only` filter removes those, and the
// response does not say whether the filter ran: the Hermes API server and
// older dashboards ignore the query and still answer 200. So an
// `authenticated` row is trusted only when the dashboard's OpenAPI schema
// declares `explicit_only` for `GET /api/model/options`
// ([DashboardClient.confirmsExplicitModelOptions]). Otherwise Automatic keeps
// only rows that are configured by their own flags (custom endpoints, the
// current provider, managed local models and the opt-in MoA row), the same
// rule Ares used before `explicit_only` existed.
import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'connection_manager.dart';
import 'desktop_gateway_client.dart';

/// A user's choice for one provider.
enum ProviderVisibility {
  automatic,
  show,
  hide;

  static ProviderVisibility? fromStorage(Object? value) => switch (value) {
    'show' => show,
    'hide' => hide,
    _ => null,
  };
}

/// One provider-and-model pair.
typedef ModelPickerPair = ({String provider, String model});

/// The saved overrides for one connection and gateway profile.
class ModelPickerVisibility {
  const ModelPickerVisibility({
    this.providers = const {},
    this.hiddenModels = const {},
  });

  /// Explicit Show/Hide choices by provider slug. Absent means Automatic.
  final Map<String, ProviderVisibility> providers;

  /// Individually hidden models.
  final Set<ModelPickerPair> hiddenModels;

  static const empty = ModelPickerVisibility();

  bool get isEmpty => providers.isEmpty && hiddenModels.isEmpty;

  ProviderVisibility providerChoice(String slug) =>
      providers[slug] ?? ProviderVisibility.automatic;

  bool isModelHidden(String provider, String model) =>
      hiddenModels.contains((provider: provider, model: model));

  /// Slugs the user asked to show. A dashboard that applied `explicit_only`
  /// leaves these out of its answer, so the loader asks for them separately.
  Set<String> get shownProviders => {
    for (final entry in providers.entries)
      if (entry.value == ProviderVisibility.show) entry.key,
  };

  ModelPickerVisibility withProvider(String slug, ProviderVisibility choice) {
    final next = Map<String, ProviderVisibility>.of(providers);
    if (choice == ProviderVisibility.automatic) {
      next.remove(slug);
    } else {
      next[slug] = choice;
    }
    return ModelPickerVisibility(providers: next, hiddenModels: hiddenModels);
  }

  ModelPickerVisibility withModelHidden(
    String provider,
    String model,
    bool hidden,
  ) {
    final next = Set<ModelPickerPair>.of(hiddenModels);
    final pair = (provider: provider, model: model);
    hidden ? next.add(pair) : next.remove(pair);
    return ModelPickerVisibility(providers: providers, hiddenModels: next);
  }

  /// Drops every override for [slug], including its hidden models. Used for a
  /// provider the gateway no longer reports.
  ModelPickerVisibility forgetProvider(String slug) => ModelPickerVisibility(
    providers: Map.of(providers)..remove(slug),
    hiddenModels: {
      for (final pair in hiddenModels)
        if (pair.provider != slug) pair,
    },
  );

  Map<String, Object> toJson() => {
    'version': 1,
    'providers': {
      for (final entry in providers.entries)
        if (entry.value != ProviderVisibility.automatic)
          entry.key: entry.value.name,
    },
    'hidden_models': [
      for (final pair in hiddenModels) [pair.provider, pair.model],
    ],
  };

  /// Reads what [toJson] wrote. Anything malformed is skipped rather than
  /// failing the whole set, and an unreadable value is treated as no
  /// overrides: the pickers then fall back to Automatic.
  factory ModelPickerVisibility.fromJson(Object? json) {
    if (json is! Map) return empty;
    final providers = <String, ProviderVisibility>{};
    final rawProviders = json['providers'];
    if (rawProviders is Map) {
      for (final entry in rawProviders.entries) {
        final slug = entry.key;
        final choice = ProviderVisibility.fromStorage(entry.value);
        if (slug is String && slug.trim().isNotEmpty && choice != null) {
          providers[slug.trim()] = choice;
        }
      }
    }
    final hidden = <ModelPickerPair>{};
    final rawHidden = json['hidden_models'];
    if (rawHidden is List) {
      for (final pair in rawHidden) {
        if (pair is List &&
            pair.length == 2 &&
            pair[0] is String &&
            pair[1] is String &&
            (pair[0] as String).isNotEmpty &&
            (pair[1] as String).isNotEmpty) {
          hidden.add((provider: pair[0] as String, model: pair[1] as String));
        }
      }
    }
    return ModelPickerVisibility(providers: providers, hiddenModels: hidden);
  }
}

/// Persists [ModelPickerVisibility] per saved connection and gateway profile,
/// like the other model routing choices. Two profiles on one gateway, or two
/// connections to one host, never share overrides.
abstract final class ModelPickerVisibilityStore {
  static const _prefix = 'model_picker_visibility.v1';

  static final _writes = <String, Future<void>>{};

  /// The connection id and the selected profile. A host or port edit keeps
  /// the overrides; choosing another profile starts from Automatic.
  static String identityOf(SavedConnection connection) {
    final profile = connection.gatewayProfile?.trim() ?? '';
    return jsonEncode([connection.id, profile]);
  }

  static String keyFor(String identity) =>
      '$_prefix.${Uri.encodeComponent(identity)}';

  static ModelPickerVisibility read(
    SharedPreferences preferences,
    String identity,
  ) {
    try {
      final raw = preferences.getString(keyFor(identity));
      if (raw == null || raw.isEmpty) return ModelPickerVisibility.empty;
      return ModelPickerVisibility.fromJson(jsonDecode(raw));
    } catch (_) {
      return ModelPickerVisibility.empty;
    }
  }

  /// Reads the overrides for [connection], or none when preferences cannot be
  /// opened. A picker must still open without them.
  static Future<ModelPickerVisibility> load(SavedConnection connection) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      return read(preferences, identityOf(connection));
    } catch (_) {
      return ModelPickerVisibility.empty;
    }
  }

  /// Saves [visibility], one write at a time per identity so a quick series
  /// of taps lands in order. Throws when the write is not confirmed by
  /// reading it back.
  static Future<void> save(
    SharedPreferences preferences,
    String identity,
    ModelPickerVisibility visibility,
  ) {
    final previous = _writes[identity];
    final ready = previous == null
        ? Future<void>.value()
        : previous.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    late final Future<void> operation;
    operation = ready
        .then((_) async {
          final key = keyFor(identity);
          if (visibility.isEmpty) {
            await preferences.remove(key);
            if (preferences.getString(key) != null) {
              throw StateError('Model picker settings were not cleared.');
            }
            return;
          }
          final encoded = jsonEncode(visibility.toJson());
          if (!await preferences.setString(key, encoded) ||
              preferences.getString(key) != encoded) {
            throw StateError('Model picker settings were not saved.');
          }
        })
        .whenComplete(() {
          if (identical(_writes[identity], operation)) {
            _writes.remove(identity);
          }
        });
    _writes[identity] = operation;
    return operation;
  }
}

/// Why a provider is shown by Automatic, for the settings hints.
enum ProviderConfiguredReason {
  /// A `custom_providers`/`providers:` endpoint the user added.
  userDefined,

  /// The profile's current provider.
  current,

  /// A managed local model.
  localRuntime,

  /// The opt-in MoA routing row.
  virtual,

  /// The dashboard confirmed it filtered to explicitly configured providers.
  explicitlyConfigured,
}

/// One provider row from `model/options`, reduced to what the pickers and
/// the settings need. Endpoint addresses and key names are never kept.
class ModelPickerProvider {
  const ModelPickerProvider({
    required this.slug,
    required this.name,
    required this.models,
    required this.authenticated,
    required this.configuredReason,
  });

  final String slug;
  final String name;
  final List<String> models;

  /// The row's `authenticated` value; null when the row has none.
  final bool? authenticated;

  /// Why Automatic shows it, or null when Automatic hides it.
  final ProviderConfiguredReason? configuredReason;

  bool get automaticallyConfigured => configuredReason != null;
}

/// The `model/options` answer plus whether it can be trusted.
class ModelPickerInventory {
  ModelPickerInventory._({
    required this.options,
    required this.explicitFilterConfirmed,
    required this.providers,
  });

  /// Builds the inventory from an answer. [explicitSlugs], when the dashboard
  /// confirmed `explicit_only`, lists the rows that came from the filtered
  /// answer; rows merged in from an unfiltered read are not trusted.
  factory ModelPickerInventory.fromOptions(
    Map<String, dynamic> options, {
    required bool explicitFilterConfirmed,
    Set<String>? explicitSlugs,
  }) {
    final providers = <ModelPickerProvider>[];
    final seen = <String>{};
    final rows = options['providers'];
    if (rows is List) {
      for (final row in rows) {
        if (row is! Map) continue;
        final slug = (row['slug'] ?? row['id'])?.toString().trim() ?? '';
        if (slug.isEmpty || !seen.add(slug)) continue;
        final name = row['name']?.toString().trim();
        final authenticated = row['authenticated'];
        providers.add(
          ModelPickerProvider(
            slug: slug,
            name: name == null || name.isEmpty ? slug : name,
            models: _modelIds(row['models']),
            authenticated: authenticated is bool ? authenticated : null,
            configuredReason: _configuredReason(
              row,
              trustAuthenticated:
                  explicitFilterConfirmed &&
                  (explicitSlugs == null || explicitSlugs.contains(slug)),
            ),
          ),
        );
      }
    }
    return ModelPickerInventory._(
      options: options,
      explicitFilterConfirmed: explicitFilterConfirmed,
      providers: List.unmodifiable(providers),
    );
  }

  /// The answer as the pickers already parse it. When the user showed a
  /// provider the filtered answer left out, its row is appended here.
  final Map<String, dynamic> options;

  /// True only when the dashboard declares `explicit_only` support.
  final bool explicitFilterConfirmed;

  final List<ModelPickerProvider> providers;

  Set<String> get automaticallyConfiguredSlugs => {
    for (final provider in providers)
      if (provider.automaticallyConfigured) provider.slug,
  };

  static ProviderConfiguredReason? _configuredReason(
    Map row, {
    required bool trustAuthenticated,
  }) {
    if (row['is_user_defined'] == true) {
      return ProviderConfiguredReason.userDefined;
    }
    if (row['is_current'] == true) return ProviderConfiguredReason.current;
    final source = row['source']?.toString();
    if (source == 'local-runtime') return ProviderConfiguredReason.localRuntime;
    if (source == 'virtual') return ProviderConfiguredReason.virtual;
    // A dashboard that applied explicit_only returns only explicitly
    // configured rows; its only `authenticated: false` row is the current
    // provider's re-auth skeleton, which is already kept above.
    if (trustAuthenticated && row['authenticated'] != false) {
      return ProviderConfiguredReason.explicitlyConfigured;
    }
    return null;
  }

  static List<String> _modelIds(Object? models) {
    if (models is! List) return const [];
    final ids = <String>[];
    for (final model in models) {
      final id = model is String
          ? model.trim()
          : model is Map
          ? (model['id'] ?? model['model'] ?? model['name'])
                    ?.toString()
                    .trim() ??
                ''
          : '';
      if (id.isNotEmpty && !ids.contains(id)) ids.add(id);
    }
    return List.unmodifiable(ids);
  }
}

/// The two calls every model-options client offers.
class ModelPickerSource {
  const ModelPickerSource({
    required this.fetch,
    required this.confirmExplicitOnly,
  });

  factory ModelPickerSource.dashboard(DashboardClient client) =>
      ModelPickerSource(
        fetch: ({required explicitOnly}) =>
            client.getModelOptions(explicitOnly: explicitOnly),
        confirmExplicitOnly: client.confirmsExplicitModelOptions,
      );

  factory ModelPickerSource.api(ApiClient client) => ModelPickerSource(
    fetch: ({required explicitOnly}) =>
        client.getModelOptions(explicitOnly: explicitOnly),
    confirmExplicitOnly: client.confirmsExplicitModelOptions,
  );

  factory ModelPickerSource.desktop(DesktopGatewayClient client) =>
      ModelPickerSource(
        fetch: ({required explicitOnly}) =>
            client.getModelOptions(explicitOnly: explicitOnly),
        confirmExplicitOnly: client.confirmsExplicitModelOptions,
      );

  final Future<Map<String, dynamic>> Function({required bool explicitOnly})
  fetch;
  final Future<bool> Function() confirmExplicitOnly;
}

/// Reads the inventory a picker or the settings page shows.
///
/// The picker read is `explicit_only`. When the dashboard confirmed that
/// filter and the user explicitly shows a provider it leaves out (or
/// [everyProvider] asks for the full list, as the settings page does), one
/// unfiltered read adds the missing rows. They are added untrusted, so only
/// the user's Show makes them visible. A failed extra read keeps the filtered
/// answer.
Future<ModelPickerInventory> loadModelPickerInventory(
  ModelPickerSource source, {
  ModelPickerVisibility visibility = ModelPickerVisibility.empty,
  bool everyProvider = false,
}) async {
  final confirmation = source.confirmExplicitOnly().then<bool>(
    (value) => value,
    onError: (Object _, StackTrace _) => false,
  );
  final options = await source.fetch(explicitOnly: true);
  final confirmed = await confirmation;
  if (!confirmed) {
    return ModelPickerInventory.fromOptions(
      options,
      explicitFilterConfirmed: false,
    );
  }
  final explicitSlugs = <String>{
    for (final row
        in (options['providers'] is List
            ? options['providers'] as List
            : const []))
      if (row is Map) (row['slug'] ?? row['id'])?.toString().trim() ?? '',
  }..remove('');
  final wanted = visibility.shownProviders.difference(explicitSlugs);
  var merged = options;
  if (everyProvider || wanted.isNotEmpty) {
    try {
      final full = await source.fetch(explicitOnly: false);
      final extra = [
        for (final row
            in (full['providers'] is List
                ? full['providers'] as List
                : const []))
          if (row is Map &&
              !explicitSlugs.contains(
                (row['slug'] ?? row['id'])?.toString().trim() ?? '',
              ) &&
              (everyProvider ||
                  wanted.contains(
                    (row['slug'] ?? row['id'])?.toString().trim() ?? '',
                  )))
            row,
      ];
      if (extra.isNotEmpty) {
        merged = {
          ...options,
          'providers': [
            ...(options['providers'] is List
                ? options['providers'] as List
                : const []),
            ...extra,
          ],
        };
      }
    } catch (_) {
      // The filtered answer is still a complete, trusted picker inventory.
    }
  }
  return ModelPickerInventory.fromOptions(
    merged,
    explicitFilterConfirmed: true,
    explicitSlugs: explicitSlugs,
  );
}

/// What a picker shows after Automatic and the user's overrides.
class ModelPickerFilterResult {
  const ModelPickerFilterResult({
    required this.visible,
    required this.hiddenByUser,
  });

  /// Visible pairs, in inventory order.
  final List<ModelPickerPair> visible;

  /// True when the inventory has models but the user's overrides hide them
  /// all (apart from none being pinned). The picker explains that instead of
  /// saying the gateway has no models.
  final bool hiddenByUser;
}

/// Applies Automatic and the user's overrides to [choices].
///
/// - Automatic shows [automaticallyConfigured] providers. When there is no
///   such signal (a legacy answer with no flags), or it would leave nothing
///   to pick, it shows everything, as Ares always has.
/// - Show and Hide replace Automatic for that provider; a hidden model is
///   hidden whatever its provider's setting.
/// - [pinned] (the model the chat is on) always stays visible, so a hidden
///   provider or model can never make the picker lose the current selection.
ModelPickerFilterResult filterModelPickerChoices(
  List<ModelPickerPair> choices, {
  required Set<String> automaticallyConfigured,
  ModelPickerVisibility visibility = ModelPickerVisibility.empty,
  ModelPickerPair? pinned,
}) {
  final automatic = choices
      .where((pair) => automaticallyConfigured.contains(pair.provider))
      .toSet();
  // A configured provider with no models still counts as a signal: then only
  // the pinned model shows, never the unconfigured catalogue. With no signal
  // at all, or nothing left to pick, Automatic is the whole inventory.
  final pinnedPresent = pinned != null && choices.contains(pinned);
  final base =
      automaticallyConfigured.isEmpty || (automatic.isEmpty && !pinnedPresent)
      ? choices.toSet()
      : automatic;
  final visible = <ModelPickerPair>[];
  final seen = <ModelPickerPair>{};
  for (final pair in choices) {
    if (!seen.add(pair)) continue;
    final shown =
        pair == pinned ||
        (switch (visibility.providerChoice(pair.provider)) {
              ProviderVisibility.show => true,
              ProviderVisibility.hide => false,
              ProviderVisibility.automatic => base.contains(pair),
            } &&
            !visibility.isModelHidden(pair.provider, pair.model));
    if (shown) visible.add(pair);
  }
  return ModelPickerFilterResult(
    visible: List.unmodifiable(visible),
    hiddenByUser: visible.isEmpty && choices.isNotEmpty,
  );
}
