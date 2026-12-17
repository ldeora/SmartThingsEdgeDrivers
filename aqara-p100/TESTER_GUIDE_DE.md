# Aqara P100 — Kurzleitfaden für den Alpha-Test

## 0. Kurztest mit der neuen Version (Dezember 2026)

Erst prüfen, dass die neue Treiberversion installiert ist. Dann:

1. Sensor in der App **löschen**.
2. Sensor zurücksetzen: Taste **10-mal schnell** drücken.
3. Sensor **direkt neben dem Hub** hinzufügen.
4. **Noch einmal koppeln**, ohne zu löschen: In der App wieder „Gerät hinzufügen“ starten und die Sensor-Taste **5 Sekunden** halten. Wenn das nicht klappt: überspringen.
5. Sensor **senkrecht** an die Tür kleben, **nahe am Griff** (nicht an der Scharnierseite).
6. Tür ganz schließen. Taste **3-mal** drücken. Auf das Licht achten: **9-mal schnell blinken, dann 2 Sekunden an** = richtig. Sonst wiederholen.
7. Tür **3-mal** normal öffnen und schließen.
8. Dann **an die Tür klopfen** und sie öffnen.
9. **⋮ → Einstellungen → Door/window type → Hinged door** wählen. Danach die Sensor-Taste **einmal** drücken.
10. Screenshot vom **Verlauf** schicken.
11. Am nächsten Tag: Ist der Sensor „offline“? Screenshot vom Verlauf schicken.

Bitte auch sagen: Welches Modell ist der zweite Hub?

## 1. Zuerst den Funkweg prüfen — mit dem bisherigen Treiber

Bitte den Sensor nicht nur näher an den Hub legen. Ein schlafender Zigbee-Endknoten bleibt normalerweise mit seinem bisherigen Parent-Router verbunden, solange die Verbindung zu diesem Router nicht abbricht. Das bloße Umstellen testet daher nicht zuverlässig eine direkte Verbindung zum Hub.

Für einen aussagekräftigen Vergleich:

1. Logcat für den bisherigen P100-Treiber starten.
2. Den Sensor in SmartThings löschen.
3. Den Sensor direkt neben dem SmartThings-Hub neu koppeln — zunächst weiterhin mit dem bisherigen Treiber.
4. Unter **Configuration → Confirm existing operating mode (local only)** den tatsächlich eingestellten Modus (**Door/window** oder **Object**) bestätigen.
5. Die üblichen physischen Tests durchführen:
   - **Door/window:** einmal öffnen und schließen; Contact prüfen.
   - **Object:** den Sensor einmal bewegen/neigen und die Taste einmal drücken; Action prüfen.
6. Bitte genau notieren, welche Aktionen durchgeführt wurden und ob Ereignisse ankamen.

Wenn die Ereignisse jetzt eintreffen, ist der vorherige Funkweg die wahrscheinlichste Erklärung. Bitte das Ergebnis mitteilen und vor einer weiteren Neukopplung Rücksprache halten.

Wenn weiterhin keine Ereignisse eintreffen, ist der bisherige Funkweg als Hauptursache weniger wahrscheinlich. Dann folgt der Test mit dem neuen Treiber.

## 2. Neuer Treiber — Pairing-Konfiguration prüfen

Den neuen Treiber im Kanal **ARoedl SmartThings Edge Drivers** installieren. Die Konfiguration wird durch `doConfigure` ausgelöst, nicht durch einen Fresh-Pairing-Marker. SmartThings liefert diesen Aufruf während der Provisionierung bzw. bei einem Rejoin, solange das Gerät noch nicht als provisioniert markiert ist. Ein normales Treiberupdate, `init`, ein Hub-Neustart oder `driverSwitched` allein sendet nichts; nur ein zusätzlich zugestellter `doConfigure`-Aufruf kann eine Konfiguration fortsetzen. Für einen reproduzierbaren Test den Sensor nach Installation des neuen Treibers nochmals löschen und direkt neben dem Hub neu koppeln. Bei einem Rejoin mit erhaltener SmartThings-Gerätekarte kann ein späterer `doConfigure`-Aufruf eine unvollständige Konfiguration fortsetzen; nach Abschluss aller vier Versuche und Ablauf des 130-Sekunden-Antwortfensters kann ein weiterer Aufruf einen neuen Zyklus starten.

1. Logcat starten, bevor der Sensor gelöscht und neu gekoppelt wird.
2. Den Sensor in SmartThings löschen.
3. Direkt neben dem Hub neu koppeln.
4. Im aktiven Provisionierungszyklus versucht der Treiber jede der vier
   Operationen höchstens einmal (ein neuer Zyklus ist erst nach Abschluss
   aller vier Versuche und Ablauf des 130-Sekunden-Antwortfensters möglich):
   - **Contact:** Bind des On/Off-Clusters `0006` an den Hub und Configure Reporting für `0006/0000`.
   - **Action:** Bind des Door-Lock-Clusters `0101` an den Hub und Configure Reporting für `0101/0055`.
   - Beide Reporting-Konfigurationen verwenden Minimum 0 und Maximum 0 (Änderungsmeldungen, keine periodischen Meldungen).
5. Anschließend unter **Configuration → Confirm existing operating mode (local only)** den tatsächlich eingestellten Modus bestätigen.

