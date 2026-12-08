import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/legal_links.dart';

void main() {
  test('public legal and AI report links use HTTPS GitHub destinations', () {
    expect(aresPrivacyPolicyUri.scheme, 'https');
    expect(aresPrivacyPolicyUri.host, 'github.com');
    expect(aresPrivacyPolicyUri.path, endsWith('/PRIVACY.md'));
    expect(aresAiOutputReportUri.scheme, 'https');
    expect(aresAiOutputReportUri.host, 'github.com');
    expect(aresAiOutputReportUri.path, endsWith('/issues/new'));
    expect(
      aresAiOutputReportUri.queryParameters['body'],
      isNot(contains('chat content')),
    );
  });
}
