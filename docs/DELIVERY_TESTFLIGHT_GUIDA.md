# NeuralNotes su TestFlight — Guida completa

La build interna **1.0.0 (257)** è disponibile dal **15 dicembre 2026**. App Store Connect conferma `VALID` e `IN_BETA_TESTING` per il gruppo `io`. [Invio 257](https://github.com/sminikiller/NeuralNotes/actions/runs/49502240252) · [Conferma Apple](https://github.com/sminikiller/NeuralNotes/actions/runs/49553137859).

## Cosa c’è in questa build

Apri un PDF scansionato e scegli **Evidenziatore → Parole**. Sottolinea subito. Se l’app sta ancora leggendo la pagina, aspetta che appaia **Evidenzia** con le parole trovate. Solo un tocco sul suggerimento applica il colore. Per ignorarlo usa la ×, cambia strumento o inizia un altro tratto. Prova anche **Rettangolo → Aggancia alle righe del PDF**. In **Tratto libero** trascina la regolazione della larghezza e controlla che gli spessori recenti includano la misura finale.

La **Guida completa** contiene 84 tutorial e 123 esercizi. Si può cercare per funzione, opzione, gesto o scorciatoia. Ogni prova indica le azioni da eseguire e il risultato atteso. L’utente conferma l’esito e l’app conserva il progresso sul dispositivo. [Manuale](GUIDA_FUNZIONI.md).

## Da provare sull’iPad

1. Aggiorna **NeuralNotes** da **TestFlight** e controlla la build in **Libreria → Informazioni su NeuralNotes**.
2. Crea un quaderno di prova. Apri **⋯ → Guida completa**, cerca **scarabocchio** o **forma trattenuta** e apri un tutorial.
3. Tocca **Torna al quaderno per provare**. Esegui l’esercizio, riapri la guida dallo stesso menu e scegli **Riprendi il tutorial**. Spunta **Esito verificato** dopo aver confrontato il risultato. Controlla che il progresso sia presente anche dopo aver riaperto l’app.
4. Prova **Apri le opzioni di qualsiasi strumento** tenendo premuta la gomma. Con un PDF di esempio prova anche **Ritaglia un pezzo di PDF negli appunti**, sia come immagine sia come testo selezionabile.
5. Apri una presentazione affiancata. Scorri alcune slide con il dito, poi trascina il singolo cursore celeste e osserva il numero. Chiudi il lettore e riaprilo alla slide lasciata.
6. Su un quaderno di prova, verifica l’aggiornamento dell’app, la scrittura con Apple Pencil, una registrazione lunga in standby e la sincronizzazione iCloud con un secondo iPad. [Procedura di prova iCloud](../release/CLOUDKIT_SCHEMA.md).

## Verifiche della 257

Il commit [`da99bf1`](https://github.com/sminikiller/NeuralNotes/commit/da99bf1236af527124d46c7d969b50ab2aba1257) ha superato [557 test Core, 306 nativi e 4 di interfaccia](https://github.com/sminikiller/NeuralNotes/actions/runs/49495764778). La build è firmata con iCloud abilitato. Apple ha confermato il caricamento senza errori o avvisi e la disponibilità per il gruppo interno. Il gruppo esterno `altri` non è associato a questa build.

## Modifiche successive in attesa di una nuova beta

Il commit `346f9f2` ha superato [560 test Core, 311 nativi, 5 di interfaccia e la compilazione Release](https://github.com/sminikiller/NeuralNotes/actions/runs/49504075801). Lo ZIP di Swift Playgrounds contiene 383 file verificati con CRC e confronto dei contenuti. La prova di avvio è riuscita sul simulatore iPad. I test su PDF denso controllano la resa dello sfondo e dell’inchiostro, mentre il ritardo percepito alla punta della Pencil richiede un confronto su iPad fisico.

## Verifiche della 255

Il commit `1f6305041fe48816c0bd308e7dfb6f0fabc8e06f` ha superato 556 test Core, 305 nativi e 6 UI. Il pacchetto Swift Playgrounds ha superato 60 controlli di avvio sul simulatore. L’archivio firmato usa il profilo iCloud di produzione. [Verifica della 255](https://github.com/sminikiller/NeuralNotes/actions/runs/49421401021) · [Controllo iCloud](https://github.com/sminikiller/NeuralNotes/actions/runs/49495075299).

Su iPad prova a scrivere subito dopo aver aperto un PDF denso, quindi evidenzia più righe e annulla. Confronta il risultato con una pagina vuota sullo stesso dispositivo. [Sequenza completa](COLLAUDO_FLUIDITA_EDITOR.md).

## Verifiche della 249

Sorgenti `d1d8dc24b5690c6586e0bc74b4e001c6a8faced3`. Test Core, 300 test nativi, un test UI sul pannello PDF, Release e Swift Playgrounds superati. Lo ZIP contiene 383 voci e il controllo CRC è riuscito. L’archivio TestFlight firmato include CloudKit. [Verifica della 249](https://github.com/sminikiller/NeuralNotes/actions/runs/47153537775).

### Verifiche storiche della 212

Sorgenti del rilascio `1ea79b123f0e58ff8bc992be2cdc1e16e1dcd8a7`. Passati 454 XCTest Core, 98 test Swift Testing, 291 test applicativi e il test UI della guida su iPad Pro 13″ (M5). La build Release nativa è riuscita. [Verifica Apple](https://github.com/sminikiller/NeuralNotes/actions/runs/44285553227).

Per Swift Playgrounds, lo ZIP generato dagli stessi sorgenti si compila in Debug con Xcode 26.6. Sono stati confrontati 379 file, con verifica CRC e SHA-256 `0f8a853bda3730a7e89a9464ad73cdde5e36b378990d0649afd09465ae9fe2ad`. [ZIP Playgrounds della guida](https://github.com/sminikiller/NeuralNotes/actions/runs/44285553227/artifacts/14418514315).
