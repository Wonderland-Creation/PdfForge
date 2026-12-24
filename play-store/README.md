# PDFForge — pacchetto Google Play

Tutto quello che serve per compilare la scheda su Play Console. Copia e incolla.

## Dati app

| Campo | Valore |
|---|---|
| Nome app | PDFForge |
| ID pacchetto | `com.wonderlandcreation.pdfforge` |
| Categoria | Produttività |
| Tipo | App, gratuita |
| Lingua predefinita | Italiano (it-IT) |
| Privacy policy | https://github.com/Wonderland-Creation/PdfForge/blob/main/PRIVACY.md |
| File da caricare | `PDFForge-<n>.aab` dalla GitHub Release (non l'APK) |

## Scheda dello store — Italiano

**Titolo (max 30):**
```
PDFForge - Editor PDF offline
```

**Descrizione breve (max 80):**
```
Modifica, firma, scansiona e converti PDF in Word. Gratis, offline, senza ads.
```

**Descrizione completa (max 4000):**
```
PDFForge è un editor PDF completo che funziona interamente sul tuo telefono. Nessun account, nessun caricamento su server, nessuna pubblicità.

COSA PUOI FARE
• Aprire e leggere qualsiasi PDF
• Annotare: evidenziare, sottolineare, barrare, disegnare a mano libera, forme, note e testo
• Firmare documenti con la tua firma
• Compilare moduli PDF
• Aggiungere timbri personalizzati
• Cercare testo in tutto il documento
• Oscurare in modo definitivo testo e immagini riservate
• Unire PDF inserendo pagine da altri file
• Riordinare le pagine trascinandole
• Estrarre pagine in un nuovo PDF
• Dividere un PDF in più file
• Annulla / ripeti illimitati
• Scansionare documenti con la fotocamera
• Creare PDF da foto, immagini o testo
• Convertire Word (.docx) e TXT in PDF
• Esportare PDF in Word con tabelle, elenchi e immagini, oppure in testo o immagini
• Comprimere e ruotare i PDF
• Firma digitale PAdES con la carta d'identità elettronica (CIE, via NFC) o con un certificato (.p12 / .pfx)
• Aprire PDF protetti da password
• Salvare sul file originale, con bozza automatica delle modifiche
• OCR: rendere ricercabile il testo dei PDF scansionati
• Salvare dove vuoi tu

PRIVACY PRIMA DI TUTTO
I tuoi documenti non lasciano mai il telefono. PDFForge funziona senza Internet e non raccoglie alcun dato (serve la rete solo per scaricare una volta il modello OCR, se lo usi).

GRATIS E SENZA PUBBLICITÀ
Nessun abbonamento, nessuna funzione bloccata, nessuna pubblicità.
```

## Store listing — English (opzionale, consigliata)

**Title:** `PDFForge - Offline PDF Editor`

**Short description:** `Edit, sign, annotate, merge and split PDFs. Free, offline, no ads.`

**Full description:**
```
PDFForge is a full PDF editor that runs entirely on your phone. No account, no uploads, no ads.

WHAT YOU CAN DO
• Open and read any PDF
• Annotate: highlight, underline, strikeout, freehand, shapes, notes and text
• Sign documents
• Fill in PDF forms
• Add custom stamps
• Search text across the whole document
• Permanently redact sensitive text and images
• Merge PDFs by inserting pages from other files
• Reorder pages by drag and drop
• Extract pages into a new PDF
• Split a PDF into multiple files
• Unlimited undo / redo
• Scan documents with the camera into PDF
• Create PDFs from images or text
• Convert Word (.docx) and TXT to PDF
• Export PDF to Word, text or images
• Compress and rotate PDFs
• PAdES digital signatures with the Italian electronic ID card (CIE, over NFC) or a certificate (.p12 / .pfx)
• Open password-protected PDFs
• Save over the original file, with automatic drafts
• OCR: make scanned PDFs searchable
• Save wherever you want

PRIVACY FIRST
Your documents never leave your phone. PDFForge works without Internet and collects no data (the network is used only for a one-time OCR model download, if you use OCR).

FREE, NO ADS
No subscriptions, no locked features, no ads.
```

## Sicurezza dei dati (Data safety)

| Domanda | Risposta |
|---|---|
| L'app raccoglie o condivide dati utente? | **No** |
| Tutti i dati sono criptati in transito? | Non applicabile (nessun dato trasmesso) |
| Gli utenti possono chiedere l'eliminazione dei dati? | Non applicabile (nessun dato raccolto) |

## Contenuti dell'app (App content)

| Sezione | Risposta |
|---|---|
| Pubblicità | L'app **non** contiene annunci |
| Accesso all'app | Tutte le funzioni sono disponibili senza restrizioni / login |
| Classificazione contenuti (IARC) | Categoria "Utility, produttività, comunicazione o altro"; rispondi **No** a tutte le domande su violenza, sesso, gioco d'azzardo, ecc. → PEGI 3 |
| Pubblico di destinazione | 18+ (evita gli obblighi della Families Policy) |
| App di notizie | No |
| ID pubblicità | L'app **non** usa l'ID pubblicità |
| App governative | No |
| Funzionalità finanziarie | Nessuna |
| Salute | Nessuna |

## Grafica richiesta

| Elemento | Formato |
|---|---|
| Icona app | pronta: `play-store/grafica/icona-512.png` |
| Immagine in evidenza | pronta: `play-store/grafica/immagine-in-evidenza-1024x500.png` |
| Screenshot telefono | almeno 2 (consigliati 4–8), 9:16, lato tra 320 e 3840 px |

Gli screenshot li fai dall'app installata con l'APK: home, PDF aperto, annotazione, firma, gestione pagine.

## Percorso di pubblicazione

1. Crea l'account sviluppatore su https://play.google.com/console (25 $, verifica identità con documento).
2. **Crea app** → nome PDFForge, lingua italiano, app, gratuita.
3. **Configurazione → Integrità app → Firma dell'app**: lascia attiva la firma dell'app di Google Play (Play App Signing). La chiave in `pdfforge-upload.jks` diventa la *chiave di caricamento*.
4. Compila tutte le sezioni di **Contenuti dell'app** con le risposte sopra.
5. Compila la **Scheda dello store principale** con i testi e la grafica.
6. **Test → Test chiuso**: crea una release, carica l'`.aab`, aggiungi un elenco di almeno **12 tester** (indirizzi Gmail) e pubblica. I tester devono accettare l'invito dal link e tenere l'app installata.
7. Dopo **14 giorni** di test chiuso con 12+ tester attivi, da **Dashboard** chiedi l'accesso alla produzione (Google fa qualche domanda sul test).
8. **Produzione** → nuova release → stesso `.aab` (o uno più recente) → invio per revisione.

Ogni nuova versione: push su `main` → GitHub Actions genera un nuovo `.aab` con versionCode più alto → caricalo come nuova release.
