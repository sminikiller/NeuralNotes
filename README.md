# NeuralNotes — Guida completa e beta TestFlight

NeuralNotes è un quaderno digitale per iPadOS 17 o successivo. Permette di scrivere con Apple Pencil, leggere documenti a fianco del foglio, registrare lezioni e organizzare il ripasso. Puoi consultare i [sorgenti della beta 270](https://github.com/sminikiller/NeuralNotes/tree/701e1ee0c9705c6f66c50bca2c10297269f744dd) oppure seguire lo sviluppo sul ramo [`codex/library-appearance-apple`](https://github.com/sminikiller/NeuralNotes/tree/codex/library-appearance-apple).

## Beta TestFlight

La build firmata **1.0.0 (270)** è disponibile dal **16 dicembre 2026** per il gruppo interno `io`. Su iPad apri **TestFlight → NeuralNotes → Aggiorna**. Il progetto e lo ZIP Swift Playgrounds usano la versione **0.33.2**. [Invio](https://github.com/sminikiller/NeuralNotes/actions/runs/49847278845) · [Disponibilità confermata da Apple](https://github.com/sminikiller/NeuralNotes/actions/runs/49853230558).

### PDF e PowerPoint affiancati nella beta 270

1. Nel quaderno tocca l’icona con i due riquadri. Dal nome del documento scegli un PDF importato oppure **Apri PDF o PowerPoint da File**. Puoi scrivere sul foglio mentre il documento rimane visibile a destra.
2. Tocca il contatore in alto nel lettore, digita il numero e premi **Vai**. Le frecce nel riquadro cambiano pagina o slide. La barra del quaderno resta indipendente. Chiudi il lettore con **×** e riaprilo per ritrovare la posizione salvata per quel quaderno.
3. Per prelevare un’immagine, tocca **Ritaglia** e trascina tra due angoli. Il ritaglio si ferma al bordo della pagina iniziale. Trovi l’immagine selezionata nella zona visibile del foglio, anche con lo zoom. Per citare un passaggio seleziona il testo e tocca **Inserisci testo**. La fonte indica la pagina o la slide.
4. Su un PDF importato nel quaderno scegli **Selezione → Evidenzia** o **Sottolinea**. Puoi annullare una selezione estesa su più pagine con un solo tocco. Le annotazioni rispettano i livelli visibili e la geometria della copia attiva. In una selezione con destinazioni bloccate l’intera operazione si ferma prima del salvataggio.
5. Con un PPTX supportato apri **⋯ → Mostra gli elementi delle animazioni** per alternare le viste statiche. La scelta resta associata all’ultimo documento del quaderno. La conversione locale accetta PPTX fino a 96 MB. Per i vecchi PPT e in caso di conversione non riuscita si apre l’anteprima di sistema, con funzioni diverse.

Le slide vengono elaborate a blocchi. La riapertura di una presentazione già preparata riutilizza la copia locale dopo un controllo. Il lettore evita di ricostruire tutte le annotazioni a ogni aggiornamento della barra. Quando usi il lazo, **Duplica** conserva il contenuto degli appunti e puoi continuare a modificare una selezione mista dopo il trasferimento. [Prove del lazo](https://github.com/sminikiller/NeuralNotes/actions/runs/49799428457).

La [verifica finale](https://github.com/sminikiller/NeuralNotes/actions/runs/49839003159) ha superato 464 test Core, 98 test Swift Testing, 347 test nativi e 3 prove di interfaccia su iPad simulato, oltre alla compilazione Release. Lo ZIP Playgrounds ha superato i controlli su tutti i 383 file e l’avvio su simulatore. Per misurare la fluidità durante la scrittura con Apple Pencil servono le [prove su iPad fisico](docs/COLLAUDO_FLUIDITA_EDITOR.md).

### Scrittura e libreria

Con **Evidenziatore → Parole** puoi recuperare una sottolineatura fatta mentre l’app legge una scansione. Tocca **Evidenzia** nel suggerimento in basso per applicarla. Se chiudi il suggerimento o cambi pagina, il quaderno resta invariato. Se il testo non viene riconosciuto, puoi passare a **Tratto libero**. Tieni premuto lo strumento per regolare l’intensità dal 10% al 100%. [867 test e Release](https://github.com/sminikiller/NeuralNotes/actions/runs/49495764778) · [Collaudo sull’iPad](docs/COLLAUDO_FLUIDITA_EDITOR.md).

**Novità della 265.** La [verifica dell’editor](https://github.com/sminikiller/NeuralNotes/actions/runs/49504075801) copre il ridisegno delle evidenziazioni, il primo tocco sopra un tratto colorato, le rotazioni di foto e testo, il trasferimento tra pagine e la ricerca con filtri nel quaderno. Puoi provare queste modifiche nella beta.

**Libreria.** In una cartella o nei Preferiti, **Riprendi da qui** mostra fino a cinque quaderni recenti della sezione. Dopo un’eliminazione, l’avviso in basso indica il titolo del quaderno. Puoi scegliere **Annulla eliminazione** oppure aprire il **Cestino** e toccare il quaderno da ripristinare. L’avviso scompare anche se lo ripristini da un’altra finestra. VoiceOver indica preferiti, quaderni in primo piano e tag. I comandi della libreria si adattano alle dimensioni di testo per l’accessibilità.

[Verifica del 15 dicembre 2026](https://github.com/sminikiller/NeuralNotes/actions/runs/49575762280) sul [codice verificato](https://github.com/sminikiller/NeuralNotes/tree/24ad5c977618d9b6662a9b6f296843a9f74af3c1) con Xcode 27. Sono passati 560 test Core, 328 nativi, 4 di interfaccia e la compilazione Release. Il pacchetto Playgrounds compilato con Xcode 26.6 ha superato la prova di avvio su simulatore iPad.

### Evidenziazione e ricerca nella beta 265

- **PDF e scansioni.** L’evidenziatore prepara una volta le posizioni delle parole e delle righe. Finché la punta resta sulla stessa parola, l’anteprima mantiene i rettangoli già calcolati. Con **Rettangolo → Aggancia alle righe del PDF**, evidenziare e annullare sulla scansione conserva le parole riconosciute.
- **Foto e livelli.** Aggiungere un’evidenziazione su una foto aggiorna la zona interessata sulle pagine a livello singolo. Quando riapri un quaderno durante il riconoscimento, la nuova finestra può completare la lettura anche in presenza di caselle bloccate.
- **Documento affiancato.** Nel PDF o nelle slide con testo ricercabile, scrivi almeno due caratteri. Premi **Cerca** sulla tastiera o tocca la freccia verso il basso per selezionare la prima occorrenza. La freccia verso l’alto parte dall’ultima. **200+** indica che puoi scorrere le prime 200 corrispondenze. Cambiando ricerca, una selezione fatta a mano rimane disponibile.

Nella [prima verifica](https://github.com/sminikiller/NeuralNotes/actions/runs/49621790405) il test su due ricerche da 200 e 201 occorrenze ha impiegato 21,47 secondi. Dopo aver raggruppato gli aggiornamenti di PDFKit, [lo stesso scenario sul simulatore](https://github.com/sminikiller/NeuralNotes/actions/runs/49630395178/job/152849771992) ha richiesto 1,23 secondi e due aggiornamenti per ricerca. I tempi riguardano il test completo. La fluidità alla punta della Pencil si misura separatamente con le [prove su iPad](docs/COLLAUDO_FLUIDITA_EDITOR.md).

Il 15 dicembre 2026 la [verifica nativa con Xcode 27](https://github.com/sminikiller/NeuralNotes/actions/runs/49630395178/job/152849771992) ha superato 561 test Core, 331 test nativi, 4 prove di interfaccia e la compilazione Release. Il controllo Playgrounds ha raggiunto il limite di tempo nella stessa esecuzione. Con gli stessi sorgenti e un limite di 45 minuti, [Playgrounds con Xcode 26.6](https://github.com/sminikiller/NeuralNotes/actions/runs/49646889632/job/152942753126) ha completato le compilazioni Release per dispositivo e simulatore e tutte le 60 osservazioni di avvio. Lo ZIP contiene 383 file verificati.

## Funzioni disponibili

| Area | Cosa puoi fare |
| --- | --- |
| Libreria e quaderni | Organizza per cartelle, cerca, usa preferiti e recenti e recupera dal cestino. Modifica copertina, simbolo, colore e carta anche dopo la creazione. Apri più quaderni e ritrova l’ultima pagina. |
| Scrittura e disegno | Usa Apple Pencil, penne e preset, evidenzia a mano o per parole riconosciute, cancella singoli tratti o oggetti e usa lo scarabocchio. Tieni la punta ferma per riconoscere linee e forme. Usa righello, goniometro, squadre, guide e livelli. |
| Testo e selezione | Scrivi con tastiera o Scribble. Formatta con stili, apice, pedice ed elenchi. Ridimensiona, ruota, copia, taglia, duplica o trasferisci tratti, testo, immagini e oggetti. Usa Annulla e Ripristina dalla barra rapida. |
| PDF e PowerPoint | Importa PDF annotabili o affianca PDF e presentazioni agli appunti. Cerca il testo, salta a una pagina o slide e riprendi dal punto di lettura. Inserisci un ritaglio o una citazione con la fonte. Le slide PowerPoint supportate vengono preparate localmente per la lettura. |
| Foto e scansioni | Scatta o importa, rileva i bordi, raddrizza con quattro maniglie, ruota, migliora e ritaglia nello stesso pannello. Riapri e modifica la foto nella pagina conservando l’originale. |
| Studio e ricerca | Crea mappe con collegamenti, schemi, elenchi, post-it e capitoli. Copri e scopri risposte con lo scotch. Cerca negli appunti, nei PDF, nell’OCR e nelle trascrizioni. Ripassa con flashcard e quiz. |
| Audio | Registra o importa audio da File. Collega i tratti alla registrazione, trascrivi, correggi ed esporta testo e audio. Sul ramo di sviluppo puoi cercare in Recenti, Archivio e Cestino per titolo, segnalibro o frase trascritta e ascoltare dal primo punto trovato. La trascrizione sul dispositivo dipende dal supporto della lingua. |
| Backup e servizi | Esporta PDF o un backup nativo e reimporta una copia. Nella beta firmata puoi accedere con Apple e sincronizzare quaderni chiusi con iCloud. Cartelle e cestino restano locali. La Lente offre funzioni offline e motori online configurabili. L’AI gestita richiede un servizio di produzione verificato. |

[Cronologia delle versioni](#cronologia-delle-versioni) · [Assistenza](SUPPORT.md) · [Preparazione App Store](release/APP_STORE_IT.md) · [Stato della produzione](release/DELIVERY.md).

## Guida completa

Apri **Libreria → Guida completa** o, nel quaderno, **⋯ → Guida completa**. Gli **84 tutorial e 124 esercizi** coprono strumenti, gesti Apple Pencil, scorciatoie da tastiera, ritagli PDF, studio, audio, IA e protezione dei quaderni.

Cerca una funzione, segui i passaggi e prova l’esercizio su un quaderno di test. **Riprendi il tutorial** riapre l’ultima lezione. Spunta **Esito verificato** dopo aver confrontato il risultato e segna la lezione come completata. Le spunte sono salvate sul dispositivo. [Leggi il manuale](docs/GUIDA_FUNZIONI.md) · [Note di rilascio e prove suggerite](docs/DELIVERY_TESTFLIGHT_GUIDA.md).

## Cronologia delle versioni

### Build TestFlight della versione sorgente 0.33.2

| Build | Progressi della consegna | Evidenza Apple |
| --- | --- | --- |
| 270 | Lettura affiancata indipendente, salto a pagina o slide, ritagli e citazioni, evidenziazione multipagina, livelli, anteprime PPTX e lazo misto. | [Disponibilità](https://github.com/sminikiller/NeuralNotes/actions/runs/49853230558) |
| 265 | Ridisegno mirato sulle foto, anteprima dell’evidenziatore sui PDF, ricerca nel documento affiancato, rotazione di gruppi, Preferiti e ripristino dal Cestino. | [Disponibilità](https://github.com/sminikiller/NeuralNotes/actions/runs/49745927100) |
| 257 | Recupero della sottolineatura dopo il riconoscimento del testo, aggancio alle righe dei PDF e controlli dell’evidenziatore per modalità. | [Disponibilità](https://github.com/sminikiller/NeuralNotes/actions/runs/49553137859) |
| 255 | Scrittura su PDF e immagini, intensità dell’evidenziatore, anteprime del lazo e miniature. | [Disponibilità](https://github.com/sminikiller/NeuralNotes/actions/runs/49495390250) |
| 249 | Un cursore verticale per PowerPoint, movimento continuo e numero slide durante il trascinamento. | [Disponibilità](https://github.com/sminikiller/NeuralNotes/actions/runs/47169317816) |
| 246 | Conversione locale delle slide con DeckCraft, controllo degli elementi animati, separazione dell’inchiostro tra pagine e preparazione aggiornata dei PDF delle presentazioni. | [Disponibilità](https://github.com/sminikiller/NeuralNotes/actions/runs/47103799140) |
| 243 | Navigazione slide, ritaglio foto dopo il raddrizzamento, mirino sulle maniglie e comandi rapidi per immagine selezionata. | [Disponibilità](https://github.com/sminikiller/NeuralNotes/actions/runs/46757676141) |
| 240 | Anteprima della selezione di grafia leggibile sulla carta anche in modalità scura durante la trasformazione. | [Disponibilità](https://github.com/sminikiller/NeuralNotes/actions/runs/46086047355) |
| 238 | Selezioni multiple con due maniglie ai lati e presa separata per ruotare. | [Disponibilità](https://github.com/sminikiller/NeuralNotes/actions/runs/46074184509) |
| 234 | Lettura di PowerPoint tramite il lettore PDF, ripresa della posizione, operazioni sulla grafia selezionata e accesso Apple separato dal servizio AI. | [Disponibilità](https://github.com/sminikiller/NeuralNotes/actions/runs/46050321099) |
| 229 | Primo lettore PowerPoint affiancato, maniglie per il testo, comandi contestuali e identità Apple per i servizi. | [Disponibilità](https://github.com/sminikiller/NeuralNotes/actions/runs/45827721383) |
| 227 | Trascinamento e deposito di selezioni sulle miniature di altre pagine, aggiornamenti ridotti durante lo scorrimento verticale e firma CloudKit. | [Disponibilità](https://github.com/sminikiller/NeuralNotes/actions/runs/45815349138) |
| 223 | Libreria riorganizzata, modifica di icone, copertina e fogli, selezione mantenuta dopo Incolla e passaggi più stabili tra pagine. | [Disponibilità](https://github.com/sminikiller/NeuralNotes/actions/runs/45458724393) |
| 217 | Ripresa del PDF affiancato, taglio e duplicazione del testo, retta trattenuta con angolo fisso e meno ridisegni vicino alle immagini. | [Disponibilità](https://github.com/sminikiller/NeuralNotes/actions/runs/45250897079) |
| 212 | Guida con 84 tutorial cercabili e 122 esercizi interattivi. | [Disponibilità](https://github.com/sminikiller/NeuralNotes/actions/runs/44292223832) |
| 210 | Editor fino ai bordi e barra delle pagine riposizionata più in basso. | [Consegna 0.33.2](docs/DELIVERY_0_33_2.md) |

### Consegne dalla 0.25 alla 0.33.1

| Versione | Funzioni introdotte | Dettagli |
| --- | --- | --- |
| 0.33.1 | Toolbar compatta, allineamento di Annulla/Ripristina e REC, accesso più visibile agli strumenti Studio. | [0.33.1](docs/DELIVERY_0_33_1.md) |
| 0.33 | Mappe e collegamenti, elenchi, scotch, ripasso, post-it e capitoli. | [0.33](docs/DELIVERY_0_33.md) |
| 0.32 | Anteprime durante lo sfoglio, ritaglio PDF affiancato, resa dei PDF pesanti e preparazione del primo tratto. | [0.32](docs/DELIVERY_0_32.md) |
| 0.31 | Rifinitura e allineamento della grafia selezionata, con anteprima e Annulla. | [0.31](docs/DELIVERY_0_31.md) |
| 0.30 | Livelli per pagina, ordine, visibilità, blocco, opacità, unione ed export. | [0.30](docs/DELIVERY_0_30.md) |
| 0.29 | Formattazione avanzata, palette, evidenziatore rettangolare, finestra di scrittura ingrandita e riproduzione dei tratti. | [0.29](docs/DELIVERY_0_29.md) |
| 0.28.2 | Cache per le aree visibili dei PDF, scorrimento e disegno indipendenti dallo sfondo. | [0.28.2](docs/DELIVERY_0_28_2.md) |
| 0.28.1 | Lazo misto, stile completo degli oggetti, righello e squadre, riconoscimento figure, evidenziatore per parole e pagina nuova. | [0.28.1](docs/DELIVERY_0_28_1.md) |
| 0.28 | Copia e trasferimento tra pagine, PNG trasparente della selezione, gomma oggetti e goniometro. | [0.28](docs/DELIVERY_0_28.md) |
| 0.27 | Collegamenti tra oggetti, diagrammi e scrittura assistita. | [0.27](docs/DELIVERY_0_27.md) |
| 0.26 | Aggancio a griglia e oggetti, guide di allineamento e spaziatura. | [0.26](docs/DELIVERY_0_26.md) |
| 0.25 | Crediti, informazioni, licenze e strumenti per la geometria. | [0.25](docs/DELIVERY_0_25.md) |

## Note storiche delle versioni precedenti

Queste note conservano le funzioni e gli esiti al momento di ciascuna consegna. Per lo stato attuale usa la cronologia TestFlight sopra.

### 0.24.1 — preparazione delivery e TestFlight

**0.24.1/build 52:** pipeline Xcode 26.6 e archivio Store 1.0.0/build 114 verificati senza firma; privacy e assistenza nell’app, manifest con le motivazioni delle API effettivamente usate e controlli per firma/upload. [Consegna e prove](docs/DELIVERY_0_24_1.md), [percorso operativo](release/DELIVERY.md), [metadati Store](release/APP_STORE_IT.md).

[Verifica finale](https://github.com/sminikiller/NeuralNotes/actions/runs/40209152163) PASS: 104 test nativi e tre UI, Core/FSRS, Release e ZIP compilato e avviato. [Compatibilità Swift 5.10](https://github.com/sminikiller/NeuralNotes/actions/runs/40209156663) PASS sullo stesso contenuto. [Archivio SDK 26.5](https://github.com/sminikiller/NeuralNotes/actions/runs/40209182333) PASS, **senza firma e senza upload**. Backend pubblico, provider/SMTP live e prove fisiche restano aperti; la build non è su TestFlight.

**0.24.0/build 51 — foto e centro sincronizzazione:** correzione prospettica non distruttiva con rilevamento bordi, quattro angoli, rotazione, miglioramento e ritaglio condivisi da editor, PDF e Lente; centro account/servizi unico, backup alla chiusura con coda persistente e Wi-Fi facoltativo, badge della libreria e versioni cloud scaricabili come copie indipendenti. [Dettagli, verifiche e limiti](docs/DELIVERY_0_24_0.md). I servizi pubblici e iCloud firmato richiedono ancora l’attivazione descritta nella guida: le nuove schermate non pubblicano automaticamente il backend.

[Verifica completa](https://github.com/sminikiller/NeuralNotes/actions/runs/40111820267) PASS (tutti i 29 test UI, backend con Storage reale e aggiornamento senza eliminare il quaderno di prova). [Seguito finale](https://github.com/sminikiller/NeuralNotes/actions/runs/40148822439) PASS su 104 test nativi e tre UI, Release e ZIP effettivamente avviato; [Swift 5.10 / Xcode 15.4](https://github.com/sminikiller/NeuralNotes/actions/runs/40148826004) PASS sullo stesso contenuto del pacchetto finale.

**0.23.0/build 50 — Annulla, account e guida:** ripristino della pagina corrente in memoria senza attendere il disco; sincronizzazione account dei quaderni chiusi con checkpoint, ripresa e conflitti; 45 tutorial ricercabili con progressi salvati. Il controllo automatico trasferisce solo quaderni già associati all’account; il comando esplicito aggiunge quelli nuovi. [Consegna, hash e verifiche](docs/DELIVERY_0_23_0.md), [guida completa](docs/GUIDA_FUNZIONI.md). Backend pubblico, SMTP/provider live e iCloud firmato restano da attivare: il codice predisposto e i test locali non sono un servizio online già pubblicato.

**0.22.0/build 49 — navigazione compatta:** cursore delle pagine con numero ingrandito durante il trascinamento, salto numerico, messaggi temporanei e stato raccolto in un'icona. I quaderni aperti si scelgono dal titolo, senza una riga dedicata alle schede. [Verifica finale Apple](https://github.com/sminikiller/NeuralNotes/actions/runs/40047775770) PASS: 268 Core, 98 FSRS, 93 test nativi, cinque UI, Release e ZIP reale compilato e avviato. Anche [Swift 5.10 / Xcode 15.4](https://github.com/sminikiller/NeuralNotes/actions/runs/40047781343) PASS sulla revisione finale. [Consegna, schermate, esiti completi e limiti](docs/DELIVERY_0_22_0.md).

**0.21.3/build 48:** compatibilità Swift 5.10 per callback audio, selezione PDF e sintesi locale. La verifica del pacchetto con il compilatore precedente è inclusa anche nella consegna successiva. [Compatibilità della 0.22](https://github.com/sminikiller/NeuralNotes/actions/runs/40047781343).

**0.21.2/build 47 — scarabocchio per tratti:** elimina per intero tutti i tratti attraversati, rispettando il percorso effettivo dello scarabocchio e le zone già cancellate. Conservati gomma parziale e Annulla/Ripristina. [Verifica Apple](https://github.com/sminikiller/NeuralNotes/actions/runs/40004819461) PASS: 265 Core, 98 FSRS, 76 test dell'editor, cinque UI, Release e ZIP App Playground. [Consegna e limiti](docs/DELIVERY_0_21_2.md).

**0.21.1/build 46 — Annulla e nuova scrittura:** chiusura del tratto PencilKit in arrivo prima di scegliere la voce della cronologia, sostituzione del disegno senza disattivare il responder nativo e protezione dai nuovi tocchi durante il ripristino. Aggiunte quattro regressioni native e una prova UI che confronta i pixel dei tratti annullati e nuovi. Verificati 265 Core, 98 FSRS e tutti i 73 test nativi dell’editor; [seguito UI](https://github.com/sminikiller/NeuralNotes/actions/runs/40001794761) PASS per tutte le cinque prove, con identità dei sorgenti dell’app imposta dalla CI. Release e ZIP App Playground compilati realmente nella verifica precedente sugli stessi sorgenti. [Dettagli e limiti](docs/DELIVERY_0_21_1.md).

**0.21.0/build 45 — account, affidabilità e test:** reset dei livelli al cambio pagina, code cloud isolate per account, profilo/esportazione/cancellazione account e condivisione esplicita delle trascrizioni. [Verifica finale Apple](https://github.com/sminikiller/NeuralNotes/actions/runs/39982456433) PASS: 265 Core, 98 FSRS, 26 test di affidabilità, quattro UI audio, Release e ZIP App Playground compilato. Le altre classi native/UI sono state eseguite nella suite completa precedente; i percorsi corretti sono stati riprovati. Auth email/database/Storage reali locali e aggiornamento del binario conservando il quaderno di controllo passati. Servizi pubblici e prove fisiche iPad ancora aperti. [Stato, hash e limiti](docs/DELIVERY_0_21_0.md).

**0.20.8/build 44 — ZIP App Playground compilato:** riprodotto il mancato AppIcon generato delle 0.20.6/0.20.7; ripristinata l'icona personalizzata nel catalogo alla radice. Semplificate tre espressioni misurate come lente dal compilatore. La [run 39942124235](https://github.com/sminikiller/NeuralNotes/actions/runs/39942124235) estrae e compila lo ZIP con il suo manifest AppleProductTypes: PASS per simulatore iOS arm64/x86_64. Consegnato l'archivio esatto della CI. Restano prova fisica su iPad e sei fallimenti della suite funzionale separata. [Evidenze e limiti](docs/FIXES_0_20_8.md).

**0.20.7/build 43 — pacchetto dopo la prima verifica Apple:** include la correzione dei percorsi della libreria su Darwin e i controlli di annullamento dei backup del commit `5efb2b3`. Su GitHub la build Xcode Release è riuscita e i 260 test Core macOS più 98 FSRS sono passati. Restano un fallimento nei test nativi delle forme e cinque nei test UI; Playgrounds su iPad non è ancora verificato. Da quel commit questa consegna cambia soltanto versione, documentazione e nomi degli archivi. [Risultati e limiti](docs/DELIVERY_0_20_7.md).

**0.20.6/build 42 — errore AppIcon in Playgrounds:** la foto identifica un errore del compilatore degli asset, non dimostra un timeout SwiftUI. Nel pacchetto iPad l'icona è ora il libro generato da Playgrounds, senza richiedere l'asset `AppIcon`. Catalogo alla radice del target e risorse dichiarate singolarmente; il progetto Xcode conserva l'icona personalizzata. Verifiche locali del pacchetto passate, compilazione Apple ancora da confermare. [Correzione e limiti](docs/FIXES_0_20_6.md).

**0.20.5/build 41 — build della Lente:** divise le espressioni SwiftUI del pannello e delle azioni in parti indipendenti, per contenere il rischio di timeout del compilatore. La causa del nuovo blocco segnalato sull'iPad non è accertata senza il messaggio di Playgrounds; questa non è una build SDK verificata. [Intervento ed evidenze](docs/BUILD_0_20_5.md).

**0.20.4/build 40 — Lente temporanea e note facoltative:** selezione evidenziata, ritorno allo strumento precedente, poi Spiega/Chiedi/Cerca/Copia. Risposte in anteprima con Inserisci o Scarta, senza note automatiche; Nuova selezione per riattivare la Lente. Icone più piccole con area di tocco separata. [Flusso e verifiche](docs/WORKFLOW_0_20_4.md).

**0.20.3/build 39 — errore reale di compilazione della Lente:** rinominata la proprietà `hidden` che collide con UIKit e corretto l'avviso della ricerca. Aggiunta una protezione mirata al controllo AST. La 0.20.2 mostrata sull'iPad non compilava; la nuova patch è verificata sintatticamente, senza build Apple. [Correzione e limiti](docs/FIXES_0_20_3.md).

**0.20.2/build 38 — parole, ricerca PDF e note formattate:** integrato il lavoro non salvato di Claude e completato l'editor RTF delle note. Lente con parole intere, lazo/area, barra sulla selezione e cache; ricerca del livello digitale dei PDF grandi con avanzamento e ripresa; trascinamento di singoli oggetti tramite anteprima limitata. Elenchi, grassetti e paragrafi nel pannello e nella nota. [Comandi, verifiche e limiti](docs/DELIVERY_0_20_2.md).


Editor SwiftUI/UIKit e PencilKit, libreria SwiftData, PDFKit/Core Graphics, AVFoundation, Vision e Apple Speech. iPadOS 17 minimo. FSRS-6 è incluso con licenza MIT; le altre funzioni dell’app usano i framework di sistema. Pacchetto App Playground per iPad 10 / iPadOS 18.7.8 e progetto Xcode con test.

**0.20.1/build 37 — Lente AI più comoda e note collegate:** la conversazione della Lente si apre in un pannello a destra (o in una finestra mobile da trascinare), mai sopra la pagina; la barra della Lente sta sotto la barra degli strumenti; foto ritagliata prima di chiedere; domande successive sulla stessa selezione. Le note della Lente sono collegate al testo che spiegano, si spostano trascinandole, si riducono a 💡 e si riaprono con un tocco, si modificano e hanno un elenco con salto alla pagina. [Consegna e verifiche](docs/DELIVERY_0_20_1.md).

**0.20.0/build 36 — funzioni AI complete, account e cloud:** scheda, quiz e flashcard anche con chiave personale (OpenAI, Claude, Gemini, DeepSeek) e ricerca web con OpenAI; Lente con inserimento accanto alla selezione e flashcard sensate; flashcard generate, Interrogami e valutazione Difficile; sbobina AI a capitoli riprendibile; piano e consumi dell'account; backup nel cloud NeuralNotes con coda e conflitti. Core e backend verificati su Linux e con servizi locali reali; compilazione Apple e servizi ospitati non ancora provati. [Consegna, verifiche e attivazione](docs/DELIVERY_0_20_0.md).

**0.19.0/build 35 — PDF grandi e account:** import locale fino a 1 GiB e 5.000 pagine con copia/hash in blocchi, testo dei PDF grandi su richiesta e correzione del caricamento delle pagine appena create/importate. Auth/email/database reali verificati in locale; DeepSeek simulato nel test, servizi pubblici non attivati. Blueprint hosting e collegamento app predisposti. [Consegna e limiti](docs/DELIVERY_0_19_0.md), [attivazione](backend/ACTIVATION.md).

**0.18.0/build 34 — primo lotto AI gestita:** accesso email con codice, sessione rinnovabile nel portachiavi, consenso/cache per account e collegamento delle azioni della Lente al gateway. Spiegazione automatica dopo un gesto Lente esplicito con account e consenso attivi. Nessun servizio pubblicato o AI remota già attiva; schermate native e Keychain reale non ancora provati con Apple. [Implementazione, test e attivazione](docs/AI_MANAGED_0_18_0.md). Include la correzione della linea della 0.17.2 e la barra compatta 0.17.1.

**0.17.2/build 33:** riconoscimento della retta trattenuta con tolleranza limitata a una piccola sbavatura iniziale; la linea corretta usa la stessa geometria in anteprima e nell’inchiostro salvato. Pieghe centrali/finali e scarabocchi restano esclusi. [Correzione e test](docs/FIXES_0_17_2.md).

**0.17.1/build 32:** corregge la regressione del layout mostrata sull’iPad nella 0.17.0: la barra delle pagine con LazyHStack occupava altezza senza limite e comprimeva il foglio. Altezza ora vincolata a 56 punti, mantenendo pulsanti da almeno 44 e creazione lazy. Predisposto test UI delle dimensioni in verticale/orizzontale, non eseguito con Apple. [Patch e verifiche](docs/FIXES_0_17_1.md).

**0.17.0/build 31:** corretta la conferma di eliminazione delle pagine, ripristino esplicito, righello più largo e ridimensionabile con due dita, ritaglio foto con presentazione legata ai dati, testo sul foglio senza autofocus della tastiera o reset dello zoom per la sola variazione di altezza. [Consegna e limiti](docs/DELIVERY_0_17_0.md). Backend locale ampliato con DeepSeek, account verificati, quote atomiche, community e revisioni cloud; servizi online e schermate account/community non attivati. [Piano completo e costi](docs/AI_COMMUNITY_PLAN_0_17.md), [configurazione server](backend/ENVIRONMENT.md).

**0.16.0/build 30:** eliminate le scansioni ripetute delle pagine all’apertura e al cambio foglio. Manutenzione dopo inattività, cancellabile durante l’uso; il flush pulito e la chiusura non lanciano backup. Recupero audio senza player sul thread UI, tre anteprime vicine limitate e tempi di apertura visibili in Spazio e recupero. [Analisi, benchmark 6/12/300 pagine e limiti](docs/PERFORMANCE_0_16_0.md). Non è una garanzia di apertura entro un secondo sull’iPad.

**0.15.2/build 29:** completa la correzione del righello con l’override di gestureRecognizerShouldBegin ereditato da UIView. La foto successiva prova il fallimento della 0.15.1; la patch corrente non è ancora compilata con Apple. [Dettagli](docs/FIXES_0_15_2.md).

**0.15.1/build 28:** corregge il conflitto Objective-C `move:` del righello mostrato sull’iPad. Azioni dedicate per spostamento e rotazione, senza override del metodo UIKit. [Patch e limiti della verifica](docs/FIXES_0_15_1.md). Compilazione Apple della patch non ancora eseguita.

**0.15.0/build 27:** recupero dei pacchetti locali senza indice e import da cartella; lettura File coordinata, ordine stabile e confronto dei percorsi nei backup. Cestino pagine con selezione multipla e trasferimento nativo, mini toolbar fino a cinque strumenti, righello vincolante, cache dei ritagli e testo direttamente sul foglio. [Comandi, recupero e limiti](docs/DELIVERY_0_15_0.md).

**0.14.1/build 26:** corregge i due errori reali di compilazione del PDF mostrati sull’iPad: conformità del delegato già ereditata da PDFView e metodo ridichiarato senza override. Il filtro Pencil è ora sul solo riconoscitore della Lente, lasciando intatti i delegati nativi. [Correzione e limiti della verifica](docs/FIXES_0_14_1.md). La compilazione Apple della patch resta da confermare.

**0.14.0/build 25:** eliminazione visibile delle pagine, mini toolbar personalizzabile, popup verso l’interno, stili e colori RTF, forme precise, salti audio ±15 s. Import PDF/foto preparati fuori dal thread UI; PDF esterno affiancato con estratti e ricerca del termine senza import. Compressione PCM → AAC mono 64 kbps dopo la registrazione, transazione riprendibile, limiti di spazio per i backup e comando per le vecchie lezioni. [Comandi, test e pacchetti](docs/DELIVERY_0_14_0.md), [piano AI e dipendenze](docs/AI_FUNCTIONAL_PLAN.md).

**Verifiche di quel periodo:** 260 XCTest Core (258 passati, due skip Darwin) e 98 FSRS passati su Swift Linux. Backend e account verificati in locale con modello simulato. Le build Apple sono riprese nelle consegne successive.

**0.12.2:** correzioni in `SelectionCommands`, `LibraryView` e `PencilControls`, con espressioni SwiftUI più semplici e controlli mirati nei `catch`. [Correzione 0.12.2](docs/FIXES_0_12_2.md).

**0.12.1:** correzione di compilazione per il tipo CoreGraphics usato nel rendering. [Correzione 0.12.1](docs/FIXES_0_12_1.md).

**Sviluppo successivo alla 0.9.1:** correzioni di testo Pencil, gomma selettiva, foto e import PDF, nuovi strumenti, sezioni/sottosezioni, collegamenti e fonti, statistiche di ripasso, glossario e schede di definizione strutturate. [Avanzamento completo del piano](docs/CLAUDE_PLAN_AUDIT.md), [verifiche e limiti attuali](docs/ROADMAP_VALIDATION.md). La CI Apple più recente non è partita per il blocco di fatturazione GitHub; le ultime schermate non sono ancora compilate con l’SDK Apple. I test locali del Core sono eseguibili anche tramite Docker/Swift ufficiale, senza sostituire le prove UIKit o sull’iPad.

**0.12.0:** archivio e cestino delle lezioni, ricerca per nome, export audio e trascrizione con timestamp. Lente sul testo selezionato o sottolineato e ricerca web facoltativa. [Consegna 0.12.0](docs/DELIVERY_0_12_0.md).

**0.11.0:** trasferimento tra pagine, taglio protetto, risultati di ricerca evidenziati sul foglio, laser temporaneo, quiz e modalità esame. [Consegna 0.11.0](docs/DELIVERY_0_11_0.md).

**0.10.0:** pressioni prolungate sugli strumenti, sezioni e sottosezioni, collegamenti in entrata, estratti PDF con fonte, glossario e ripasso. [Consegna 0.10.0](docs/DELIVERY_0_10_0.md).

**Nuove funzioni:** PDF e testo più nitidi allo zoom, backup automatici con versioni, penne/preset e gomma selettiva, selezione trasformabile, testo formattato, scanner, PDF affiancato, ricerca globale e Lente AI. [Funzioni, accesso ai comandi e limiti della 0.9](docs/STUDY_WORKSPACE_0_9.md). iCloud è predisposto con il Team ID fornito; firma e attivazione del contenitore restano da completare. Il backend AI richiede hosting HTTPS e configurazione.

**0.9.1 — trascrizione delle registrazioni lunghe:** ogni blocco viene letto direttamente dalla registrazione, senza conversione; il silenzio iniziale non ferma più il lavoro; un blocco che fallisce viene saltato e riprovato con Riprendi; parole salvate in frasi brevi; schermo acceso durante la trascrizione; "Prova il primo blocco" e registro diagnostico. [Prova sull'iPad](docs/TESTING_0_9_1.md).

**Stato della consegna:** [CI Apple superata per la 0.9.1](https://github.com/sminikiller/NeuralNotes/actions/runs/39472735749): 91 test core macOS, 164 unit/integrazione iPad (2 esclusioni del simulatore) e 16 UI test; build Release senza firma riuscita; 12 test backend. [Esiti e limiti](docs/VALIDATION.md). Apple Speech reale, Pencil fisica e runner Swift Playground restano da provare sull'iPad.

## Aprire sul solo iPad

Per usare NeuralNotes come app, installa la 270 da TestFlight. Per aprire il progetto in Swift Playgrounds, genera lo ZIP con `python tools/package_ipad.py` oppure scarica l’[archivio Playgrounds dei sorgenti della beta 270](https://github.com/sminikiller/NeuralNotes/actions/runs/49839003159). Decomprimi **NeuralNotes-iPad-0.33.2.zip** in una cartella separata e apri **NeuralNotes.swiftpm**.

Il nuovo Playground può avere un container diverso: non elimina né aggiorna automaticamente i quaderni del precedente. Esporta dalla vecchia versione e importa dalla sidebar un `.nnbackup` o una cartella `.nnbook`. Per cercare i pacchetti in una cartella usa Recupero quaderni → Importa quaderni da una cartella. Non selezionare il progetto `.swiftpm` nell’importatore di quaderni. Conserva l’originale finché la copia non è riaperta e controllata. Questo pacchetto non è un IPA firmato.

## Correzioni 0.8.2

Scarabocchio lungo la traccia reale, forme riconosciute confermate fino al sollevamento, riapertura sull’ultima pagina modificata e copertina opzionale con anteprima della stessa pagina. [Comportamento e prova iPad](docs/FIXES_0_8_2.md).

## Consolidamento 0.8.1

Corretto il type-check troppo lento di HeldShapeRecognition segnalato sull’iPad, dividendo le formule in passaggi Double espliciti. Salvataggio dell’inchiostro indipendente dagli errori delle impostazioni, modifiche arrivate durante IO salvate prima del cambio pagina, protezione dei tratti attivi e recupero esplicito del catalogo precedente anche dall’editor, conservando originali/media e sessioni in memoria. Fine sopra la tastiera, ripristino persistente della sessione e trasferimento nativo del file della trascrizione. Ambiente SDK/compilatore visibile nella Verifica e workflow Apple attivo. [Prove e limiti](docs/CONSOLIDATION_0_8_1.md).

## Workspace e strumenti 0.8

Toolbar flottante nei quattro lati, workspace indipendenti salvati per quaderno e backup, preferiti riordinabili, tre colori e spessori recenti per strumento, mini toolbar espandibile in focus e indicatore REC/durata. Menu Azioni organizzato per attività. Libreria con recenti ad accesso diretto, copertine a colori/motivi/simboli o foto. Forme trascinate dal punto iniziale a quello finale, righello PencilKit e riconoscimento conservativo di linea/cerchio/rettangolo con pressione prolungata. [Comportamento, prove e limiti](docs/TESTING_0_8.md).

## Doppio tocco per lo zoom 0.7.1

Il doppio tocco/doppio clic alterna foglio intero centrato e foglio a tutta larghezza, senza margini laterali. Da uno zoom manuale torna al foglio intero. Il pulsante Pagina intera mantiene la propria funzione. Aggiornati il controllo geometrico incorporato e il test UI; aggiunte due regressioni di integrazione. [Prova sul dispositivo](docs/FIXES_0_7_1.md).

## Scorrimento continuo e voltata a libro 0.7

Il verticale ora mostra fogli consecutivi con distacco di 12 punti del documento e decelerazione continua nel PKCanvasView principale. Il cambio della pagina attiva mantiene la posizione del documento, senza ricreare il contenitore esterno della 0.6. Prefetch delle pagine vicine e protezione del primo contatto se una pagina non è pronta. L’orizzontale usa una voltata curl nei due sensi; Riduci movimento usa una dissolvenza. [Comportamento e prove](docs/TESTING_0_7.md). Le sei regressioni sono incluse nella suite Apple.

## Correzione layout e Pencil 0.6.1

Rimosso il secondo contenitore scorrevole introdotto nella 0.6. Il canvas principale occupa tutta l’area dell’editor e resta lo stesso nelle tre modalità. Pagina singola torna predefinita; sfoglio verticale e orizzontale usano solo le dita. Pan/pinch escludono Pencil e lo sfoglio è bloccato durante un tratto. Il precedente flusso verticale con anteprime impilate è sostituito dallo sfoglio nel canvas. [Dettagli, regressioni e prova iPad](docs/FIXES_0_6_1.md).

## Funzioni della 0.6

- Navigazione scelta per quaderno. Nella 0.6.1 il layout verticale della 0.6 viene sostituito: tutte le modalità mantengono il canvas principale, senza selezione automatica delle anteprime.
- Doppio tocco integrato con i gesti PencilKit e comando esplicito Pagina intera. Con disegno tramite dito, doppio tocco/sfoglio a due dita.
- Scarabocchio valutato dopo la consegna del disegno, con passaggi verticali e giri continui per annerire. Cancellazione locale con undo; riconoscimento euristico.
- Testo con Pencil: campo UITextView direttamente sul foglio per scrittura e gesti Scribble disponibili in iPadOS, oltre alla tastiera.
- Visualizza trascrizione apre un lettore completo. Checkpoint recuperati se la proiezione è vuota; risultati senza parole segnalati e ripetibili; rinomina con chunk vuoti conserva il testo.

[Prove, comportamento e limiti della 0.6](docs/TESTING_0_6.md). Le regressioni della 0.6 sono incluse nella suite Apple corrente.

## Correzioni 0.5.1

Registrazione senza pausa automatica passando in background, modalità audio dichiarata anche per il blocco schermo e controllo del recorder al ritorno. Il supporto effettivo del runner va verificato. Doppio tocco per pagina intera; scarabocchio più sensibile con cancellazione locale dell’inchiostro e delle parole digitate; pulsanti Audio indipendenti. [Dettagli e prove](docs/FIXES_0_5_1.md).

## Novità 0.5

- **Import PDF dalla libreria:** Importa PDF o quaderno riconosce i PDF e crea direttamente un quaderno annotabile col nome del file. Il percorso PDF è separato dal backup, con errori specifici e rollback del solo nuovo quaderno se fallisce. Originale conservato.
- **Carta e tipo quaderno:** alla creazione scegli carta libera/rigata/quadrettata/puntinata, sei colori, passo, margine, formato Classico/A4/Letter/Quadrato e orientamento. Icona foglio nell’editor per la pagina corrente e/o il modello delle pagine future. Cambio formato con contenuti ridimensionati e undo. Le pagine PDF mantengono il loro originale.
- **Focus completo:** nasconde toolbar, schede, navigazione e stato; mantiene lo strumento corrente. Pulsante flottante in alto a destra trascinabile, con posizione della scena e ritorno animato agli strumenti. Punto rosso se il microfono registra.
- **Avanzamento con trascinamento:** a pagina intera, trascina molto oltre il fondo per passare alla successiva o crearla se sei all’ultima. L’aggiunta è annullabile. Disattivabile in Carta e gesti rapidi.
- **Scarabocchio configurabile:** uno zig-zag ripetuto cancella parole digitate e inchiostro nella zona attraversata, con undo. Nella 0.5.1 è attivo inizialmente salvo preferenze già salvate; Carta e gesti rapidi permette di disattivarlo. La grafia viene cancellata geometricamente. Immagini e forme restano intatte.
- **Trascrizioni:** continua a usare Apple Speech on-device, ora con blocchi di 45 s, checkpoint persistenti, avanzamento, pausa/ripresa e un retry del blocco fallito. Chiudere il pannello per scrivere non cancella il lavoro; uscita dal quaderno/background lo sospendono. L’utente ha riferito che il riconoscimento precedente ora sembra funzionare: la qualità della nuova versione richiede comunque prova.
- **Nomi e correzioni:** Audio → Rinomina / correggi cambia titolo e testo per minuto senza toccare il CAF. Le correzioni sono conservate separatamente e protette durante una successiva ripresa. Esporta testo produce un .txt con riferimenti [hh:mm:ss] circa ogni minuto, marcato parziale quando necessario.

La suite storica della 0.5 conteneva **151 metodi XCTest** e **26 controlli incorporati**. Gli esiti della CI Apple sono in [VALIDATION.md](docs/VALIDATION.md). [Prove e limiti 0.5](docs/TESTING_0_5.md).

## Novità 0.4

- Toolbar con icone dirette per strumenti, undo/redo, testo, Foto, fotocamera e forme; palette richiudibile, colori/spessori rapidi, modalità concentrazione.
- Foto scattate o importate: anteprima, ritaglio libero/quadrato, rotazione di 90°, ridimensionamento. Il ritaglio è reversibile e conserva l’asset normalizzato.
- Cerchio/ellisse, rettangolo, linea e freccia; colore, spessore e geometria modificabili. Pannello oggetti aperto sulla selezione.
- Selezione multipla o a rettangolo di testi, immagini, forme e tratti. Spostamento di gruppi misti, copia/incolla interno anche tra quaderni, duplicazione ed eliminazione.
- Cronologia dell’editor per inchiostro, oggetti e pagine, incluso ordine/importazione/ripristino. Fino a 60 azioni e 48 MB stimati, nella sessione corrente. L’azione non viene consumata se il salvataggio fallisce.
- Ripristino di schede e quaderno selezionato tramite SceneStorage; ultima pagina per documento. Fino a sei schede, un canvas montato alla volta. Nuove finestre con libreria indipendente e protezione contro due editor che scrivono nello stesso quaderno.
- PDF con inchiostro ricostruito in geometria vettoriale; PDF originale e testo restano contenuti PDF. Export pagina per pagina, rilascio dei temporanei e possibilità di cancellazione tra pagine. Disponibile anche l’export con aspetto PencilKit raster.
- Recupero dei quaderni non registrati in libreria, indice precedente conservato, pagine rimosse recuperabili e report dello spazio. Pulizia esplicita dei file non referenziati a quaderno chiuso, con blocco se gli indici sono illeggibili.
- Nuovi test core, integrazione editor/PDF/concorrenza e UI; diagnostica incorporata estesa e prova temporanea con 50 pagine e CAF sintetico di 60 secondi.

## Funzioni già presenti

Libreria con cartelle/sottocartelle, copertine colore/fotografiche, preferiti, ricerca titoli, ordinamento, griglia/elenco e cestino. Pagine con miniature, titoli/segnalibri e sfondi bianco, rigato, quadrettato o puntinato. PencilKit con penna, evidenziatore, gomma vettoriale e lazo; zoom/pan e scrittura con dito opzionale. Import PDF, caselle di testo, immagini e allegati originali. Backup completo a blocchi con checksum, importazione e unione con nuove identità.

Audio CAF segmentato, pausa/ripresa, timeline/seek, gestione interruzioni e collegamento dai tratti ai momenti registrati. Vision OCR su pagina/area; Apple Speech richiesto esclusivamente on-device, a finestre per file lunghi. Ricerca nel testo, PDF, OCR e trascrizioni con pagina/minuto. Ricerca semantica opzionale con embedding italiani del sistema se disponibili.

Studio offline estrattivo, schemi, flashcard/quiz e ripasso persistente. L’estrazione locale seleziona frasi delle fonti: non è un LLM. AI remota opzionale con client HTTPS, consenso, token backend in Keychain e citazioni validate. Il [backend Node](backend/README.md) ha 23 test locali superati; hosting, modello, segreti e prova live non sono configurati.

### Prime consegne

- **0.3.1** — correzioni di carta, scala e stabilità del canvas rispetto ai controlli su iPad della 0.3. [Dettagli della 0.3.1](docs/FIXES_0_3_1.md).
- **0.3** — evoluzione di quaderni e fogli, inchiostro, strumenti, audio, ricerca, studio ed export. [Verifica della 0.3](docs/TESTING_0_3.md).
- **0.2.2** e **0.2.1** — correzioni della visibilità dei tratti tra aspetto chiaro e scuro, controlli per carta e percorsi dei dati. [0.2.2](docs/FIXES_0_2_2.md) · [0.2.1](docs/FIXES_0_2_1.md).
- **0.2** e **0.1** — prime prove del progetto e dei flussi di libreria, scrittura e audio su iPad. [Verifica delle prime versioni](docs/TESTING_0_2.md).

## Permessi e finestre

Microfono, fotocamera e riconoscimento vocale sono dichiarati nel manifest Playground e nell’Info.plist Xcode; richiesta all’uso. Foto usa il selettore del sistema. La dichiarazione di più scene è inclusa anche nel Playground tramite AppInfo.plist. Il menu Nuova finestra controlla il supporto del processo ospitante: se Swift Playground non espone più scene, mostra un messaggio; la prova di finestre resta necessaria sul dispositivo.

Il ripristino delle schede dipende dal ripristino della scena iPadOS; non è una sincronizzazione tra installazioni o dispositivi. Le schede conservano editor e canvas inattivi: memoria con sei quaderni da misurare.

La registrazione attiva può continuare con schermo bloccato e passando ad altre app quando il processo ospitante supporta la modalità audio in background. Il pannello Audio verifica la dichiarazione nel bundle. Chiudere il quaderno o un’interruzione audio sospende il microfono; la terminazione del processo non consente di continuare. La trascrizione viene sospesa in background.

## Salvataggio e limiti

```text
Application Support/NeuralNotes/Library.store
Documents/Notebooks/<documentID>.nnbook/
  manifest.json               # identità e ordine attuale
  manifest.previous.json      # indice precedente
  pages/<pageID>.json          # oggetti, coordinate, revisione, anchor, OCR
  drawings/*.drawing          # PKDrawing corrente e precedente
  images/                     # asset normalizzati, crop nei metadati
  attachments/                # originali PDF e allegati
  audio/                      # segmenti CAF
  catalog.json                # allegati, audio, trascrizioni, flashcard
  artifacts/                  # elaborazioni con fonti
  recovery/                   # copie di indici danneggiati
```

Writer actor per documento, scritture atomiche, autosave a 700 ms e flush alla navigazione/uscita/background. Un arresto può perdere la parte ancora in memoria. Recuperare un indice non ripara un media realmente danneggiato. La pulizia protegge anche le pagine rimosse e i loro disegni precedenti; il cestino dei quaderni resta persistente, senza svuotamento fisico globale.

La ricostruzione PDF vettoriale approssima texture e opacità dei pennelli PencilKit: il `.drawing` nativo resta l’originale. Le immagini fotografiche restano raster. La selezione a rettangolo include tratti interi in base ai loro bounding box; il lazo PencilKit agisce sull’inchiostro. La cronologia unificata usa i pulsanti della toolbar; il gesto nativo a tre dita e l’undo dentro TextEditor restano gestiti dai rispettivi controlli. L’incolla di tratti crea nuove identità senza copiare i collegamenti audio.

## Verifiche e parti aperte

[Prove iPad 0.7](docs/TESTING_0_7.md) · [Correzione iPad 0.6.1](docs/FIXES_0_6_1.md) · [Prove iPad 0.6](docs/TESTING_0_6.md) · [Correzioni iPad 0.5.1](docs/FIXES_0_5_1.md) · [Prove iPad 0.5](docs/TESTING_0_5.md) · [Validazione effettiva](docs/VALIDATION.md) · [Accettazione](docs/ACCEPTANCE.md).

Su Windows: `python tools/check_project.py --swift-syntax`, `python tools/package_ipad.py`, `python tools/package_project.py`. Sono controlli di sorgenti e packaging, non compilazione Swift. Su un futuro Mac: `bash tools/verify_macos.sh` per core, unit/UI test su simulatore e build Release senza firma.

Il collaudo su iPad fisico comprende registrazioni prolungate in standby, documenti grandi, accessibilità e prestazioni. I servizi account e AI gestita dipendono dal backend configurato. La distribuzione pubblica su App Store segue la procedura di produzione. [Prove di accettazione](docs/ACCEPTANCE.md) · [Architettura](ARCHITECTURE.md) · [Distribuzione di produzione](release/DELIVERY.md).
