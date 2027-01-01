import 'package:danmasnag/core/account.dart';
import 'package:danmasnag/core/bili_api.dart';
import 'package:danmasnag/core/models.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

class MemoryStore implements CredentialStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String value) async => this.value = value;
  @override
  Future<void> delete() async => value = null;
}

void main() {
  test('cookie extraction rejects unknown keys and unsafe separators', () {
    final c = loginCookies([
      'SESSDATA=xyz%2C123; Path=/; Secure',
      'bili_jct=test; HttpOnly',
      'unsafe=secret',
      'DedeUserID=42',
    ], 'https://www.bilibili.com/?SESSDATA=ignored&DedeUserID__ckMd5=abcd');
    expect(c, {
      'SESSDATA': 'xyz%2C123',
      'bili_jct': 'test',
      'DedeUserID': '42',
      'DedeUserID__ckMd5': 'abcd',
    });
    expect(parseCookies(['SESSDATA=abc\r\nInjected: true']), isEmpty);
    expect(
      loginCookies([], 'https://bilibili.com.evil.test/?SESSDATA=secret'),
      isEmpty,
    );
    expect(officialAccountHost(Uri.parse('https://api.bilibili.com/x')), true);
    expect(officialAccountHost(Uri.parse('https://a.bilivideo.com/x')), false);
    expect(officialAccountHost(Uri.parse('http://api.bilibili.com/x')), false);
  });
  test(
    'official QR phases, verified persistence, restore, logout and API host isolation',
    () async {
      final transport = Dio(), store = MemoryStore();
      var polls = 0, revoked = false;
      transport.interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) {
            if (o.path.contains('/qrcode/generate')) {
              h.resolve(
                Response(
                  requestOptions: o,
                  data: {
                    'code': 0,
                    'data': {
                      'url': 'https://www.bilibili.com/h5/login?key=test',
                      'qrcode_key': 'local-test',
                    },
                  },
                ),
              );
              return;
            }
            if (o.path.contains('/qrcode/poll')) {
              polls++;
              h.resolve(
                Response(
                  requestOptions: o,
                  data: {
                    'code': 0,
                    'data': {
                      'code': switch (polls) {
                        1 => 86101,
                        2 => 86090,
                        _ => 0,
                      },
                      'url': 'https://www.bilibili.com/',
                    },
                  },
                  headers: Headers.fromMap({
                    'set-cookie': [
                      'SESSDATA=fictional; Secure',
                      'DedeUserID=42; Secure',
                      'bili_jct=fictionalcsrf; Secure',
                    ],
                  }),
                ),
              );
              return;
            }
            if (o.path.contains('/nav')) {
              expect(o.headers['Cookie'], contains('SESSDATA=fictional'));
              h.resolve(
                Response(
                  requestOptions: o,
                  data: {
                    'code': 0,
                    'data': {
                      'isLogin': true,
                      'uname': 'fixture',
                      'mid': 42,
                      'vipStatus': 1,
                      'vipType': 2,
                    },
                  },
                ),
              );
              return;
            }
            if (o.path.contains('/login/exit/v2')) {
              revoked = true;
              h.resolve(Response(requestOptions: o, data: {'code': 0}));
              return;
            }
            h.reject(DioException(requestOptions: o));
          },
        ),
      );
      final account = BiliAccount(store: store, transport: transport);
      final qr = await account.startQr();
      expect((await account.pollQr(qr)).progress, QrProgress.waiting);
      expect((await account.pollQr(qr)).progress, QrProgress.scanned);
      final login = await account.pollQr(qr);
      expect(login.progress, QrProgress.success);
      await account.signIn(login.cookies);
      expect(account.profile?.uid, 42);
      expect(account.profile?.membership, '年度大会员');
      expect(store.value, isNotNull);
      final api = BiliApi(account: account);
      api.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) {
            if (officialAccountHost(o.uri)) {
              expect(o.headers['Cookie'], contains('SESSDATA=fictional'));
            } else {
              expect(
                o.headers.keys.any((k) => k.toLowerCase() == 'cookie'),
                false,
              );
            }
            expect(o.followRedirects, false);
            h.resolve(Response(requestOptions: o, data: {}));
          },
        ),
      );
      await api.dio.get('https://api.bilibili.com/x/web-interface/nav');
      await api.dio.get(
        'https://a.bilivideo.com/fixture',
        options: Options(
          headers: {'Cookie': 'should-not-leak'},
          followRedirects: true,
        ),
      );
      final second = BiliAccount(store: store, transport: transport);
      await second.restore();
      expect(second.profile?.uid, 42);
      await second.signOut();
      expect(revoked, true);
      expect(store.value, isNull);
      expect(second.profile, isNull);
      api.dio.close(force: true);
      account.dispose();
      second.dispose();
    },
  );
  test(
    'failed verification does not store credentials or promote a profile',
    () async {
      final dio = Dio(), store = MemoryStore();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) => h.resolve(
            Response(
              requestOptions: o,
              data: {
                'code': 0,
                'data': {'isLogin': false},
              },
            ),
          ),
        ),
      );
      final account = BiliAccount(store: store, transport: dio);
      await expectLater(
        account.importCookie('SESSDATA=invalid'),
        throwsA(isA<AccountFailure>()),
      );
      expect(store.value, isNull);
      expect(account.profile, isNull);
      account.dispose();
    },
  );
  test(
    'authenticated quality request uses actual entitlement, refuses preview and revalidates account',
    () async {
      final auth = Dio(), store = MemoryStore();
      auth.interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) => h.resolve(
            Response(
              requestOptions: o,
              data: {
                'code': 0,
                'data': {
                  'isLogin': true,
                  'mid': 42,
                  'uname': 'fixture',
                  'vipStatus': 1,
                },
              },
            ),
          ),
        ),
      );
      final account = BiliAccount(store: store, transport: auth);
      await account.importCookie('SESSDATA=fictional; DedeUserID=42');
      final api = BiliApi(account: account);
      var restricted = false, expired = false;
      api.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) {
            expect(o.headers['Cookie'], contains('SESSDATA=fictional'));
            if (o.path.contains('/nav')) {
              h.resolve(
                Response(
                  requestOptions: o,
                  data: {
                    'code': 0,
                    'data': {
                      'wbi_img': {
                        'img_url': 'https://i0.hdslb.com/${'a' * 32}.png',
                        'sub_url': 'https://i0.hdslb.com/${'b' * 32}.png',
                      },
                    },
                  },
                ),
              );
              return;
            }
            expect(o.queryParameters['qn'], 120);
            expect(o.queryParameters.containsKey('try_look'), false);
            expect(o.queryParameters.containsKey('w_rid'), true);
            h.resolve(
              Response(
                requestOptions: o,
                data: expired
                    ? {'code': -101, 'message': '未登录'}
                    : {
                        'code': 0,
                        'data': {
                          'is_preview': restricted ? 1 : 0,
                          'dash': {
                            'video': [
                              {
                                'id': 120,
                                'height': 2160,
                                'codecs': 'hev1',
                                'baseUrl': 'https://fixture.bilivideo.com/v',
                              },
                            ],
                          },
                        },
                      },
              ),
            );
          },
        ),
      );
      const p = Part(9, 1, 5, 'fixture');
      const v = VideoInfo(
        bvid: 'BV1Fixture01',
        aid: 4,
        title: 'fixture',
        author: 'fiction',
        description: '',
        cover: '',
        parts: [p],
        restricted: false,
      );
      final plan = await api.media(v, p, height: 2160);
      expect(
        plan.chooseVideo(2160, codec: 'hevc', supported: {'hevc'})?.height,
        2160,
      );
      restricted = true;
      await expectLater(
        api.media(v, p, height: 2160),
        throwsA(isA<ApiFailure>()),
      );
      expired = true;
      await expectLater(
        api.media(v, p, height: 2160),
        throwsA(isA<ApiFailure>()),
      );
      expect(account.profile, isNull);
      expect(store.value, isNull);
      api.dio.close(force: true);
      account.dispose();
    },
  );
  test(
    'previously verified login survives offline reopen and transient verification failure',
    () async {
      final store = MemoryStore(), auth = Dio();
      var offline = false, expired = false;
      auth.interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) {
            if (offline) {
              h.reject(
                DioException(
                  requestOptions: o,
                  type: DioExceptionType.connectionError,
                ),
              );
              return;
            }
            h.resolve(
              Response(
                requestOptions: o,
                data: expired
                    ? {'code': -101, 'message': '未登录'}
                    : {
                        'code': 0,
                        'data': {
                          'isLogin': true,
                          'mid': 42,
                          'uname': 'fixture',
                          'vipStatus': 1,
                        },
                      },
              ),
            );
          },
        ),
      );
      final first = BiliAccount(store: store, transport: auth);
      await first.importCookie('SESSDATA=fictional; DedeUserID=42');
      expect(first.verified, true);
      expect(store.value, contains('"profile"'));
      offline = true;
      final second = BiliAccount(store: store, transport: auth);
      await second.restore();
      expect(second.hasSession, true);
      expect(second.profile?.uid, 42);
      expect(second.verified, false);
      expect(second.status, contains('待验证'));
      expect(
        second.headerFor(Uri.parse('https://api.bilibili.com/x')),
        contains('SESSDATA=fictional'),
      );
      expect(
        second.headerFor(Uri.parse('https://fixture.bilivideo.com/v')),
        isNull,
      );
      await second.refresh();
      expect(second.hasSession, true);
      expect(store.value, isNotNull);
      offline = false;
      await second.refresh();
      expect(second.verified, true);
      expired = true;
      await second.refresh();
      expect(second.hasSession, false);
      expect(store.value, isNull);
      first.dispose();
      second.dispose();
    },
  );
  test(
    'legacy cookie record survives network failure before first migration',
    () async {
      final store = MemoryStore()
        ..value = '{"SESSDATA":"fixture","DedeUserID":"42"}';
      final auth = Dio();
      auth.interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) => h.reject(
            DioException(
              requestOptions: o,
              type: DioExceptionType.connectionError,
            ),
          ),
        ),
      );
      final a = BiliAccount(store: store, transport: auth);
      await a.restore();
      expect(a.hasSession, true);
      expect(a.profile, isNull);
      expect(a.status, contains('待验证'));
      expect(store.value, contains('fixture'));
      a.dispose();
    },
  );
}
