on run argv
	set b to item 1 of argv -- Ordner bau, endet mit /
	set ziel to item 2 of argv -- Pfad der .key-Datei
	set notizen to {"Begrüßung. Ich zeige euch heute unsere eigene Firmen-App. Sie bringt Projekte, Fotos, Chats, Termine und Kunden an einen Ort, für jeden im Team.", "Ins Publikum fragen: Wer hat heute schon ein Baustellenfoto in irgendeinem Chat gesucht?", "Teaser-Video, rund 10 Sekunden, ohne Ton. Alle Namen und Daten im Video sind erfunden.", "Projekt: Fotos und Pläne landen vom Handy direkt im Projektordner, dazu ein Chat je Projekt. Kalender: Termine aus der App und aus HIW gleichen sich über den Google-Kalender ab. Kunden: Suche im HIW-Kundenstamm mit Kartei, nur lesend, und von dort direkt einen Termin anlegen.", "Erste Idee am 16. Dezember 2026, erste Testversion über Apples TestFlight am 22. Dezember. Die App läuft auf einem eigenen Server im Haus. Nur der Kalender läuft über Google.", "Fragen und Live-Vorführung. Auf der Anmeldeseite „Demo ansehen“ antippen, dann erscheinen nur erfundene Daten."}
	set dateien to {"f1.png", "f2.png", "Jokesch-App-Teaser.mp4", "f4.png", "f5.png", "f6.png"}
	tell application "Keynote"
		set d to make new document with properties {width:1920, height:1080}
		tell d
			repeat with i from 1 to 6
				if i > 1 then make new slide
				tell slide i
					set base layout to last slide layout of d -- leere Folie, bitte prüfen
					set f to POSIX file (b & item i of dateien) as alias
					set p to make new image with properties {file:f}
					set position of p to {0, 0}
					set width of p to 1920
					set presenter notes to item i of notizen
					set transition properties to {transition effect:dissolve, transition duration:0.6, transition delay:0.0, automatic transition:false}
				end tell
			end repeat
			save d in POSIX file ziel
		end tell
	end tell
end run
