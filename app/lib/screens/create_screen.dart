import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../data/models.dart';
import '../services/notifications_service.dart';
import '../services/pickups_provider.dart';
import '../services/session.dart';
import '../theme/app_theme.dart';
import '../widgets/offline_pill.dart';
import '../widgets/app_tour.dart';
import '../widgets/court_lines.dart';
import '../widgets/form_style.dart';
import '../widgets/pressable_widget.dart';
import '../widgets/under_construction.dart';
import 'add_court_screen.dart';
import 'main_shell.dart';
import 'pickup_chat_screen.dart';
import 'pickup_create_screen.dart';

class CreateScreen extends StatelessWidget {
  const CreateScreen({super.key});

  /// Lo que va debajo del bloque de crear: (índice de [_onTap], título, texto,
  /// ícono, key del tour). Reservar todavía no tiene backend.
  static final _others = [
    (
      1,
      'Unirme con un código',
      'Entrá al pickup con el código que te pasaron',
      Icons.key_outlined,
      TourKeys.joinPickup,
    ),
    (
      2,
      'Agregar una cancha',
      '¿Conocés una que no está en el mapa?',
      Icons.add_location_alt_outlined,
      TourKeys.addCourt,
    ),
    (
      3,
      'Reservar una cancha',
      'Todavía no está lista',
      Icons.event_available_outlined,
      null,
    ),
  ];

