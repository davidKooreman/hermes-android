import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/services/phone_use_platform.dart';
import '../../l10n/app_localizations.dart';
import '../nextgen_l10n.dart';
import '../theme/nextgen_theme.dart';
import 'phone_use_remote_guide.dart';
import 'widgets.dart';

/// Prominent in-app disclosure copy for each sensitive Android access gate.
@immutable
class _DisclosureCopy {
  const _DisclosureCopy({required this.title, required this.dataAccessed});

  final String title;
  final String dataAccessed;
}

/// Ares → Settings → Phone use.
///
/// Explains what phone use does, holds the master and per-category switches
/// (all off by default), shows a prominent in-app disclosure before any
/// sensitive Android access or runtime permission request, links the
/// remote-server setup guide, and shows the action log. Toggles take effect for
/// new chats (Ares declares phone support when it connects).
class PhoneUseSettingsPage extends StatefulWidget {
  const PhoneUseSettingsPage({super.key, this.platform});

  /// Test seam; defaults to [PhoneUsePlatform.instance].
  final PhoneUsePlatform? platform;

  @override
  State<PhoneUseSettingsPage> createState() => _PhoneUseSettingsPageState();
}

class _PhoneUseSettingsPageState extends State<PhoneUseSettingsPage>
    with WidgetsBindingObserver {
  PhoneUsePlatform get _platform =>
      widget.platform ?? PhoneUsePlatform.instance;
  PhoneUseStatus? _status;
  List<Map<String, Object?>> _audit = const [];
  bool _saving = false;
  int _generation = 0;

  AppLocalizations _l(BuildContext context) =>
      AppLocalizations.of(context) ?? ngL;

  static (String, String, IconData) _categoryInfo(
    AppLocalizations l,
    String key, {
    required bool isIos,
  }) => switch (key) {
    PhoneCategories.screenRead => (
      l.ng_phone_use_cat_screen_read_title,
      l.ng_phone_use_cat_screen_read_desc,
      Icons.visibility_outlined,
    ),
    PhoneCategories.screenControl => (
      l.ng_phone_use_cat_screen_control_title,
      l.ng_phone_use_cat_screen_control_desc,
      Icons.touch_app_outlined,
    ),
    PhoneCategories.apps => (
      l.ng_phone_use_cat_apps_title,
      isIos ? l.ng_phone_use_cat_apps_desc_ios : l.ng_phone_use_cat_apps_desc,
      Icons.apps_outlined,
    ),
    PhoneCategories.calendar => (
      l.ng_phone_use_cat_calendar_title,
      l.ng_phone_use_cat_calendar_desc,
      Icons.event_outlined,
    ),
    PhoneCategories.contacts => (
      l.ng_phone_use_cat_contacts_title,
      l.ng_phone_use_cat_contacts_desc,
      Icons.contacts_outlined,
    ),
    PhoneCategories.messaging => (
      l.ng_phone_use_cat_messaging_title,
      l.ng_phone_use_cat_messaging_desc,
      Icons.sms_outlined,
    ),
    PhoneCategories.alarms => (
      l.ng_phone_use_cat_alarms_title,
      l.ng_phone_use_cat_alarms_desc,
      Icons.alarm_outlined,
    ),
    PhoneCategories.location => (
      l.ng_phone_use_cat_location_title,
      isIos
          ? l.ng_phone_use_cat_location_desc_ios
          : l.ng_phone_use_cat_location_desc,
      Icons.place_outlined,
    ),
    PhoneCategories.notifications => (
      l.ng_phone_use_cat_notifications_title,
      l.ng_phone_use_cat_notifications_desc,
      Icons.notifications_outlined,
    ),
    PhoneCategories.clipboard => (
      l.ng_phone_use_cat_clipboard_title,
      l.ng_phone_use_cat_clipboard_desc,
      Icons.content_paste_outlined,
    ),
    _ => (key, '', Icons.phone_android_outlined),
  };

  static _DisclosureCopy? _disclosureCopy(
    AppLocalizations l,
    String key, {
    required bool isIos,
  }) => switch (key) {
    PhoneDisclosures.accessibility => _DisclosureCopy(
      title: l.ng_phone_use_disclosure_accessibility_title,
      dataAccessed: l.ng_phone_use_disclosure_accessibility_body,
    ),
    PhoneDisclosures.notifications => _DisclosureCopy(
      title: l.ng_phone_use_disclosure_notifications_title,
      dataAccessed: l.ng_phone_use_disclosure_notifications_body,
    ),
    PhoneDisclosures.calendar => _DisclosureCopy(
      title: l.ng_phone_use_disclosure_calendar_title,
      dataAccessed: l.ng_phone_use_disclosure_calendar_body,
    ),
    PhoneDisclosures.contacts => _DisclosureCopy(
      title: l.ng_phone_use_disclosure_contacts_title,
      dataAccessed: l.ng_phone_use_disclosure_contacts_body,
    ),
    PhoneDisclosures.location => _DisclosureCopy(
      title: l.ng_phone_use_disclosure_location_title,
      dataAccessed: isIos
          ? l.ng_phone_use_disclosure_location_body_ios
          : l.ng_phone_use_disclosure_location_body,
    ),
    _ => null,
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from Android Settings or a permission dialog: re-read the truth.
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final generation = ++_generation;
    final status = await _platform.status();
    var audit = const <Map<String, Object?>>[];
    if (status.supported) {
      audit = await _platform
          .audit(limit: 50)
          .catchError((_) => const <Map<String, Object?>>[]);
    }
    if (!mounted || generation != _generation) return;
    setState(() {
      _status = status;
      _audit = audit;
    });
  }

  Future<bool> _save(PhoneUseSettings next) async {
    setState(() => _saving = true);
    try {
      final status = await _platform.saveSettings(next);
      if (!mounted) return false;
      setState(() => _status = status);
      unawaited(_refresh());
      return true;
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_l(context).ng_phone_use_save_failed)),
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Shows the prominent in-app disclosure for [disclosureKey] if the user has
  /// not yet agreed to it. Returns true when consent is already recorded or the
  /// user affirmatively tapped "Agree & continue"; false on "Not now".
  Future<bool> _showDisclosureDialog(String disclosureKey) async {
    final l = _l(context);
    final isIos = Theme.of(context).platform == TargetPlatform.iOS;
    final copy = _disclosureCopy(l, disclosureKey, isIos: isIos);
    if (copy == null) return true;
    final agreed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        key: ValueKey('phone-use-disclosure-dialog-$disclosureKey'),
        title: Text(copy.title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(copy.dataAccessed),
              const SizedBox(height: 12),
              Text(l.ng_phone_use_disclosure_usage_note),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('phone-use-disclosure-decline'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l.ng_phone_use_disclosure_not_now),
          ),
          FilledButton(
            key: const ValueKey('phone-use-disclosure-agree'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l.ng_phone_use_disclosure_agree),
          ),
        ],
      ),
    );
    return agreed == true;
  }

  Future<void> _openAccessWithDisclosure(
    PhoneUseStatus status,
    String disclosureKey,
    Future<bool> Function() action,
  ) async {
    if (_saving) return;
    if (!status.settings.hasAcceptedDisclosure(disclosureKey)) {
      final agreed = await _showDisclosureDialog(disclosureKey);
      if (!agreed || !mounted) return;
      final saved = await _save(
        status.settings.copyWith(
          disclosuresAccepted: {
            ...status.settings.disclosuresAccepted,
            disclosureKey,
          },
        ),
      );
      if (!saved || !mounted) return;
    }
    await action();
  }

  Future<void> _toggleCategory(
    PhoneUseStatus status,
    String key,
    bool enabled,
  ) async {
    if (_saving) return;
    final settings = status.settings;
    if (!enabled) {
      await _save(
        settings.copyWith(
          enabled: {...settings.enabled}..remove(key),
          allowWithoutAsking: {...settings.allowWithoutAsking}..remove(key),
        ),
      );
      return;
    }
    final disclosureKey = PhoneDisclosures.forCategory(key);
    var accepted = settings.disclosuresAccepted;
    if (disclosureKey != null && !accepted.contains(disclosureKey)) {
      final agreed = await _showDisclosureDialog(disclosureKey);
      if (!agreed || !mounted) return;
      accepted = {...accepted, disclosureKey};
    }
    final saved = await _save(
      settings.copyWith(
        enabled: {...settings.enabled, key},
        disclosuresAccepted: accepted,
      ),
    );
    if (!saved || !mounted) return;
    // Runtime permissions are requested only when the user enables that
    // category, never at startup.
    if ((key == PhoneCategories.calendar ||
            key == PhoneCategories.contacts ||
            key == PhoneCategories.location) &&
        status.permissions[key] != true) {
      unawaited(_platform.requestPermission(key));
    }
  }

  void _openGuide() => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => const PhoneUseRemoteGuidePage()),
  );

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final l = _l(context);
    final isIos = Theme.of(context).platform == TargetPlatform.iOS;
    final status = _status;
    final supported = status?.supportedCategories ?? const <String>{};
    final visibleCategories = [
      for (final k in PhoneCategories.all)
        if (supported.contains(k)) k,
    ];
    // The Google Play build has no screen categories (no accessibility service).
    final noScreen =
        !isIos &&
        supported.isNotEmpty &&
        !supported.contains(PhoneCategories.screenRead) &&
        !supported.contains(PhoneCategories.screenControl);
    final hasAccessRows =
        supported.contains(PhoneCategories.screenRead) ||
        supported.contains(PhoneCategories.screenControl) ||
        supported.contains(PhoneCategories.notifications) ||
        supported.contains(PhoneCategories.calendar) ||
        supported.contains(PhoneCategories.contacts) ||
        supported.contains(PhoneCategories.location);
    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        title: Text(l.ng_phone_use_title),
      ),
      body: SafeArea(
        top: false,
        child: status == null
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                key: const ValueKey('phone-use-settings-list'),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: [
                  _intro(c, l, isIos: isIos, noScreen: noScreen),
                  const SizedBox(height: 12),
                  if (!status.supported || visibleCategories.isEmpty)
                    NgCard(
                      child: Text(
                        l.ng_phone_use_unavailable,
                        style: NgType.body.copyWith(color: c.text2),
                      ),
                    )
                  else ...[
                    _master(c, l, status),
                    if (status.settings.masterEnabled) ...[
                      if (hasAccessRows) ...[
                        const SizedBox(height: 16),
                        NgSectionLabel(
                          isIos
                              ? l.ng_phone_use_section_permissions
                              : l.ng_phone_use_section_android_access,
                          trailing: status.settings.disclosuresAccepted.isEmpty
                              ? null
                              : TextButton(
                                  key: const ValueKey(
                                    'phone-use-reset-disclosures',
                                  ),
                                  onPressed: _saving
                                      ? null
                                      : () => unawaited(
                                          _save(
                                            status.settings.copyWith(
                                              disclosuresAccepted: const {},
                                            ),
                                          ),
                                        ),
                                  child: Text(l.ng_phone_use_reset_disclosures),
                                ),
                        ),
                        _access(c, l, status, supported),
                      ],
                      const SizedBox(height: 16),
                      NgSectionLabel(l.ng_phone_use_section_categories),
                      _categories(
                        c,
                        l,
                        status,
                        visibleCategories,
                        isIos: isIos,
                      ),
                    ],
                    const SizedBox(height: 16),
                    NgSectionLabel(
                      l.ng_phone_use_section_activity,
                      trailing: _audit.isEmpty
                          ? null
                          : TextButton(
                              key: const ValueKey('phone-use-clear-audit'),
                              onPressed: () async {
                                await _platform.clearAudit();
                                unawaited(_refresh());
                              },
                              child: Text(l.ng_phone_use_clear_activity),
                            ),
                    ),
                    _auditList(c, l),
                  ],
                ],
              ),
      ),
    );
  }

  Widget _intro(
    NgColors c,
    AppLocalizations l, {
    required bool isIos,
    bool noScreen = false,
  }) => NgCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l.ng_phone_use_intro_heading,
          style: NgType.heading.copyWith(color: c.text),
        ),
        const SizedBox(height: 8),
        Text(
          isIos || noScreen
              ? l.ng_phone_use_intro_body_ios
              : l.ng_phone_use_intro_body,
          style: NgType.body.copyWith(color: c.text2),
        ),
        if (noScreen) ...[
          const SizedBox(height: 8),
          Text(
            l.ng_phone_use_play_note,
            key: const ValueKey('phone-use-play-note'),
            style: NgType.body.copyWith(color: c.text2),
          ),
        ],
        const SizedBox(height: 12),
        Text(
          isIos
              ? l.ng_phone_use_intro_servers_ios
              : l.ng_phone_use_intro_servers,
          style: NgType.body.copyWith(color: c.text),
        ),
        const SizedBox(height: 4),
        TextButton.icon(
          key: const ValueKey('phone-use-remote-guide-link'),
          style: TextButton.styleFrom(padding: EdgeInsets.zero),
          onPressed: _openGuide,
          icon: const Icon(Icons.menu_book_outlined, size: 18),
          label: Text(l.ng_phone_use_remote_guide_link),
        ),
      ],
    ),
  );

  Widget _master(NgColors c, AppLocalizations l, PhoneUseStatus status) =>
      NgCard(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: SwitchListTile(
          key: const ValueKey('phone-use-master'),
          title: Text(l.ng_phone_use_title),
          subtitle: Text(
            status.settings.masterEnabled
                ? l.ng_phone_use_master_on
                : l.ng_phone_use_master_off,
          ),
          value: status.settings.masterEnabled,
          onChanged: _saving
              ? null
              : (v) => _save(status.settings.copyWith(masterEnabled: v)),
        ),
      );

  Widget _access(
    NgColors c,
    AppLocalizations l,
    PhoneUseStatus s,
    Set<String> supported,
  ) {
    Widget row(
      String key,
      String title,
      bool ok,
      String okText,
      String fixText,
      VoidCallback fix,
    ) => NgRow(
      key: ValueKey(key),
      icon: ok ? Icons.check_circle_outline : Icons.error_outline,
      title: title,
      subtitle: ok ? okText : fixText,
      trailing: ok
          ? null
          : TextButton(onPressed: fix, child: Text(l.ng_phone_use_access_open)),
      onTap: ok ? null : fix,
    );
    final perms = s.permissions;
    return NgCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Column(
        children: [
          if (supported.contains(PhoneCategories.screenRead) ||
              supported.contains(PhoneCategories.screenControl))
            row(
              'phone-use-a11y',
              l.ng_phone_use_access_a11y_title,
              s.accessibilityEnabled,
              l.ng_phone_use_status_on,
              l.ng_phone_use_access_a11y_fix,
              () => unawaited(
                _openAccessWithDisclosure(
                  s,
                  PhoneDisclosures.accessibility,
                  _platform.openAccessibilitySettings,
                ),
              ),
            ),
          if (supported.contains(PhoneCategories.notifications))
            row(
              'phone-use-notifications',
              l.ng_phone_use_access_notifications_title,
              s.notificationAccessEnabled,
              l.ng_phone_use_status_on,
              l.ng_phone_use_access_notifications_fix,
              () => unawaited(
                _openAccessWithDisclosure(
                  s,
                  PhoneDisclosures.notifications,
                  _platform.openNotificationAccessSettings,
                ),
              ),
            ),
          if (supported.contains(PhoneCategories.calendar))
            row(
              'phone-use-calendar',
              l.ng_phone_use_access_calendar_title,
              perms['calendar'] == true,
              l.ng_phone_use_status_granted,
              l.ng_phone_use_access_calendar_fix,
              () => unawaited(
                _openAccessWithDisclosure(
                  s,
                  PhoneDisclosures.calendar,
                  () => _platform.requestPermission('calendar'),
                ),
              ),
            ),
          if (supported.contains(PhoneCategories.contacts))
            row(
              'phone-use-contacts',
              l.ng_phone_use_access_contacts_title,
              perms['contacts'] == true,
              l.ng_phone_use_status_granted,
              l.ng_phone_use_access_contacts_fix,
              () => unawaited(
                _openAccessWithDisclosure(
                  s,
                  PhoneDisclosures.contacts,
                  () => _platform.requestPermission('contacts'),
                ),
              ),
            ),
          if (supported.contains(PhoneCategories.location))
            row(
              'phone-use-location',
              l.ng_phone_use_access_location_title,
              perms['location'] == true,
              perms['locationFine'] == true
                  ? l.ng_phone_use_location_precise
                  : l.ng_phone_use_location_approximate,
              l.ng_phone_use_access_location_fix,
              () => unawaited(
                _openAccessWithDisclosure(
                  s,
                  PhoneDisclosures.location,
                  () => _platform.requestPermission('location'),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _categories(
    NgColors c,
    AppLocalizations l,
    PhoneUseStatus status,
    List<String> visibleCategories, {
    required bool isIos,
  }) {
    final settings = status.settings;
    return NgCard(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: Column(
        children: [
          for (final key in visibleCategories) ...[
            Builder(
              builder: (_) {
                final info = _categoryInfo(l, key, isIos: isIos);
                return SwitchListTile(
                  key: ValueKey('phone-use-cat-$key'),
                  secondary: Icon(info.$3),
                  title: Text(info.$1),
                  subtitle: Text(info.$2),
                  value: settings.enabled.contains(key),
                  onChanged: _saving
                      ? null
                      : (v) => unawaited(_toggleCategory(status, key, v)),
                );
              },
            ),
            if (settings.enabled.contains(key) &&
                PhoneCategories.withActions.contains(key))
              Padding(
                padding: const EdgeInsets.only(left: 56),
                child: CheckboxListTile(
                  key: ValueKey('phone-use-allow-$key'),
                  dense: true,
                  title: Text(l.ng_phone_use_allow_without_asking),
                  value: settings.allowWithoutAsking.contains(key),
                  onChanged: _saving
                      ? null
                      : (v) => _save(
                          settings.copyWith(
                            allowWithoutAsking: {...settings.allowWithoutAsking}
                              ..removeWhere((e) => e == key)
                              ..addAll(v == true ? {key} : const {}),
                          ),
                        ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _auditList(NgColors c, AppLocalizations l) {
    if (_audit.isEmpty) {
      return NgCard(
        child: Text(
          l.ng_phone_use_no_activity,
          style: NgType.body.copyWith(color: c.text2),
        ),
      );
    }
    return NgCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Column(
        children: [
          for (final e in _audit)
            NgRow(
              icon: e['allowed'] == true ? Icons.check : Icons.block,
              title: '${e['tool']}',
              subtitle: [
                if (e['result'] != 'ok') '${e['result']}',
                if (e['target_package'] != null) '${e['target_package']}',
                _time(e['ts']),
              ].join(' · '),
            ),
        ],
      ),
    );
  }

  static String _time(Object? ts) {
    if (ts is! num) return '';
    final t = DateTime.fromMillisecondsSinceEpoch(ts.toInt());
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }
}
