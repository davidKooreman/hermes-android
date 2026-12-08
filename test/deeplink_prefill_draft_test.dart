// A hermes:// prefill for an existing chat never replaces the user's unsent
// draft (review of 8d733edd, "also" gap): it is appended after it, whether the
// chat is already open or only has a saved draft. Nothing is sent.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/hermes_deeplink.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('appendComposerPrefill', () {
    test('an empty composer takes the prefill as is', () {
      expect(appendComposerPrefill('', 'From link'), 'From link');
      expect(appendComposerPrefill('  \n', 'From link'), 'From link');
    });
    test('a draft keeps its text and gets the prefill after it', () {
      expect(
        appendComposerPrefill('My draft', 'From link'),
        'My draft\n\nFrom link',
      );
      expect(
        appendComposerPrefill('My draft\n\n', 'From link'),
        'My draft\n\nFrom link',
      );
    });
    test('the same link opened twice does not repeat the prefill', () {
      expect(
        appendComposerPrefill('My draft\n\nFrom link', 'From link'),
        'My draft\n\nFrom link',
      );
    });
  });
}