  void _onTap(BuildContext context, int i) {
    if (i == 0) {
      // Un solo pickup activo por creador: si ya tiene uno, ni abrimos el
      // formulario. El backend revalida al crear (puede que la lista local
      // esté desactualizada), pero avisar acá evita que llene todo al pedo.
      final email = context.read<Session>().email ?? '';
      final activo = context.read<PickupsProvider>().activeCreatedBy(email);
      if (activo != null) {
        _warnActivePickup(context, activo);
        return;
      }
      if (!requireOnline(context)) return;
      Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => const PickupCreateScreen()));
    } else if (i == 1) {
      _showJoinDialog(context);
    } else if (i == 2) {
      Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => const AddCourtScreen()));
    } else {
      showUnderConstruction(context, 'Reservar cancha');
    }
  }

  /// Aviso de que ya tiene un pickup activo, con atajo al chat de ese pickup
  /// (desde ahí puede reprogramarlo o eliminarlo para liberar el lugar).
  void _warnActivePickup(BuildContext context, Pickup activo) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Ya tenés un pickup activo. Vas a poder crear otro cuando termine, o si lo eliminás.',
          style: AppText.grotesk(size: 13),
        ),
        backgroundColor: AppColors.bgElev,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 5),
        action: SnackBarAction(
          label: 'VER',
          textColor: AppColors.accent,
          onPressed: () {
            if (!requireOnline(context)) return;
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => PickupChatScreen(pickupId: activo.pageId),
              ),
            );
          },
        ),
      ),
    );
  }

  /// Modal para unirse a un pickup con el código de 5 dígitos que pasa el
  /// creador. Éxito → notificación, badge de Crew y directo al chat del pickup.
  void _showJoinDialog(BuildContext context) {
    final codeCtrl = TextEditingController();
    var busy = false;
    String? error;

    showDialog<void>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setState) {
          Future<void> join() async {
            if (busy) return;
            setState(() {
              busy = true;
              error = null;
            });
            final email = ctx.read<Session>().email ?? '';
            final res = await ctx.read<PickupsProvider>().joinByCode(
              codeCtrl.text,
              email,
            );
            if (!ctx.mounted) return;
            if (res.error != null) {
              setState(() {
                busy = false;
                error = res.error;
              });
              return;
            }
            // Dentro: avisar (con botón "Ir al chat") y caer directo en el chat.
            unawaited(
              NotificationsService.instance.showPickupChat(
                '¡Estás dentro! 🏀',
                'Tocá para ir al chat del pickup.',
                res.pickupId!,
              ),
            );
            crewActivityNotifier.value = true;
            Navigator.of(dialogCtx).pop();
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => PickupChatScreen(pickupId: res.pickupId!),
              ),
            );
          }

          return AlertDialog(
            backgroundColor: AppColors.bgElev,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppShape.rCard),
            ),
            title: Text(
              'Unirme a un pickup',
              style: AppText.archivo(size: 18, weight: FontWeight.w900),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Ingresá el código de 5 dígitos que te pasó quien creó el pickup.',
                  style: AppText.grotesk(
                    size: 13,
                    color: AppColors.white(0.65),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: codeCtrl,
                  enabled: !busy,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  maxLength: 5,
                  textAlign: TextAlign.center,
                  style: AppText.archivo(
                    size: 24,
                    weight: FontWeight.w900,
                    color: AppColors.accent,
                    letterSpacing: 0.35,
                  ),
                  decoration: InputDecoration(
                    counterText: '',
                    hintText: '·····',
                    hintStyle: AppText.archivo(
                      size: 24,
                      weight: FontWeight.w900,
                      color: AppColors.white(0.2),
                      letterSpacing: 0.35,
                    ),
                    filled: true,
                    fillColor: AppColors.white(0.05),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  onSubmitted: (_) => join(),
                ),
                if (error != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    error!,
                    textAlign: TextAlign.center,
                    style: AppText.grotesk(
                      size: 12,
                      weight: FontWeight.w600,
                      color: AppColors.busy,
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: busy ? null : () => Navigator.of(dialogCtx).pop(),
                child: Text(
                  'Cancelar',
                  style: AppText.grotesk(size: 13, color: AppColors.white(0.6)),
                ),
              ),
              TextButton(
                onPressed: busy ? null : join,
                child: busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.accent,
                        ),
                      )
                    : Text(
                        'Unirme',
                        style: AppText.archivo(
                          size: 13,
                          weight: FontWeight.w900,
                          color: AppColors.accent,
                        ),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppColors.bg,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 160),
        children: [
          KeyedSubtree(
            key: TourKeys.createPickup,
            child: _createBlock(context),
          ),
          const SizedBox(height: 4),
          for (var i = 0; i < _others.length; i++) ...[
            if (i > 0)
              Padding(
                padding: const EdgeInsets.only(left: 60),
                child: hairline(),
              ),
            _row(context, _others[i]),
          ],
        ],
      ),
    );
  }

  /// Lo principal de la pestaña: armar un pickup. Bloque naranja con la cancha
  /// dibujada y el corte en diagonal, el mismo recurso que la web.
  Widget _createBlock(BuildContext context) {
    return Semantics(
      button: true,
      child: PressableWidget(
        onTap: () => _onTap(context, 0),
        child: ClipPath(
          clipper: const SlantClipper(bottom: 44),
          child: Container(
            color: AppColors.accent,
            child: Stack(
              children: [
                // Apenas más oscura que el fondo: se ve sin ensuciar el texto.
                const Positioned(
                  // El aro del lado libre, no atrás del título.
                  right: -16,
                  top: -26,
                  width: 830,
                  height: 445,
                  child: CustomPaint(
                    painter: CourtLinesPainter(
                      color: Color(0xFFDF570F),
                      strokeWidth: 3,
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                      20, MediaQuery.of(context).viewPadding.top + 52, 20, 76),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Armá tu\npickup',
                        style: AppText.display(
                          size: 64,
                          color: AppColors.onAccent,
                          letterSpacing: -0.01,
                          height: 1.05,
                        ),
                      ),
                      const SizedBox(height: 10),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 270),
                        child: Text(
                          'Elegí cancha, horario y formato, y juntá a tu gente.',
                          style: AppText.grotesk(
                            size: 17,
                            weight: FontWeight.w600,
                            color: AppColors.onAccent,
                            height: 1.3,
                          ),
                        ),
                      ),
                      const SizedBox(height: 22),
                      Container(
                        height: 52,
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        decoration: BoxDecoration(
                          color: AppColors.onAccent,
                          borderRadius: BorderRadius.circular(AppShape.rBtn),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Crear pickup',
                              style: AppText.archivo(
                                size: 16,
                                weight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(width: 10),
                            const Icon(Icons.arrow_forward,
                                size: 20, color: AppColors.ink),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(
    BuildContext context,
    (int, String, String, IconData, GlobalKey?) o,
  ) {
    final (index, title, text, icon, key) = o;
    // Reservar no está: va atenuada y sin flecha, para que no prometa.
    final ready = index != 3;
    return PressableWidget(
      key: key,
      onTap: () => _onTap(context, index),
      child: Container(
        color: AppColors.bg,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        child: Row(
          children: [
            Icon(icon, size: 24, color: AppColors.white(ready ? 0.9 : 0.45)),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: AppText.archivo(
                      size: 16,
                      weight: FontWeight.w800,
                      color: AppColors.white(ready ? 1 : 0.6),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    text,
                    style: AppText.grotesk(
                      size: 14,
                      color: AppColors.white(0.65),
                    ),
                  ),
                ],
              ),
            ),
            if (ready)
              Icon(Icons.chevron_right,
                  color: AppColors.white(0.5), size: 22),
          ],
        ),
      ),
    );
  }
}
