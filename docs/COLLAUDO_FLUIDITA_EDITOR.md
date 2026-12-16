# Fluidità dell’editor su iPad

Questa prova serve a confrontare due build sullo stesso dispositivo. I controlli sul simulatore verificano disegno, colore, cronologia e riuso delle immagini. Il ritardo percepito alla punta della Pencil va misurato sull’iPad.

## Preparazione

Usa un quaderno di prova con quattro pagine a righe uguali. Lascia la prima vuota, inserisci una foto grande nella seconda e disegna dieci evidenziazioni nella terza. Nella quarta combina la stessa foto, le evidenziazioni e una casella di testo. Aggiungi un PDF con testo selezionabile come quinta pagina.

Annota modello di iPad, versione di iPadOS, numero della build, modalità di risparmio energetico e zoom. Confronta le build alle stesse condizioni. Usa una copia diversa del quaderno per ciascuna prova.

## Sequenza di prova

| Prova | Gesto | Risultato da controllare |
|---|---|---|
| Primo contatto | Apri ciascuna pagina e scrivi subito una parola. Ripeti con il foglio ingrandito. | Il tratto parte dalla prima lettera. Lo sfondo mantiene il dettaglio e non ricompare inchiostro della pagina precedente. |
| Scrittura continua | Scrivi tre righe prima lontano, poi sopra la foto e attraverso le evidenziazioni. Ripeti con il riconoscimento forme disattivato. | La punta resta visibile anche durante gli incroci. Nessuna interruzione al rilascio o ridisegno delle righe lontane. |
| Colore | Tieni premuto **Evidenziatore**. Prova lo stesso giallo al 10%, al 60% e al 100% in **Parole**, **Tratto libero** e **Rettangolo**, su sfondo bianco. | A pari intensità i tre campioni corrispondono. Il testo nero rimane leggibile. Riaprendo il quaderno, i segni precedenti conservano la propria intensità. |
| Lazo | Seleziona un gruppo di tratti insieme alla foto e al testo. Trascina rapidamente a zigzag, poi ingrandisci e ruota usando le maniglie. | La selezione segue il dito. Al rilascio non resta una seconda copia. Annulla una volta per ogni gesto e ripeti con Ripristina. |
| Miniature | Scorri rapidamente la barra in basso, torna indietro e fermati su una pagina modificata. Apri la panoramica zoom, scrivi e spostati. | La miniatura corrisponde alla pagina indicata. La panoramica si aggiorna dopo la scrittura. Il riquadro di posizione segue il movimento. |
| Scorrimento e salvataggio | Attiva lo scorrimento verticale, passa più volte tra le pagine e scrivi prima che le anteprime adiacenti siano pronte. Chiudi e riapri. | La pagina attiva resta stabile. Gli oggetti e i tratti si trovano dove sono stati lasciati. |
| PDF appena aperto | Apri una pagina con molte righe, ingrandisci e scrivi subito mentre si definiscono i caratteri. Evidenzia una parola e poi una frase al contrario, passando da una riga alla successiva. | La pagina resta visibile al primo tratto. L’anteprima segue le parole. Annulla rimuove solo l’ultima evidenziazione. |
| PDF scansionato | Passa rapidamente tra cinque pagine fotografiche. Sull’ultima scrivi in modalità libera, poi scegli **Parole**. Sottolinea prima della fine del riconoscimento. Quando compare **Evidenzia**, conferma e poi annulla. Ripeti passando subito a un’altra pagina. | La penna funziona durante la lettura. Le parole riconosciute appartengono alla pagina corretta. Un risultato in ritardo richiede conferma e non modifica un’altra pagina. Se manca il testo, il pulsante **Tratto libero** permette di annotare la scansione. |
| Aggancio alla scansione | Su una scansione in cui **Parole** riconosce già una frase, tieni premuto **Evidenziatore**, scegli **Rettangolo** e attiva **Aggancia alle righe del PDF**. Trascina su una riga, annulla e passa subito a **Parole** sulla riga successiva. | Il rettangolo segue le parole. Dopo **Annulla** la frase successiva si seleziona subito, senza una nuova attesa di riconoscimento. |
| Evidenziazione su foto | Ingrandisci al 200% una foto con due righe di testo ben distanti. Traccia una fascia azzurra sulla prima. Con **Parole** evidenzia in giallo prima la seconda riga, poi una parola nella prima. Annulla l’ultima modifica. | La fascia azzurra rimane stabile quando evidenzi lontano. All’incrocio si combinano i colori. Dopo **Annulla** la fascia torna azzurra e la seconda riga resta gialla. |
| Riapertura durante la lettura | Su una pagina con una foto e una casella di testo bloccata su un altro livello, avvia **Parole** e torna in libreria. Riapri e riprova sulla foto. | La nuova lettura arriva a un risultato o propone il tratto libero. La casella è ancora bloccata e nessun tratto viene aggiunto da solo. |
| Primo punto sulla fascia | Crea una fascia larga a mano libera su un PDF. Passa alla penna e appoggia la punta al centro senza trascinare. Poi scrivi una parola attraversando la fascia. | Il punto compare al contatto e la parola resta leggibile. I tratti già presenti non si scuriscono durante l’anteprima. |
| Selezione a ritroso | Evidenzia tre righe avanzando e tornando indietro prima di sollevare la punta. Ripeti in direzione opposta. | Le parole abbandonate tornano subito al colore iniziale. Il segno definitivo coincide con l’ultima selezione. |
| Ricerca | Cerca una cifra in **Azioni → Documento → Cerca nel documento**. Passa da **Tutto** a **PDF**, prova un filtro senza risultati e rimuovilo. Cambia rapidamente la parola digitata anche nella ricerca dalla libreria. | I risultati aprono la pagina della ricerca attuale. Durante il cambio di filtro non si possono aprire corrispondenze precedenti. |
| Ricerca nel PDF affiancato | Cerca un termine presente su due pagine. Tocca **Risultato successivo** tre volte, poi **Risultato precedente**. Cambia parola e premi **Cerca** sulla tastiera mentre la ricerca è in corso. Infine seleziona manualmente un altro brano e chiudi la ricerca. | Il contatore passa da **1/2** a **2/2**, poi **1/2** e **2/2**. All’inizio di una nuova ricerca spariscono subito i risultati precedenti. **Cerca** seleziona la prima occorrenza della nuova parola. Il brano selezionato a mano resta disponibile. Con più di 200 occorrenze, **200+** indica che puoi scorrere le prime 200. |
| Foto e testo | Seleziona una foto rettangolare e ruotala a 90°, poi torna a 75°. Ripeti insieme a un testo formattato e trasferisci la selezione su un altro foglio. | La foto conserva le proporzioni, i caratteri mantengono lo stile e la striscia di trasferimento lascia il foglio nella stessa posizione. |
| Esportazione | Esporta il PDF e ingrandisci la foto e i segni nello stesso punto della pagina originale. | La foto conserva il dettaglio disponibile e l’inchiostro resta sopra l’evidenziatore. |

