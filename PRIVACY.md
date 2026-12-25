# Informativa sulla privacy di PDFForge

*Ultimo aggiornamento: 25 dicembre 2026*

PDFForge ("l'app") è un editor PDF per Android sviluppato da Kreshnik Aliaj (Wonderland-Creation). Questa informativa spiega come l'app tratta i tuoi dati.

## In breve

**PDFForge non raccoglie, non invia e non condivide alcun dato personale.** L'app funziona interamente offline sul tuo dispositivo.

## Dati trattati

- **Documenti PDF**: i file che apri vengono letti ed elaborati solo nella memoria del tuo dispositivo. Non vengono caricati su server, né nostri né di terzi.
- **Salvataggio**: i PDF modificati vengono salvati sul file che hai aperto o nella posizione che scegli tu tramite il selettore di file di Android.
- **Bozze automatiche**: finché non salvi, l'app tiene una copia delle modifiche nella propria cartella privata sul telefono, per non farti perdere il lavoro. Le altre app non possono leggerla ed è esclusa dal backup di Android. Viene cancellata quando salvi, quando chiudi senza salvare o quando elimini la bozza. Se il PDF è protetto da password, lo è anche la bozza; la password non viene salvata.
- **Nessun account**: l'app non richiede registrazione né accesso.
- **Nessuna analisi o pubblicità**: l'app non contiene strumenti di analisi, tracciamento, pubblicità o SDK di terze parti che raccolgono dati.
- **Connessione di rete solo per il modello OCR**: tutte le funzioni lavorano senza Internet. L'unica eccezione è il riconoscimento del testo (OCR): la prima volta che lo usi, e solo se lo confermi, l'app scarica il modello di riconoscimento (circa 21 MB, PaddleOCR PP-OCRv5) da GitHub e ne verifica l'integrità. Il download non contiene né invia alcun tuo dato o documento: il riconoscimento avviene poi interamente sul telefono.

## Permessi

L'app accede ai file solo quando li selezioni tu tramite il selettore di documenti di sistema. Non chiede l'accesso a tutta la memoria del dispositivo.

La fotocamera viene usata solo quando tocchi "Scansiona" per fotografare un documento: le foto restano sul dispositivo e vengono usate solo per creare il PDF.

L'NFC viene usato solo per firmare con la carta d'identità elettronica.

L'app chiede ad Android quale app apre oggi i PDF, solo per proporti di impostare PDFForge come predefinita.

Quando usi "Condividi", il file viene passato all'app che scegli tu (ad esempio email o messaggistica) tramite il menu di condivisione di Android.

## Firma digitale

**Con la carta d'identità elettronica (CIE)**: l'app legge la carta via NFC solo mentre firmi. Il PIN serve per quella firma e non viene salvato; se è sbagliato, l'app ricorda solo quanti tentativi restano, per avvisarti prima dell'ultimo. Dalla carta l'app legge il certificato, che contiene nome, cognome e codice fiscale: finisce nel PDF firmato, come previsto dallo standard, e in nessun altro posto. Nulla viene inviato in rete.

**Con un certificato**: scegli tu il file del certificato (.p12 / .pfx) e ne inserisci la password. Il certificato e la chiave privata vengono letti solo nella memoria dell'app per il tempo in cui è aperta: non vengono salvati, copiati altrove né inviati. Nel PDF firmato finisce solo la parte pubblica del certificato, come previsto dallo standard di firma PAdES.

## Minori

L'app non raccoglie dati di alcun utente, minori compresi.

## Modifiche

Eventuali modifiche a questa informativa saranno pubblicate in questa pagina con una nuova data di aggiornamento.

## Contatti

Per domande: https://github.com/Wonderland-Creation/PdfForge/issues

---

# PDFForge Privacy Policy (English)

PDFForge does not collect, transmit or share any personal data. PDF files are processed only on your device and saved only where you choose. The app has no accounts, analytics, ads or third-party tracking SDKs. It works offline; the only network access is a one-time, user-confirmed download of the OCR model (no user data is sent). Unsaved edits are kept as a draft in the app's private storage on the device (excluded from backup) and deleted once you save or discard them. Signing certificates (.p12/.pfx), PDF passwords and the PIN of the Italian electronic ID card (read over NFC only while signing) are held in memory only and never stored or transmitted; after a wrong PIN the app only remembers how many attempts are left, to warn you before the last one. Contact: https://github.com/Wonderland-Creation/PdfForge/issues
