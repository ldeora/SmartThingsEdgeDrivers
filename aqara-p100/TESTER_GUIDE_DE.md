# Aqara P100 — Kurzleitfaden für den Alpha-Test

## Treiber installieren und Sensor koppeln

1. Im bereits eingerichteten Edge-Kanal **ARoedl SmartThings Edge Drivers** unter „Available Drivers“ den **Aqara Multi-State Sensor P100** installieren.
2. Der Sensor muss im **Zigbee-Modus** sein (nicht Matter/Thread). Falls nötig, vorher in Aqara Home per Bluetooth auf Zigbee umstellen.
3. In SmartThings „Gerät hinzufügen“ → „In der Nähe suchen“ wählen. Die Taste am P100 etwa fünf Sekunden gedrückt halten, bis die LED blinkt.

## Wichtigster erster Schritt nach dem Pairing

In der Geräteansicht **Configuration** öffnen und unter **„Confirm existing operating mode (local only)“** den tatsächlich eingestellten Modus auswählen: **Door/window mode** oder **Object mode**. Das ist nur eine lokale Bestätigung und sendet keinen Zigbee-Befehl. Bitte zunächst nicht „Change device operating mode“ verändern.

Ohne diese Bestätigung kann der Treiber den Modus nur aus Reports ableiten. Ein widersprechender Report kann dann mode-abhängige Ereignisse unterdrücken.

## Erste einfache Checks

- **Door/window mode:** Sensor schließen/öffnen und prüfen, ob der Contact-Zustand wechselt.
- **Object mode:** vorsichtig bewegen/neigen und Action-/Orientierungsereignisse prüfen. Die Contact-Kachel bleibt in diesem Modus absichtlich leer.
- Batteriestand und Spannung erscheinen erst nach dem ersten gültigen Telemetrie-Report; anfangs leere Felder sind normal.
- Nach einem Hub-Neustart kann ein nur abgeleiteter Modus zunächst wieder „unknown“ sein, bis ein neuer passender Report eintrifft.
- Firmware-Felder können leer bleiben: Der Treiber liest die Basic-Attribute nicht aktiv aus. Falls nötig, Firmware in Aqara Home vor dem Wechsel zu Zigbee notieren.

## Falls der Gerätemodus geändert wurde

Nach Abschluss eines Mode-Write-Versuchs zuerst den Sensor physisch neu kalibrieren (ruhig halten, passende Referenzposition, obere Taste dreimal drücken) und danach unter **„Confirm existing operating mode (local only)“** den tatsächlichen Modus bestätigen. Falls ein Mode-Write keine Antwort erhält, **„Change device operating mode“** auf **„Preserve (no write)“** zurückstellen und anschließend den tatsächlichen Modus bestätigen.

Bitte zunächst keine weiteren Einstellungen oder Experimente aktivieren. Der erste Hardware-Schreibtest (H35) erfolgt ausschließlich nach vorheriger Abstimmung.

Bitte schicke Screenshots der Geräteansicht und Configuration sowie eine kurze Rückmeldung zu Pairing, Modus und den ersten Ereignissen.
