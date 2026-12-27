# Prueba cerrada: recordatorio a testers

Google pide 12 testers anotados **a la vez** durante 14 días seguidos. Mientras
dura, la app les manda **un aviso por día** (entre las 18 y las 22) con el día en
que van, y al completar los 14 les da el título **"Tester fundador"**.

- Cada tester tiene su cuenta: empieza la primera vez que abre la app con la
  prueba prendida.
- El aviso tiene un botón "No recordarme más".
- La app no sabe si alguien se salió de la prueba en Play. El número oficial está
  en Play Console.

## Prender y apagar

En `/etc/oneofone/oneofone.env` de la VPS: `TEST_CAMPAIGN=1` (prendida) o `0`, y
`systemctl restart oneofone`. Se comprueba en `https://api.buschfranco.com/testing`.
Cada celular se entera la próxima vez que se abre la app; aunque no la abran, el
aviso se corta solo a los 14 días.

**Prenderla recién cuando arranque la prueba cerrada**, no antes.

## Quitar el recordatorio (antes de publicar en producción)

1. Apagar `TEST_CAMPAIGN`.
2. Borrar `app/lib/services/tester_campaign.dart`, su test y lo que marque el
   analizador: `maybeShowTesterReminder` en `session_alarms.dart`, `_syncTester` en
   `sync_coordinator.dart`, `showTesterReminder` y `kTesterMuteAction` en
   `notifications_service.dart`, `testCampaignActive` en `api_client.dart`.
3. Borrar `backend/src/testing/` y su línea en `app.module.ts`.
4. **Dejar** el título y `kTesterBadge` en `achievements.dart`: si se borran, lo
   pierden quienes ya lo ganaron.