Dabei werden keine Sensor-Einstellungen wie Modus, Empfindlichkeit oder Erkennungsdauer verändert. Die vier Operationen werden einzeln vor dem Senden gespeichert und innerhalb des aktiven Zyklus bei Neustart oder erneutem `doConfigure` nicht wiederholt. Nach Abschluss aller vier Versuche und Ablauf des 130-Sekunden-Antwortfensters kann ein späterer `doConfigure`-Aufruf einen neuen Zyklus starten.

Bitte in **Diagnostics** die Bind- und Configure-Reporting-Ergebnisse für Contact und Action prüfen. Bind-Antworten werden anhand der unterschiedlichen ZDO-Sequenznummern zugeordnet; wenn eine Antwort nicht passend zurückkommt, bleibt sie sicherheitshalber unmatched. Eine Antwort belegt, dass die jeweilige Anfrage den Sensor erreicht hat. Keine Antwort oder eine unmatched-Antwort ist dagegen kein Beweis, dass kein Frame angekommen ist. Ein bislang unbekanntes Cluster/Command-Paar erscheint außerdem im Feld **Last report**; wiederholte Frames erhöhen den gespeicherten Zähler, ohne die Anzeige ständig neu zu veröffentlichen.

## 3. Ereignisse prüfen — insbesondere Duplikate und Wiederholungen

- **Door/window:** einmal öffnen und schließen. Es soll genau ein passendes Contact-Ereignis pro physischer Änderung geben.
- **Object:** eine Aktion ausführen und prüfen, ob genau ein Action-Ereignis eintrifft.
- Zwei identische Aktionen unmittelbar nacheinander müssen weiterhin zwei Ereignisse ergeben.
- Bitte auch notieren, wenn direkt nach dem Pairing und noch vor einer physischen Aktion ein Contact- oder Action-Ereignis erscheint. Manche Geräte können nach Configure Reporting zunächst einen aktuellen Wert melden.

Wichtig sind sowohl mögliche doppelte Ereignisse als auch verlorene Wiederholungen. Bitte keine künstlichen Wiederholungen oder zusätzlichen Einstellungen vornehmen, um ein Ergebnis zu erzwingen.

Der Treiber bietet keine automatische Rücknahme der Bindings oder Reporting-Konfiguration. Das Löschen des SmartThings-Geräts oder ein Treiber-Downgrade garantiert nicht, dass die sensorinterne Zigbee-Konfiguration zurückgesetzt wird. Falls Duplikate oder verlorene Ereignisse auftreten, bitte den Test stoppen und Rücksprache halten; keine eigenständige Rücksetzung oder erneute Neukopplung versuchen.

## 4. Explizite Diagnosebefehle — nur wenn weiterhin Reports fehlen

**H34 (Contact oder Action):** Nur für das Ziel verwenden, für das weiterhin keine nativen Reports eintreffen. Befehl antippen und innerhalb von **2–3 Sekunden** die Taste am Sensor drücken. Der Befehl sendet Bind und Configure Reporting sofort. Vor einer ausdrücklichen Wiederholung mindestens **130 Sekunden** warten. Es gibt keine automatischen Wiederholungen.

**Read device mode setting (diagnostic):** Ebenfalls Befehl antippen und innerhalb von **2–3 Sekunden** die Taste drücken. Der Lesevorgang ist diagnostisch und ändert keine Einstellung. Ein gültiger Wert zeigt den konfigurierten Modus, beweist aber nicht allein den tatsächlich aktiven physischen Modus.

Bitte keine weiteren Experimente oder Hardware-Einstellungen ohne vorherige Abstimmung durchführen. H35 — der erste tatsächliche Einstellungs-Schreibvorgang — wird betreut.

## 5. Weitere Hinweise und Rückmeldung

- Die Contact-Kachel bleibt im Object-Modus absichtlich leer.
- Orientierung kann erst nach Modusbestätigung oder dem ersten passenden Action-Report erscheinen.
- Batterie und Spannung erscheinen erst nach dem ersten gültigen Telemetrie-Report; anfangs leere Felder sind normal.
- Nach einem Hub-Neustart kann ein nur aus Live-Reports abgeleiteter Modus bis zum nächsten passenden Report wieder „unknown“ sein.
- Firmware-Felder können leer bleiben: Der Treiber liest Basic nicht aktiv aus. Firmware ggf. vor dem Zigbee-Wechsel in Aqara Home notieren.
- Nach einer tatsächlichen Modusänderung physisch kalibrieren: Sensor in der passenden Referenzposition ruhig halten und die obere Taste dreimal drücken. Danach den tatsächlich aktiven Modus lokal bestätigen. Bei einem unbeantworteten Mode-Write **Change device operating mode** auf **Preserve (no write)** stellen.

Bitte mitteilen:
- Hub-Modell und Firmwareversion.
- Sensor-Firmware, soweit bekannt.
- Die konkreten physischen Schritte und die Reihenfolge.
- Ob der Funkweg über Router bekannt ist; vermutete Topologie bitte als Vermutung kennzeichnen.
- Ob ein Ereignis vor der ersten physischen Aktion, doppelt oder gar nicht erschien.

Zusätzlich bitte einen frischen Diagnostics-Screenshot mehrere Stunden nach dem Pairing sowie Screenshots der Geräteansicht und Configuration schicken.

Logcat-Auszüge bitte ausschließlich privat senden. Sie können Nutzdaten und kurze Netzwerkadressen enthalten und müssen vor einer Veröffentlichung bereinigt werden.
