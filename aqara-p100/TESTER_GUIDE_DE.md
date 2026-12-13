# Aqara P100 — Kurzleitfaden für den Alpha-Test

**Treiber und Pairing**
1. Im bereits eingerichteten Kanal **ARoedl SmartThings Edge Drivers** unter „Available Drivers“ den **Aqara Multi-State Sensor P100** installieren.
2. Der Sensor muss im **Zigbee-Modus** sein (nicht Matter/Thread); falls nötig, vorher in Aqara Home per Bluetooth umstellen.
3. In SmartThings „Gerät hinzufügen“ → „In der Nähe suchen“ wählen und die Taste am P100 etwa fünf Sekunden gedrückt halten, bis die LED blinkt.

**Direkt nach dem Pairing — wichtig**
Unter **Configuration → Confirm existing operating mode (local only)** den tatsächlich eingestellten Modus (**Door/window** oder **Object**) auswählen. Das ist nur eine lokale Bestätigung und sendet keinen Zigbee-Befehl. **Change device operating mode** zunächst nicht verändern; ohne Bestätigung kann ein widersprechender Report mode-abhängige Ereignisse unterdrücken.

**Erste Checks**
- Door/window: öffnen/schließen und Contact prüfen.
- Object: vorsichtig bewegen/neigen und Action/Orientierung prüfen. Die Contact-Kachel bleibt absichtlich leer; Orientierung kann erst nach Bestätigung oder dem ersten passenden Action-Report erscheinen.
- Batterie/Spannung erscheinen erst nach dem ersten Telemetrie-Report.
- Nach einem Hub-Neustart kann ein nur abgeleiteter Modus bis zum nächsten Report wieder „unknown“ sein.
- Firmware-Felder können leer bleiben: Der Treiber liest Basic nicht aktiv aus. Firmware ggf. vor dem Zigbee-Wechsel in Aqara Home notieren.

**Nach einer Modusänderung**
Wenn sich der Modus tatsächlich geändert hat: physisch in der passenden Referenzposition kalibrieren (obere Taste dreimal drücken), dann den tatsächlichen Modus lokal bestätigen. Bleibt ein Mode-Write ohne Antwort, **Change device operating mode** auf **Preserve (no write)** stellen und anschließend den tatsächlichen Modus bestätigen. Weitere Einstellungen/Experimente erst nach Abstimmung; H35 ist betreut.

Bitte Screenshots der Geräteansicht und Configuration sowie eine kurze Rückmeldung schicken.
