import Foundation

public enum GuideCategory: String, CaseIterable, Sendable {
    case library = "Libreria", writing = "Scrittura", pages = "Pagine e PDF", audio = "Audio", study = "Studio e AI", protection = "Account e protezione"
}
public struct FeatureGuide: Identifiable, Sendable {
    public let id: String
    public let category: GuideCategory
    public let title: String
    public let icon: String
    public let summary: String
    public let steps: [String]
    public let tools: [WorkspaceTool]
    public init(_ id: String, _ category: GuideCategory, _ title: String, _ icon: String, _ summary: String,
                _ steps: [String], tools: [WorkspaceTool] = []) {
        self.id = id; self.category = category; self.title = title; self.icon = icon; self.summary = summary; self.steps = steps; self.tools = tools
    }
    public func matches(_ query: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let content = ([title, summary, category.rawValue] + steps + exercises.flatMap { [$0.task, $0.expected] }).joined(separator: " ")
        return words.allSatisfy { content.range(of: String($0), options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
    public static func completedIDs(_ stored: String) -> Set<String> {
        let ids = (try? JSONDecoder().decode([String].self, from: Data(stored.utf8))) ?? []
        return Set(ids).intersection(Set(catalog.map(\.id)))
    }
    public static func store(_ ids: Set<String>) -> String {
        String(data: (try? JSONEncoder().encode(ids.intersection(Set(catalog.map(\.id))).sorted())) ?? Data(), encoding: .utf8) ?? "[]"
    }
    public static let catalog: [FeatureGuide] = [
        .init("study-kit", .study, "Scotch, mappe e post-it", "square.grid.2x2", "Organizza e ripeti gli appunti senza servizi esterni.", [
            "Tocca il + cerchiato nella toolbar, poi Studio. Qui trovi sei schemi modificabili ed elenchi puntati, numerati e checklist. Due spazi iniziali creano un sottoelenco. Crea mappa conserva i collegamenti tra voci e sottoelenchi, fino a 15 voci. In Solo foglio trovi Studio negli strumenti essenziali.",
            "Seleziona un nodo con Oggetti: trascina dai punti sul bordo per collegarlo o tocca il + per creare un ramo. Doppio tap su nodi e frecce modifica l’etichetta; Stile forma cambia aspetto. Le frecce seguono i nodi. Collegamenti e fonti può collegare il nodo selezionato a una pagina.",
            "In Ripasso scegli colore, dimensioni e aspetto dello scotch. Oggetti lo sposta e ridimensiona; con altri strumenti un tocco del dito scopre la risposta. Inizia ripasso blocca la scrittura e offre Scopri prossima, Ricopri e Fine. Le operazioni rispettano il livello attivo e si annullano.",
            "Post-it crea richiami Importante, Da ripassare, Dubbio ed Esempio. Puoi richiuderli in linguette dalla selezione; un tocco con il dito li riapre. L’elenco del quaderno porta alla pagina del richiamo. Per modificare testo e colore usa Modifica selezione.",
            "Capitoli organizza le sezioni esistenti, assegna la pagina e attiva le linguette colorate sul bordo. Crea o modifica una sezione per scegliere il colore. Nell’esportazione PDF dei livelli scegli scotch come sul foglio, coperture piene o senza scotch; gli originali restano intatti." ]),
        .init("page-layers", .pages, "Lavora su livelli separati", "square.3.layers.3d", "Mostra, proteggi e riordina gli appunti senza modificare il PDF.", [
            "Apri Livelli nella barra superiore del quaderno. Nuovo livello separa i prossimi appunti da quelli della Base; il nome del livello attivo compare sotto la toolbar.",
            "Tocca il nome per scegliere dove lavorare. Penna, gomma, lazo, testo e forme modificano soltanto il livello attivo. L’occhio nasconde; il lucchetto protegge il contenuto.",
            "Nel menu del livello puoi rinominare, duplicare, svuotare, eliminare o unire al livello sotto. Regola l’opacità e riordina l’elenco; Annulla ripristina l’operazione.",
            "Esporta livelli permette di scegliere tutti, visibili o alcuni livelli; Esporta solo questo livello prepara una sola selezione. Il backup nativo conserva anche i livelli nascosti e bloccati. Il PDF di sfondo resta intatto." ]),
        .init("handwriting-refine", .writing, "Raddrizza e ripulisci la grafia", "pencil.and.scribble", "Un’anteprima geometrica, senza cambiare le parole.", [
            "Con il lazo seleziona la grafia. Nella barra delle azioni apri Grafia: scegli Raddrizza, Uniforma dimensione o Ripulisci tratto. Gli oggetti e l’evidenziatore restano intatti.",
            "Con Raddrizza puoi allineare a sinistra e appoggiare le basi sulla carta a righe. Ripulisci offre intensità Leggera, Media e Forte. Controlla sempre l’anteprima prima di applicare.",
            "Riadatta alla larghezza mostra due maniglie laterali: trascinale per ridistribuire parole intere, oppure regolale con VoiceOver. Spazio tra le righe uniforma l’interlinea della sola selezione.",
            "Applica crea un solo passo di annulla. Annulla nell’anteprima non modifica né salva gli appunti. Se il risultato supera il foglio, aumenta la larghezza o riduci l’interlinea." ], tools: [.lasso]),
        .init("text-scripts", .writing, "Pedice, apice e incolla", "textformat.superscript", "Formule e testo formattato, con annulla.", [
            "Scegli Testo, tocca il foglio e seleziona i caratteri. Nella barra usa Apice o Pedice; premi lo stesso comando per tornare alla riga normale.",
            "Da tastiera usa ⌘= per il pedice e ⇧⌘= per l’apice. ⌘B, ⌘I e ⌘U applicano grassetto, corsivo e sottolineato.",
            "Incolla mantiene la formattazione RTF; ⇧⌘V usa lo stile della destinazione. Ogni formattazione si annulla separatamente. Nelle opzioni Testo scegli Resta attivo per creare più caselle." ], tools: [.text]),
        .init("subject-palettes", .writing, "Colori per materia", "swatchpalette", "Set nominati senza cambiare i recenti personali.", [
            "Apri Workspace → Colori per materia → Nuovo set. Assegna un nome, scegli fino a dodici colori distinti e salva.",
            "Tocca il set per usarlo nell’attività attuale. La tavolozza mostra quel set insieme a preferiti e recenti, separati per strumento.",
            "Usa Modifica per riordinare o eliminare set e colori. Cambiare materia non cancella i colori personali." ]),
        .init("marker-rectangle", .writing, "Evidenziatore rettangolare", "rectangle.fill", "Aree trasparenti modificabili e testo leggibile.", [
            "Tieni premuto Evidenziatore. Regola Intensità dal 10% al 100% e guarda il campione su bianco. Il valore iniziale è 60% e la modifica vale per i nuovi segni in tutte e tre le modalità. Scegli Rettangolo e trascina tra due angoli.",
            "Su un PDF attiva Aggancia alle righe del PDF se vuoi aree distinte attorno alle righe selezionate.",
            "Con il lazo seleziona il rettangolo per spostarlo o ridimensionarlo. Stile cambia colore e opacità. Gomma Solo evidenziatore o Elimina per tipo lo trattano come evidenziatore, senza contarlo due volte." ], tools: [.marker, .lasso]),
        .init("zoom-writing", .writing, "Finestra di scrittura ingrandita", "rectangle.bottomthird.inset.filled", "Scrivi in una zona 2–4× mantenendo la panoramica.", [
            "Da Azioni apri Finestra di scrittura. Il pannello inferiore mostra la zona delimitata dal riquadro turchese sulla pagina.",
            "Trascina quel riquadro con un dito per spostarti. Nel pannello scrivi con penna o evidenziatore oppure cancella con la gomma; i tratti rimangono nelle coordinate originali del foglio.",
            "Regola zoom e margini nelle opzioni. Usa le frecce o Nuova riga. Avanza dopo il tratto sposta la zona quando scrivi nell’ultimo 15% a destra; sulla carta a righe rispetta l’interlinea.",
            "Chiudi per tornare all’editor intero. Annulla e Ripristina lavorano sugli stessi tratti. Il pannello si chiude salvando il tratto consegnato quando cambi pagina, strumento incompatibile o passi in background." ], tools: [.pen, .marker, .eraser]),
        .init("audio-replay-modes", .audio, "Mostra tutto e punti chiave", "waveform.path", "Tre modi di seguire la scrittura registrata.", [
            "Nel pannello Audio avvia la riproduzione con i tratti sincronizzati e scegli Segui in tempo reale, Mostra tutto oppure Punti chiave.",
            "Mostra tutto mantiene l’inchiostro completo e colora temporaneamente di turchese il tratto del momento: non cambia il file salvato.",
            "Nei Punti chiave usa precedente e successivo per saltare tra segnalibri e riprese del parlato nella trascrizione. Nessun audio viene tagliato automaticamente." ]),
        .init("sections-outline", .pages, "Indice comprimibile e riordinabile", "list.bullet.indent", "Organizza sezioni e sottosezioni conservando le pagine.", [
            "Apri l’indice del quaderno. La freccia a fianco del titolo comprime o espande tutte le sottosezioni.",
            "Con Modifica trascina la maniglia per riordinare una sezione insieme ai suoi figli. Nel menu usa Rientra per inserirla sotto la precedente o Riduci rientro per riportarla fuori.",
            "Annulla ripristina l’organizzazione precedente, senza riscrivere gli audio o gli altri dati aggiunti nel frattempo." ]),

        .init("drawing-squares", .writing, "Squadre da disegno", "triangle", "Traccia lungo un bordo a 45° oppure 30°/60°.", [
            "Apri Tutti gli strumenti e scegli Squadra 45° oppure Squadra 30°/60°. Il pulsante opzioni e la pressione prolungata funzionano anche senza aggiungerla ai preferiti.",
            "Trascina il corpo con un dito per spostarlo. Ruota con due dita e pizzica per ridimensionare. Con scrittura a dito attiva, usa due dita anche per spostare la guida.",
            "Con la penna parti vicino al lato desiderato e traccia. Quel lato resta agganciato fino al rilascio anche se ti allontani; Annulla rimuove l’intero tratto in un passo."
        ], tools: [.square45, .square60]),

        .init("snap-align", .writing, "Aggancio e allineamento", "align.horizontal.left", "Sposta con precisione e distribuisci gli oggetti.", [
            "Nel Workspace apri Aggancio. Scegli oggetti, griglia, linee guida e Mantieni proporzioni. Le opzioni sono separate per attività.",
            "Con Oggetti trascina vicino a bordi, centri, margini o griglia. Le guide sottili indicano gli allineamenti; due segni = mostrano spaziature uguali tra oggetti.",
            "Appoggia un secondo dito durante il trascinamento, o tieni premuto ⌥, per sospendere l’aggancio. Avviare lo scorrimento con due dita continua a spostare la pagina.",
            "Seleziona almeno due oggetti e apri Allinea e distribuisci nella barra di selezione o nel menu contestuale. Per distribuire servono tre oggetti. Un solo Annulla ripristina tutta l’operazione.",
            "Il lazo tratta i tratti selezionati come un riquadro. Gli oggetti bloccati o ruotati non attraggono il trascinamento." ], tools: [.objects, .lasso]),
        .init("about", .library, "Informazioni e crediti", "info.circle", "Controlla versione e build prima di inviare una segnalazione.", [
            "Nella libreria apri Informazioni su NeuralNotes, accanto alla guida; la trovi anche in Account e servizi.",
            "Leggi versione e build oppure premi Copia informazioni. Il testo contiene solo versione, sistema e modello del dispositivo, senza appunti o dati dell’account.",
            "Consulta ringraziamenti, privacy e licenze. Se l’indirizzo è configurato, usa Invia un feedback o Segnala un problema." ]),
        .init("shape-tools", .writing, "Forme e maniglie", "square.on.circle", "Rombi, poligoni, stelle e archi modificabili.", [
            "Tieni premuto uno strumento forma o apri Inserisci foto o forma. Scegli la figura; per poligoni e stelle imposta il numero di lati o punte nelle opzioni.",
            "Trascina tra due angoli. Per frecce e linee parti dalla coda; per un arco trascina tra gli estremi della corda.",
            "Passa a Oggetti e seleziona il contorno. Trascina angoli, rotazione o maniglie specifiche. Sul poligono libero tieni premuto un lato per aggiungere un vertice, o un vertice per rimuoverlo.",
            "Con una o più forme selezionate apri Stile forme. Scegli contorno, riempimento, tratteggio e punte, poi Applica. Annulla ripristina lo stile precedente in un passo." ], tools: [.line, .arrow, .ellipse, .rectangle, .triangle, .objects]),
        .init("shape-recognition", .writing, "Riconoscimento automatico delle forme", "wand.and.stars", "Scegli quando correggere e se ottenere una forma o inchiostro.", [
            "Nel Workspace apri Riconoscimento forme. Scegli Spento, Tieni ferma la punta oppure Automatico al rilascio; puoi farlo anche dalle opzioni della penna.",
            "Scegli quali figure riconoscere e se ottenere una Forma modificabile o un Tratto di penna. L’evidenziatore rimane un tratto diritto.",
            "In modalità Tieni ferma la punta disegna la figura, fermati per circa mezzo secondo e solleva. In Automatico solleva normalmente: le figure riconosciute con sicurezza si correggono.",
            "L’avviso Corretto in… offre Annulla per ripristinare il tratto originale. Il riconoscimento è prudente vicino alla scrittura; puoi sempre usare gli strumenti forma espliciti." ], tools: [.pen, .marker]),
        .init("library", .library, "Crea e organizza i quaderni", "books.vertical", "Cartelle, tag, preferiti e recenti.", [
            "Dalla libreria premi + per creare un quaderno e scegli titolo e cartella.",
            "Usa il menu del quaderno per rinominarlo, spostarlo o gestire tag e preferiti. Crea cartelle dalla barra laterale.",
            "Ritrova gli ultimi quaderni nei recenti; usa Cerca e l’ordinamento per ridurre l’elenco." ]),
        .init("cover", .library, "Personalizza la copertina", "book.closed", "Colori, motivi, foto e anteprima degli appunti.", [
            "Apri il menu del quaderno e le opzioni della copertina.",
            "Scegli colore, motivo o un’immagine; puoi usare l’ultima pagina modificata come anteprima.",
            "Torna in libreria e verifica la copertina. La scelta cambia l’aspetto senza alterare le pagine." ]),
        .init("tabs", .library, "Schede aperte e finestre", "rectangle.on.rectangle", "Cambia quaderno dal titolo.", [
            "Nell’editor tocca il titolo del quaderno per mostrare quelli aperti.",
            "Scegli un altro quaderno o aprine uno dalla libreria. La croce chiude la scheda dopo aver salvato.",
            "Puoi affiancare finestre dai controlli iPadOS. Lo stesso quaderno resta protetto da modifiche simultanee in due editor." ]),
        .init("pen", .writing, "Penna e colori recenti", "pencil.tip", "Inchiostro, spessore e palette per strumento.", [
            "Seleziona la penna e scrivi con Pencil; le dita possono scorrere il foglio.",
            "Tieni premuta l’icona per le opzioni di penna e spessore. Tocca un colore o la palette per personalizzarlo.",
            "I colori e gli spessori recenti sono separati per strumento. Nel workspace puoi salvare i preferiti per attività." ], tools: [.pen]),
        .init("marker", .writing, "Evidenziatore", "highlighter", "Colori dedicati e cancellazione selettiva.", [
            "Scegli l’evidenziatore e il colore: i suoi recenti sono indipendenti dalla penna.",
            "Tieni premuto lo strumento. Intensità regola il colore dei nuovi segni dal 10% al 100%. Prova il 60% sul bianco e confrontalo con il 100%. Per regolare lo spessore scegli Tratto libero.",
            "Per togliere solo il colore usa la gomma con Solo evidenziatore: l’inchiostro della penna viene conservato." ], tools: [.marker]),
        .init("eraser", .writing, "Gomma e scarabocchio", "eraser", "Cancella parti di inchiostro o tratti con un gesto.", [
            "Tieni premuta la gomma, anche nella mini toolbar di Solo foglio. In Cancella scegli Tutto, Solo evidenziatore, Solo penna, Solo forme e connettori, Solo testo e post-it oppure Solo immagini. Con Cancella anche gli oggetti includi o proteggi foto, testi e forme. Regola dimensione e modalità parziale o tratto intero.",
            "La modalità parziale ritaglia soltanto l’inchiostro; gli oggetti toccati vengono eliminati interi. I blocchi proteggono gli oggetti e ogni passata si annulla in un passo.",
            "Per cancellare con la penna abilita Scarabocchio nel workspace e fai passate ravvicinate sopra i tratti da eliminare.",
            "Usa Annulla in caso di errore. Il testo convertito usa invece i gesti Scribble di iPadOS quando disponibili." ], tools: [.eraser]),
        .init("undo", .writing, "Annulla e ripristina", "arrow.uturn.backward", "Cronologia di inchiostro, testo, immagini e pagine.", [
            "Premi Annulla nell’overlay in alto a sinistra del foglio: le due frecce sono disponibili anche in Solo foglio e non riducono lo spazio della pagina.",
            "Ripristina riapplica l’azione annullata. Una nuova modifica dopo Annulla scarta il ramo da ripristinare.",
            "Le modifiche della pagina corrente appaiono subito e poi vengono salvate. Le operazioni fra pagine attendono anche il disco; controlla l’icona di stato." ]),
        .init("lasso", .writing, "Seleziona con il lazo", "lasso", "Muovi, ruota, ridimensiona e ricolora una selezione.", [
            "Scegli il lazo e circonda l’inchiostro o gli oggetti; tieni premuta l’icona per le modalità disponibili.",
            "Trascina la selezione e usa i controlli di trasformazione per dimensione e rotazione.",
            "Dal menu selezione puoi copiare, tagliare, duplicare, eliminare o cambiare colore dove supportato. Annulla ripristina la trasformazione." ], tools: [.lasso]),
        .init("objects", .writing, "Immagini e oggetti sul foglio", "cursorarrow.square", "Selezione diretta e disposizione degli inserimenti.", [
            "Scegli Oggetti e tocca una foto, una forma o un testo.",
            "Trascina per spostare; usa i controlli della selezione per ridimensionare, ruotare o regolare l’ordine.",
            "Il menu della selezione offre le azioni compatibili con quell’elemento. Tocca fuori per terminare." ], tools: [.objects]),
        .init("text", .writing, "Testo con Pencil e tastiera", "textformat", "Scrittura trasparente e formattazione.", [
            "Scegli Testo e tocca il foglio o una casella esistente. Scrivi con Pencil tramite Scribble di iPadOS oppure con la tastiera.",
            "Seleziona il testo per grassetto, corsivo, stili Titolo e Corpo, colore ed evidenziazione. I gesti Scribble agiscono nel campo attivo.",
            "Tocca Fine o cambia strumento. Se Pencil non converte la scrittura verifica Scrivi a mano nelle impostazioni Apple Pencil di iPadOS." ], tools: [.text]),
        .init("shapes", .writing, "Forme da punto a punto", "square.on.circle", "Rette, frecce, cerchi, rettangoli e triangoli.", [
            "Tieni premuto lo strumento forme e scegli la figura desiderata.",
            "Appoggia Pencil nel punto iniziale e trascina al secondo punto: per la freccia parti dalla coda e termina sulla punta.",
            "Rilascia per inserire la figura. Selezionala con Oggetti per modificarla o usa Annulla per rimuoverla." ], tools: [.line, .arrow, .ellipse, .rectangle, .triangle]),
        .init("held-shapes", .writing, "Riconosci una forma trattenuta", "scribble.variable", "Raddrizza una linea o regolarizza una figura.", [
            "Nel workspace attiva il riconoscimento delle forme trattenute.",
            "Con penna o evidenziatore disegna una retta, un cerchio o un rettangolo e mantieni ferma la punta alla fine per un istante.",
            "Attendi l’anteprima corretta e rilascia per confermare. Se la figura è troppo irregolare rimane il tratto originale." ]),
        .init("ruler", .writing, "Righello e aggancio del tratto", "ruler", "Guida orientabile per disegnare rette.", [
            "Attiva Righello dalla toolbar. Spostalo e ruotalo con le dita; usa i controlli disponibili per la dimensione.",
            "Inizia il tratto vicino al bordo con la penna e scorri lungo la guida: l’aggancio mantiene la linea sul bordo.",
            "Disattiva Righello per tornare alla scrittura libera. Usa Annulla se desideri rifare una linea." ], tools: [.ruler]),
        .init("protractor", .writing, "Goniometro: archi, raggi e misure", "circle.lefthalf.filled", "Una guida da 180 o 360 gradi, alternativa al righello.", [
            "Scegli Goniometro da Tutti gli strumenti o dal Workspace Matematica. Tieni premuta l’icona per scegliere 180° o 360°, dimensione e modalità Misura.",
            "Trascina il corpo con un dito, ruota con due dita e pizzica per ridimensionare. Quando disegni con le dita, usa due dita anche per spostare la guida.",
            "Parti con la penna vicino al bordo per un arco preciso, oppure dal centro per un raggio agganciato ai gradi. Puoi allontanarti dal bordo: il tratto resta guidato fino al rilascio e si annulla in un passo.",
            "In Misura traccia due raggi dal centro e leggi l’angolo; non vengono aggiunti tratti al foglio. Righello e goniometro sono guide visive e non compaiono nei PDF esportati." ], tools: [.protractor]),
        .init("selection-transfer", .pages, "Copia o sposta la selezione tra pagine", "doc.on.doc", "Scegli una miniatura o crea una nuova pagina, con un solo annulla.", [
            "Con Oggetti seleziona inchiostro, immagini, testo o forme. Tocca Altra pagina nella barra della selezione. Con il lettore affiancato o in una finestra stretta, cerca il comando in Azioni (⋯).",
            "Scegli Sposta oppure Copia. Tocca la miniatura di destinazione, cercala per numero o titolo, oppure scegli Nuova dopo la pagina di origine oppure Nuova alla fine del quaderno.",
            "Con almeno due pagine puoi anche scegliere Miniature nella barra o in Azioni (⋯). In Solo foglio apri gli strumenti essenziali, poi Azioni sulla selezione e Trascina sulle miniature. Scegli Sposta o Copia, tieni premuta la selezione sul foglio e trascinala sopra una miniatura. Puoi anche toccare la miniatura, oppure chiudere la striscia per tornare a muovere normalmente gli oggetti.",
            "La selezione viene proporzionata se lo spazio disponibile è più piccolo. Una sola azione Annulla ripristina origine e destinazione; se hai creato una pagina nuova, la rimuove dall’ordine attivo.",
            "Per incollare altrove solo gli elementi selezionati, scegli Azioni (⋯) → Usa la selezione → Copia come immagine. Condividi immagine apre il foglio di condivisione: il PNG è trasparente e a risoluzione doppia, senza carta o PDF di sfondo." ]),
        .init("type-deletion", .pages, "Elimina elementi di un tipo", "line.3.horizontal.decrease.circle", "Conteggio preventivo, scelta delle pagine e annulla unico.", [
            "Dal menu della pagina oppure da Azioni, Documento apri Elimina elementi per tipo. Dalla griglia pagine puoi avviarlo anche sulle pagine selezionate.",
            "Scegli questa pagina, pagine selezionate o tutto il quaderno. Attendi i conteggi e attiva i tipi desiderati: penna, evidenziatore, forme, connettori, testo, immagini, nastri, note della Lente o collegamenti audio.",
            "Conferma il numero di elementi. Per tutto il quaderno viene creato prima un backup; se il backup non riesce, la modifica viene rifiutata. Concludi registrazione o compressione prima di procedere.",
            "Una sola azione Annulla ripristina gli elementi su tutte le pagine. Gli oggetti bloccati sono esclusi; Collegamenti audio rimuove i rimandi, conservando registrazioni e trascrizioni." ]),
        .init("workspace", .writing, "Workspace e toolbar personale", "slider.horizontal.3", "Profili per scrittura, matematica, lettura e disegno.", [
            "Apri Workspace dalle opzioni dell’editor e scegli il profilo dell’attività.",
            "Organizza strumenti preferiti, posizione della toolbar, palette e gesti senza cambiare gli altri profili.",
            "Personalizza anche gli strumenti di Solo foglio: fino a cinque, incluso il lazo. Le preferenze vengono salvate nel quaderno." ]),
        .init("focus", .writing, "Solo foglio e mini toolbar", "arrow.up.left.and.arrow.down.right", "Libera lo schermo conservando gli strumenti essenziali.", [
            "Tocca Solo foglio per nascondere le barre principali e continuare con lo strumento attivo.",
            "Tocca l’icona della penna in alto a destra per espandere i preferiti e aprire Studio. Il timer REC rimane sulla stessa riga e apre il pannello Audio con un tocco; Annulla e Ripristina restano a sinistra.",
            "Usa il comando per tornare alla toolbar completa. Cambia i preferiti della mini toolbar nel workspace." ]),
        .init("zoom", .pages, "Zoom e navigazione", "arrow.up.left.and.arrow.down.right", "Pagina intera, larghezza schermo e scorrimento.", [
            "Pizzica con due dita per ingrandire e trascina con le dita per muoverti; Pencil resta dedicata alla scrittura.",
            "Il doppio tocco alterna pagina intera e zoom alla larghezza disponibile, riducendo i margini laterali.",
            "Dal menu Navigazione scegli pagina singola, verticale continuo o sfoglio orizzontale. Lo zoom si adatta alla rotazione." ]),
        .init("scrubber", .pages, "Cambia pagina dalla barra minima", "slider.horizontal.below.rectangle", "Scorri l’indicatore o vai direttamente a un numero.", [
            "Trascina la piccola barra inferiore: il numero della pagina si ingrandisce durante il gesto.",
            "Rilascia per aprire la pagina scelta. Tocca il contatore per digitare un numero e premi Vai.",
            "Per la vista d’insieme apri la griglia pagine. Il pulsante + aggiunge una pagina; il menu contiene le altre azioni." ]),
        .init("paper", .pages, "Carta e modelli per pagina", "square.grid.3x3", "Righe, quadretti, puntini, colori e formati.", [
            "Apri le opzioni Carta o Modello della pagina corrente.",
            "Scegli formato, sfondo, righe, griglia o puntini. Le impostazioni riguardano la pagina selezionata; puoi scegliere il modello per le successive.",
            "Per usare un PDF come modello scegli la relativa azione dopo l’importazione. Scrittura e oggetti rimangono sopra lo sfondo." ]),
        .init("page-trash", .pages, "Elimina e ripristina le pagine", "trash", "Selezione multipla e cestino dedicato.", [
            "Apri la griglia pagine, attiva la selezione e scegli una o più pagine.",
            "Premi Elimina per spostarle nel cestino pagine. Il menu della pagina corrente offre anche l’eliminazione singola.",
            "Apri Pagine eliminate e scegli Ripristina. La rimozione definitiva è separata; il cestino in libreria riguarda interi quaderni." ]),
        .init("sections", .pages, "Sezioni, titoli e segnalibri", "bookmark", "Organizza un quaderno lungo.", [
            "Dalla gestione pagine assegna un titolo e un segnalibro ai punti importanti.",
            "Apri Sezioni per creare raggruppamenti e assegnare le pagine selezionate.",
            "Usa l’elenco per navigare. Alla riapertura il quaderno riprende la pagina ricordata." ]),
        .init("photo", .pages, "Foto, ritaglio e raddrizzamento", "camera", "Correggi la prospettiva senza modificare l’originale.", [
            "Usa Inserisci immagine per scegliere da Foto oppure Scatta foto; al primo utilizzo consenti l’accesso richiesto da iPadOS.",
            "Nel pannello foto scegli Rettangolo per ritagliare o Raddrizza per rilevare i bordi: trascina i quattro angoli aiutandoti con la lente. Puoi ruotare di 90 gradi e attivare Migliora.",
            "Conferma e seleziona l’immagine con Oggetti per spostarla. Raddrizza nella barra o nel menu riapre le correzioni; Annulla recupera lo stato precedente. Anche Foto e chiedi usa la foto corretta." ]),
        .init("scanner", .pages, "Scanner e trascinamento", "doc.viewfinder", "Acquisisci documenti e materiale da altre app.", [
            "Apri Scansiona documento dal menu di inserimento e inquadra il foglio.",
            "Correggi i bordi e conferma. Scanner e fotocamera richiedono un dispositivo fisico e il relativo permesso.",
            "Con un’altra app affiancata trascina contenuti compatibili nel quaderno; verifica l’inserimento prima di chiudere la fonte." ]),
        .init("pdf-import", .pages, "Importa PDF come quaderno", "doc.richtext", "Annota le pagine del PDF originale.", [
            "Dalla libreria scegli Importa e seleziona un PDF in File; per aggiungere pagine al quaderno aperto usa l’importazione dell’editor.",
            "Attendi il completamento: file grandi o in cloud devono essere scaricati e copiati nello spazio locale.",
            "Annota con Pencil sopra le pagine. L’originale viene conservato. Il limite di importazione locale è distinto da quello del backup account." ]),
        .init("pdf-study", .pages, "PDF affiancato e ricerca di concetti", "rectangle.split.2x1", "Consulta fonti senza importarle nel quaderno.", [
            "Apri la vista PDF affiancata e scegli un documento da File.",
            "Usa la selezione del testo, l’indice e i collegamenti disponibili nel PDF. Puoi copiare il testo negli appunti.",
            "Attiva la ricerca concetti per cerchiare o sottolineare con Pencil una parola, poi scegli la ricerca. La modalità non modifica il PDF esterno." ]),
        .init("export", .pages, "Esporta PDF e backup nativo", "square.and.arrow.up", "Condivisione e recupero in formati distinti.", [
            "Apri Condividi o Esporta dal quaderno.",
            "Scegli PDF per sfondi, testo, immagini e inchiostro vettoriale. Il backup nativo conserva anche i dati modificabili.",
            "Salva in File e verifica la copia. Importare un backup manuale crea una nuova identità; la sincronizzazione conserva quella originale." ]),
        .init("record", .audio, "Registra una lezione lunga", "mic", "Segmenti, pause e indicatore sempre visibile.", [
            "Apri Audio → Nuova registrazione e consenti l’uso del microfono. Tocca il timer REC per tornare ad Audio anche in Solo foglio. Per cambiare finestra di registrazione metti prima in pausa quella attiva.",
            "Tocca Segna questo momento per ricordare un passaggio. Per interrompere la lezione e continuarla nello stesso file di appunti usa Pausa e Riprendi registrazione.",
            "Tocca Termina e salva. Riascolta il tratto prima e dopo la pausa. Per una lezione lunga fai prima una prova con lo schermo bloccato sul tuo iPad, perché il sistema può interrompere l’audio." ]),
        .init("audio-link", .audio, "Collega appunti e audio", "waveform.path", "Torna al momento della lezione dal tratto scritto.", [
            "Avvia la registrazione e prendi appunti: il quaderno conserva i riferimenti temporali disponibili.",
            "Scegli Collegamento audio e tocca un tratto associato per raggiungere quel momento.",
            "Trascina il cursore di ascolto o usa −15 s e +15 s per riascoltare il contesto. Tocca Segnalibro qui per segnare il punto ascoltato. Un tocco sul nome del segnalibro riporta a quel punto." ], tools: [.audioLink]),
        .init("audio-import", .audio, "Importa registrazioni da iPhone", "waveform.badge.plus", "Trascrivi audio registrato su altri dispositivi.", [
            "Esporta da Memo Vocali o dall’app usata su iPhone e salva l’audio in File.",
            "Nel pannello Audio scegli Importa audio da File e seleziona la registrazione. Al termine la trovi in Recenti anche se prima stavi consultando l’Archivio.",
            "Attendi l’importazione, controlla durata e riproduzione, poi avvia la trascrizione. L’audio viene copiato nel quaderno." ]),
        .init("transcript", .audio, "Trascrivi e correggi il testo", "text.bubble", "Finestre audio, risultati parziali e titoli.", [
            "Dal pannello Audio seleziona una sessione e avvia Trascrivi. Gli audio lunghi sono elaborati a finestre e i risultati completati vengono salvati.",
            "Con Pausa trascrizione puoi fermarti e con Riprendi trascrizione recuperare i blocchi mancanti. Puoi usare Prova il primo blocco per controllare se il parlato è riconoscibile.",
            "Tocca Visualizza trascrizione per leggere il testo. Da Rinomina / correggi puoi modificare il titolo e correggere un minuto alla volta. Se riprendi una trascrizione parziale, i nuovi passaggi si aggiungono alle correzioni.",
            "Scegli Esporta testo per un file con riferimenti temporali. Se il riconoscimento non è disponibile verifica permessi, lingua e stato nell’app." ]),
        .init("audio-storage", .audio, "Esporta, comprimi e organizza audio", "archivebox", "Riduci lo spazio delle registrazioni concluse.", [
            "In Audio scegli Recenti, Archivio o Cestino. Cerca per titolo, nome del segnalibro o parole della trascrizione. Il filtro rimane attivo quando cambi raccolta.",
            "Quando compare Ascolta da, toccalo per sentire il primo passaggio trovato. Per ascoltare una registrazione nel Cestino, prima tocca Ripristina registrazione.",
            "Apri Organizza registrazione per archiviare una lezione o spostarla nel Cestino. Per riportare una lezione dall’Archivio a Recenti usa Sposta nei recenti.",
            "Da Spazio e archiviazione scegli Comprimi registrazioni per convertire PCM conclusi in AAC, quando non sono in uso.",
            "La conversione verifica durata e tempi prima di rimuovere il PCM. Per salvare una copia in File scegli Esporta audio e trascrizione." ]),
        .init("search", .study, "Ricerca e OCR", "magnifyingglass", "Trova testo e rendi ricercabile la grafia.", [
            "Apri Azioni → Documento → Cerca nel documento o premi ⌘F. Puoi cercare anche una sola cifra. In Contenuto scegli Testo, PDF, Grafia e OCR, Audio o Glossario. Il filtro compare durante la ricerca testuale.",
            "Per cercare in più quaderni usa ⌘⇧F o la ricerca dalla libreria e scrivi almeno due caratteri. Puoi limitare i risultati alla cartella aperta e alle sottocartelle.",
            "Testo digitale e PDF leggibili possono essere indicizzati. Usa OCR per aggiungere al contenuto ricercabile la grafia o le immagini.",
            "Tocca un risultato per la pagina e il riferimento. Dopo una modifica attendi l’aggiornamento dell’indice o ripeti il riconoscimento dove necessario." ]),
        .init("lens", .study, "Lente AI: seleziona, chiedi, conserva", "sparkle.magnifyingglass", "Risposta nel popup senza creare note automaticamente.", [
            "Scegli la Lente e seleziona area o testo. Dopo la selezione ritorna alla modalità precedente per evitare richieste involontarie.",
            "Scegli spiegazione, sintesi o ricerca disponibile. La risposta appare nel popup; i servizi remoti richiedono una Connessione AI attiva.",
            "Decidi se inserire la risposta nel foglio, salvarla come nota o chiudere senza conservarla. Controlla le fonti web." ], tools: [.lens]),
        .init("ai-connection", .study, "Collega il servizio AI", "network", "Account gestito o motore configurato.", [
            "Apri Connessione AI nel pannello studio e scegli un motore disponibile.",
            "Per il servizio gestito accedi all’account NeuralNotes: il backend deve essere pubblicato e configurato. Le chiavi dei provider restano sul server.",
            "Prova una richiesta breve e controlla errori, crediti e fonti. Senza servizio attivo restano gli strumenti locali, senza simulare risposte generative." ]),
        .init("study", .study, "Sintesi, glossario e mappe", "sparkles", "Ripassa dalle fonti del quaderno.", [
            "Apri Studio e scegli le pagine o le fonti da usare.",
            "Genera una sintesi, estrai i termini del glossario o consulta le mappe disponibili.",
            "Apri i riferimenti per tornare alle fonti. Le funzioni locali usano anche estrazione del testo; la generazione richiede il motore AI attivo." ]),
        .init("flashcards", .study, "Flashcard, quiz e ripasso", "rectangle.on.rectangle.angled", "Domande, risposte e pianificazione.", [
            "Dal pannello Studio crea o genera carte dalle fonti e controlla domanda e risposta.",
            "Avvia il ripasso, rispondi prima di mostrare la soluzione e valuta la difficoltà.",
            "Consulta scadenze e statistiche oppure usa quiz ed esercizi. I riferimenti alle pagine aiutano a correggere gli errori." ]),
        .init("links", .study, "Collegamenti fra pagine e web", "link", "Mantieni i riferimenti alle fonti.", [
            "Apri i collegamenti della pagina e crea un riferimento a una pagina o a un indirizzo web.",
            "Scegli un titolo che descriva il contenuto e verifica la destinazione prima di salvare.",
            "Tocca il collegamento per tornare alla fonte. Controlla anche i link dei risultati AI come qualsiasi altra fonte esterna." ]),
        .init("account", .protection, "Account, accesso email e privacy", "person.crop.circle", "Codice di accesso, profilo, dati ed eliminazione.", [
            "Dalla barra della libreria apri Account e servizi → Account NeuralNotes. Nella stessa scheda trovi centro sincronizzazione, iCloud e motore AI. Serve un backend NeuralNotes HTTPS configurato con servizio email attivo.",
            "Inserisci l’email, richiedi il codice e confermalo. La sessione è nel portachiavi; dal profilo gestisci nome, crediti e uscita.",
            "Esporta i dati o richiedi l’eliminazione con nuova verifica. Uscire non elimina i quaderni locali: su dispositivi condivisi gestiscili separatamente." ]),
        .init("account-sync", .protection, "Sincronizza con l’account NeuralNotes", "arrow.triangle.2.circlepath.icloud", "Invio, ricezione e conflitti fra dispositivi.", [
            "Accedi allo stesso account sui dispositivi e apri Account e servizi → Centro sincronizzazione. Chiudi i quaderni e scegli Sincronizza adesso per collegarli a questo account.",
            "Attiva il backup alla chiusura e, se vuoi, Solo Wi-Fi: sui quaderni già collegati prepara una copia e la mantiene in coda fino a una rete adatta. Il limite è 100 MB per quaderno; cartelle e cestino restano locali.",
            "I badge mostrano cloud, coda o conflitto. Da Versioni precedenti puoi scaricare una revisione come quaderno indipendente. Risolvi i conflitti conservando entrambe le copie o scegliendo una versione: prima della sostituzione locale viene conservato un backup." ]),
        .init("icloud", .protection, "Account Apple, iCloud e copie in File", "icloud", "Sincronizzazione privata e backup dei quaderni in iCloud Drive.", [
            "Apri Account e servizi → Account Apple e iCloud. Il servizio usa l’Account Apple in Impostazioni. Su due iPad usa lo stesso account se vuoi ritrovare i quaderni.",
            "Se la build è abilitata a CloudKit, verifica la connessione e usa Sincronizza un quaderno o Sincronizza tutti i quaderni chiusi. Attiva l’opzione automatica solo se vuoi sincronizzare l’intera libreria.",
            "Se entrambe le copie sono cambiate, importa quella remota come nuovo quaderno per confrontarle. Le eliminazioni locali restano nel cestino del dispositivo.",
            "In Backup in File, salva la copia di un quaderno chiuso scegliendo iCloud Drive. Ripristina una copia da File aggiunge il backup alla libreria come quaderno separato.",
            "Per ricevere le copie periodiche in iCloud Drive, scegli una cartella per le copie automatiche e controlla che Backup automatici sia attivo in Spazio e recupero." ]),
        .init("backup", .protection, "Backup automatici e recupero", "externaldrive.badge.checkmark", "Versioni locali e copie esterne.", [
            "Apri Spazio e archiviazione per vedere i backup e configurare una cartella esterna per le copie automatiche.",
            "Conserva un export nativo in File prima di aggiornare o spostare il Playground. Copie diverse dell’app possono usare librerie locali separate.",
            "Se mancano quaderni apri Account e servizi → Assistenza sui quaderni → Recupero quaderni o importa un backup. Non eliminare i dati dell’app per risolvere un errore di compilazione." ]),
        .init("status", .protection, "Stato del salvataggio e spazio", "checkmark.circle", "Dettagli a richiesta e conferme discrete.", [
            "Tocca l’icona di stato in basso per i dettagli e il comando Salva adesso.",
            "Le conferme appaiono pochi istanti. In caso di errore controlla spazio libero e permessi prima di chiudere.",
            "Da Spazio e archiviazione controlla audio e backup. Due copie recenti vengono protette anche se superano il budget calcolato." ]),
        .init("diagnostics", .protection, "Verifica sul dispositivo", "checkmark.seal", "Controlli isolati e collaudo fisico.", [
            "Nella versione di sviluppo trovi Verifica sul dispositivo in Account e servizi → Assistenza sui quaderni.",
            "I test usano documenti di prova e mostrano i risultati per area. Non sostituiscono il collaudo del tuo materiale reale.",
            "Prima della delivery verifica audio lungo, standby, fotocamera, PDF grandi e un aggiornamento conservando il backup dei quaderni." ]),
        .init("laser", .writing, "Puntatore laser", "scope", "Indica un punto senza aggiungere inchiostro permanente.", [
            "Dal menu dell’editor attiva Puntatore laser per spiegare o mostrare una parte del foglio.",
            "Muovi la punta sul contenuto da indicare. Il segno temporaneo aiuta a seguire la spiegazione e non diventa un appunto.",
            "Disattiva il puntatore per riprendere la scrittura. Verifica lo strumento attivo prima di aggiungere nuovi tratti." ]),
        .init("study-tape", .study, "Nastro per il ripasso", "rectangle.fill", "Nascondi una risposta e prova a ricordarla.", [
            "Dal menu di inserimento scegli Nastro per il ripasso per aggiungere una copertura sul foglio.",
            "Posiziona e ridimensiona il nastro sopra il testo da nascondere usando lo strumento Oggetti.",
            "Usa il controllo del nastro per mostrare o nascondere il contenuto mentre ripassi. Puoi spostarlo o eliminarlo dal menu della selezione." ]),
        .init("diagrams", .writing, "Diagrammi con i punti blu", "point.topleft.down.curvedto.point.bottomright.up", "Blocchi collegati, con testo modificabile.", [
            "Disegna una forma e selezionala con Oggetti: compaiono quattro punti blu. Tocca un punto per creare un blocco uguale collegato, a 48 punti di distanza se c’è spazio.",
            "Trascina un punto su un altro oggetto per collegarlo. Nel vuoto nasce un blocco; trattieni circa mezzo secondo per lasciare invece un estremo libero. Gli estremi seguono spostamenti, dimensioni e rotazione.",
            "Fai doppio tocco dentro un blocco o su un connettore per scrivere. Usa Aa per elenchi e rientri; puoi ridurre il carattere automaticamente. Dal menu del connettore scegli Dritto, Curvo, A gomito e lo stile.",
            "Copia più blocchi per includere anche i collegamenti interni. Le mappe create da uno schema AI si modificano con gli stessi strumenti. Annulla torna indietro di un’operazione." ], tools: [.objects]),
        .init("marker-words", .writing, "Evidenziatore sottile e parole PDF", "highlighter", "Larghezza reale e parole agganciate, senza coprire il testo.", [
            "Tieni premuto Evidenziatore e scegli Tratto libero. Larghezza reale scende fino a 1 punto. Questo valore è lo spessore effettivo sulla pagina, indipendente dallo zoom.",
            "Scegli Parole e sottolinea come con la Lente nei PDF, nei testi inseriti, nelle etichette o nelle scansioni. Se la lettura è ancora in corso, attendi il suggerimento in basso e tocca Evidenzia per confermare. Un nuovo gesto lo chiude. Se non trova parole, tocca Tratto libero per disegnare a partire da 1 pt.",
            "Il colore viene composto con il foglio e il PDF senza schiarire le lettere nere; l’inchiostro della penna resta sopra. Lo stesso criterio si usa nelle anteprime e nell’esportazione. Un solo annulla rimuove l’intera evidenziazione." ], tools: [.marker]),
        .init("pdf-highlight", .pages, "Testo ed evidenziazioni del PDF", "highlighter", "Seleziona testo digitale e conserva i riferimenti.", [
            "Apri lo studio PDF e un documento con testo selezionabile. I PDF composti soltanto da scansioni possono richiedere OCR.",
            "Seleziona le righe da copiare o evidenziare con i controlli PDF disponibili; usa l’indice per raggiungere una sezione.",
            "Riporta le parti utili negli appunti e controlla il risultato. Per un tratto libero sopra la pagina usa invece l’evidenziatore dell’editor." ]),
        .init("tool-options", .writing, "Apri le opzioni di qualsiasi strumento", "slider.horizontal.3", "Tocco, pressione prolungata e opzioni dal catalogo.", [
            "Nella toolbar tocca rapidamente un’icona per attivare il suo strumento. Tieni premuto il dito sull’icona finché si apre il pannello delle opzioni. La mini toolbar espansa di Solo foglio supporta lo stesso gesto.",
            "Se l’icona non è fra i preferiti, tocca il + cerchiato e scorri fino allo strumento. Tieni premuto il nome oppure usa il pulsante con i cursori sul lato destro della riga.",
            "Le opzioni dipendono dallo strumento. Per esempio, Gomma mostra bersaglio, modalità e dimensione, Penna mostra punte e preset, Goniometro mostra geometria e misura. Tocca fuori per chiudere senza cambiare l’assetto del foglio." ]),
        .init("scratch", .writing, "Cancella facendo uno scarabocchio", "scribble.variable", "Cancella una parola con la penna o nel campo di testo.", [
            "Apri Workspace → Gesti e automatismi e attiva Scarabocchio per cancellare. Con Penna scrivi due parole ben distanziate, sollevando spesso la punta per creare tratti separati.",
            "Sopra la parola da togliere traccia un solo zig zag serrato con più inversioni avanti e indietro. Rilascia sopra la parola. NeuralNotes valuta quanto lo scarabocchio copre i singoli tratti. Un tratto continuo che attraversa più lettere può sparire interamente.",
            "Lo stesso gesto con Penna può togliere parole da caselle di testo sul livello modificabile. Dentro una casella già in modifica lo zig zag è invece il comando Scrivi a mano di iPadOS. Da impostazioni Apple Pencil attiva Scrivi a mano per quest’ultimo caso.",
            "Se il segno resta sul foglio, annullalo, controlla strumento e livello e ripeti con passate più fitte su una zona piccola. Per togliere solo una parte di un tratto continuo usa Gomma parziale." ], tools: [.pen, .eraser, .text]),
        .init("pencil-gestures", .writing, "Apple Pencil e gesti con le dita", "hand.draw", "Scrittura, zoom, scorrimento e comandi della Pencil compatibile.", [
            "Con Scrittura con il dito disattivata, usa Pencil per scrivere e il dito per muoverti. Il doppio tocco del dito alterna pagina intera e larghezza. Se abiliti la scrittura con il dito, scorri e fai doppio tocco con due dita; pizzica sempre con due dita.",
            "Con Trascina oltre il fondo per avanzare attivo nel Workspace, trascina oltre il fondo nella navigazione verticale. Avanzi alla pagina dopo o aggiungi una pagina se sei già all’ultima.",
            "Se la Pencil supporta doppio tocco o pressione sul corpo, configura il gesto in Impostazioni → Apple Pencil. NeuralNotes segue l’azione del sistema: cambia gomma, torna allo strumento precedente o apre le opzioni. Dove supportato, il passaggio sopra il foglio mostra l’ingombro dello strumento.",
            "Il doppio tocco sul corpo della Pencil e il doppio tocco sul foglio sono gesti distinti. Se il tuo modello non offre il primo, usa le icone e la pressione prolungata della toolbar." ]),
        .init("keyboard-editor", .writing, "Scorciatoie da tastiera del quaderno", "keyboard", "Cerca, naviga e modifica con la tastiera fisica.", [
            "Esci dal campo di testo con Fine e tocca il foglio. P sceglie Penna, E Gomma, H Evidenziatore, L Lazo, T Testo, S Rettangolo, G Goniometro e R Righello. I numeri da 1 a 5 richiamano i preset di penna salvati. Queste lettere nel campo attivo scrivono testo.",
            "Freccia sinistra o Pagina su torna indietro. Freccia destra o Pagina giù avanza. ⇧⌘N aggiunge una pagina e ⌘N crea un quaderno dalla libreria. ⌘T apre una scheda e ⌘W chiude quella corrente.",
            "⌘0 adatta la pagina intera, ⌘+ ingrandisce, ⌘− riduce e ⌘. alterna Solo foglio. ⌘F cerca nel quaderno, ⇧⌘F cerca nella libreria e ⌘K attiva o disattiva la Lente.",
            "⌘Z annulla e ⇧⌘Z ripristina. ⌘A seleziona tutto, ⌘X taglia, ⌘D duplica l’oggetto selezionato. Nelle azioni della selezione ⌘C copia e ⌘V incolla. ⇧⌘V incolla testo senza lo stile della fonte. Per le scorciatoie di formattazione apri il tutorial Pedice, apice e incolla." ]),
        .init("pen-presets", .writing, "Punte, spessori e preset di penna", "pencil.tip", "Scegli la resa dell’inchiostro e richiamala rapidamente.", [
            "Tieni premuta Penna e apri Tipo di penna. Confronta Penna, Matita, Monolinea, Stilografica, Acquerello, Pastello e Calligrafica fra i tipi disponibili sulla tua versione di iPadOS.",
            "Regola colore e spessore e prova due tratti. Puoi usare i campioni recenti, scegliere un colore con il selettore o impostarlo con un valore esadecimale nella tavolozza. Lo spessore si applica ai tratti successivi.",
            "Usa Salva questa penna per registrare tipo, colore e spessore. Richiama il preset dalle opzioni o premendo il numero del preset, da 1 a 5. La palette dell’evidenziatore rimane separata." ], tools: [.pen]),
        .init("pdf-snippet", .pages, "Ritaglia un pezzo di PDF negli appunti", "crop", "Inserisci una figura come immagine oppure una citazione come testo.", [
            "Apri il quaderno di destinazione e controlla che il livello attivo sia visibile e sbloccato. Tocca PDF affiancato nella barra superiore, poi Apri PDF da File. Per un PDF già usato nel quaderno puoi scegliere il nome della fonte.",
            "Se vuoi una figura, tocca l’icona Ritaglia PDF negli appunti. Nel riquadro PDF trascina fra gli angoli della zona da conservare e rilascia. Attendi l’inserimento come immagine nella pagina del quaderno. Con Oggetti toccala, spostala o ridimensionala.",
            "Se vuoi parole modificabili, esci dal ritaglio e seleziona testo digitale nel PDF con le maniglie, poi tocca Inserisci testo. Se il PDF contiene solo una scansione, puoi ritagliare il blocco e usare Riconosci un’area per leggere il testo.",
            "La fonte esterna rimane un riferimento consultabile. Annulla rimuove l’inserimento dal quaderno. Per annotare tutte le pagine come fogli del quaderno, usa invece Importa PDF." ]),
        .init("shape-line-arrow", .writing, "Linea e Freccia con estremi modificabili", "arrow.up.right", "Disegna da un punto all’altro e cambia le punte.", [
            "Scegli Linea o Freccia dal + cerchiato. Per la freccia appoggia la punta nel punto di partenza e trascina verso il punto che vuoi indicare.",
            "Con Oggetti seleziona la figura e muovi uno dei due estremi. Per agganciare una linea vicino a un angolo standard, controlla l’aggancio nelle opzioni forme.",
            "Apri Stile forme per cambiare spessore, colore e tratteggio. Per le forme che lo consentono scegli dove mettere le punte. Il connettore da un nodo della mappa segue invece il suo nodo se lo sposti." ], tools: [.line, .arrow]),
        .init("shape-closed", .writing, "Cerchio, Rettangolo, Triangolo e Rombo", "square.on.circle", "Disegna figure chiuse, poi cambia forma e riempimento.", [
            "Scegli Cerchio per un’ellisse e trascina in un riquadro largo o alto. Per un cerchio regolare usa un riquadro quadrato. Seleziona Rettangolo, Triangolo o Rombo per lavorare nello stesso modo con un profilo diverso.",
            "Tocca la figura con Oggetti. Usa le maniglie per cambiare dimensione o rotazione. In Stile forme regola contorno e riempimento. Per il rettangolo usa il raggio degli angoli quando disponibile.",
            "Con Stile per le nuove forme imposti il prossimo disegno. Le forme già presenti conservano il proprio stile fino a quando le selezioni e applichi una modifica." ], tools: [.ellipse, .rectangle, .triangle]),
        .init("shape-polygons", .writing, "Poligoni, stelle e archi", "star", "Modifica lati, vertici, punte e apertura.", [
            "Nel menu Inserisci con l’icona della foto scegli Poligono, Poligono libero, Stella o Arco. Il poligono regolare e la stella usano le opzioni per numero di lati o punte.",
            "Per Poligono libero tocca un punto per ogni vertice e chiudi la figura come indicato dalla barra. Con Oggetti selezionala e sposta un vertice. Nella stella puoi cambiare la profondità delle punte; nell’arco, l’inizio e l’apertura.",
            "Dopo aver modificato un parametro, prova Annulla e Ripristina. Stile forme applica colori e contorno alla selezione; controlla che stia lavorando sulla forma giusta prima di confermare." ]),
        .init("text-scribble", .writing, "Scrivi a mano dentro una casella", "character.cursor.ibeam", "Correggi testo digitato usando i gesti di iPadOS.", [
            "In Impostazioni → Apple Pencil attiva Scrivi a mano. Nell’app scegli Testo e tocca la pagina. Scrivi con Pencil nel campo attivo e aspetta la conversione in testo modificabile.",
            "Traccia uno zig zag su una parola per cancellarla. Tieni ferma la punta in un punto del testo per aprire uno spazio in cui scrivere. Traccia una breve linea verticale tra due caratteri per unirli o separarli.",
            "Cerchia o sottolinea una parte del testo per selezionarla. Il doppio tocco seleziona la parola, tre tocchi selezionano un paragrafo. Usa le maniglie per regolare la selezione. Tocca Fine quando vuoi tornare al foglio." ], tools: [.text]),
        .init("study-maps", .study, "Elenchi, checklist e mappe di Studio", "point.3.connected.trianglepath.dotted", "Costruisci uno schema o trasformalo partendo da un elenco.", [
            "Dal + cerchiato apri Studio → Inserisci. Scegli un modello fra mappa concettuale, causa e conseguenza, confronto, albero gerarchico, domanda e risposta e scheda infermieristica. Regola colore e nodi prima di inserire.",
            "Per un elenco, scrivi una voce per riga, con due spazi all’inizio delle voci secondarie. Scegli Punti, Numeri o Checklist. Usa Inserisci elenco per ottenere un oggetto di testo modificabile, oppure crea una mappa per avere nodi collegati.",
            "Seleziona un nodo con Oggetti. Fai doppio tocco per rinominarlo. I punti sul bordo servono a collegare un altro nodo o aggiungerne uno. Usa Collegamenti e fonti per associare un nodo a un’altra pagina." ]),
        .init("study-notes", .study, "Post-it, linguette e capitoli", "note.text", "Segna dubbi e punti chiave e ritrovali da un indice.", [
            "In Studio → Post-it inserisci un richiamo e scegli fra Importante, Da ripassare, Dubbio ed Esempio. Scrivi nel campo e scegli un colore. Con Oggetti sposta il post-it o apri Modifica selezione.",
            "Usa la linguetta per richiudere il post-it e ritrovalo da Studio → Post-it. Tocca una voce dell’elenco per raggiungere la pagina del richiamo.",
            "In Studio → Capitoli crea o modifica una sezione e assegna una pagina. Usa il colore per distinguerla e attiva le linguette laterali. Tocca una linguetta per saltare al capitolo. Puoi riorganizzare le sezioni dall’indice." ]),
        .init("layer-exports", .pages, "Esportazioni mirate e scotch nel PDF", "square.and.arrow.up", "Scegli formato, livelli e cosa rivelare nel documento condiviso.", [
            "Da ⋯ → Esporta → Scegli livelli e formato scegli PDF, immagine o quaderno nativo fra le opzioni offerte. Per il PDF puoi usare tutti i livelli, quelli visibili o selezionarli esplicitamente.",
            "Con Scotch nel PDF scegli se esportare lo stato del foglio, il contenuto coperto o le risposte senza scotch. Apri il file prodotto e controlla prima di condividerlo.",
            "Dal resto del menu Esporta puoi scegliere PDF vettoriale o con aspetto PencilKit, pagina PNG o JPEG, area selezionata PNG, testo semplice, Markdown, raccolta evidenziazioni PDF e Stampa. Il formato nativo serve quando vuoi mantenere il quaderno modificabile." ]),
        .init("quick-note", .library, "Nota rapida, Inbox e cestino dei quaderni", "tray", "Cattura un’idea senza scegliere subito dove archiviarla.", [
            "Dalla barra laterale della libreria tocca Nota rapida. Scrivi nel foglio che si apre e torna alla libreria quando hai finito.",
            "Apri Inbox per trovare le note rapide. Dal menu del quaderno puoi sistemare il titolo, aggiungere tag e spostarlo in una cartella.",
            "Se elimini un quaderno, cercalo nel Cestino della libreria per ripristinarlo. Il cestino del quaderno, dentro la griglia Pagine, serve invece per i singoli fogli." ]),
        .init("clipboard-selection", .writing, "Copia, taglia, duplica e incolla una selezione", "doc.on.clipboard", "Sposta contenuti modificabili o ricava un’immagine trasparente.", [
            "Con il lazo misto o con Oggetti seleziona inchiostro e oggetti. Copia mantiene l’originale. Taglia rimuove la selezione dopo averla copiata. Duplica aggiunge una copia sulla pagina.",
            "Usa Incolla dalla barra della selezione. Se lo spazio si riduce, tocca i due fogli per copiare, le forbici per tagliare o la tavoletta con il foglio per incollare. Apri Azioni (⋯) per i comandi che non entrano nella barra. Per scegliere una destinazione precisa, tocca Altra pagina. Copiando insieme due nodi puoi mantenere i collegamenti interni alla selezione.",
            "Per usare il risultato come immagine in un’altra app, scegli Copia come immagine o Condividi immagine. Il PNG della selezione ha sfondo trasparente. Per esportare anche la carta scegli Pagina PNG." ], tools: [.lasso, .objects]),
        .init("document-attachments", .pages, "Allegati e inserimento da File", "paperclip", "Scegli quando importare un documento e quando conservarlo come allegato.", [
            "Apri ⋯ → Inserisci. Importa immagine porta una foto nel foglio, Importa PDF crea pagine, Aggiungi pagine da un backup copia i contenuti del quaderno selezionato.",
            "Per conservare un file insieme agli appunti senza trasformarlo in nuove pagine, usa Aggiungi allegato e selezionalo da File.",
            "Con un’altra app affiancata puoi anche trascinare sulla pagina contenuti compatibili. Controlla pagina, file e formato prima di proseguire." ]),
        .init("lecture-notes", .audio, "Trascrizioni per capitoli e sbobina", "doc.richtext", "Passa dal parlato agli appunti con riferimenti audio.", [
            "Apri la trascrizione di una sessione. Seleziona Per minuto o Per capitoli e tocca un riferimento temporale per ascoltare da quel punto. Esporta capitoli crea una copia Markdown.",
            "Dalla sessione apri la sezione Sbobina. Per generare appunti strutturati serve una trascrizione e un servizio AI compatibile configurato. Leggi la richiesta di consenso prima di inviare testo.",
            "Se disponibile, apri Leggi la sbobina, ascolta da un blocco e controlla il testo rispetto alla registrazione. Nelle azioni puoi esportare Markdown o inserire il risultato come pagine del quaderno." ]),
        .init("search-global", .study, "Cerca in più quaderni e torna alla fonte", "magnifyingglass", "Distingui la ricerca locale delle pagine dalla ricerca in libreria.", [
            "Da ⋯ → Documento → Cerca nel documento, oppure ⌘F, cerca nella pagina e nel quaderno aperto. Seleziona il risultato per passare alla pagina e vedere l’evidenziazione disponibile.",
            "Dalla libreria usa Cerca negli appunti, oppure ⇧⌘F mentre sei nell’editor, per cercare in più quaderni. Un termine presente solo in una scansione o nella grafia può richiedere il riconoscimento OCR.",
            "Verifica quaderno, numero di pagina ed estratto prima di aprire un risultato. Se una parola scritta a mano manca, riconosci una pagina o un’area e cerca di nuovo dopo il salvataggio." ]),
        .init("study-session", .study, "Prepara una pagina da ripassare", "eye.slash", "Copri, rivela e verifica le risposte una alla volta.", [
            "Scrivi una domanda seguita dalla risposta su più righe. Vai in Studio → Ripasso e inserisci uno scotch sopra la prima risposta. Con Oggetti spostalo o ridimensionalo per lasciare la domanda leggibile.",
            "Prova Pieno, Trasparente e A righe dalle opzioni. Il trasparente lascia intravedere il contenuto; usa una copertura piena quando vuoi ricordarlo senza indizi. Con uno strumento diverso da Oggetti, tocca la copertura per rivelarla o ricoprirla.",
            "Avvia Inizia ripasso sul livello modificabile. Usa Scopri prossima e Ricopri tutte, poi esci con Fine. Controlla lo stato delle coperture prima di condividere un PDF." ]),
        .init("pencil-navigation-rail", .pages, "Barra pagine, anteprima e comandi rapidi", "slider.horizontal.below.rectangle", "Scorri fino a una pagina e gestisci i fogli senza chiudere l’editor.", [
            "Trascina il cursore della barra in basso. Leggi il numero e la miniatura dell’anteprima. Rilascia per aprire quel foglio. Tocca il contatore per saltare direttamente a un numero.",
            "Usa le frecce per passare al foglio vicino. Il + in basso aggiunge una pagina; nel menu ⋯ della barra puoi inserire una pagina bianca dopo questa, duplicare, riordinare o aprire la griglia.",
            "Il + cerchiato della toolbar in alto ha un altro compito: apre il catalogo degli strumenti e Studio. In Solo foglio puoi tornare alla vista normale per riaprire la barra pagine." ])
    ]
}

