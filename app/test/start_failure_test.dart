// A phone that does not start after a sign-in says why, without the
// backtrace a Rust error carries, instead of looking ready.

import 'package:anvil/src/phone/phone_api.dart';
import 'package:anvil/src/phone/phone_model.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_phone.dart';

void main() {
  test('a saved session whose phone does not start says why', () async {
    final phone = FakePhone()
      ..saved = const SignedInAccount('alice', 'https://pbx.example.com')
      ..startFails = Exception(
        'starting SIP: connecting to d8.feryx.io:5061: invalid peer certificate'
        '\n\nStack backtrace:\n   0: <unknown>\n   1: <unknown>',
      );
    final model = PhoneModel(phone);
    await model.boot();
    expect(model.account, isNotNull);
    expect(model.notice?.kind, 'start');
    expect(
      model.notice?.text,
      'starting SIP: connecting to d8.feryx.io:5061: invalid peer certificate',
    );
  });

  test('a phone that starts leaves no notice', () async {
    final phone = FakePhone()
      ..saved = const SignedInAccount('alice', 'https://pbx.example.com');
    final model = PhoneModel(phone);
    await model.boot();
    expect(model.notice, isNull);
    expect(phone.log, contains('start'));
  });
}
