import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:triplesapp/data/models.dart';
import 'package:triplesapp/services/api/api_client.dart';
import 'package:triplesapp/services/friend_invite_link.dart';
import 'package:triplesapp/services/friends_service.dart';
import 'package:triplesapp/widgets/friend_qr_sheet.dart';

class _Fake extends FriendsService {
  bool fail = false;
  List<Friend> list = const [];
  int invites = 0;

  @override
  Future<({String url, Duration expiresIn})> createInvite() async {
    if (fail) throw Exception('sin red');
    invites++;
    return (
      url: 'https://api.buschfranco.com/amigo/u.x.firma$invites',
      expiresIn: const Duration(minutes: 10)
    );
  }

  int? error;
  final accepted = <String>[];

  @override
  Future<({String name, bool already})> inviteInfo(String token) async {
    if (error != null) throw ApiException(error!, 'x');
    return (name: 'Ana', already: false);
  }

  @override
  Future<Friend> acceptInvite(String token) async {
    accepted.add(token);
    return _f('ana', 'Ana');
  }

  @override
  Future<List<Friend>> fetchFriends(String ownerEmail) async => list;
}

const _yo = Profile(name: 'Mateo', handle: '@mateo', userEmail: 'm@x.com');

Friend _f(String id, String name) => Friend(
    pageId: id,
    ownerEmail: 'm@x.com',
    friendHandle: '@$id',
    friendName: name,
    friendEmail: '$id@x.com');

Future<void> _pump(WidgetTester t, _Fake s) async {
  t.view.physicalSize = const Size(720, 1500);
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
      home: Scaffold(body: FriendQrSheet(profile: _yo, service: s))));
  await t.pump();
}

/// Simula que se abrió el link y devuelve si quedaron amigos.
Future<bool?> _scan(WidgetTester t, _Fake s, {String? answer}) async {
  bool? result;
  late BuildContext ctx;
  await t.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (c) {
    ctx = c;
    return const SizedBox();
  }))));
  confirmFriendInvite(ctx, 'a.b.c', service: s).then((v) => result = v);
  await t.pump();
  await t.pump(const Duration(milliseconds: 500));
  if (answer != null) {
    expect(find.text('¿Agregar a Ana?'), findsOneWidget);
    await t.tap(find.text(answer));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
  }
  return result;
}

void main() {
  test('solo toma links de amistad', () {
    String? tk(String u) => friendInviteToken(Uri.parse(u));
    expect(tk('https://api.buschfranco.com/amigo/a.b.c'), 'a.b.c');
    expect(tk('https://api.buschfranco.com/amigo/'), isNull);
    expect(tk('https://api.buschfranco.com/otra/a.b.c'), isNull);
    expect(tk('https://api.buschfranco.com/amigo/a/b'), isNull);
  });

  testWidgets('avisa cuando el otro lo escanea', (t) async {
    final s = _Fake()..list = [_f('vieja', 'Ana')];
    await _pump(t, s);
    expect(find.byType(QrImageView), findsOneWidget);

    await t.pump(const Duration(seconds: 4));
    expect(find.text('¡Ya son amigos!'), findsNothing);

    s.list = [_f('vieja', 'Ana'), _f('nueva', 'Lucía')];
    await t.pump(const Duration(seconds: 4));
    await t.pump();
    expect(find.text('¡Ya son amigos!'), findsOneWidget);
    expect(find.textContaining('Lucía'), findsOneWidget);
  });

  testWidgets('se renueva antes de vencer', (t) async {
    final s = _Fake();
    await _pump(t, s);
    await t.pump(const Duration(minutes: 9));
    await t.pump();
    expect(s.invites, 2);
  });

  testWidgets('sin red ofrece reintentar', (t) async {
    final s = _Fake()..fail = true;
    await _pump(t, s);
    expect(find.byType(QrImageView), findsNothing);
    s.fail = false;
    await t.tap(find.text('Reintentar'));
    await t.pump();
    expect(find.byType(QrImageView), findsOneWidget);
  });

  testWidgets('escanear pregunta y agrega', (t) async {
    final s = _Fake();
    expect(await _scan(t, s, answer: 'Agregar'), isTrue);
    expect(s.accepted, ['a.b.c']);
  });

  testWidgets('cancelar no agrega', (t) async {
    final s = _Fake();
    expect(await _scan(t, s, answer: 'Cancelar'), isFalse);
    expect(s.accepted, isEmpty);
  });

  testWidgets('un código vencido lo explica', (t) async {
    final s = _Fake()..error = 400;
    expect(await _scan(t, s), isFalse);
    expect(find.textContaining('venció'), findsOneWidget);
    expect(s.accepted, isEmpty);
  });
}