## Lettura affiancata mentre scrivi

Per separare i tempi di conversione dalla fluidità di lettura, prova una volta con un PPTX appena aperto e una seconda volta riaprendo lo stesso file. Scegli una presentazione con una slide vuota tra due slide illustrate e una con oggetti animati. Ripeti i gesti con un PDF lungo che contenga testo selezionabile.

| Prova | Gesto | Risultato da controllare |
|---|---|---|
| Due posizioni indipendenti | Rimani sul primo foglio del quaderno. Tocca il contatore del documento, digita **4** e premi **Vai**. Scrivi tre righe, chiudi con **×** e riapri. | Il foglio resta sul primo, il documento sulla quarta pagina o slide. Aprendo un altro quaderno si ritrova il riferimento scelto per quel quaderno. |
| Scorrimento e penna | Scorri velocemente a destra e inizia a scrivere sul foglio mentre il documento rallenta. Ripeti con il foglio ingrandito sopra una foto e con la Lente aperta sotto il lettore. | Controlla se perdi l’inizio della parola, se il foglio salta o se le barre coprono la pagina. Segna il primo gesto che causa uno scatto. |
| Azioni sulla selezione | Ritaglia un’immagine, ruota l’iPad e riduci lo spazio del quaderno. Apri Altra pagina dalla barra o da Azioni (⋯). Premi Annulla e torna in orizzontale. | La barra rimane su una riga, con pulsanti interi. Il ritaglio resta selezionato e il lettore rimane aperto. Con più pagine, Miniature permette di trascinare la selezione. |
| Posizione dopo la ricerca | Cerca una parola della prima pagina in un pannello in cui se ne vedono almeno due. Scorri di poco, poi scegli l’ultima slide e riduci l’altezza del pannello. | Il contatore indica prima la pagina trovata. Dopo lo scorrimento segue la lettura. Se l’ultima slide esce dalla vista, il contatore e la riapertura seguono la nuova pagina visibile. |
| Ritaglio | Trascina da destra verso sinistra oltre il bordo tra due slide. Ripeti il ritaglio senza spostare il foglio. | La cornice si ferma sul bordo della prima slide. L’immagine entra nel foglio nella zona visibile, resta selezionata e, quando c’è spazio, lascia visibile il ritaglio precedente. **Annulla** rimuove solo l’ultimo. |
| Evidenziazioni | Affianca un PDF importato. Seleziona un brano a cavallo di due pagine, evidenzialo, annulla e ripristina. Nascondi il livello con i segni. | Un gesto di annullamento toglie le due parti. I tratti della penna e lo zoom rimangono invariati. I segni del livello nascosto scompaiono anche nel lettore. |
| PowerPoint | Apri una slide, alterna le due viste con **Mostra gli elementi delle animazioni** e riapri il pannello. Poi cerca una parola dell’ultima slide. | La modalità scelta e la posizione restano memorizzate. La slide vuota resta vuota. Confronta testi, colori e frecce con la corrispondente vista statica della presentazione originale. |

## Misura e riproduzione

Ripeti ogni sequenza tre volte, distinguendo la prima apertura da quelle successive. Per misurare il ritardo alla punta, riprendi lateralmente con una seconda fotocamera che inquadri la Pencil e il display. Conta i fotogrammi fra il contatto e la comparsa del tratto. Moltiplica per 1.000 e dividi per i fotogrammi al secondo della ripresa. Confronta la mediana e la prova peggiore con la pagina vuota.

Se si verifica uno scatto, annota pagina, gesto, zoom, modalità dell’evidenziatore, presenza di livelli, registrazione audio e risparmio energetico. Una registrazione dello schermo può documentare una scia, ma da sola non mostra il momento del contatto fisico.
