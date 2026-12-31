import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_cookie_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('parses auth cookies and scopes them to their source', () {
    final store = HgCookieStore();
    final changed = store.capture('https://a.example', [
      '_USER_TOKEN_=alpha; Path=/; HttpOnly; SameSite=Lax',
      '_LOGIN_=1; Path=/; Max-Age=3600',
      'vid=ignored; Path=/',
    ]);

    expect(changed, isTrue);
    expect(store.authTokenFor('https://a.example'), 'alpha');
    expect(
      store.headerFor('https://a.example'),
      contains('_USER_TOKEN_=alpha'),
    );
    expect(store.headerFor('https://b.example'), isEmpty);
    expect(store.authTokenFor('https://b.example'), isNull);
  });

  test('honors deletion and expired cookies', () {
    final store = HgCookieStore();
    store.capture('https://a.example', [
      '_USER_TOKEN_=alpha; Path=/; Max-Age=3600',
    ]);
    store.capture('https://a.example', ['_USER_TOKEN_=; Path=/; Max-Age=0']);
    expect(store.authTokenFor('https://a.example'), isNull);
    expect(store.headerFor('https://a.example'), isEmpty);

    store.capture('https://a.example', [
      '_USER_TOKEN_=old; Expires=Wed, 21 Oct 2015 07:28:00 GMT',
    ]);
    expect(store.authTokenFor('https://a.example'), isNull);
  });

  test('persists and restores cookies per source', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final first = HgCookieStore(prefs);
    first.capture('https://a.example', [
      '_USER_TOKEN_=alpha; Path=/; HttpOnly; Max-Age=3600',
    ]);
    await first.persist();

    final second = HgCookieStore(prefs);
    expect(second.authTokenFor('https://a.example'), 'alpha');
    expect(second.headerFor('https://a.example'), '_USER_TOKEN_=alpha');
  });

  test('corrupt persisted data never blocks startup', () async {
    SharedPreferences.setMockInitialValues({'guomu.hg.cookies.v1': '{broken'});
    final prefs = await SharedPreferences.getInstance();
    final store = HgCookieStore(prefs);
    expect(store.headerFor('https://a.example'), isEmpty);
  });
}
