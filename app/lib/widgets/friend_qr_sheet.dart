import 'dart:async';
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../data/models.dart';
import '../services/api/api_client.dart';
import '../services/friends_service.dart';
import '../theme/app_theme.dart';
import 'busy_overlay.dart';
import 'form_style.dart';
import 'pressable_widget.dart';

/// Muestra el QR para que otro jugador lo escanee con la cámara de su celu.
/// Devuelve true si alguien se agregó mientras estaba abierto.
Future<bool> showFriendQrSheet(BuildContext context, Profile profile,
    {FriendsService? service}) async {
  final added = await showModalBottomSheet<bool>(
    context: context,
    backgroundColor: AppColors.bgElev,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(AppShape.rCard)),
    ),
    builder: (_) =>
        FriendQrSheet(profile: profile, service: service ?? FriendsService()),
  );
  return added ?? false;
}

/// Del otro lado del QR: muestra de quién es el código y, si acepta, los agrega
/// a los dos. Devuelve true si quedaron amigos; los errores los avisa acá.
Future<bool> confirmFriendInvite(BuildContext context, String token,
    {FriendsService? service}) async {
  final friends = service ?? FriendsService();
  final messenger = ScaffoldMessenger.of(context);
  void say(String msg) => messenger.showSnackBar(SnackBar(
        content: Text(msg, style: AppText.grotesk(size: 14)),
        backgroundColor: AppColors.bgElev,
      ));
  try {
    final info = await runBusy(context, () => friends.inviteInfo(token));
    if (info == null || !context.mounted) return false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('¿Agregar a ${info.name}?'),
        content: Text(info.already
            ? 'Ya está en tu lista. Si aceptás, vos también vas a estar en la '
                'suya.'
            : 'Quedan como amigos los dos: cada uno aparece en la lista del '
                'otro.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancelar',
                style: AppText.grotesk(color: AppColors.white(0.7))),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Agregar',
                style: AppText.grotesk(
                    weight: FontWeight.w700, color: AppColors.accent)),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return false;
    await runBusy(context, () => friends.acceptInvite(token));
    say('¡Vos y ${info.name} ya son amigos!');
    return true;
  } on ApiException catch (e) {
    say(switch (e.statusCode) {
      400 => 'Ese código venció o es el tuyo. Pedile que te muestre uno nuevo.',
      403 => 'No podés agregar a este jugador.',
      _ => 'No se pudo agregar. Probá de nuevo.',
    });
  } catch (_) {
    say('No se pudo agregar. Revisá la conexión.');
  }
  return false;
}

class FriendQrSheet extends StatefulWidget {
  final Profile profile;
  final FriendsService service;
  const FriendQrSheet(
      {super.key, required this.profile, required this.service});

  @override
  State<FriendQrSheet> createState() => _FriendQrSheetState();
}

class _FriendQrSheetState extends State<FriendQrSheet> {
  String? _url;
  bool _failed = false;
  Friend? _added;
  Set<String>? _before;
  bool _polling = false;
  Timer? _renew;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _load();
    // No hay push: para avisar que el otro ya escaneó se consulta la lista
    // mientras el QR está a la vista.
    _poll = Timer.periodic(const Duration(seconds: 4), (_) => _check());
    _check();
  }

  @override
  void dispose() {
    _renew?.cancel();
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (_failed) setState(() => _failed = false);
    try {
      final invite = await widget.service.createInvite();
      if (!mounted) return;
      setState(() => _url = invite.url);
      // Se renueva un minuto antes de vencer, sin que el usuario lo note.
      final s = invite.expiresIn.inSeconds - 60;
      _renew?.cancel();
      _renew = Timer(Duration(seconds: s < 30 ? 30 : s), _load);
    } catch (_) {
      if (!mounted) return;
      // Un código que no se pudo renovar está por vencer: mejor no mostrarlo.
      setState(() {
        _url = null;
        _failed = true;
      });
    }
  }

  Future<void> _check() async {
    if (_polling || _added != null) return;
    _polling = true;
    try {
      final list = await widget.service.fetchFriends(widget.profile.userEmail);
      if (!mounted) return;
      final before = _before;
      if (before == null) {
        _before = {for (final f in list) f.pageId};
        return;
      }
      for (final f in list) {
        if (before.contains(f.pageId)) continue;
        _poll?.cancel();
        _renew?.cancel();
        setState(() => _added = f);
        return;
      }
    } catch (_) {
      // Sin red un momento: se reintenta en la próxima vuelta.
    } finally {
      _polling = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final added = _added;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                    child: displayTitle(
                        added == null ? 'Tu código' : '¡Ya son amigos!',
                        size: 32)),
                Semantics(
                  button: true,
                  label: 'Cerrar',
                  child: PressableWidget(
                    onTap: () => Navigator.pop(context, added != null),
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                          color: AppColors.white(0.08), shape: BoxShape.circle),
                      child: const Icon(Icons.close,
                          size: 20, color: AppColors.ink),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (added != null) ..._done(added) else ..._code(),
          ],
        ),
      ),
    );
  }

  List<Widget> _done(Friend f) => [
        Row(
          children: [
            const Icon(Icons.check_circle, color: AppColors.open, size: 28),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '${f.friendName.isEmpty ? f.friendHandle : f.friendName} '
                'ya está en tu lista, y vos en la suya.',
                style: AppText.grotesk(size: 16, height: 1.4),
              ),
            ),
          ],
        ),
        const SizedBox(height: 22),
        PressableWidget(
          onTap: () => Navigator.pop(context, true),
          child: primaryButton('Listo'),
        ),
      ];

  List<Widget> _code() {
    final url = _url;
    return [
      Center(
        child: Container(
          width: 272,
          height: 272,
          // El margen blanco es parte del código: sin él la cámara no lo lee.
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: url == null ? AppColors.white(0.06) : Colors.white,
            borderRadius: BorderRadius.circular(AppShape.rCard),
          ),
          child: url != null
              ? QrImageView(
                  data: url,
                  padding: EdgeInsets.zero,
                  errorCorrectionLevel: QrErrorCorrectLevel.M,
                  semanticsLabel: 'Código QR para agregarte como amigo',
                  eyeStyle: const QrEyeStyle(
                      eyeShape: QrEyeShape.square, color: AppColors.bg),
                  dataModuleStyle: const QrDataModuleStyle(
                      dataModuleShape: QrDataModuleShape.square,
                      color: AppColors.bg),
                )
              : Center(
                  child: _failed
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('No se pudo crear el código.',
                                textAlign: TextAlign.center,
                                style: AppText.grotesk(
                                    size: 15, color: AppColors.white(0.75))),
                            const SizedBox(height: 8),
                            TextButton(
                              onPressed: _load,
                              child: Text('Reintentar',
                                  style: AppText.grotesk(
                                      size: 15,
                                      weight: FontWeight.w700,
                                      color: AppColors.accent)),
                            ),
                          ],
                        )
                      : const BusySpinner(),
                ),
        ),
      ),
      const SizedBox(height: 16),
      Text(widget.profile.handle,
          textAlign: TextAlign.center,
          style: AppText.archivo(size: 17, weight: FontWeight.w800)),
      const SizedBox(height: 8),
      Text(
        'Que lo escanee con la cámara de su celu y quedan agregados los dos. '
        'Si no tiene la app, lo lleva a descargarla y después lo escanea de '
        'nuevo.',
        textAlign: TextAlign.center,
        style: AppText.grotesk(
            size: 15, height: 1.4, color: AppColors.white(0.7)),
      ),
    ];
  }
}
