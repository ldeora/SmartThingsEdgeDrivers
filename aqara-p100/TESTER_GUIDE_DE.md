# Aqara P100 — Kurzleitfaden für den Alpha-Test

## Treiber installieren und koppeln

1. Im bereits eingerichteten Kanal **ARoedl SmartThings Edge Drivers** unter „Available Drivers“ den **Aqara Multi-State Sensor P100** installieren.
2. Der Sensor muss im **Zigbee-Modus** sein (nicht Matter/Thread). Falls nötig, vorher in Aqara Home per Bluetooth auf Zigbee umstellen.
3. In SmartThings „Gerät hinzufügen“ → „In der Nähe suchen“ wählen und die Taste am P100 etwa fünf Sekunden gedrückt halten, bis die LED blinkt.

## Direkt nach dem Pairing

In **Configuration** unter **„Confirm existing operating mode (local only)“** den tatsächlich eingestellten Modus auswählen: **Door/window mode** oder **Object mode**. Das ist eine lokale Bestätigung und sendet keinen Zigbee-Befehl. Bitte die Einstellung **„Change device operating mode“** zunächst nicht verändern. Ohne Bestätigung kann ein widersprechender Report mode-abhängige Ereignisse unterdrücken.

## Erste Checks und erwartetes Verhalten

- **Door/window mode:** Sensor öffnen/schließen; der Contact-Zustand sollte wechseln.
- **Object mode:** vorsichtig bewegen/neigen; Action- und Orientierungsereignisse prüfen. Die Contact-Kachel bleibt hier absichtlich leer. Orientierung kann erst nach Bestätigung oder dem ersten passenden Action-Report erscheinen.
- Batterie und Spannung erscheinen erst nach dem ersten gültigen Telemetrie-Report; anfangs leere Felder sind normal.
- Nach einem Hub-Neustart kann ein nur abgeleiteter Modus bis zum nächsten passenden Report wieder „unknown“ sein.
- Firmware-Felder können leer bleiben: Der Treiber liest die Basic-Attribute nicht aktiv aus. Falls möglich, Firmware in Aqara Home vor dem Wechsel zu Zigbee notieren.

## Falls der Gerätemodus geändert wurde

Nach einer tatsächlich erfolgten Modusänderung den Sensor in der passenden Referenzposition physisch kalibrieren (obere Taste dreimal drücken) und danach den tatsächlichen Modus lokal bestätigen. Bleibt die Antwort auf einen Mode-Write aus, **„Change device operating mode“** auf **„Preserve (no write)“** zurückstellen und anschließend den tatsächlichen Modus bestätigen. Weitere Einstellungen und Experimente bitte erst nach Abstimmung; H35 ist der betreute erste Schreibtest.

Bitte schicke Screenshots der Geräteansicht und Configuration sowie eine kurze Rückmeldung zu Pairing, Modus und den ersten Ereignissen.
