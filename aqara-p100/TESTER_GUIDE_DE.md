# Aqara P100 — Kurzleitfaden für den Alpha-Test

**Installation und Pairing**

Installiere den neuen Treiber im bereits eingerichteten Kanal **ARoedl SmartThings Edge Drivers** auf dem bereits gekoppelten Gerät, ohne es zunächst zu löschen oder neu zu koppeln. Ein Treiberupdate löst keine erneute Pairing-Konfiguration aus. Der Sensor muss im **Zigbee-Modus** sein (nicht Matter/Thread); falls nötig, vorher in Aqara Home per Bluetooth umstellen. Bitte erst nach ausdrücklicher Rücksprache neu koppeln.

**Direkt nach dem Pairing — wichtig**

Nach einem frischen Pairing unter **Configuration → Confirm existing operating mode (local only)** den tatsächlich eingestellten Modus (**Door/window** oder **Object**) auswählen. Das ist eine lokale Bestätigung, kein Zigbee-Schreibbefehl. Beim frischen Pairing versucht der Treiber einmalig, Bind und Change-only Reporting für Contact und Action einzurichten. **Change device operating mode** zunächst nicht verändern; ohne Bestätigung kann ein widersprechender Report mode-abhängige Ereignisse unterdrücken.

**Erste Checks**

- Door/window: öffnen/schließen und Contact prüfen.
- Object: vorsichtig bewegen/neigen und Action/Orientierung prüfen. Die Contact-Kachel bleibt absichtlich leer; Orientierung kann erst nach Bestätigung oder dem ersten passenden Action-Report erscheinen.
- Batterie/Spannung erscheinen erst nach dem ersten Telemetrie-Report; anfangs leere Felder sind normal.
- Nach einem Hub-Neustart kann ein nur abgeleiteter Modus bis zum nächsten Report wieder „unknown“ sein.
- Firmware-Felder können leer bleiben: Der Treiber liest Basic nicht aktiv aus. Firmware ggf. vor dem Zigbee-Wechsel in Aqara Home notieren.

**Nach einer tatsächlichen Modusänderung**

In der passenden Referenzposition physisch kalibrieren (obere Taste dreimal drücken) und anschließend den tatsächlichen Modus lokal bestätigen. Bleibt ein Mode-Write ohne Antwort, **Change device operating mode** auf **Preserve (no write)** stellen und danach den tatsächlichen Modus bestätigen. Weitere Einstellungen/Experimente erst nach Abstimmung; H35 ist betreut.

**Diagnose während der Tests**

- Zuerst den bestehenden Sensor ohne erneutes Pairing aktualisieren und die normalen physischen Tests durchführen.
- Bei **Read device mode setting** oder einem ausdrücklich angeforderten H34-Befehl: Befehl antippen und innerhalb von **2–3 Sekunden** die Taste am Sensor drücken.
- H34 nur für Contact oder Action anfordern, wenn für dieses Ziel keine nativen Reports eintreffen. Nach einem Versuch mindestens 130 Sekunden bis zu einer ausdrücklichen Wiederholung warten.
- Nur wenn die Diagnose und H34 nichts ergeben, den Sensor nach Rücksprache löschen und nahe am Hub neu koppeln. Dabei muss Logcat bereits laufen; das Pairing führt dann einmalig die Bind-/Reporting-Konfiguration für beide Ziele aus.
- Bitte mitteilen, welche konkreten physischen Schritte beim ersten Test durchgeführt wurden. Zusätzlich einen frischen Diagnostics-Screenshot mehrere Stunden später senden.
- Bitte Hub-Modell und Firmware sowie – soweit bekannt – die drei Router auf dem Verbindungsweg nennen. Vermutete Topologie bitte als solche kennzeichnen.

Logcat-Auszüge bitte nur privat senden; sie können Nutzdaten und kurze Netzwerkadressen enthalten. Vor einer Veröffentlichung müssen sie bereinigt werden.

Bitte Screenshots der Geräteansicht und Configuration sowie eine kurze Rückmeldung schicken.
