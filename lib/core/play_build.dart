/// True in the Google Play bundle (`--dart-define=ARES_PLAY_BUILD=true`).
///
/// Build-time distribution policy: the Play bundle ships without the
/// accessibility service, so Phone use has no screen categories there.
const isPlayBuild = bool.fromEnvironment('ARES_PLAY_BUILD');
